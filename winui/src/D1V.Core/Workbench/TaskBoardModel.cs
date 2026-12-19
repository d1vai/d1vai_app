using System.Globalization;
using System.Text;
using D1V.Core.Json;
using D1V.Core.Localization;
using D1V.Core.Protocol;
using D1V.Core.Transcript;

namespace D1V.Core.Workbench;

/// <summary>How the background-tasks page groups its rows.</summary>
public enum TaskGrouping { Session, Kind, None }

public enum TaskStateFilterKind { All, Active, Finished, State }

/// <summary>Which states the page shows. <c>State</c> is set only for <see cref="TaskStateFilterKind.State"/>.</summary>
public sealed record TaskStateFilter(TaskStateFilterKind Kind, LocalTaskState? State = null)
{
    public static readonly TaskStateFilter All = new(TaskStateFilterKind.All);
    /// <summary>Queued, running, waiting.</summary>
    public static readonly TaskStateFilter Active = new(TaskStateFilterKind.Active);
    public static readonly TaskStateFilter Finished = new(TaskStateFilterKind.Finished);
    public static TaskStateFilter Only(LocalTaskState state) => new(TaskStateFilterKind.State, state);

    public bool Matches(LocalTaskState state) => Kind switch
    {
        TaskStateFilterKind.All => true,
        TaskStateFilterKind.Active => state.IsActive(),
        TaskStateFilterKind.Finished => state.IsTerminal(),
        _ => state == State,
    };
}

/// <summary>Filters of the background-tasks page.</summary>
public sealed record TaskFilter
{
    public static readonly TaskFilter None = new();

    public string? SessionId { get; init; }
    public LocalTaskKind? Kind { get; init; }
    public TaskStateFilter State { get; init; } = TaskStateFilter.All;
    /// <summary>Only tasks listening on a port.</summary>
    public bool HasPorts { get; init; }
    /// <summary>Matches title, command and ports.</summary>
    public string Search { get; init; } = "";

    public bool IsActive => this != None;

    public bool Matches(LocalTaskInfo task) => Matches(task, Search.Trim(' ', '\t'));

    /// <summary><see cref="Matches(LocalTaskInfo)"/> with the search already trimmed, for filtering many tasks.</summary>
    internal bool Matches(LocalTaskInfo task, string query)
    {
        if (SessionId is not null && task.Origin.SessionId != SessionId) return false;
        if (Kind is { } kind && task.Kind != kind) return false;
        if (!State.Matches(task.State)) return false;
        if (HasPorts && task.Ports.IsEmpty) return false;
        if (query.Length > 0)
        {
            var haystack = task.Title + " " + (task.Command ?? "") + " " + string.Join(" ", task.Ports.Select(p => p.ToString(CultureInfo.InvariantCulture)));
            if (CultureInfo.CurrentCulture.CompareInfo.IndexOf(haystack, query, CompareOptions.IgnoreCase) < 0) return false;
        }
        return true;
    }
}

public enum TaskGroupKeyKind { Session, Kind, All }

/// <summary>What a group of rows is: a session, a kind, or everything.</summary>
public sealed record TaskGroupKey(TaskGroupKeyKind Kind, string? SessionId = null, LocalTaskKind? TaskKind = null)
{
    public static readonly TaskGroupKey All = new(TaskGroupKeyKind.All);
    public static TaskGroupKey Session(string sessionId) => new(TaskGroupKeyKind.Session, sessionId);
    public static TaskGroupKey OfKind(LocalTaskKind kind) => new(TaskGroupKeyKind.Kind, TaskKind: kind);
}

/// <summary>One group of rows: a session, a kind, or everything.</summary>
public sealed record TaskGroup(TaskGroupKey Key, string Title, byte? Color, ValueList<LocalTaskInfo> Active, ValueList<LocalTaskInfo> Finished)
{
    public TaskGroupKey Id => Key;
    /// <summary>The session, for session groups. <c>Title</c> is the session's title and <c>Color</c> its tag palette index there.</summary>
    public string? SessionId => Key.Kind == TaskGroupKeyKind.Session ? Key.SessionId : null;
    public int Count => Active.Count + Finished.Count;
}

