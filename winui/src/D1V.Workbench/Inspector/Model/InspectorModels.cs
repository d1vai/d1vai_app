using System.ComponentModel;
using D1V.Core.Composer;
using D1V.Core.Json;
using D1V.Core.Protocol;
using D1V.Core.Store;
using D1V.Core.Transcript;
using D1V.Core.Workbench;
using D1V.Workbench.Common;

namespace D1V.Workbench.Inspector;

/// <summary>What the side panel's "+" menu offers (WorkbenchInspector.swift): panes not open yet, a new side chat, and the session's tasks with their count.</summary>
public sealed record InspectorAddItem(InspectorPane Pane, string Title, bool IsNewSideChat = false, int Count = 0);

/// <summary>
/// The side panel of a session: browser-style tabs kept per session (Core's InspectorTabStore,
/// persisted), and what each tab is titled and offers. The one tab model of the app: the shell's
/// side panel is <see cref="InspectorView"/>.
/// </summary>
public sealed class InspectorModel
{
    private readonly LocalAgentStore _store;
    private readonly InspectorTabStore _tabs;

    public InspectorModel(LocalAgentStore store, ISettingsStore settings)
    {
        _store = store;
        _tabs = new InspectorTabStore(settings);
        _tabs.Changed += id => Changed?.Invoke(id);
    }

    /// <summary>The tabs of a session changed (its id).</summary>
    public event Action<string>? Changed;

    public InspectorTabs TabsFor(string sessionId) => _tabs.TabsFor(sessionId);

    public void Open(InspectorPane pane, string sessionId) => _tabs.Open(pane, sessionId);
    public void Select(InspectorPane pane, string sessionId) => _tabs.Select(pane, sessionId);
    public void Close(InspectorPane pane, string sessionId) => _tabs.Close(pane, sessionId);
    public void Forget(string sessionId) => _tabs.Forget(sessionId);

    /// <summary>A tab's title: the pane's name, with the running task count on Tasks and the number of changed files on Changes.</summary>
    public string Title(InspectorPane pane, string sessionId)
    {
        var title = pane.Title();
        return pane switch
        {
            InspectorPane.Tasks when _store.ActiveTaskCountBySession.GetValueOrDefault(sessionId) is > 0 and var n => $"{title} {n}",
            InspectorPane.Changes when ChangesModel.Files(_store.TranscriptChanges(sessionId)).Count is > 0 and var n => $"{title} {n}",
            InspectorPane.SideChat when _store.Directory.SideSessions(sessionId).Count is > 1 and var n => $"{title} {n}",
            _ => title,
        };
    }

    public IReadOnlyList<InspectorAddItem> AddMenu(string sessionId)
    {
        var tabs = TabsFor(sessionId);
        var items = new List<InspectorAddItem>();
        foreach (var pane in new[] { InspectorPane.Changes, InspectorPane.Files, InspectorPane.Terminal })
            if (!tabs.Tabs.Contains(pane)) items.Add(new InspectorAddItem(pane, pane.Title()));
        if (_store.Supports(LocalMethod.SessionsSide))
            items.Add(new InspectorAddItem(InspectorPane.SideChat, ViewStrings.T("Inspector_NewSideChat"), IsNewSideChat: true));
        items.Add(new InspectorAddItem(InspectorPane.Tasks, ViewStrings.T("Inspector_BackgroundTasks"),
            Count: _store.ActiveTaskCountBySession.GetValueOrDefault(sessionId)));
        return items;
    }
}

/// <summary>A changed file: every edit the agent made to it, newest last, and the lines added and removed in all of them.</summary>
public sealed record ChangedFileRow(string Path, string Name, int Added, int Removed, string Diff, long LastSeq, bool IsExpanded)
{
    public string Key => Path;
}

/// <summary>
/// The Changes pane: the files the agent edited in this session, newest edit first, each with its
/// +/− counts; a row opens to the diff. Edits to the same file are shown together.
/// </summary>
public sealed class ChangesModel
{
    private readonly LocalAgentStore _store;
    private readonly HashSet<string> _expanded = new(StringComparer.Ordinal);

