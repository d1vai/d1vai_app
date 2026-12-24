using System.ComponentModel;
using D1V.Core.Json;
using D1V.Core.Protocol;
using D1V.Core.Store;
using D1V.Core.Workbench;
using D1V.Workbench.Common;

namespace D1V.Workbench.Tasks;

/// <summary>A row of a task list, flattened for a virtualizing list. Value-equal, so only changed rows are rebound.</summary>
public abstract record TaskListRow(string Key);

/// <summary>A group header: a session (with its colour and Stop All) or a kind.</summary>
public sealed record TaskGroupRow(TaskGroupKey GroupKey, string Title, string? Emoji, byte? Color, int ActiveCount, string? SessionId)
    : TaskListRow("group:" + GroupKey)
{
    public bool OffersStopAll => SessionId is not null && ActiveCount > 0;
}

/// <summary>One task.</summary>
public sealed record TaskItemRow(LocalTaskInfo Task, bool ShowsSessionTag, string SessionTitle, string? SessionEmoji, byte SessionColor, bool IsSelected)
    : TaskListRow("task:" + Task.Id)
{
    public bool IsActive => Task.State.IsActive();
    public bool IsPinned => Task.Lifetime == LocalLifetime.Pinned;
    public bool CanRestart => Task.State.IsTerminal() && Task.Command is not null;
    public string AgentLabel => TaskBoardModel.AgentLabel(Task.Origin.AgentPath);
    public string PortsText => string.Join(" ", Task.Ports.Select(p => ":" + p));

    /// <summary>CPU and memory of a running task ("12% · 210 MB"), or null.</summary>
    public string? ResourcesText => Task.State == LocalTaskState.Running && (Task.Cpu > 0 || Task.Rss > 0)
        ? TaskBoardModel.Cpu(Task.Cpu) + " · " + TaskBoardModel.Memory(Task.Rss)
        : null;
}

/// <summary>"N finished" under a group's active tasks: shows or hides them.</summary>
public sealed record TaskFinishedToggleRow(TaskGroupKey GroupKey, int Count, int FailedCount, bool IsExpanded) : TaskListRow("finished:" + GroupKey);

/// <summary>"Show N earlier finished" at the end of the page.</summary>
public sealed record TaskEarlierRow(int Count, bool IsShowing) : TaskListRow("earlier");

public sealed record TaskEmptyRow(string Text) : TaskListRow("empty");

/// <summary>
/// The Background Tasks page (BackgroundTasksView.swift) over D1V.Core's TaskBoardModel: filters,
/// grouping, finished tasks folded per group, the 24-hour window, and the selected task. Rows are
/// rebuilt by <see cref="Refresh"/>, which the view calls at most once per frame however many
/// task.changed notifications arrive, and the list virtualizes, so a thousand tasks stay smooth.
/// </summary>
public sealed class TaskBoardPageModel : INotifyPropertyChanged, IDisposable
{
    private readonly LocalAgentStore _store;
    private readonly Func<DateTimeOffset> _now;
    private readonly HashSet<TaskGroupKey> _expandedFinished = [];
    private TaskFilter _filter = TaskFilter.None;
    private TaskGrouping _grouping = TaskGrouping.Session;
    private bool _showsEarlier;
    private IReadOnlyList<TaskListRow> _rows = [];

    private readonly TaskRestarts _restarts;

    public TaskBoardPageModel(LocalAgentStore store, Func<DateTimeOffset>? now = null, TaskRestarts? restarts = null)
    {
        _store = store;
        _restarts = restarts ?? TaskRestarts.Shared;
        _now = now ?? (() => DateTimeOffset.Now);
        _store.PropertyChanged += OnStoreChanged;
    }

    public event PropertyChangedEventHandler? PropertyChanged;
    public event Action? Invalidated;

    public IReadOnlyList<TaskListRow> Rows => _rows;
    public int RefreshCount { get; private set; }

    public TaskFilter Filter
    {
        get => _filter;
        set { if (_filter != value) { _filter = value; Invalidated?.Invoke(); } }
    }

    public TaskGrouping Grouping
    {
        get => _grouping;
        set { if (_grouping != value) { _grouping = value; Invalidated?.Invoke(); } }
    }

