using D1V.Core.Client;
using D1V.Core.Localization;
using D1V.Core.Options;
using D1V.Core.Protocol;
using D1V.Core.Store;

namespace D1V.Core.Workbench;

// SessionImport.swift without UI: importing conversations from other coding agents.

public sealed class SessionImportSummary
{
    public int Created { get; private set; }
    public int Updated { get; private set; }
    public int Unchanged { get; private set; }
    public int Failed { get; private set; }
    public long NewMessages { get; private set; }
    public string? LastError { get; private set; }
    public string? FirstSession => Sessions.Count > 0 ? Sessions[0] : null;
    /// <summary>Sessions created or updated, in order.</summary>
    public List<string> Sessions { get; } = [];

    public void Add(IEnumerable<LocalImportOutcome> outcomes)
    {
        foreach (var outcome in outcomes)
        {
            switch (outcome.Status)
            {
                case LocalImportStatus.Created: Created++; break;
                case LocalImportStatus.Updated: Updated++; NewMessages += outcome.Messages; break;
                case LocalImportStatus.Unchanged: Unchanged++; break;
                default:
                    Failed++;
                    LastError = outcome.Error ?? LastError;
                    break;
            }
            if (outcome.Status is LocalImportStatus.Created or LocalImportStatus.Updated && outcome.SessionId is { } id) Sessions.Add(id);
        }
    }

    public void AddFailure(int count, string message)
    {
        Failed += count;
        LastError = message;
    }

    public string Text
    {
        get
        {
            var parts = new List<string>();
            if (Created > 0) parts.Add(L.T("{0} imported", Created));
            if (Updated > 0) parts.Add(L.T("{0} updated with {1} new messages", Updated, NewMessages));
            if (Unchanged > 0) parts.Add(L.T("{0} had nothing new", Unchanged));
            if (Failed > 0) parts.Add(L.T("{0} failed", Failed));
            return parts.Count == 0 ? L.T("Nothing to import") : string.Join(L.IsChinese ? "，" : ", ", parts);
        }
    }
}

public enum SessionImportPhase { Loading, Ready, Importing, Finished }

/// <summary>Selection and progress of the import dialog. Lives on the UI thread; <see cref="Changed"/> asks the view to redraw.</summary>
public sealed class SessionImportModel(LocalAgentStore store)
{
    /// <summary>Conversations per call: progress moves while a long list imports.</summary>
    public const int Batch = 5;

    private readonly Dictionary<LocalImportSource, IReadOnlyList<LocalImportCandidate>> _candidates = [];
    private readonly Dictionary<LocalImportSource, string> _failures = [];
    private readonly HashSet<string> _selected = new(StringComparer.Ordinal);
    private string _query = "";

    public event Action? Changed;

    public LocalImportSource Source { get; private set; } = LocalImportSource.ClaudeCode;
    public SessionImportPhase Phase { get; private set; } = SessionImportPhase.Loading;
    public int Done { get; private set; }
    public int Total { get; private set; }
    public SessionImportSummary? Summary { get; private set; }
    public IReadOnlySet<string> Selected => _selected;
    public bool IsBusy => Phase == SessionImportPhase.Importing;

    public string Query
    {
        get => _query;
        set { _query = value; Changed?.Invoke(); }
    }

    public IReadOnlyList<LocalImportCandidate> Candidates(LocalImportSource source) => _candidates.GetValueOrDefault(source) ?? [];
    public string? Failure(LocalImportSource source) => _failures.GetValueOrDefault(source);

    /// <summary>The agents installed on this computer: those with conversations to import (or that failed to list).</summary>
    public IReadOnlyList<LocalImportSource> Detected =>
        LocalImportSources.All.Where(s => Candidates(s).Count > 0 || _failures.ContainsKey(s)).ToList();

    public IReadOnlyList<LocalImportCandidate> Shown
    {
        get
        {
            var all = Candidates(Source);
            var query = _query.Trim();
            return query.Length == 0 ? all : all.Where(c => c.Title.Contains(query, StringComparison.CurrentCultureIgnoreCase)
                || c.Cwd.Contains(query, StringComparison.CurrentCultureIgnoreCase)).ToList();
        }
    }

    public int Updates => Candidates(Source).Count(c => c.HasNew);

    /// <summary>What "Import All" takes: everything new in every agent found, whichever one is shown.</summary>
    public IReadOnlyList<(LocalImportSource Source, IReadOnlyList<string> Ids)> EverythingNew =>
        LocalImportSources.All
            .Select(s => (s, (IReadOnlyList<string>)Candidates(s).Where(c => c.WantsImport).Select(c => c.SourceId).ToList()))
            .Where(p => p.Item2.Count > 0).ToList();

