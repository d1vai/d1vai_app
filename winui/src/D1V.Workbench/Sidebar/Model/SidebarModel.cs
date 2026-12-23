using System.ComponentModel;
using D1V.Core.Client;
using D1V.Core.Protocol;
using D1V.Core.Store;
using D1V.Core.Workbench;
using D1V.Workbench.Common;

namespace D1V.Workbench.Sidebar;

/// <summary>A row of the sessions sidebar, flattened so the list virtualizes. Rows are value-equal: the view rebinds only changed ones.</summary>
public abstract record SidebarRow(string Key);

/// <summary>A project folder group header.</summary>
public sealed record SidebarFolderRow(string Folder, string Title, int Count, bool IsExpanded) : SidebarRow("folder:" + Folder);

/// <summary>A session row.</summary>
public sealed record SidebarSessionRow(string Id) : SidebarRow("session:" + Id)
{
    public required string Title { get; init; }
    /// <summary>The daemon's placeholder ("New session") until the first message names the session.</summary>
    public bool IsPlaceholderTitle { get; init; }
    public required string Emoji { get; init; }
    public required string Folder { get; init; }
    public required string Cwd { get; init; }
    public string? Branch { get; init; }
    public int ColorIndex { get; init; }
    public int Depth { get; init; }
    public bool HasChildren { get; init; }
    public bool IsExpanded { get; init; }
    public LocalSessionState State { get; init; }
    /// <summary>Running background tasks of the session.</summary>
    public int RunningTasks { get; init; }
    /// <summary>Sessions forked from this one (nested below it).</summary>
    public int ForkCount { get; init; }
    /// <summary>Subtasks this session started (nested below it).</summary>
    public int SubtaskCount { get; init; }
    public bool IsSelected { get; init; }
    public bool IsRenaming { get; init; }

    public bool IsRunning => State == LocalSessionState.Running;
    /// <summary>Waiting for the user (an approval or a question): the orange dot.</summary>
    public bool NeedsYou => State == LocalSessionState.Waiting;
    public bool IsInterrupted => State == LocalSessionState.Interrupted;

    /// <summary>Title and folder, the row's tooltip.</summary>
    public string Tooltip => Title + "\n" + Cwd;

    /// <summary>What a screen reader says after the title.</summary>
    public string AccessibleStatus
    {
        get
        {
            var parts = new List<string> { LocalAgentStyle.Title(State) };
            if (RunningTasks > 0) parts.Add(ViewStrings.TF(RunningTasks == 1 ? "Sidebar_OneTaskRunning" : "Sidebar_TasksRunning", RunningTasks));
            if (Branch is { } branch) parts.Add(branch);
            return string.Join(", ", parts);
        }
    }
}

public enum SidebarEmptyKind { NoMatches, Connecting, LaunchProblem, NoSessions }

/// <summary>The one row shown when there is no session to list.</summary>
public sealed record SidebarEmptyRow(SidebarEmptyKind Kind, string Title, string? Detail) : SidebarRow("empty:" + Kind);

/// <summary>
/// The sessions sidebar (LocalSessionsSidebar.swift): search, sessions grouped by project folder
/// with collapsible groups (persisted; the selected session is revealed), nested forks and
/// subtasks, state markers, rename, archive, emoji, and keyboard navigation in the order the rows
/// show. UI-free: the view calls <see cref="Refresh"/> at most once per frame after
/// <see cref="Invalidated"/>, so a burst of store changes costs one rebuild.
/// </summary>
public sealed class SidebarModel : INotifyPropertyChanged, IDisposable
{
    /// <summary>Gitmoji the daemon picks titles' emoji from (d1v-agent/src/title.rs), offered in Change Emoji.</summary>
    public static readonly IReadOnlyList<string> EmojiChoices =
    [
        "✨", "🐛", "♻️", "📝", "🎨", "⚡️", "✅", "🔧", "🚀", "🔒", "🔥", "🚑",
        "💄", "🏗️", "📦", "🔍", "💬", "🗃️", "🌐", "🧪", "🩹", "👷", "📈", "🧹",
        "🔀", "🚚", "💡", "🧑‍💻", "♿️", "🤖",
    ];

    private readonly LocalAgentStore _store;
    private readonly ISettingsStore _settings;
    private SidebarCollapseState _collapse;
    private const string ArchivedKey = "workbench.sidebar.archivedProjects";
    private readonly HashSet<string> _archived;
    private const string ClosedKey = "workbench.sidebar.closedSessions";
    private readonly HashSet<string> _closed = new(StringComparer.Ordinal);
    private string _query = "";
    private string? _renamingId;
    private IReadOnlyList<SidebarRow> _rows = [];
    private IReadOnlyList<SessionSidebarGroup> _groups = [];
    private IReadOnlyList<string> _order = [];
    private string? _revealedFor;

