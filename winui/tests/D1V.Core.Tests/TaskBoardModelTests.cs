using D1V.Core.Localization;
using D1V.Core.Json;
using D1V.Core.Protocol;
using D1V.Core.Transcript;
using D1V.Core.Workbench;

namespace D1V.Core.Tests;

/// <summary>Port of TaskBoardModelTests.swift: the view model of the background-tasks page.</summary>
public class TaskBoardModelTests
{
    private const long Now = 1_765_000_000_000;
    private static readonly DateTimeOffset Clock = DateTimeOffset.FromUnixTimeMilliseconds(Now);

    private static LocalTaskInfo Task(string id, LocalTaskKind kind = LocalTaskKind.Shell, string session = "a", LocalTaskState state = LocalTaskState.Running,
        ValueList<int>? ports = null, long? started = null, long? ended = null, int? exit = null, string? title = null, string? command = null,
        ValueList<string>? agent = null) => new()
    {
        Id = id, Kind = kind, Title = title ?? id, Origin = new LocalOrigin(session, agentPath: agent ?? ["main"]), Command = command,
        State = state, ExitCode = exit, Ports = ports ?? [], CreatedAt = (started ?? Now) - 1000, StartedAt = started, EndedAt = ended,
    };

    private static LocalSessionInfo Session(string id, string title, long updated, byte color = 0) => new()
    {
        Id = id, Title = title, Cwd = "/", State = LocalSessionState.Idle, Model = "m", Color = color, UpdatedAt = updated,
    };

    private readonly List<LocalTaskInfo> _tasks =
    [
        Task("dev", LocalTaskKind.DevServer, session: "a", ports: [3000], started: Now - 60_000),
        Task("test", LocalTaskKind.Shell, session: "a", state: LocalTaskState.Waiting, started: Now - 30_000, agent: ["main", "explore#2"]),
        Task("build", LocalTaskKind.Build, session: "a", state: LocalTaskState.Succeeded, started: Now - 90_000, ended: Now - 50_000, exit: 0),
        Task("docs", LocalTaskKind.DevServer, session: "b", ports: [4321], started: Now - 10_000),
        Task("lint", LocalTaskKind.Shell, session: "b", state: LocalTaskState.Failed, started: Now - 80_000, ended: Now - 70_000, exit: 1, command: "pnpm markdownlint"),
        Task("queued", LocalTaskKind.Subagent, session: "c", state: LocalTaskState.Queued),
    ];

    private readonly List<LocalSessionInfo> _sessions = [Session("a", "Checkout", Now - 100, color: 6), Session("b", "Docs", Now, color: 1)];

    private Dictionary<string, LocalSessionInfo> ById => _sessions.ToDictionary(s => s.Id);

    [Fact]
    public void BadgeCountsQueuedRunningAndWaiting()
    {
        Assert.Equal(4, TaskBoardModel.BadgeCount(_tasks));
        Assert.Equal(0, TaskBoardModel.BadgeCount([]));
    }

    [Fact]
    public void SortingPutsActiveFirstThenNewestFinished() =>
        Assert.Equal(["docs", "dev", "test", "queued", "build", "lint"], TaskBoardModel.Sorted(_tasks).Select(t => t.Id));

    [Fact]
    public void GroupingBySession()
    {
        var groups = TaskBoardModel.Groups(_tasks, _sessions, TaskFilter.None, TaskGrouping.Session);
        // Groups with running work first, most recently updated session first; an unknown session last.
        Assert.Equal([TaskGroupKey.Session("b"), TaskGroupKey.Session("a"), TaskGroupKey.Session("c")], groups.Select(g => g.Key));
        Assert.Equal("Docs", groups[0].Title);
        Assert.Equal((byte?)1, groups[0].Color);
        Assert.Equal(["dev", "test"], groups[1].Active.Select(t => t.Id));
        Assert.Equal(["build"], groups[1].Finished.Select(t => t.Id));
        Assert.Equal("a", groups[1].SessionId);
        Assert.Equal("c", groups[2].Title); // a session that is gone shows its short id
        Assert.Null(groups[2].Color);
        Assert.Equal(_tasks.Count, groups.Sum(g => g.Count));
    }