/// <summary>What the background-tasks page lists: its groups, and how many older finished tasks the recent window hid from them.</summary>
public sealed record TaskPage(ValueList<TaskGroup> Groups, int EarlierCount);

/// <summary>Pure view model of the background-tasks page: filtering, grouping, sorting, formatting.</summary>
public static class TaskBoardModel
{
    /// <summary>The kinds in the protocol's order (the order of kind groups).</summary>
    public static readonly ValueList<LocalTaskKind> AllKinds =
    [
        LocalTaskKind.Shell, LocalTaskKind.DevServer, LocalTaskKind.Subagent, LocalTaskKind.Session, LocalTaskKind.Monitor,
        LocalTaskKind.Schedule, LocalTaskKind.Build, LocalTaskKind.Simulator, LocalTaskKind.Mcp, LocalTaskKind.Cloud, LocalTaskKind.Unknown,
    ];

    /// <summary>Number on the sidebar badge.</summary>
    public static int BadgeCount(IEnumerable<LocalTaskInfo> tasks) => tasks.Count(t => t.State.IsActive());

    private static int StateRank(LocalTaskState state) => state switch
    {
        LocalTaskState.Running => 0,
        LocalTaskState.Waiting => 1,
        LocalTaskState.Queued => 2,
        _ => 3,
    };

    /// <summary>Active tasks first (running, waiting, queued; newest first within a state), then finished tasks by when they ended, newest first.</summary>
    public static List<LocalTaskInfo> Sorted(IReadOnlyList<LocalTaskInfo> tasks)
    {
        // Sorts small keys instead of moving whole tasks through the comparator.
        var keys = new (int Rank, long Time, int Index)[tasks.Count];
        for (var i = 0; i < tasks.Count; i++)
        {
            var task = tasks[i];
            var rank = StateRank(task.State);
            keys[i] = (rank, rank < 3 ? task.StartedAt ?? task.CreatedAt : task.EndedAt ?? task.CreatedAt, i);
        }
        Array.Sort(keys, (a, b) =>
        {
            if (a.Rank != b.Rank) return a.Rank.CompareTo(b.Rank);
            if (a.Time != b.Time) return b.Time.CompareTo(a.Time);
            return string.CompareOrdinal(tasks[a.Index].Id, tasks[b.Index].Id);
        });
        var result = new List<LocalTaskInfo>(keys.Length);
        foreach (var key in keys) result.Add(tasks[key.Index]);
        return result;
    }

    /// <summary>How long a finished task stays on the page by default.</summary>
    public static readonly TimeSpan RecentWindow = TimeSpan.FromHours(24);

    /// <summary>
    /// The recent-window rule. The daemon keeps every finished task (it never prunes them), so by
    /// default the page lists only active tasks, finished tasks that ended within
    /// <see cref="RecentWindow"/> of <paramref name="now"/> (a task without an end time counts from
    /// when it started, else was created), and pinned tasks and the task open in the detail pane
    /// (<paramref name="keeping"/>), however old. Everything older is reached with "Show earlier".
    /// </summary>
    public static bool IsRecent(LocalTaskInfo task, DateTimeOffset now, string? keeping = null)
    {
        if (!task.State.IsTerminal() || task.Lifetime == LocalLifetime.Pinned || task.Id == keeping) return true;
        var ended = DateTimeOffset.FromUnixTimeMilliseconds(task.EndedAt ?? task.StartedAt ?? task.CreatedAt);
        return now - ended <= RecentWindow;
    }

    /// <summary>
    /// The page: groups over the tasks the filters match, limited to the recent window unless
    /// <paramref name="showsEarlier"/> is set, with the number of matching tasks the window hid.
    /// A group whose tasks are all hidden is left out.
    /// </summary>
    public static TaskPage Page(IReadOnlyList<LocalTaskInfo> tasks, IReadOnlyList<LocalSessionInfo> sessions, TaskFilter filter, TaskGrouping grouping,
        DateTimeOffset now, bool showsEarlier = false, string? keeping = null)
    {
        var matching = Filtered(tasks, filter);
        var recent = matching.Where(t => IsRecent(t, now, keeping)).ToList();
        var earlierCount = matching.Count - recent.Count;
        return new TaskPage(Grouped(showsEarlier ? matching : recent, sessions, grouping), earlierCount);
    }