    public SidebarModel(LocalAgentStore store, ISettingsStore settings)
    {
        _store = store;
        _settings = settings;
        _collapse = SidebarCollapseState.FromStorage(settings.Get(SidebarCollapseState.StorageKey));
        try
        {
            _archived = new(System.Text.Json.JsonSerializer.Deserialize<string[]>(settings.Get(ArchivedKey) ?? "[]") ?? [],
                StringComparer.OrdinalIgnoreCase);
        }
        catch (System.Text.Json.JsonException) { _archived = new(StringComparer.OrdinalIgnoreCase); }
        try { _closed.UnionWith(System.Text.Json.JsonSerializer.Deserialize<string[]>(settings.Get(ClosedKey) ?? "[]") ?? []); }
        catch (System.Text.Json.JsonException) { }
        _store.PropertyChanged += OnStoreChanged;
    }

    public event PropertyChangedEventHandler? PropertyChanged;

    /// <summary>Something the rows depend on changed; call <see cref="Refresh"/> (the view does so once per frame).</summary>
    public event Action? Invalidated;

    /// <summary>The flattened rows, as of the last <see cref="Refresh"/>.</summary>
    public IReadOnlyList<SidebarRow> Rows => _rows;

    /// <summary>Session ids in the order they show (collapsed groups and children skipped), for arrows and Ctrl+1…9.</summary>
    public IReadOnlyList<string> VisibleOrder => _order;

    public int RefreshCount { get; private set; }

    public string Query
    {
        get => _query;
        set
        {
            if (_query == value) return;
            _query = value;
            Raise(nameof(Query));
            Invalidate();
        }
    }

    public bool IsSearching => _query.Trim().Length > 0;

    public string? SelectedId => _store.SelectedSessionId;

    public string? RenamingId => _renamingId;

    public SidebarCollapseState Collapse => _collapse;

    private void OnStoreChanged(object? sender, PropertyChangedEventArgs e)
    {
        switch (e.PropertyName)
        {
            case nameof(LocalAgentStore.Sessions):
            case nameof(LocalAgentStore.ActiveTaskCountBySession):
            case nameof(LocalAgentStore.Connection):
            case nameof(LocalAgentStore.LaunchProblem):
            case nameof(LocalAgentStore.SelectedSessionId):
            case null:
                Invalidate();
                break;
        }
    }

    public void Invalidate() => Invalidated?.Invoke();

    /// <summary>Rebuilds the rows from the store.</summary>
    public void Refresh()
    {
        RefreshCount++;
        var sessions = _store.Sessions;
        var query = _query.Trim();
        var searching = query.Length > 0;
        _groups = SessionSidebarModel.Groups(sessions.Where(s => !_closed.Contains(s.Id)), query).Where(g => !_archived.Contains(g.Folder)).ToArray();

        // The selected session is revealed once when it changes (a click in a nested list, Ctrl+Tab, a toast).
        if (_store.SelectedSessionId is { } selected && selected != _revealedFor && !searching)
        {
            _revealedFor = selected;
            var revealed = _collapse.Reveal(selected, _groups);
            if (!revealed.Equals(_collapse)) StoreCollapse(revealed);
        }

        var counts = _store.ActiveTaskCountBySession;
        var rows = new List<SidebarRow>();
        if (_groups.Count == 0)
        {
            rows.Add(EmptyRow(searching, sessions.Count));
        }
        else
        {
            foreach (var group in _groups)
            {
                var expanded = searching || _collapse.IsExpandedFolder(group.Folder);
                rows.Add(new SidebarFolderRow(group.Folder, group.Title, SessionSidebarModel.AllIds(group).Count, expanded));
                if (!expanded) continue;
                AddNodes(rows, group.Nodes, 0, searching, counts);
            }
        }
        _order = SessionSidebarModel.VisibleOrder(_groups, _collapse, searching);
        if (!rows.SequenceEqual(_rows))
        {
            _rows = rows;
            Raise(nameof(Rows));
        }
    }

