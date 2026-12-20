using D1V.Core.Json;
using D1V.Core.Localization;
using D1V.Core.Protocol;
using D1V.Core.Transcript;
using D1V.Core.Workbench;
using static D1V.Core.Tests.T;

namespace D1V.Core.Tests;

/// <summary>Port of LocalStepTimingTests.swift: step lists, step groups, whole turns, and how durations are written.</summary>
public class LocalStepTimingTests
{
    private const long Second = 1_000;

    private static LocalEvent At(long seq, LocalEventBody body, long seconds, ValueList<string>? agent = null) =>
        new(Sid, seq, seconds * Second, agent ?? LocalEvent.MainPath, body);

    private static LocalEvent Plan(long seq, long seconds, params (string, LocalTodoStatus)[] steps) => PlanOf(seq, seconds, "t1", steps);

    private static LocalEvent PlanOf(long seq, long seconds, string turn, params (string, LocalTodoStatus)[] steps) =>
        At(seq, new LocalEventBody.Todo(turn, steps.Select(s => new LocalTodoItem(s.Item1, s.Item2)).ToValueList()), seconds);

    private static List<LocalTodoList> Plans(LocalTranscript transcript) =>
        transcript.Items.Select(i => i.Kind).OfType<LocalTranscriptKind.Plan>().Select(p => p.List).ToList();

    private const LocalTodoStatus Done = LocalTodoStatus.Completed;
    private const LocalTodoStatus Doing = LocalTodoStatus.InProgress;
    private const LocalTodoStatus Waiting = LocalTodoStatus.Pending;

    /// <summary>A plan whose steps go pending → in progress → completed, one skipping "in progress".</summary>
    private static List<LocalEvent> PlanEvents() =>
    [
        At(1, Msg("go"), 0),
        At(2, Start("t1"), 1),
        Plan(3, 10, ("Read", Doing), ("Edit", Waiting), ("Test", Waiting)),
        At(4, Call("t1", "c1", "read", O(("path", "a.txt"))), 12),
        At(5, Result("t1", "c1"), 14),
        Plan(6, 40, ("Read", Done), ("Edit", Doing), ("Test", Waiting)),
        Plan(7, 100, ("Read", Done), ("Edit", Done), ("Test", Waiting)),
        // "Test" was never seen in progress: timed from the step before it.
        Plan(8, 130, ("Read", Done), ("Edit", Done), ("Test", Done)),
        At(9, new LocalEventBody.TurnFinished("t1", LocalTurnOutcome.Completed, null, new LocalUsage(13_000, 74)), 133),
    ];

    [Fact]
    public void StepDurationsFromSuccessiveLists()
    {
        var transcript = Reduce(PlanEvents());
        var lists = Plans(transcript);
        Assert.Single(lists);
        var list = lists[0];
        Assert.Equal(list, transcript.Todo);
        Assert.Equal([Done, Done, Done], list.Items.Select(i => i.Status));
        const long later = 9_999 * Second;
        Assert.Equal(30 * Second, list.Duration(0, later));
        Assert.Equal(60 * Second, list.Duration(1, later));
        Assert.Equal(30 * Second, list.Duration(2, later));
        Assert.Equal(133 * Second, list.EndedAt);
        Assert.False(list.IsTicking);

        // The card sits where the turn first wrote its steps, before the read that followed.
        Assert.Equal(3, transcript.Items.First(i => i.Kind is LocalTranscriptKind.Plan).Seq);
        Assert.Equal([1L, 3, 4, 9], transcript.Items.Select(i => i.Seq));
    }

    [Fact]
    public void InProgressStepTicksUntilTheTurnEnds()
    {
        var transcript = Reduce(PlanEvents().Take(6));
        var list = transcript.Todo!;
        Assert.True(list.IsTicking);
        Assert.Equal(12 * Second, list.Duration(1, 52 * Second));
        Assert.Null(list.Duration(2, 52 * Second));

        // Interrupted: the step in progress stops counting at the turn's end.
        transcript.Apply(At(7, Finish("t1", outcome: LocalTurnOutcome.Interrupted), 70));
        list = Plans(transcript)[0];
        Assert.Equal(70 * Second, list.EndedAt);
        Assert.False(list.IsTicking);
        Assert.Equal(30 * Second, list.Duration(1, 9_999 * Second));
        Assert.Equal(list, transcript.Todo);
    }

    [Fact]
    public void StepCompletedInTheFirstListHasNoTime()
    {
        var transcript = Reduce([
            At(1, Start("t1"), 0),
            Plan(2, 5, ("Plan", Done), ("Build", Doing)),
            Plan(3, 25, ("Plan", Done), ("Build", Done), ("Ship", Done)),
        ]);
        var list = transcript.Todo!;
        Assert.Equal(0, list.Duration(0, 100 * Second));
        Assert.Null(LocalDurationFormat.Shown(list.Duration(0, 100 * Second)));
        Assert.Equal(20 * Second, list.Duration(1, 100 * Second));
        // Completed together with the step before it: nothing measurable.
        Assert.Equal(0, list.Duration(2, 100 * Second));
    }