    /// <summary>
    /// Filters, groups and sorts, without the recent window. Session groups with running work
    /// come first, then the most recently updated sessions; kind groups follow the protocol's kind order.
    /// </summary>
    public static ValueList<TaskGroup> Groups(IReadOnlyList<LocalTaskInfo> tasks, IReadOnlyList<LocalSessionInfo> sessions, TaskFilter filter, TaskGrouping grouping) =>
        Grouped(Filtered(tasks, filter), sessions, grouping);

    private static IReadOnlyList<LocalTaskInfo> Filtered(IReadOnlyList<LocalTaskInfo> tasks, TaskFilter filter)
    {
        if (filter == TaskFilter.None) return tasks;
        var query = filter.Search.Trim(' ', '\t');
        return tasks.Where(t => filter.Matches(t, query)).ToList();
    }

    /// <summary>Groups and sorts tasks that are already filtered.</summary>
    private static ValueList<TaskGroup> Grouped(IReadOnlyList<LocalTaskInfo> tasks, IReadOnlyList<LocalSessionInfo> sessions, TaskGrouping grouping)
    {
        var visible = Sorted(tasks);
        var sessionsById = new Dictionary<string, LocalSessionInfo>(StringComparer.Ordinal);
        foreach (var session in sessions) sessionsById.TryAdd(session.Id, session);

        TaskGroup MakeGroup(TaskGroupKey key, List<LocalTaskInfo> members)
        {
            string title;
            byte? color = null;
            switch (key.Kind)
            {
                case TaskGroupKeyKind.Session:
                    sessionsById.TryGetValue(key.SessionId!, out var session);
                    title = SessionTitle(key.SessionId!, session);
                    color = session?.Color;
                    break;
                case TaskGroupKeyKind.Kind:
                    title = KindTitle(key.TaskKind!.Value);
                    break;
                default:
                    title = L.T("All Tasks");
                    break;
            }
            var active = new List<LocalTaskInfo>();
            var finished = new List<LocalTaskInfo>();
            foreach (var task in members) (task.State.IsTerminal() ? finished : active).Add(task);
            return new TaskGroup(key, title, color, active, finished);
        }

        switch (grouping)
        {
            case TaskGrouping.None:
                return visible.Count == 0 ? ValueList<TaskGroup>.Empty : [MakeGroup(TaskGroupKey.All, visible)];
            case TaskGrouping.Kind:
            {
                var byKind = new Dictionary<LocalTaskKind, List<LocalTaskInfo>>();
                foreach (var task in visible)
                {
                    if (!byKind.TryGetValue(task.Kind, out var list)) byKind[task.Kind] = list = [];
                    list.Add(task);
                }
                return AllKinds.Where(byKind.ContainsKey).Select(k => MakeGroup(TaskGroupKey.OfKind(k), byKind[k])).ToValueList();
            }
            default:
            {
                var bySession = new Dictionary<string, List<LocalTaskInfo>>(StringComparer.Ordinal);
                foreach (var task in visible)
                {
                    if (!bySession.TryGetValue(task.Origin.SessionId, out var list)) bySession[task.Origin.SessionId] = list = [];
                    list.Add(task);
                }
                long Updated(TaskGroup g) => g.SessionId is { } id && sessionsById.TryGetValue(id, out var s) ? s.UpdatedAt : 0;
                var groups = bySession.Select(p => MakeGroup(TaskGroupKey.Session(p.Key), p.Value)).ToList();
                groups.Sort((a, b) =>
                {
                    if (a.Active.IsEmpty != b.Active.IsEmpty) return a.Active.IsEmpty ? 1 : -1;
                    var ua = Updated(a);
                    var ub = Updated(b);
                    return ua != ub ? ub.CompareTo(ua) : string.CompareOrdinal(a.Title, b.Title);
                });
                return groups;
            }
        }
    }