    private void AddNodes(List<SidebarRow> rows, IEnumerable<SessionSidebarNode> nodes, int depth, bool searching, IReadOnlyDictionary<string, int> counts)
    {
        foreach (var node in nodes)
        {
            var session = node.Session;
            var expanded = !node.Children.IsEmpty && (searching || _collapse.IsExpandedSession(node.Id));
            var forks = node.Children.Count(c => c.Session.ForkedFrom == node.Id);
            rows.Add(new SidebarSessionRow(session.Id)
            {
                Title = session.Title,
                IsPlaceholderTitle = session.TitleSource == LocalTitleSource.Placeholder,
                Emoji = SessionSidebarModel.Emoji(session),
                Folder = session.Folder,
                Cwd = session.Cwd,
                Branch = session.Branch,
                ColorIndex = session.Color,
                Depth = depth,
                HasChildren = !node.Children.IsEmpty,
                IsExpanded = expanded,
                State = session.State,
                RunningTasks = counts.GetValueOrDefault(session.Id),
                ForkCount = forks,
                SubtaskCount = node.Children.Count - forks,
                IsSelected = session.Id == _store.SelectedSessionId,
                IsRenaming = session.Id == _renamingId,
            });
            if (expanded) AddNodes(rows, node.Children, depth + 1, searching, counts);
        }
    }

    private SidebarEmptyRow EmptyRow(bool searching, int sessionCount)
    {
        var connected = _store.Connection.IsConnected;
        var incompatible = _store.Connection.Kind == LocalConnectionKind.Incompatible;
        var silent = _store.Connection.Kind == LocalConnectionKind.Reconnecting && _store.Connection.Attempt >= Onboarding.EntryModel.NoAnswerAttempts;
        return EmptyKind(searching, sessionCount, connected, _store.LaunchProblem is not null || silent, incompatible) switch
        {
            SidebarEmptyKind.NoMatches => new SidebarEmptyRow(SidebarEmptyKind.NoMatches, ViewStrings.T("Sidebar_NoMatches"), ViewStrings.TF("Sidebar_NoMatchesDetail", _query.Trim())),
            SidebarEmptyKind.LaunchProblem when _store.LaunchProblem is { } problem => new SidebarEmptyRow(SidebarEmptyKind.LaunchProblem, ViewStrings.T("Agent_CouldNotStartShort"), problem),
            SidebarEmptyKind.LaunchProblem when silent => new SidebarEmptyRow(SidebarEmptyKind.LaunchProblem, ViewStrings.T("Agent_CouldNotStartShort"), ViewStrings.T("Agent_NoAnswer")),
            SidebarEmptyKind.LaunchProblem => new SidebarEmptyRow(SidebarEmptyKind.LaunchProblem, ViewStrings.T("Agent_TooOldShort"), LocalAgentStyle.ConnectionTitle(_store.Connection)),
            SidebarEmptyKind.Connecting => new SidebarEmptyRow(SidebarEmptyKind.Connecting, ViewStrings.T("Agent_Starting"), null),
            _ => new SidebarEmptyRow(SidebarEmptyKind.NoSessions, ViewStrings.T("Sidebar_NoSessions"), ViewStrings.T("Sidebar_NoSessionsDetail")),
        };
    }

    /// <summary>
    /// Which empty row the list shows. A search that matches nothing always says "No Matching
    /// Sessions" once the agent is connected (or sessions are listed), even when there is no session
    /// at all: "No Sessions Yet" under a filter reads as if the filter had deleted them.
    /// </summary>
    internal static SidebarEmptyKind EmptyKind(bool searching, int sessionCount, bool connected, bool launchProblem, bool incompatible)
    {
        if (searching && (sessionCount > 0 || connected)) return SidebarEmptyKind.NoMatches;
        if (!connected)
        {
            if (launchProblem || incompatible) return SidebarEmptyKind.LaunchProblem;
            return SidebarEmptyKind.Connecting;
        }
        return SidebarEmptyKind.NoSessions;
    }

    // MARK: Collapse

    public IReadOnlyList<string> ArchivedFolders => _archived.OrderBy(path => path, StringComparer.OrdinalIgnoreCase).ToArray();

    public bool ArchiveFolder(string folder)
    {
        if (_archived.Add(folder)) SaveArchived();
        return _store.SelectedSessionId is { } id && _store.Session(id) is { } selected
            && string.Equals(SessionSidebarModel.NormalizedFolder(selected.Folder), folder, StringComparison.OrdinalIgnoreCase);
    }

    public void RestoreFolder(string folder)
    {
        if (_archived.Remove(folder)) SaveArchived();
    }

    private void SaveArchived()
    {
        _settings.Set(ArchivedKey, System.Text.Json.JsonSerializer.Serialize(ArchivedFolders));
        Invalidate();
    }

    public bool IsClosed(string id) => _closed.Contains(id);

    public IEnumerable<LocalSessionInfo> ClosedSessions => _store.Sessions.Where(s => _closed.Contains(s.Id)
        && !_archived.Contains(SessionSidebarModel.NormalizedFolder(s.Folder)));