    /// <summary>Replaying the log (in other batches, with duplicates, out of order) gives the same times.</summary>
    [Fact]
    public void ReplayIsDeterministic()
    {
        var events = PlanEvents();
        var once = Reduce(events);

        var oneByOne = new LocalTranscript(Sid);
        foreach (var e in events) oneByOne.Apply(e);
        oneByOne.Apply(events);
        Assert.True(oneByOne.SameAs(once));

        var shuffled = Reduce(Enumerable.Reverse(events));
        Assert.Equal(once.Items, shuffled.Items);
        Assert.Equal(once.Todo, shuffled.Todo);

        var resumed = Reduce(events.Take(5));
        resumed.Apply(events.Skip(3));
        Assert.Equal(once.Items, resumed.Items);
    }

    /// <summary>A later turn gets its own card; finished steps keep their times; an open step restarts with the new turn.</summary>
    [Fact]
    public void ANewTurnGetsItsOwnCard()
    {
        var transcript = Reduce(PlanEvents().Take(6));
        transcript.Apply([
            At(7, Finish("t1", outcome: LocalTurnOutcome.Interrupted), 50),
            At(8, Msg("go on"), 200),
            At(9, Start("t2"), 201),
            PlanOf(10, 205, "t2", ("Read", Done), ("Edit", Doing), ("Test", Waiting)),
        ]);
        var lists = Plans(transcript);
        Assert.Equal(["t1", "t2"], lists.Select(l => l.TurnId));
        Assert.Equal(50 * Second, lists[0].EndedAt);
        Assert.Equal(30 * Second, lists[1].Duration(0, 300 * Second));
        Assert.Equal(10 * Second, lists[1].Duration(1, 215 * Second));
        Assert.True(lists[1].IsTicking);
    }

    [Fact]
    public void TurnDuration()
    {
        var transcript = Reduce(PlanEvents());
        Assert.Null(transcript.RunningTurnStartedAt);
        var end = transcript.Items[^1];
        Assert.Equal(132 * Second, end.TurnDuration);
        Assert.Equal("2m 12s · 13,074 tokens", LocalAgentStyle.TurnDetail(end.TurnDuration, new LocalUsage(13_000, 74)));
        Assert.Null(LocalAgentStyle.TurnDetail(400, new LocalUsage()));

        var running = Reduce(PlanEvents().Take(4));
        Assert.Equal(1 * Second, running.RunningTurnStartedAt);
    }

    [Fact]
    public void GroupDurationAndSingleNames()
    {
        var transcript = Reduce([
            At(1, Msg("go"), 0),
            At(2, Start("t1"), 0),
            At(3, Think("t1", "hm"), 4),
            At(4, Call("t1", "c1", "read", O(("path", "docs/desktop-key-guide.png"))), 5),
            At(5, Result("t1", "c1"), 6),
            At(6, Call("t1", "c2", "shell", O(("command", "npm test"))), 7),
            At(7, Result("t1", "c2", "1 failed", status: LocalToolStatus.Error), 52),
        ]);
        var segment = transcript.Segments[^1];
        Assert.True(segment.IsStepGroup);
        var group = new LocalStepGroup(transcript.Items.Skip(segment.Start).Take(segment.Count), transcript.Items[segment.Start - 1].At);
        Assert.Equal("Read desktop-key-guide.png, ran npm test, and thought", group.Summary);
        Assert.Equal("Read desktop-key-guide.png, ran npm test, and thought (1 failed)", group.FullSummary);
        Assert.Equal(0, group.StartedAt);
        Assert.Equal(52 * Second, group.Duration);
        Assert.Equal("52s", LocalDurationFormat.Shown(group.Duration));
        var call = Assert.IsType<LocalTranscriptKind.Tool>(transcript.Items[^1].Kind).Call;
        Assert.Equal(52 * Second, call.FinishedAt);
    }

    [Theory]
    [InlineData("shell", "command", "cargo build --release --timings --features all,extra,more", "Ran a command")]
    [InlineData("shell", "command", "cd src\nls", "Ran a command")]
    [InlineData("read", "path", ".", "Read a file")]
    [InlineData("read", "path", "src/main.rs", "Read main.rs")]
    public void LongOrMultilineCommandsAndFoldersAreNotNamed(string name, string key, string value, string expected)
    {
        var transcript = Reduce([
            At(1, Start("t1"), 0),
            At(2, Call("t1", "c1", name, O((key, value))), 1),
            At(3, Result("t1", "c1"), 2),
        ]);
        Assert.Equal(expected, new LocalStepGroup(transcript.Items, null).Summary);
    }

    [Fact]
    public void CompactDurations()
    {
        Assert.Equal("0s", LocalDurationFormat.Compact(0));
        Assert.Equal("42s", LocalDurationFormat.Compact(42_400));
        Assert.Equal("1m 00s", LocalDurationFormat.Compact(60_000));
        Assert.Equal("3m 05s", LocalDurationFormat.Compact(185_000));
        Assert.Equal("14m 27s", LocalDurationFormat.Compact(867_000));
        Assert.Equal("1h 02m", LocalDurationFormat.Compact(3_720_000));
        Assert.Equal("0s", LocalDurationFormat.Compact(-5_000));
        Assert.Null(LocalDurationFormat.Shown(999));
        Assert.Null(LocalDurationFormat.Shown(null));
        Assert.Equal("1s", LocalDurationFormat.Shown(1_000));
    }
}
