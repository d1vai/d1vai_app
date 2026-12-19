using D1V.Core.Protocol;
using D1V.Core.Transcript;
using static D1V.Core.Tests.T;

namespace D1V.Core.Tests;

/// <summary>
/// QA: the daemon was killed mid-turn and restarted; the session came back stopped, but the page kept
/// "Thinking" until Esc because the turn's <c>turn_finished</c> never came. The transcript can end
/// such a turn and remembers it as interrupted.
/// </summary>
public class OrphanedTurnTests
{
    private static LocalTranscript Running()
    {
        var transcript = Reduce([Ev(1, Msg("Refactor the parser")), Ev(2, Start("t1"))]);
        transcript.Apply(new LocalStreamDelta(Sid, "t1", "Working on it"));
        transcript.Apply(new LocalStreamDelta(Sid, "t1", "hmm", LocalStreamChannel.Reasoning));
        return transcript;
    }

    [Fact]
    public void EndsTheRunningTurnAndRemembersItWithTheMessageToRetry()
    {
        var transcript = Running();
        Assert.True(transcript.LooksBusy);

        Assert.True(transcript.EndOrphanedTurn());

        Assert.Null(transcript.RunningTurnId);
        Assert.Null(transcript.RunningTurnStartedAt);
        Assert.Empty(transcript.Live);
        Assert.Equal(new LocalInterruptedTurn("t1", 2, "Refactor the parser"), transcript.InterruptedTurn);
        // Nothing left to end.
        Assert.False(transcript.EndOrphanedTurn());
    }

    [Fact]
    public void ATurnWhoseMessageNeverReachedTheHistoryOffersNoRetryOfAnOlderMessage()
    {
        // e2e: the message was queued behind a notification's turn when d1vd was killed; after the
        // restart the history ends with an answered message and a turn without a user message.
        var transcript = Reduce([Ev(1, Msg("queued follow-up")), Ev(2, Start("t1")), Ev(3, Text("t1", "answered")), Ev(4, Finish("t1")),
            Ev(5, Start("t2"))]);
        Assert.True(transcript.EndOrphanedTurn());
        Assert.Equal(new LocalInterruptedTurn("t2", 5, null), transcript.InterruptedTurn);
        Assert.Null(LocalTranscript.RetryMessage(transcript.Items, transcript.Items.Count));
    }

    [Fact]
    public void RetryMessageIsTheMessageThatStartedTheRunningTurn()
    {
        var items = Reduce([Ev(1, Msg("Refactor the parser")), Ev(2, Start("t1"))]).Items.ToList();
        Assert.Equal("Refactor the parser", LocalTranscript.RetryMessage(items, items.Count));
        Assert.Null(LocalTranscript.RetryMessage(items, 0));
    }

    [Fact]
    public void AnIdleTranscriptIsLeftAlone()
    {
        var transcript = Reduce([Ev(1, Msg("hi")), Ev(2, Start("t1")), Ev(3, Text("t1", "hello")), Ev(4, Finish("t1"))]);
        Assert.False(transcript.EndOrphanedTurn());
        Assert.Null(transcript.InterruptedTurn);
    }

    [Fact]
    public void TheNoticeGoesWhenTheTurnsEndArrivesAfterAll()
    {
        var transcript = Running();
        transcript.EndOrphanedTurn();
        transcript.Apply(Ev(3, Finish("t1", outcome: LocalTurnOutcome.Interrupted)));
        Assert.Null(transcript.InterruptedTurn);
    }

    [Fact]
    public void TheNoticeGoesWhenTheUserWritesAgainOrANewTurnStarts()
    {
        var first = Running();
        first.EndOrphanedTurn();
        first.Apply(Ev(3, Msg("Refactor the parser")));
        Assert.Null(first.InterruptedTurn);

        var second = Running();
        second.EndOrphanedTurn();
        second.Apply(Ev(3, Start("t2")));
        Assert.Null(second.InterruptedTurn);
        Assert.Equal("t2", second.RunningTurnId);

        // Another session's message (a subagent's or a bus message) does not count.
        var third = Running();
        third.EndOrphanedTurn();
        third.Apply(Ev(3, new LocalEventBody.Message(LocalMessageSource.System, "note")));
        Assert.NotNull(third.InterruptedTurn);
    }

    [Fact]
    public void ResetAndCloneCarryTheState()
    {
        var transcript = Running();
        transcript.EndOrphanedTurn();
        var copy = transcript.Clone();
        Assert.True(copy.SameAs(transcript));
        Assert.Equal(transcript.InterruptedTurn, copy.InterruptedTurn);
        transcript.Reset();
        Assert.Null(transcript.InterruptedTurn);
    }

    [Fact]
    public void LiveStreamsReadPartsWithoutTheWholeText()
    {
        var stream = new LocalLiveStream(new LocalLiveStreamKey("t1", LocalEvent.MainPath, LocalStreamChannel.Text), "Hello ");
        stream.Append("world, ");
        stream.Append("again.");
        Assert.Equal("world, ", stream.Slice(6, 7));
        Assert.Equal("again.", stream.Tail(6));
        Assert.Equal("Hello world, again.", stream.Tail(1000));
        Assert.Equal("", stream.Slice(3, 0));
        // The cached whole text and the buffer agree.
        _ = stream.Text;
        Assert.Equal("world, ", stream.Slice(6, 7));
    }
}