    public bool ShowsEarlier
    {
        get => _showsEarlier;
        set { if (_showsEarlier != value) { _showsEarlier = value; Invalidated?.Invoke(); } }
    }

    public string? SelectedTaskId
    {
        get => _store.SelectedTaskId;
        set => _store.SelectedTaskId = value;
    }

    public LocalTaskInfo? SelectedTask => _store.SelectedTaskId is { } id ? _store.Board[id] : null;

    public IReadOnlyList<LocalSessionInfo> Sessions => _store.Sessions;

    private void OnStoreChanged(object? sender, PropertyChangedEventArgs e)
    {
        if (e.PropertyName is nameof(LocalAgentStore.Tasks) or nameof(LocalAgentStore.Sessions) or nameof(LocalAgentStore.SelectedTaskId) or null)
            Invalidated?.Invoke();
    }

    public void ToggleFinished(TaskGroupKey key)
    {
        if (!_expandedFinished.Remove(key)) _expandedFinished.Add(key);
        Invalidated?.Invoke();
    }

    public void Refresh()
    {
        RefreshCount++;
        var sessions = _store.Sessions;
        var byId = sessions.ToDictionary(s => s.Id, StringComparer.Ordinal);
        // A task restarted from here gives way to its new run (one row, not two).
        var (tasks, replacedBy) = _restarts.Apply(_store.Tasks);
        if (_store.SelectedTaskId is { } selected && replacedBy.TryGetValue(selected, out var replacement))
        {
            // Changing the selection invalidates again; the next refresh shows the new run selected.
            _store.SelectedTaskId = replacement;
        }
        var page = TaskBoardModel.Page(tasks, sessions, _filter, _grouping, _now(), _showsEarlier, _store.SelectedTaskId);
        var rows = new List<TaskListRow>();
        if (page.Groups.IsEmpty)
        {
            var text = _filter.IsActive ? ViewStrings.T("Tasks_NoMatches")
                : page.EarlierCount > 0 ? ViewStrings.T("Tasks_NoneRecent")
                : ViewStrings.T("Tasks_Empty");
            rows.Add(new TaskEmptyRow(text));
        }
        foreach (var group in page.Groups)
        {
            var session = group.SessionId is { } sid ? byId.GetValueOrDefault(sid) : null;
            rows.Add(new TaskGroupRow(group.Key, group.Title, session?.Emoji, group.Color, group.Active.Count, group.SessionId));
            foreach (var task in group.Active) rows.Add(Row(task, byId));
            if (group.Finished.IsEmpty) continue;
            var expanded = _expandedFinished.Contains(group.Key);
            var failed = group.Finished.Count(t => t.State is LocalTaskState.Failed or LocalTaskState.Lost);
            rows.Add(new TaskFinishedToggleRow(group.Key, group.Finished.Count, failed, expanded));
            if (expanded) foreach (var task in group.Finished) rows.Add(Row(task, byId));
        }
        if (page.EarlierCount > 0) rows.Add(new TaskEarlierRow(page.EarlierCount, _showsEarlier));
        if (!rows.SequenceEqual(_rows))
        {
            _rows = rows;
            PropertyChanged?.Invoke(this, new PropertyChangedEventArgs(nameof(Rows)));
        }
    }

    private TaskItemRow Row(LocalTaskInfo task, Dictionary<string, LocalSessionInfo> sessions)
    {
        var session = sessions.GetValueOrDefault(task.Origin.SessionId);
        return new TaskItemRow(task, _grouping != TaskGrouping.Session, TaskBoardModel.SessionTitle(task.Origin.SessionId, session), session?.Emoji,
            session?.Color ?? 11, task.Id == _store.SelectedTaskId);
    }

    public void Stop(string taskId) => _store.StopTask(taskId);
    public void Restart(string taskId) { _restarts.Requested(taskId); _store.RestartTask(taskId); }
    public void SetPinned(string taskId, bool pinned) => _store.SetPinned(pinned, taskId);
    public void StopAll(string sessionId) => _store.StopAllTasks(sessionId);

    public void Dispose() => _store.PropertyChanged -= OnStoreChanged;
}

