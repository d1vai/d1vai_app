using D1V.Core.Workbench;
using D1V.Core.Client;
using D1V.Core.Composer;
using D1V.Core.Json;
using D1V.Core.Localization;
using D1V.Core.Options;
using D1V.Core.Protocol;
using D1V.Core.Transcript;

namespace D1V.Core.Store;

// LocalAgentStore+Composer.swift, LocalAgentStore+SessionOptions.swift and the model catalogue of
// NewSessionCenter.swift: the composer's calls on the store, session options and environments.
public sealed partial class LocalAgentStore : IComposerHost
{
    private readonly Dictionary<string, LocalModelsListResult> _catalogs = new(WorkbenchPaths.FolderComparer);
    private readonly Dictionary<string, Task<LocalModelsListResult?>> _loadingCatalogs = new(WorkbenchPaths.FolderComparer);
    private bool? _supportsOptions;

    // MARK: Composer

    /// <summary>Sends a message with its attachments and mentions. Throws, so the composer can give the draft back when the daemon refused it.</summary>
    public async Task SendMessageAsync(LocalSessionsSendParams message, CancellationToken cancellationToken = default)
    {
        if (_directory[message.SessionId] is { } session && message.Target is null)
            message = message with { Target = new LocalModelDefault(session.Provider, session.Model) };
        await OnUi(_client.SendAsync(message));
    }

    public async Task<LocalFilesSearchResult> SearchFilesAsync(string cwd, string query, int limit = 50, CancellationToken cancellationToken = default) =>
        await OnUi(_client.SearchFilesAsync(new LocalFilesSearchParams(cwd, query, limit)));

    public async Task<ValueList<LocalCustomCommand>> ListCommandsAsync(string cwd, CancellationToken cancellationToken = default) =>
        await OnUi(_client.ListCommandsAsync(cwd));

    public async Task<string> ExpandCommandAsync(string cwd, string name, string arguments, CancellationToken cancellationToken = default) =>
        await OnUi(_client.ExpandCommandAsync(new LocalCommandsExpandParams(cwd, name, arguments)));

    /// <summary>Forks a session (through <paramref name="throughSeq"/>, else all of it) and selects the fork unless <paramref name="select"/> is false.</summary>
    public async Task<LocalSessionInfo> ForkSessionAsync(string sessionId, long? throughSeq = null, bool select = true)
    {
        var fork = await OnUi(_client.ForkSessionAsync(new LocalSessionsForkParams(sessionId, ThroughSeq: throughSeq)));
        if (_directory.Upsert(fork)) _sessionsDirty = true;
        RefreshDerived();
        if (select) SelectedSessionId = fork.Id;
        return fork;
    }

    Task<LocalSessionInfo> IComposerHost.ForkSessionAsync(string sessionId, CancellationToken cancellationToken) => ForkSessionAsync(sessionId);

    /// <summary>Asks a side question; the side session is subscribed to, not selected.</summary>
    public async Task<LocalSessionInfo> AskSideAsync(string sessionId, string question, CancellationToken cancellationToken = default)
    {
        var side = await OnUi(_client.SideSessionAsync(new LocalSessionsSideParams(sessionId, question)));
        if (_directory.Upsert(side)) _sessionsDirty = true;
        RefreshDerived();
        Open(side.Id);
        return side;
    }

    /// <summary>Starts a linked subtask of <paramref name="parent"/> in the same folder, with the same options, and sends it <paramref name="prompt"/>. The selection does not change.</summary>
    public async Task<LocalSessionInfo> StartSubtaskAsync(LocalSessionInfo parent, string prompt, CancellationToken cancellationToken = default)
    {
        var parameters = new LocalSessionsCreateParams
        {
            Cwd = parent.Cwd, Preset = parent.Preset, Engine = parent.Engine, Provider = parent.Provider,
            Model = parent.Model.Length == 0 ? null : parent.Model, Effort = parent.Effort, ReportTo = parent.Id,
        };
        var session = await OnUi(_client.CreateSessionAsync(parameters));
        if (_directory.Upsert(session)) _sessionsDirty = true;
        RefreshDerived();
        await OnUi(_client.SendAsync(new LocalSessionsSendParams(session.Id, prompt)));
        return session;
    }

    /// <summary>
    /// Takes the session back to just after event <paramref name="throughSeq"/>: its conversation, the
    /// files it changed, or both. The returned event is applied at once (it also arrives as a
    /// notification; the copy that comes second is dropped by its seq), so the rows go before the call
    /// returns. Returns what happened to files, null when they were not touched.
    /// </summary>
    public async Task<LocalFileRestoreReport?> RewindSessionAsync(string sessionId, long throughSeq,
        LocalRewindScope scope = LocalRewindScope.Conversation)
    {
        var result = await OnUi(_client.RewindSessionAsync(new LocalSessionsRewindParams(sessionId, throughSeq,
            scope == LocalRewindScope.Conversation ? null : scope)));
        if (result.Event.SessionId == sessionId) Apply(new LocalNotification.Event(result.Event));
        return result.Files;
    }