    public ChangesModel(LocalAgentStore store, string sessionId)
    {
        _store = store;
        SessionId = sessionId;
    }

    public string SessionId { get; }

    public IReadOnlyList<ChangedFileRow> Rows =>
        Files(_store.TranscriptChanges(SessionId)).Select(f => f with { IsExpanded = _expanded.Contains(f.Path) }).ToList();

    public void Toggle(string path)
    {
        if (!_expanded.Remove(path)) _expanded.Add(path);
    }

    public static IReadOnlyList<ChangedFileRow> Files(IReadOnlyList<LocalFileChange> changes)
    {
        var byPath = new Dictionary<string, List<LocalFileChange>>(StringComparer.Ordinal);
        foreach (var change in changes)
        {
            if (!byPath.TryGetValue(change.Path, out var list)) byPath[change.Path] = list = [];
            list.Add(change);
        }
        return byPath.Select(pair =>
        {
            var edits = pair.Value.OrderBy(c => c.Seq).ToList();
            int added = 0, removed = 0;
            foreach (var edit in edits)
            {
                var (a, r) = edit.Stats;
                added += a;
                removed += r;
            }
            var name = pair.Key[(pair.Key.LastIndexOfAny(['/', '\\']) + 1)..];
            return new ChangedFileRow(pair.Key, name, added, removed, string.Join("\n", edits.Select(e => e.Diff.TrimEnd('\n'))), edits[^1].Seq, false);
        }).OrderByDescending(f => f.LastSeq).ToList();
    }
}

public enum SideChatEntryKind { Question, Answer, Tool, Error, Live, Thinking }

/// <summary>A line of a side chat's conversation.</summary>
public sealed record SideChatEntry(string Key, SideChatEntryKind Kind, string Text);

/// <summary>A side chat tab.</summary>
public sealed record SideChatTab(string Id, string Title, bool IsSelected);

/// <summary>
/// The Side Chat pane (SideChatPane.swift): the side questions of a session asked with /btw, one
/// tab each, the selected one's conversation (the parent's history copied into it is hidden), a
/// follow-up field, "New Side Chat", and closing a tab archives that side session.
/// </summary>
public sealed class SideChatModel : INotifyPropertyChanged
{
    private readonly LocalAgentStore _store;

    /// <param name="center">
    /// Where the selected side chat and the "new side chat" and "asking" states of a session live, shared
    /// with the composer (/btw, "Ask in side chat"), so both open the same chat. Default: the shared center.
    /// </param>
    public SideChatModel(LocalAgentStore store, string parentId, ComposerCenter? center = null)
    {
        _store = store;
        ParentId = parentId;
        Center = center ?? ComposerCenter.Shared;
    }

    public string ParentId { get; }

    public ComposerCenter Center { get; }

    private string? SelectedId => Center.SideSelection(ParentId);

    /// <summary>"New Side Chat": the field for a first question shows instead of a conversation.</summary>
    public bool IsComposing => Center.ComposingSide.Contains(ParentId);

    /// <summary>A question was sent and its side session is being made (here, or by /btw in the composer).</summary>
    public bool IsAsking => Center.OpeningSide.Contains(ParentId);

    public string? Error { get; private set; }

    public event PropertyChangedEventHandler? PropertyChanged;

    public IReadOnlyList<LocalSessionInfo> Sides => _store.Directory.SideSessions(ParentId);

    public LocalSessionInfo? Selected
    {
        get
        {
            var sides = Sides;
            return sides.FirstOrDefault(s => s.Id == SelectedId) ?? (sides.Count > 0 ? sides[^1] : null);
        }
    }

    public IReadOnlyList<SideChatTab> Tabs
    {
        get
        {
            var selected = IsComposing ? null : Selected?.Id;
            return Sides.Select(s => new SideChatTab(s.Id, s.Title, s.Id == selected)).ToList();
        }
    }