    /// <summary>A session's title, or a short id when the session is gone.</summary>
    public static string SessionTitle(string id, LocalSessionInfo? session) =>
        session?.Title is { Length: > 0 } title ? title : id.Length > 8 ? id[..8] : id;

    /// <summary>The agent chip: <c>main</c>, or the subagent that started the task (<c>explore#2</c>).</summary>
    public static string AgentLabel(IReadOnlyList<string> path) => path.Count > 0 ? path[^1] : "main";

    /// <summary>Seconds a task has run: until it ended, or until <paramref name="now"/>. Null before it started.</summary>
    public static double? Runtime(LocalTaskInfo task, DateTimeOffset now)
    {
        if (task.StartedAt is not { } started) return null;
        var end = task.EndedAt is { } ended ? DateTimeOffset.FromUnixTimeMilliseconds(ended) : now;
        return Math.Max(0, (end - DateTimeOffset.FromUnixTimeMilliseconds(started)).TotalSeconds);
    }

    /// <summary>Compact duration: <c>42s</c>, <c>3m 05s</c>, <c>1h 02m</c>, <c>2d 3h</c>.</summary>
    public static string Duration(double seconds)
    {
        // Localized like LocalDurationFormat ("42 秒", "3 分 05 秒", "1 小时 02 分", "2 天 3 小时").
        var total = Math.Max(0L, (long)Math.Floor(seconds));
        if (total < 60) return L.T("{0}s", total);
        if (total < 3600) return L.T("{0}m {1}s", total / 60, (total % 60).ToString("00", CultureInfo.InvariantCulture));
        if (total < 86_400) return L.T("{0}h {1}m", total / 3600, (total % 3600 / 60).ToString("00", CultureInfo.InvariantCulture));
        return L.T("{0}d {1}h", total / 86_400, total % 86_400 / 3600);
    }

    /// <summary>Resident memory: <c>840 KB</c>, <c>312 MB</c>, <c>1.4 GB</c> (decimal units).</summary>
    public static string Memory(long bytes)
    {
        double value = bytes;
        var c = CultureInfo.InvariantCulture;
        if (value < 1_000_000) return Math.Round(value / 1000, MidpointRounding.AwayFromZero).ToString("0", c) + " KB";
        if (value < 1_000_000_000) return Math.Round(value / 1_000_000, MidpointRounding.AwayFromZero).ToString("0", c) + " MB";
        return (value / 1_000_000_000).ToString("0.0", c) + " GB";
    }

    /// <summary>Percent of one core: <c>0%</c>, <c>12%</c>, <c>140%</c>, with one decimal below 10.</summary>
    public static string Cpu(double percent)
    {
        var c = CultureInfo.InvariantCulture;
        return percent is < 10 and > 0
            ? percent.ToString("0.0", c) + "%"
            : Math.Round(percent, MidpointRounding.AwayFromZero).ToString("0", c) + "%";
    }

    /// <summary>True when <see cref="StatusText"/> changes with the clock: a started task that is neither queued nor finished.</summary>
    public static bool StatusTicks(LocalTaskInfo task) =>
        !task.State.IsTerminal() && task.State != LocalTaskState.Queued && task.StartedAt is not null;

    /// <summary>
    /// An exit code as text: Windows status codes (a process ended by an exception or a closed console)
    /// read as hex (0xC000013A) instead of a large negative number; ordinary codes stay decimal.
    /// </summary>
    public static string ExitCodeText(int code) =>
        code < 0 || (uint)code >= 0x40000000
            ? "0x" + ((uint)code).ToString("X8", System.Globalization.CultureInfo.InvariantCulture)
            : code.ToString(System.Globalization.CultureInfo.InvariantCulture);