    [Fact]
    public void GroupingByKindAndNone()
    {
        var byKind = TaskBoardModel.Groups(_tasks, _sessions, TaskFilter.None, TaskGrouping.Kind);
        Assert.Equal([TaskGroupKey.OfKind(LocalTaskKind.Shell), TaskGroupKey.OfKind(LocalTaskKind.DevServer), TaskGroupKey.OfKind(LocalTaskKind.Subagent),
            TaskGroupKey.OfKind(LocalTaskKind.Build)], byKind.Select(g => g.Key));
        Assert.Null(byKind[0].SessionId);
        Assert.Equal(["docs", "dev"], byKind[1].Active.Select(t => t.Id));
        var flat = TaskBoardModel.Groups(_tasks, _sessions, TaskFilter.None, TaskGrouping.None);
        Assert.Single(flat);
        Assert.Equal(4, flat[0].Active.Count);
        Assert.Equal(2, flat[0].Finished.Count);
        Assert.Empty(TaskBoardModel.Groups([], [], TaskFilter.None, TaskGrouping.None));
    }

    [Fact]
    public void Filters()
    {
        HashSet<string> Ids(TaskFilter filter) =>
            TaskBoardModel.Groups(_tasks, _sessions, filter, TaskGrouping.None).SelectMany(g => g.Active.Concat(g.Finished)).Select(t => t.Id).ToHashSet();
        Assert.False(TaskFilter.None.IsActive);
        Assert.False(new TaskFilter().IsActive);
        Assert.Equal(["docs", "lint"], Ids(new TaskFilter { SessionId = "b" }));
        Assert.Equal(["dev", "docs"], Ids(new TaskFilter { Kind = LocalTaskKind.DevServer }));
        Assert.Equal(["dev", "test", "docs", "queued"], Ids(new TaskFilter { State = TaskStateFilter.Active }));
        Assert.Equal(["build", "lint"], Ids(new TaskFilter { State = TaskStateFilter.Finished }));
        Assert.Equal(["lint"], Ids(new TaskFilter { State = TaskStateFilter.Only(LocalTaskState.Failed) }));
        Assert.Equal(["dev", "docs"], Ids(new TaskFilter { HasPorts = true }));
        Assert.Equal(["lint"], Ids(new TaskFilter { Search = "MARKDOWN" }));
        Assert.Equal(["docs"], Ids(new TaskFilter { Search = "4321" }));
        Assert.Equal(["dev"], Ids(new TaskFilter { SessionId = "a", HasPorts = true }));
        Assert.True(new TaskFilter { HasPorts = true }.IsActive);
    }

    [Fact]
    public void RecentWindowHidesOldFinishedTasks()
    {
        const long hour = 3_600_000;
        var pinned = Task("pinned", session: "a", state: LocalTaskState.Succeeded, started: Now - 50 * hour, ended: Now - 49 * hour, exit: 0) with
        {
            Lifetime = LocalLifetime.Pinned,
        };
        List<LocalTaskInfo> board =
        [
            Task("dev", LocalTaskKind.DevServer, session: "a", started: Now - 72 * hour),
            Task("fresh", session: "a", state: LocalTaskState.Failed, started: Now - 2 * hour, ended: Now - 1 * hour, exit: 1),
            Task("edge", session: "a", state: LocalTaskState.Succeeded, started: Now - 25 * hour, ended: Now - 24 * hour, exit: 0),
            Task("old", session: "a", state: LocalTaskState.Succeeded, started: Now - 30 * hour, ended: Now - 25 * hour, exit: 0),
            pinned,
            Task("gone", session: "b", state: LocalTaskState.Stopped, started: Now - 100 * hour, ended: Now - 99 * hour),
            Task("lostNoEnd", session: "b", state: LocalTaskState.Lost, started: Now - 48 * hour),
        ];

        // Active tasks, anything that ended within 24 hours (inclusive) and pinned tasks stay.
        Assert.True(TaskBoardModel.IsRecent(board[0], Clock)); // a running task is never hidden, however old
        Assert.True(TaskBoardModel.IsRecent(board[2], Clock)); // exactly 24 hours is still recent
        Assert.False(TaskBoardModel.IsRecent(board[3], Clock));
        Assert.True(TaskBoardModel.IsRecent(pinned, Clock));
        Assert.False(TaskBoardModel.IsRecent(board[6], Clock)); // without an end time it counts from its start
        Assert.True(TaskBoardModel.IsRecent(board[3], Clock, keeping: "old")); // the task open in the detail pane stays

        var page = TaskBoardModel.Page(board, _sessions, TaskFilter.None, TaskGrouping.Session, Clock);
        Assert.Equal(3, page.EarlierCount);
        Assert.Equal([TaskGroupKey.Session("a")], page.Groups.Select(g => g.Key)); // a session whose tasks are all old disappears
        Assert.Equal(["dev"], page.Groups[0].Active.Select(t => t.Id));
        Assert.Equal(["fresh", "edge", "pinned"], page.Groups[0].Finished.Select(t => t.Id)); // the finished count is what is shown

        // "Show earlier" lists everything and still reports how many it would hide.
        var all = TaskBoardModel.Page(board, _sessions, TaskFilter.None, TaskGrouping.Session, Clock, showsEarlier: true);
        Assert.Equal(3, all.EarlierCount);
        Assert.Equal(board.Count, all.Groups.Sum(g => g.Count));
        Assert.Equal(TaskBoardModel.Groups(board, _sessions, TaskFilter.None, TaskGrouping.Session), all.Groups);

        // The window applies after the filters, so the "Finished" filter offers the hidden ones too.
        var finished = TaskBoardModel.Page(board, _sessions, new TaskFilter { State = TaskStateFilter.Finished }, TaskGrouping.None, Clock);
        Assert.Equal(["fresh", "edge", "pinned"], finished.Groups.SelectMany(g => g.Finished).Select(t => t.Id));
        Assert.Equal(3, finished.EarlierCount);
        var failed = TaskBoardModel.Page(board, _sessions, new TaskFilter { State = TaskStateFilter.Only(LocalTaskState.Failed) }, TaskGrouping.None, Clock);
        Assert.Equal(0, failed.EarlierCount); // hidden tasks that the filters exclude are not counted

        // Time passing moves tasks out of the window; nothing hidden when everything is recent.
        var later = TaskBoardModel.Page(board, _sessions, TaskFilter.None, TaskGrouping.None, Clock.AddHours(2));
        Assert.Equal(["fresh", "pinned"], later.Groups[0].Finished.Select(t => t.Id));
        Assert.Equal(0, TaskBoardModel.Page(_tasks, _sessions, TaskFilter.None, TaskGrouping.None, Clock).EarlierCount);
        Assert.Empty(TaskBoardModel.Page([board[3]], [], TaskFilter.None, TaskGrouping.None, Clock).Groups);
    }