    /// <summary>The field for a first question shows: asked for, or no side chat yet.</summary>
    public bool ShowsNewField => IsComposing || (Selected is null && !IsAsking);

    public bool CanSend(string text) => text.Trim().Length > 0 && _store.Connection.IsConnected && !IsAsking;

    public void Select(string sideId)
    {
        Center.SetSideSelection(ParentId, sideId);
        Center.SetComposingSide(false, ParentId);
        _store.Open(sideId);
        Raise();
    }

    public void StartNew()
    {
        Center.SetComposingSide(true, ParentId);
        Raise();
    }

    public void CancelNew()
    {
        Center.SetComposingSide(false, ParentId);
        Raise();
    }

    /// <summary>Asks a first question, as /btw would: a side session seeded with this session's history.</summary>
    public async Task AskAsync(string question)
    {
        if (!CanSend(question)) return;
        Center.SetOpeningSide(true, ParentId);
        Center.SetComposingSide(false, ParentId);
        Error = null;
        Raise();
        try
        {
            var side = await _store.AskSideAsync(ParentId, question.Trim());
            Center.SetSideSelection(ParentId, side.Id);
            _store.Open(side.Id);
        }
        catch (Exception e)
        {
            Error = LocalAgentStore.Message(e);
            Center.SetComposingSide(true, ParentId);
        }
        finally
        {
            Center.SetOpeningSide(false, ParentId);
            Raise();
        }
    }

    public void FollowUp(string text)
    {
        if (!CanSend(text) || Selected is not { } side) return;
        _store.Send(text.Trim(), side.Id);
    }

    /// <summary>Closes a tab: hidden at once, archived by the daemon.</summary>
    public void Close(string sideId)
    {
        if (SelectedId == sideId) Center.SetSideSelection(ParentId, null);
        _store.Directory.Patch(sideId, s => s with { State = LocalSessionState.Archived });
        _store.Archive(sideId);
        Raise();
    }

    /// <summary>The selected side chat's conversation, without the parent's copied history and the subagents' rows.</summary>
    public IReadOnlyList<SideChatEntry> Entries
    {
        get
        {
            if (IsComposing || Selected is not { } side) return [];
            var transcript = _store.TranscriptFor(side.Id);
            var hiddenThrough = side.OriginNoteSeq ?? 0;
            var entries = new List<SideChatEntry>();
            foreach (var item in transcript.Items)
            {
                if (item.Seq <= hiddenThrough || item.IsFromSubagent) continue;
                switch (item.Kind)
                {
                    case LocalTranscriptKind.Message { Source.Kind: LocalMessageSourceKind.User or LocalMessageSourceKind.RemoteUser } message:
                        entries.Add(new SideChatEntry("m" + item.Seq, SideChatEntryKind.Question, message.Text));
                        break;
                    case LocalTranscriptKind.Assistant answer:
                        entries.Add(new SideChatEntry("a" + item.Seq, SideChatEntryKind.Answer, answer.Text));
                        break;
                    case LocalTranscriptKind.Tool tool:
                        entries.Add(new SideChatEntry("t" + item.Seq, SideChatEntryKind.Tool,
                            string.Join(" ", new[] { tool.Call.Name, tool.Call.Subject }.Where(s => !string.IsNullOrEmpty(s)))));
                        break;
                    case LocalTranscriptKind.Error error:
                        entries.Add(new SideChatEntry("e" + item.Seq, SideChatEntryKind.Error, error.MessageText));
                        break;
                }
            }
            var live = transcript.Live.Where(l => l.Key.Channel == LocalStreamChannel.Text && l.Key.AgentPath.Count <= 1).ToList();
            foreach (var stream in live) entries.Add(new SideChatEntry("live:" + stream.Key.TurnId, SideChatEntryKind.Live, stream.Text));
            if (transcript.RunningTurnId is not null && live.Count == 0) entries.Add(new SideChatEntry("thinking", SideChatEntryKind.Thinking, ""));
            return entries;
        }
    }

    private void Raise() => PropertyChanged?.Invoke(this, new PropertyChangedEventArgs(null));
}