    private void SaveClosed()
    {
        _settings.Set(ClosedKey, System.Text.Json.JsonSerializer.Serialize(_closed.ToArray()));
        Invalidate();
    }

    public string? CloseView(string id, bool hide = true)
    {
        if (hide && _closed.Add(id)) SaveClosed();
        // The sidebar reveals a next session in a collapsed project when it is selected.
        return SessionSidebarModel.AfterClosing(id, _groups, _collapse, IsSearching, candidate =>
            _closed.Contains(candidate) || _store.Session(candidate) is not { } session
            || _archived.Contains(SessionSidebarModel.NormalizedFolder(session.Folder)));
    }

    public void SetFolderExpanded(string folder, bool expanded)
    {
        if (IsSearching) return;
        StoreCollapse(_collapse.SetFolderExpanded(folder, expanded));
        Invalidate();
    }

    public void ToggleFolder(string folder) => SetFolderExpanded(folder, !_collapse.IsExpandedFolder(folder));

    public void SetSessionExpanded(string sessionId, bool expanded)
    {
        if (IsSearching) return;
        StoreCollapse(_collapse.SetSessionExpanded(sessionId, expanded));
        Invalidate();
    }

    public void ToggleSession(string sessionId) => SetSessionExpanded(sessionId, !_collapse.IsExpandedSession(sessionId));

    private void StoreCollapse(SidebarCollapseState state)
    {
        // Entries of sessions and folders that are gone are dropped, so the stored value stays small.
        // Before the sessions are listed (connecting) nothing is pruned.
        var sessions = _store.Sessions;
        _collapse = sessions.Count == 0 || IsSearching
            ? state
            : state.Pruned(sessions.Select(s => SessionSidebarModel.NormalizedFolder(s.Folder)), sessions.Select(s => s.Id));
        _settings.Set(SidebarCollapseState.StorageKey, _collapse.Storage);
    }

    // MARK: Selection and keyboard

    public void Select(string sessionId)
    {
        if (_closed.Remove(sessionId)) SaveClosed();
        _store.SelectedSessionId = sessionId;
    }

    public string? Next() => SessionSidebarNavigation.Next(_store.SelectedSessionId, _order);
    public string? Previous() => SessionSidebarNavigation.Previous(_store.SelectedSessionId, _order);
    public string? Nth(int number) => SessionSidebarNavigation.Nth(number, _order);

    // MARK: Actions

    public void BeginRename(string sessionId)
    {
        _renamingId = sessionId;
        Raise(nameof(RenamingId));
        Invalidate();
    }

    /// <summary>Saves the typed title; an empty or unchanged one changes nothing.</summary>
    public void CommitRename(string title)
    {
        if (_renamingId is not { } id) return;
        _renamingId = null;
        var trimmed = title.Trim();
        if (trimmed.Length > 0 && _store.Session(id) is { } session && session.Title != trimmed) _store.Rename(id, trimmed);
        Raise(nameof(RenamingId));
        Invalidate();
    }

    public void CancelRename()
    {
        if (_renamingId is null) return;
        _renamingId = null;
        Raise(nameof(RenamingId));
        Invalidate();
    }

    /// <summary>Archives a session; the selection moves to the next visible one.</summary>
    public void Archive(string sessionId)
    {
        if (_store.SelectedSessionId == sessionId)
        {
            var next = SessionSidebarNavigation.Next(sessionId, _order);
            if (next == sessionId) next = SessionSidebarNavigation.Previous(sessionId, _order);
            _store.SelectedSessionId = next == sessionId ? null : next;
        }
        _store.Archive(sessionId);
    }

    public void SetEmoji(string sessionId, string emoji)
    {
        var trimmed = emoji.Trim();
        if (trimmed.Length == 0) return;
        _store.SetEmoji(sessionId, trimmed);
    }

    /// <summary>The first emoji in typed text, or null (Change Emoji's field takes any emoji).</summary>
    public static string? FirstEmoji(string text)
    {
        var elements = System.Globalization.StringInfo.GetTextElementEnumerator(text.Trim());
        while (elements.MoveNext())
        {
            var element = (string)elements.Current;
            if (SessionSidebarModel.IsEmoji(element)) return element;
        }
        return null;
    }

    public int RunningTasks(string sessionId) => _store.ActiveTaskCountBySession.GetValueOrDefault(sessionId);

    public void StopAllTasks(string sessionId) => _store.StopAllTasks(sessionId);

    public LocalSessionInfo? Session(string sessionId) => _store.Session(sessionId);

    private void Raise(string name) => PropertyChanged?.Invoke(this, new PropertyChangedEventArgs(name));

    public void Dispose() => _store.PropertyChanged -= OnStoreChanged;
}