    /// <summary>What a Windows status code a process commonly ends with means, in the app's language; null for others and for ordinary codes.</summary>
    public static string? ExitCodeName(int code) => unchecked((uint)code) switch
    {
        0xC000013A => L.T("Stopped by Ctrl+C or closed"),        // STATUS_CONTROL_C_EXIT
        0x40010004 => L.T("Ended by another process"),           // DBG_TERMINATE_PROCESS
        0xC0000005 => L.T("Crashed (access violation)"),         // STATUS_ACCESS_VIOLATION
        0xC00000FD => L.T("Crashed (stack overflow)"),           // STATUS_STACK_OVERFLOW
        0xC0000409 => L.T("Crashed (fail-fast)"),                // STATUS_STACK_BUFFER_OVERRUN, __fastfail
        0xC0000135 => L.T("A required DLL was not found"),       // STATUS_DLL_NOT_FOUND
        0xC0000142 => L.T("A DLL failed to start"),              // STATUS_DLL_INIT_FAILED
        0xC0000017 => L.T("Out of memory"),                      // STATUS_NO_MEMORY
        0xC000001D => L.T("Crashed (illegal instruction)"),      // STATUS_ILLEGAL_INSTRUCTION
        0xC0000094 => L.T("Crashed (divide by zero)"),           // STATUS_INTEGER_DIVIDE_BY_ZERO
        0xC0000374 => L.T("Crashed (heap corruption)"),          // STATUS_HEAP_CORRUPTION
        0xC0000022 => L.T("Access denied"),                      // STATUS_ACCESS_DENIED
        _ => null,
    };

    /// <summary>"0xC000013A (Stopped by Ctrl+C or closed)", "0xC0000123", or "1".</summary>
    public static string ExitCodeDescription(int code) =>
        ExitCodeName(code) is { } name ? ExitCodeText(code) + " (" + name + ")" : ExitCodeText(code);

    private static readonly System.Text.RegularExpressions.Regex ExitCodeInText = new(
        @"(?<=\bexit code )(-?\d{1,11})\b", System.Text.RegularExpressions.RegexOptions.CultureInvariant);

    /// <summary>
    /// A task note as the daemon wrote it ("Background task "x" (t_1) stopped with exit code -1073741510
    /// after 3s.") with the exit code made readable: status codes in hex with their name where known.
    /// </summary>
    public static string ReadableNote(string text) =>
        string.IsNullOrEmpty(text) || !text.Contains("exit code ", StringComparison.Ordinal) ? text :
        ExitCodeInText.Replace(text, m => long.TryParse(m.Value, NumberStyles.Integer, CultureInfo.InvariantCulture, out var value) &&
                                          value is >= int.MinValue and <= uint.MaxValue
            ? ExitCodeDescription(unchecked((int)value))
            : m.Value);

    /// <summary>The runtime, or for a finished task its outcome with the exit code.</summary>
    public static string StatusText(LocalTaskInfo task, DateTimeOffset now)
    {
        if (task.State.IsTerminal())
            return task.ExitCode is { } code ? L.T("exit {0}", ExitCodeText(code)) : StateTitle(task.State);
        if (task.State == LocalTaskState.Queued) return StateTitle(LocalTaskState.Queued);
        return Runtime(task, now) is { } runtime ? Duration(runtime) : StateTitle(task.State);
    }

    /// <summary>Who is told when the task ends.</summary>
    public static string WakeText(LocalWake wake, IReadOnlyDictionary<string, LocalSessionInfo> sessions) => wake.Kind switch
    {
        LocalWakeKind.Origin => L.T("Wakes its session"),
        LocalWakeKind.Session => L.T("Wakes {0}", SessionTitle(wake.SessionId ?? "", sessions.GetValueOrDefault(wake.SessionId ?? ""))),
        LocalWakeKind.None => L.T("Wakes no one"),
        _ => "",
    };

    public static string StateTitle(LocalTaskState state) => state switch
    {
        LocalTaskState.Queued => L.T("Queued"),
        LocalTaskState.Running => L.T("Running"),
        LocalTaskState.Waiting => L.T("Waiting"),
        LocalTaskState.Succeeded => L.T("Succeeded"),
        LocalTaskState.Failed => L.T("Failed"),
        LocalTaskState.Stopped => L.T("Stopped"),
        LocalTaskState.Lost => L.T("Lost"),
        _ => L.T("Unknown"),
    };