    /// <summary>What rewinding to just after <paramref name="throughSeq"/> would do to files. Changes nothing.</summary>
    public async Task<LocalSessionsRewindPreview> PreviewRewindAsync(string sessionId, long throughSeq) =>
        await OnUi(_client.PreviewRewindAsync(new LocalSessionsRewindPreviewParams(sessionId, throughSeq)));

    public async Task CompactSessionAsync(string sessionId, CancellationToken cancellationToken = default) =>
        await OnUi(_client.CompactSessionAsync(sessionId));

    /// <summary>The user's messages of a session, oldest first (the composer's prompt history).</summary>
    public IReadOnlyList<string> UserMessages(string sessionId) =>
        TranscriptItems(sessionId)
            .Select(item => item.Kind is LocalTranscriptKind.Message { Source.Kind: LocalMessageSourceKind.User } m ? m.Text : null)
            .OfType<string>().ToList();

    /// <summary>The text of the latest assistant reply of the main agent.</summary>
    public string? LastAssistantText(string sessionId)
    {
        var items = TranscriptItems(sessionId);
        for (var i = items.Count - 1; i >= 0; i--)
            if (!items[i].IsFromSubagent && items[i].Kind is LocalTranscriptKind.Assistant { Text: { Length: > 0 } text }) return LocalProposedPlan.Plain(text);
        return null;
    }

    /// <summary>Whether a turn runs in the session (<see cref="IsWorking"/>).</summary>
    public bool RunningTurn(string sessionId) => IsWorking(sessionId);

    public bool BypassAccepted => _presetMemory.BypassAccepted;

    /// <summary>The remembered permission-mode choices (Bypass accepted once).</summary>
    public PermissionPresetMemory PresetMemory => _presetMemory;

    /// <summary>The remembered model and effort per provider.</summary>
    public ModelChoiceMemory ModelMemory => _modelMemory;

    public void RememberModelChoice(LocalModelChoice choice) => _modelMemory.Remember(choice);

    // MARK: Session options

    /// <summary>The model catalogue of a folder, once read (null folder: the account's). Starts reading it when it has not been read.</summary>
    public LocalModelsListResult? ModelCatalog(string? cwd)
    {
        var key = cwd ?? "";
        if (_catalogs.TryGetValue(key, out var catalog)) return catalog;
        _ = LoadCatalogAsync(cwd);
        return null;
    }

    /// <summary>Reads the model catalogue of a folder (once, unless <paramref name="force"/>). Null when the daemon does not list models or the call failed.</summary>
    public Task<LocalModelsListResult?> LoadCatalogAsync(string? cwd, bool force = false)
    {
        var key = cwd ?? "";
        if (!force && _catalogs.TryGetValue(key, out var cached)) return Task.FromResult<LocalModelsListResult?>(cached);
        // A second caller waits for the read under way: answering "nothing" would look like a failure.
        if (_loadingCatalogs.TryGetValue(key, out var loading)) return loading;
        if (_supportsOptions == false || !_connection.IsConnected) return Task.FromResult(_catalogs.GetValueOrDefault(key));
        var read = ReadCatalogAsync(cwd, key);
        // A read that answered at once has already finished: nothing to wait for.
        if (!read.IsCompleted) _loadingCatalogs[key] = read;
        return read;
    }

    private async Task<LocalModelsListResult?> ReadCatalogAsync(string? cwd, string key)
    {
        try
        {
            var catalog = await ListModelsAsync(cwd);
            _supportsOptions = true;
            _catalogs[key] = catalog;
            Raise(nameof(ModelCatalogs));
            return catalog;
        }
        catch (Exception e)
        {
            if (e.IsMethodNotFound()) _supportsOptions = false;
            return null;
        }
        finally
        {
            _loadingCatalogs.Remove(key);
        }
    }

    /// <summary>The catalogues read so far, by folder ("" is the account's). Raised when one arrives.</summary>
    public IReadOnlyDictionary<string, LocalModelsListResult> ModelCatalogs => _catalogs;

    /// <summary>False once the daemon answered <c>models.list</c> with <c>method_not_found</c>; null before it answered.</summary>
    public bool? SupportsOptions => _supportsOptions;

    public Task<LocalAgentUsage> UsageAsync() =>
        _client.CallAsync<LocalEmpty, LocalAgentUsage>("usage.list", LocalEmpty.Instance, TimeSpan.FromSeconds(15));

    public Task SwitchAgentAccountAsync(string id, string account) =>
        _client.CallAsync<LocalEmpty>("account.switch", w =>
        {
            w.WriteStartObject();
            w.WriteString("id", id);
            w.WriteString("account", account);
            w.WriteEndObject();
        });

    public async Task<LocalModelsListResult> ListModelsAsync(string? cwd) => await OnUi(_client.ListModelsAsync(cwd));

    public async Task<LocalEnvStatus> EnvStatusAsync(string cwd) => await OnUi(_client.EnvStatusAsync(cwd));