    [Fact]
    public void DurationFormatting()
    {
        Assert.Equal("0s", TaskBoardModel.Duration(0));
        Assert.Equal("42s", TaskBoardModel.Duration(42.9));
        Assert.Equal("3m 05s", TaskBoardModel.Duration(185));
        Assert.Equal("1h 02m", TaskBoardModel.Duration(3600 + 125));
        Assert.Equal("2d 3h", TaskBoardModel.Duration(2 * 86_400 + 3 * 3600 + 59));
    }

    // Regression: task runtimes showed "3m 05s" in the Chinese UI.
    [Fact]
    public void DurationFormattingChinese()
    {
        using var _ = L.Use("zh-Hans");
        Assert.Equal("42 秒", TaskBoardModel.Duration(42.9));
        Assert.Equal("1 分 37 秒", TaskBoardModel.Duration(97));
        Assert.Equal("1 小时 02 分", TaskBoardModel.Duration(3600 + 125));
        Assert.Equal("2 天 3 小时", TaskBoardModel.Duration(2 * 86_400 + 3 * 3600 + 59));
    }

    [Fact]
    public void RuntimeAndStatusText()
    {
        Assert.Equal(60, TaskBoardModel.Runtime(_tasks[0], Clock));
        Assert.Equal(40, TaskBoardModel.Runtime(_tasks[2], Clock)); // a finished task stops counting at its end
        Assert.Null(TaskBoardModel.Runtime(_tasks[5], Clock));
        Assert.Equal("1m 00s", TaskBoardModel.StatusText(_tasks[0], Clock));
        Assert.Equal("1m 05s", TaskBoardModel.StatusText(_tasks[0], Clock.AddSeconds(5))); // updates as time passes
        Assert.Equal("exit 1", TaskBoardModel.StatusText(_tasks[4], Clock));
        Assert.Equal("Queued", TaskBoardModel.StatusText(_tasks[5], Clock));
        Assert.Equal("Stopped", TaskBoardModel.StatusText(Task("s", state: LocalTaskState.Stopped, started: Now - 5, ended: Now), Clock));
        Assert.True(TaskBoardModel.StatusTicks(_tasks[0]));
        Assert.False(TaskBoardModel.StatusTicks(_tasks[5]));
        Assert.False(TaskBoardModel.StatusTicks(_tasks[2]));
    }