    public static string KindTitle(LocalTaskKind kind) => kind switch
    {
        LocalTaskKind.Shell => L.T("Shell"),
        LocalTaskKind.DevServer => L.T("Dev Server"),
        LocalTaskKind.Subagent => L.T("Subagent"),
        LocalTaskKind.Session => L.T("Session"),
        LocalTaskKind.Monitor => L.T("Monitor"),
        LocalTaskKind.Schedule => L.T("Schedule"),
        LocalTaskKind.Build => L.T("Build"),
        LocalTaskKind.Simulator => L.T("Simulator"),
        LocalTaskKind.Mcp => L.T("MCP Server"),
        LocalTaskKind.Cloud => L.T("Cloud"),
        _ => L.T("Other"),
    };

    /// <summary>
    /// The kind's icon key: the SF Symbol name the Swift app draws. The WinUI layer maps each key
    /// to a Segoe Fluent glyph.
    /// </summary>
    public static string KindSymbol(LocalTaskKind kind) => kind switch
    {
        LocalTaskKind.Shell => "terminal",
        LocalTaskKind.DevServer => "globe",
        LocalTaskKind.Subagent => "person.2",
        LocalTaskKind.Session => "bubble.left.and.bubble.right",
        LocalTaskKind.Monitor => "eye",
        LocalTaskKind.Schedule => "clock",
        LocalTaskKind.Build => "hammer",
        LocalTaskKind.Simulator => "iphone",
        LocalTaskKind.Mcp => "puzzlepiece.extension",
        LocalTaskKind.Cloud => "cloud",
        _ => "circle.dashed",
    };
}

// MARK: - Detail

public enum TaskTimelineEntryKind { Created, Started, Note, Ended, Woke }

/// <summary>One entry of a task's timeline.</summary>
public sealed record TaskTimelineEntry(string Id, TaskTimelineEntryKind Kind, long At, string Text);

public static class TaskTimeline
{
    /// <summary>Created, started, the notes its session received, ended, and whom it woke.</summary>
    public static ValueList<TaskTimelineEntry> Entries(LocalTaskInfo task, IReadOnlyDictionary<string, LocalSessionInfo> sessions, IEnumerable<LocalTranscriptItem> notes)
    {
        var origin = TaskBoardModel.SessionTitle(task.Origin.SessionId, sessions.GetValueOrDefault(task.Origin.SessionId));
        var agent = TaskBoardModel.AgentLabel(task.Origin.AgentPath);
        var entries = new List<TaskTimelineEntry> { new("created", TaskTimelineEntryKind.Created, task.CreatedAt, L.T("Started by {0} · {1}", origin, agent)) };
        if (task.StartedAt is { } started)
            entries.Add(new("started", TaskTimelineEntryKind.Started, started,
                task.Pid is { } pid ? L.T("Running as process {0}", pid) : TaskBoardModel.StateTitle(LocalTaskState.Running)));
        foreach (var note in notes)
            if (note.Kind is LocalTranscriptKind.TaskNote taskNote)
                entries.Add(new("note-" + note.Seq.ToString(CultureInfo.InvariantCulture), TaskTimelineEntryKind.Note, note.At, TaskBoardModel.ReadableNote(taskNote.Text)));
        if (task.State.IsTerminal())
        {
            var ended = task.EndedAt ?? task.StartedAt ?? task.CreatedAt;
            var text = TaskBoardModel.StateTitle(task.State);
            if (task.ExitCode is { } code) text += " · " + L.T("exit {0}", TaskBoardModel.ExitCodeDescription(code));
            entries.Add(new("ended", TaskTimelineEntryKind.Ended, ended, text));
            switch (task.Wake.Kind)
            {
                case LocalWakeKind.Origin:
                    entries.Add(new("woke", TaskTimelineEntryKind.Woke, ended, L.T("Woke {0}", origin)));
                    break;
                case LocalWakeKind.Session:
                    var id = task.Wake.SessionId ?? "";
                    entries.Add(new("woke", TaskTimelineEntryKind.Woke, ended, L.T("Woke {0}", TaskBoardModel.SessionTitle(id, sessions.GetValueOrDefault(id)))));
                    break;
            }
        }
        // Stable: entries at the same time keep their order.
        return entries.Select((e, i) => (e, i)).OrderBy(p => p.e.At).ThenBy(p => p.i).Select(p => p.e).ToValueList();
    }
}