    /// <summary>Merges cloud variables into a folder's <c>.env</c>. The values are only passed through.</summary>
    public async Task<LocalEnvMergeResult> MergeEnvAsync(string cwd, ValueList<LocalEnvMergeVariable> variables, LocalEnvMergeMode mode) =>
        await OnUi(_client.MergeEnvAsync(new LocalEnvMergeParams(cwd, variables, mode)));

    /// <summary>Why the last first message that <see cref="DraftReturned"/> handed back was not sent.</summary>
    public string? DraftReturnedReason { get; private set; }

    /// <summary>Starts or ends planning. Returns once the daemon has it, so a message sent next is held to it.</summary>
    public async Task SetPlanningAsync(string sessionId, bool plan) =>
        TakePlanning(await OnUi(_client.SetPlanningAsync(sessionId, plan)), preset: false);

    /// <summary>
    /// The user approved the plan: planning ends and the agent is told to go ahead. A session that
    /// may only read asks from now on, or nothing could be done. Throws; nothing is sent when
    /// planning could not be ended.
    /// </summary>
    public async Task CarryOutPlanAsync(string sessionId)
    {
        if (_directory[sessionId] is not { } session) return;
        var preset = session.PresetAfterPlan();
        var changes = preset != session.Preset;
        TakePlanning(await OnUi(_client.SetPlanningAsync(sessionId, false, changes ? preset : null)), changes);
        await SendMessageAsync(new LocalSessionsSendParams(sessionId, L.T("Carry out the plan.")));
    }

    /// <summary>Takes what the daemon confirmed; a permission change still under way gives way to the one confirmed here.</summary>
    private void TakePlanning(LocalSessionInfo confirmed, bool preset)
    {
        LocalSessionInfo With(LocalSessionInfo s) => s with { Plan = confirmed.Plan, Preset = preset ? confirmed.Preset : s.Preset };
        if (_pendingEdits.TryGetValue(confirmed.Id, out var edit))
        {
            if (preset) edit.Generations.Remove(LocalPendingSessionEdit.Field.Preset);
            edit.Daemon = With(edit.Daemon);
            edit.Local = With(edit.Local);
            if (edit.IsEmpty) _pendingEdits.Remove(confirmed.Id);
        }
        if (_directory.Patch(confirmed.Id, With) is null) return;
        _sessionsDirty = true;
        RefreshDerived();
    }

    /// <summary>
    /// Creates a session with <paramref name="parameters"/>, selects it, then sends
    /// <paramref name="text"/> with its attachments and mentions in one <c>sessions.send</c>.
    /// Throws when the session could not be created (nothing has changed then). When only the
    /// message failed, the session is kept and the text is handed back through
    /// <see cref="DraftReturned"/>, so it is not lost.
    /// </summary>
    public async Task<LocalSessionInfo> StartSessionAsync(LocalSessionsCreateParams parameters, string text,
        ValueList<LocalAttachment>? attachments = null, ValueList<LocalMention>? mentions = null, bool plan = false)
    {
        var session = await OnUi(_client.CreateSessionAsync(parameters));
        if (_directory.Upsert(session)) _sessionsDirty = true;
        RefreshDerived();
        SelectedSessionId = session.Id;
        var trimmed = text.Trim();
        if (trimmed.Length > 0 || attachments is { IsEmpty: false })
        {
            try
            {
                // Before the message: without it the agent would start working.
                if (plan) await SetPlanningAsync(session.Id, true);
                await OnUi(_client.SendAsync(new LocalSessionsSendParams(session.Id, trimmed, LocalDelivery.Queue, attachments, mentions)));
            }
            catch (Exception e)
            {
                DraftReturnedReason = Message(e);
                DraftReturned?.Invoke(session.Id, trimmed);
                Report(e);
            }
        }
        return session;
    }

    /// <summary>Changes a session's permission mode at once; the daemon applies it to the next tool call.</summary>
    public void SetPreset(string sessionId, LocalPermissionPreset preset)
    {
        if (_directory[sessionId] is not { } session || session.Preset == preset) return;
        Update(sessionId, new LocalSessionsUpdateParams(sessionId, Preset: preset), s => s with { Preset = preset });
    }

    /// <summary>Changes a session's provider, model and effort at once; queued messages retain the model selected when sent.</summary>
    public void SetModel(string sessionId, LocalModelChoice choice)
    {
        if (_directory[sessionId] is not { } session) return;
        var providerChanged = session.Provider != choice.Provider;
        var modelChanged = session.Model != choice.Model;
        var effortChanged = choice.Effort is not null && session.Effort != choice.Effort;
        if (!providerChanged && !modelChanged && !effortChanged) return;
        // `provider: ""` switches back to the folder's PAI key.
        var parameters = new LocalSessionsUpdateParams(sessionId,
            Provider: providerChanged ? choice.Provider ?? "" : null,
            Model: modelChanged || providerChanged ? choice.Model : null,
            Effort: effortChanged ? choice.Effort : null);
        Update(sessionId, parameters, s => s with { Provider = choice.Provider, Model = choice.Model, Effort = choice.Effort ?? s.Effort });
    }
}