    [Fact]
    public void ResourceFormatting()
    {
        Assert.Equal("840 KB", TaskBoardModel.Memory(840_000));
        Assert.Equal("312 MB", TaskBoardModel.Memory(312_400_000));
        Assert.Equal("1.4 GB", TaskBoardModel.Memory(1_440_000_000));
        Assert.Equal("0%", TaskBoardModel.Cpu(0));
        Assert.Equal("6.5%", TaskBoardModel.Cpu(6.54f));
        Assert.Equal("140%", TaskBoardModel.Cpu(140.2));
    }

    [Fact]
    public void Labels()
    {
        Assert.Equal("main", TaskBoardModel.AgentLabel(["main"]));
        Assert.Equal("explore#2", TaskBoardModel.AgentLabel(["main", "explore#2"]));
        Assert.Equal("main", TaskBoardModel.AgentLabel([]));
        Assert.Equal("Wakes Checkout", TaskBoardModel.WakeText(LocalWake.Session("a"), ById));
        Assert.Equal("Wakes no one", TaskBoardModel.WakeText(LocalWake.None, ById));
        Assert.Equal("ses_0123", TaskBoardModel.SessionTitle("ses_0123456789", null));
        foreach (var kind in TaskBoardModel.AllKinds)
        {
            Assert.NotEmpty(TaskBoardModel.KindTitle(kind));
            Assert.NotEmpty(TaskBoardModel.KindSymbol(kind));
        }
        Assert.Equal(Enum.GetValues<LocalTaskKind>().Length, TaskBoardModel.AllKinds.Count);
    }

    [Fact]
    public void Timeline()
    {
        var lint = _tasks[4] with { Wake = LocalWake.Session("a"), Pid = 4242 };
        var note = new LocalTranscriptItem(9, Now - 75_000, ["main"], new LocalTranscriptKind.TaskNote("lint", "half way"));
        var entries = TaskTimeline.Entries(lint, ById, [note]);
        Assert.Equal([TaskTimelineEntryKind.Created, TaskTimelineEntryKind.Started, TaskTimelineEntryKind.Note, TaskTimelineEntryKind.Ended, TaskTimelineEntryKind.Woke],
            entries.Select(e => e.Kind));
        Assert.Equal("Started by Docs · main", entries[0].Text);
        Assert.Equal("Running as process 4242", entries[1].Text);
        Assert.Equal("Failed · exit 1", entries[3].Text);
        Assert.Equal("Woke Checkout", entries[^1].Text);
        Assert.Equal(entries.Select(e => e.At).Order(), entries.Select(e => e.At));

        var silent = _tasks[0] with { Wake = LocalWake.None };
        Assert.Equal([TaskTimelineEntryKind.Created, TaskTimelineEntryKind.Started], TaskTimeline.Entries(silent, ById, []).Select(e => e.Kind));
    }

    [Fact]
    public void OutputBuffer()
    {
        var buffer = new TaskOutputBuffer();
        Assert.Null(buffer.NextOffset);
        buffer.Append(new LocalTasksTailResult("ready\nGET / 200\n", 16));
        buffer.Append(new LocalTasksTailResult("GET /cart 500\n", 30));
        Assert.Equal(30, buffer.NextOffset);
        Assert.Equal(["ready", "GET / 200", "GET /cart 500"], buffer.Lines(""));
        Assert.Equal(["GET / 200", "GET /cart 500"], buffer.Lines("get"));
        Assert.Equal(["GET /cart 500"], buffer.Lines(" 500"));
        // The log was rewritten from the front: start over.
        buffer.Append(new LocalTasksTailResult("fresh\n", 6));
        Assert.Equal(["fresh"], buffer.Lines(""));

        var big = new TaskOutputBuffer();
        big.Append(new LocalTasksTailResult(string.Concat(Enumerable.Repeat("x\n", TaskOutputBuffer.Limit)), 1));
        Assert.True(big.Text.Length <= TaskOutputBuffer.Limit);
        Assert.StartsWith("x", big.Text); // trimming keeps whole lines
    }

    [Fact]
    public void OutputBufferTreatsCrLfAsALineBreak()
    {
        var buffer = new TaskOutputBuffer();
        buffer.Append(new LocalTasksTailResult("Compiling\r", 10));
        buffer.Append(new LocalTasksTailResult("\nDone\r\n", 17));
        Assert.Equal(["Compiling", "Done"], buffer.Lines());
        Assert.Equal("Compiling\r\nDone\r\n", buffer.Text);
    }
}