    public int EverythingNewCount => EverythingNew.Sum(p => p.Ids.Count);

    private sealed record Scan(LocalImportSource Source, IReadOnlyList<LocalImportCandidate>? Found, string? Error, bool Unsupported);

    private static async Task<Scan> ScanAsync(LocalClient client, LocalImportSource source)
    {
        try { return new(source, await client.ScanImportsAsync(source).ConfigureAwait(false), null, false); }
        catch (Exception error)
        {
            // An older daemon that does not know this agent: nothing to list, nothing wrong.
            var unsupported = error is LocalClientException { Rpc.Code: LocalErrorCode.InvalidParams or LocalErrorCode.NotFound };
            return new(source, null, LocalAgentStore.Message(error), unsupported);
        }
    }

    /// <summary>Scans every agent at once: only the ones that are installed answer with conversations.</summary>
    public async Task LoadAsync()
    {
        Phase = SessionImportPhase.Loading;
        Changed?.Invoke();
        var client = store.Client;
        var scans = Task.WhenAll(LocalImportSources.All.Select(s => ScanAsync(client, s)));
        var results = await scans.ConfigureAwait(false);
        await store.Dispatcher.SwitchTo();
        foreach (var scan in results)
        {
            _candidates[scan.Source] = scan.Found ?? [];
            if (scan.Found is null && !scan.Unsupported) _failures[scan.Source] = scan.Error ?? "";
            else _failures.Remove(scan.Source);
        }
        if (Candidates(Source).Count == 0 && Detected.Count > 0) Source = Detected[0];
        SelectChanged();
        Phase = SessionImportPhase.Ready;
        Changed?.Invoke();
    }

    /// <summary>Conversations with something new are picked from the start.</summary>
    private void SelectChanged()
    {
        _selected.Clear();
        _selected.UnionWith(Candidates(Source).Where(c => c.HasNew).Select(c => c.SourceId));
    }

    public void SwitchSource(LocalImportSource source)
    {
        if (source == Source || IsBusy) return;
        Source = source;
        SelectChanged();
        Changed?.Invoke();
    }

    public void Toggle(string sourceId)
    {
        if (!_selected.Remove(sourceId)) _selected.Add(sourceId);
        Changed?.Invoke();
    }

    public void SelectNew()
    {
        _selected.Clear();
        _selected.UnionWith(Shown.Where(c => c.WantsImport).Select(c => c.SourceId));
        Changed?.Invoke();
    }

    public void Clear()
    {
        _selected.Clear();
        Changed?.Invoke();
    }

    /// <summary>Imports the selection of the agent shown.</summary>
    public Task RunAsync()
    {
        var ids = Candidates(Source).Select(c => c.SourceId).Where(_selected.Contains).ToList();
        return ids.Count == 0 ? Task.CompletedTask : RunAsync([(Source, ids)]);
    }

    /// <summary>Imports everything new from every agent found.</summary>
    public Task RunAllAsync() => EverythingNew is { Count: > 0 } plan ? RunAsync(plan) : Task.CompletedTask;

    private async Task RunAsync(IReadOnlyList<(LocalImportSource Source, IReadOnlyList<string> Ids)> plan)
    {
        if (IsBusy) return;
        var memory = store.ModelMemory;
        var choice = memory.LastProvider is { } key ? memory.Last(key) : null;
        var summary = new SessionImportSummary();
        Total = plan.Sum(p => p.Ids.Count);
        Done = 0;
        Phase = SessionImportPhase.Importing;
        Changed?.Invoke();
        foreach (var (source, ids) in plan)
        {
            foreach (var part in ids.Chunk(Batch))
            {
                try
                {
                    var outcomes = await store.Client.ImportSessionsAsync(
                        new LocalSessionsImportParams(source, new(part), choice?.Provider, choice?.Model, choice?.Effort));
                    await store.Dispatcher.SwitchTo();
                    summary.Add(outcomes);
                }
                catch (Exception error)
                {
                    await store.Dispatcher.SwitchTo();
                    summary.AddFailure(part.Length, LocalAgentStore.Message(error));
                }
                Done += part.Length;
                Changed?.Invoke();
            }
        }
        await store.AdoptImportedAsync(summary.Sessions);
        _selected.Clear();
        Summary = summary;
        Phase = SessionImportPhase.Finished;
        Changed?.Invoke();
        // Listed again so the badges are current.
        foreach (var (source, _) in plan)
        {
            var scan = await ScanAsync(store.Client, source);
            await store.Dispatcher.SwitchTo();
            if (scan.Found is { } found) _candidates[source] = found;
        }
        Changed?.Invoke();
    }
}