/// <summary>
/// The output tail of one task, read in pieces with tasks.tail. Not thread-safe: one owner
/// appends and reads. Unlike the Swift buffer, which counts grapheme clusters, the limit counts
/// UTF-16 code units, and a line break is <c>\n</c> or <c>\r\n</c> (the <c>\r</c> is not part of
/// the line), which is what Windows programs write.
/// </summary>
public sealed class TaskOutputBuffer
{
    /// <summary>UTF-16 code units kept; older output is dropped from the front, at a line start.</summary>
    public const int Limit = 256 * 1024;

    private readonly StringBuilder _text = new();
    private string? _cached = "";
    /// <summary>The text split at every <c>\n</c> (so the last element is "" when it ends with one), kept as reads arrive.</summary>
    private readonly List<string> _rawLines = [""];

    /// <summary>The kept output.</summary>
    public string Text => _cached ??= _text.ToString();

    /// <summary>Offset to read from next; null until the first read.</summary>
    public long? NextOffset { get; private set; }

    /// <summary>
    /// Appends a read. A next_offset that went backwards means the log was rewritten (truncated
    /// from the front), so the buffer starts over.
    /// </summary>
    public void Append(LocalTasksTailResult result)
    {
        if (NextOffset is { } previous && result.NextOffset < previous)
        {
            _text.Clear();
            _rawLines.Clear();
            _rawLines.Add("");
        }
        var piece = result.Text;
        var start = 0;
        while (true)
        {
            var newline = piece.IndexOf('\n', start);
            if (newline < 0)
            {
                _rawLines[^1] += piece[start..];
                break;
            }
            _rawLines[^1] += piece[start..newline];
            _rawLines.Add("");
            start = newline + 1;
        }
        _text.Append(piece);
        _cached = null;
        if (_text.Length > Limit) DropFront();
        NextOffset = result.NextOffset;
    }

    /// <summary>Keeps the last <see cref="Limit"/> code units, starting after the first newline in them.</summary>
    private void DropFront()
    {
        var keepFrom = _text.Length - Limit;
        var newline = -1;
        for (var i = keepFrom; i < _text.Length; i++)
            if (_text[i] == '\n') { newline = i; break; }
        if (newline < 0)
        {
            // One line longer than the limit: keep its end, without splitting a surrogate pair.
            if (keepFrom < _text.Length && char.IsLowSurrogate(_text[keepFrom])) keepFrom++;
            _text.Remove(0, keepFrom);
            _cached = null;
            _rawLines.Clear();
            _rawLines.Add(_text.ToString());
            return;
        }
        var cut = newline + 1;
        var droppedLines = 0;
        for (var i = 0; i < cut; i++)
            if (_text[i] == '\n') droppedLines++;
        _rawLines.RemoveRange(0, droppedLines);
        _text.Remove(0, cut);
        _cached = null;
    }

    /// <summary>Lines containing <paramref name="query"/>, ignoring case (all lines when it is empty).</summary>
    public List<string> Lines(string query = "")
    {
        var count = _rawLines[^1].Length == 0 ? _rawLines.Count - 1 : _rawLines.Count;
        var trimmed = query.Trim(' ', '\t');
        var compare = CultureInfo.CurrentCulture.CompareInfo;
        var result = new List<string>(trimmed.Length == 0 ? count : 16);
        for (var i = 0; i < count; i++)
        {
            var line = _rawLines[i];
            if (line.EndsWith('\r')) line = line[..^1];
            if (trimmed.Length == 0 || compare.IndexOf(line, trimmed, CompareOptions.IgnoreCase) >= 0) result.Add(line);
        }
        return result;
    }
}