/// <summary>
/// The side panel's Tasks pane (WorkbenchSessionTasks.swift): only the tasks the session started,
/// running ones as cards with Stop (Stop All when more than one), finished ones folded with the
/// number that failed.
/// </summary>
public sealed class SessionTasksModel : INotifyPropertyChanged, IDisposable
{
    private readonly LocalAgentStore _store;
    private SessionTaskSummary _summary = new([]);

    private readonly TaskRestarts _restarts;

    public SessionTasksModel(LocalAgentStore store, string sessionId, TaskRestarts? restarts = null)
    {
        _store = store;
        _restarts = restarts ?? TaskRestarts.Shared;
        SessionId = sessionId;
        _store.PropertyChanged += OnStoreChanged;
    }

    public string SessionId { get; }
    public bool ShowsFinished { get; private set; }
    public SessionTaskSummary Summary => _summary;
    public int RefreshCount { get; private set; }

    public event PropertyChangedEventHandler? PropertyChanged;
    public event Action? Invalidated;

    private void OnStoreChanged(object? sender, PropertyChangedEventArgs e)
    {
        if (e.PropertyName is nameof(LocalAgentStore.Tasks) or null) Invalidated?.Invoke();
    }

    public void ToggleFinished()
    {
        ShowsFinished = !ShowsFinished;
        Invalidated?.Invoke();
    }

    /// <summary>The tasks of this session only, as rows: running ones, then the finished toggle and (when open) the finished ones.</summary>
    public IReadOnlyList<TaskListRow> Rows { get; private set; } = [];

    public void Refresh()
    {
        RefreshCount++;
        _summary = new SessionTaskSummary(_restarts.Apply(_store.Board.TasksOf(SessionId)).Tasks);
        var session = _store.Session(SessionId);
        var title = TaskBoardModel.SessionTitle(SessionId, session);
        TaskItemRow Row(LocalTaskInfo t) => new(t, false, title, session?.Emoji, session?.Color ?? 11, t.Id == _store.SelectedTaskId);
        var rows = new List<TaskListRow>();
        if (_summary.IsEmpty) rows.Add(new TaskEmptyRow(SessionTaskSummary.EmptyText));
        foreach (var task in _summary.Running) rows.Add(Row(task));
        if (!_summary.Finished.IsEmpty)
        {
            rows.Add(new TaskFinishedToggleRow(TaskGroupKey.Session(SessionId), _summary.Finished.Count, _summary.FailedCount, ShowsFinished));
            if (ShowsFinished) foreach (var task in _summary.Finished) rows.Add(Row(task));
        }
        if (!rows.SequenceEqual(Rows))
        {
            Rows = rows;
            PropertyChanged?.Invoke(this, new PropertyChangedEventArgs(nameof(Rows)));
        }
    }

    public void Stop(string taskId) => _store.StopTask(taskId);
    public void Restart(string taskId) { _restarts.Requested(taskId); _store.RestartTask(taskId); }
    public void SetPinned(string taskId, bool pinned) => _store.SetPinned(pinned, taskId);
    public void StopAll() => _store.StopAllTasks(SessionId);

    public void Dispose() => _store.PropertyChanged -= OnStoreChanged;
}

/// <summary>The output tail of a task, polled while it is shown (tasks.tail, 256 KB kept).</summary>
public sealed class TaskOutputModel(LocalAgentStore store, string taskId)
{
    private readonly TaskOutputBuffer _buffer = new();

    public string TaskId { get; } = taskId;
    public string Text => _buffer.Text;

    /// <summary>Reads what was written since the last call; true when there was something new.</summary>
    public async Task<bool> PollAsync()
    {
        // Compared as text: once the buffer is full its length stops changing while the output goes on.
        var before = _buffer.Text;
        if (await store.TailAsync(TaskId, _buffer.NextOffset) is { } result) _buffer.Append(result);
        return !string.Equals(_buffer.Text, before, StringComparison.Ordinal);
    }

    /// <summary>The last <paramref name="lines"/> lines (cards show a short tail).</summary>
    public string Tail(int lines)
    {
        var all = _buffer.Lines();
        return string.Join("\n", all.Skip(Math.Max(0, all.Count - lines)));
    }
}
