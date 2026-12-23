using D1V.Core.Protocol;
using D1V.Core.Workbench;

namespace D1V.Core.Tests;

/// <summary>Port of SessionTasksTests.swift: the session's Background Tasks tab and the compact "task ended" row.</summary>
public class SessionTasksTests
{
    private const long Now = 1_765_000_000_000;

    private static LocalTaskInfo Task(string id, LocalTaskState state, long? ended = null) => new()
    {
        Id = id, Kind = LocalTaskKind.Shell, Title = id, Origin = new LocalOrigin("s"), State = state,
        CreatedAt = Now - 10_000, StartedAt = Now - 9_000, EndedAt = ended,
    };

    [Fact]
    public void SummarySplitsRunningFromFinishedAndCountsFailures()
    {
        var summary = new SessionTaskSummary([
            Task("old", LocalTaskState.Succeeded, Now - 5_000),
            Task("run", LocalTaskState.Running),
            Task("queued", LocalTaskState.Queued),
            Task("bad", LocalTaskState.Failed, Now - 1_000),
            Task("gone", LocalTaskState.Lost, Now - 3_000),
            Task("stopped", LocalTaskState.Stopped, Now - 2_000),
        ]);
        Assert.Equal(new HashSet<string> { "run", "queued" }, summary.Running.Select(t => t.Id).ToHashSet());
        // Most recently ended first.
        Assert.Equal(["bad", "stopped", "gone", "old"], summary.Finished.Select(t => t.Id));
        Assert.Equal(2, summary.FailedCount);
        Assert.False(summary.IsEmpty);
        Assert.True(new SessionTaskSummary([]).IsEmpty);
        Assert.Equal("Finished 4", summary.FinishedHeader);
        Assert.Equal("2 failed", summary.FailedText);
        Assert.True(summary.OffersStopAll);
        Assert.Null(SessionTaskSummary.RunningPillText(0));
        Assert.Equal("3 background tasks running", SessionTaskSummary.RunningPillText(3));
        Assert.Equal("1 background task running", SessionTaskSummary.RunningPillText(1));
    }

    [Fact]
    public void TaskNoteSplitsTitleStatusAndOutput()
    {
        var note = new TaskNoteSummary("Background task \"在 Chrome 搜索 \"X\" (beta)\" (task_01a2) succeeded with exit code 0 after 0.1s.\n/tmp/a.html 11127\n/tmp/b.html 27419");
        Assert.Equal("在 Chrome 搜索 \"X\" (beta)", note.Title);
        Assert.Equal("succeeded with exit code 0 after 0.1s", note.Status);
        Assert.Equal("/tmp/a.html 11127\n/tmp/b.html 27419", note.Detail);
    }

    [Fact]
    public void TaskNoteWithoutOutputOrKnownShape()
    {
        var plain = new TaskNoteSummary("Background task \"Build\" (task_9) failed.");
        Assert.Equal("Build", plain.Title);
        Assert.Equal("failed", plain.Status);
        Assert.Equal("", plain.Detail);

        var other = new TaskNoteSummary("Something else happened");
        Assert.Null(other.Title);
        Assert.Equal("Something else happened", other.Status);
    }
}
