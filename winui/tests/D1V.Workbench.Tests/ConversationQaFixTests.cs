using System.Collections.ObjectModel;
using D1V.Core.Demo;
using D1V.Core.Protocol;
using D1V.Core.Transcript;
using D1V.Workbench.Conversation;
using static D1V.Workbench.Tests.ConversationFixture;

namespace D1V.Workbench.Tests;

/// <summary>Regressions from the Windows desktop QA pass: a daemon killed mid-turn, the transcript's layout math, live rows.</summary>
public sealed class ConversationQaFixTests
{
    /// <summary>
    /// The daemon was killed mid-turn and came back with the session stopped: the page kept a
    /// spinning "Thinking" until Esc and said nothing about the turn. Now the turn ends, the page
    /// says why, and Retry sends the message again.
    /// </summary>
    [Fact]
    public Task ADaemonRestartMidTurnEndsTheTurnWithANoticeAndRetry() => OnUi(async ui =>
    {
        using var f = await StartAsync(ui);
        var id = DemoLocalDaemon.DocsSession;
        using var model = await f.OpenAsync(id);
        await Eventually(() => !f.Store.IsWorking(id), "docs session busy");

        f.Daemon.EmitForTests(id, new LocalEventBody.Message(LocalMessageSource.User, "Rename the config loader"));
        f.Daemon.EmitForTests(id, new LocalEventBody.TurnStarted("tk"));
        f.Daemon.SetStateForTests(id, LocalSessionState.Running);
        f.Daemon.DeltaForTests(id, "tk", "Thinking about it", LocalStreamChannel.Reasoning);
        await Eventually(() => model.IsWorking && model.Rows.Any(s => s.Row is LiveReasoningRow), "turn did not start");
        var connections = f.Daemon.OpenedConnectionCount;

        f.Daemon.RestartMidTurnForTests(id);

        await Eventually(() => f.Daemon.OpenedConnectionCount > connections && f.Store.Connection.IsConnected, "did not reconnect");
        await Eventually(() => !f.Store.IsWorking(id), "the turn still runs after the restart");
        await Eventually(() => model.Rows.Any(s => s.Row is InterruptedRow), "no interrupted notice");
        Assert.DoesNotContain(model.Rows, s => s.Row is LiveStatusRow or LiveReasoningRow or LiveTextRow);
        var notice = (InterruptedRow)model.Rows.Last(s => s.Row is InterruptedRow).Row;
        Assert.Equal("tk", notice.TurnId);
        Assert.Equal("Rename the config loader", notice.RetryText);
        Assert.True(notice.CanRetry);
        Assert.False(model.IsWorking);

        Assert.True(model.Retry(notice));
        await Eventually(() => f.Store.UserMessages(id, "Rename the config loader") == 2, "retry not sent");
        await Eventually(() => !model.Rows.Any(s => s.Row is InterruptedRow), "the notice stayed after Retry");
    });

    /// <summary>A reconnect while the turn really still runs (the daemon kept it) leaves it alone.</summary>
    [Fact]
    public Task AReconnectWhileTheDaemonStillRunsTheTurnKeepsIt() => OnUi(async ui =>
    {
        using var f = await StartAsync(ui);
        var id = DemoLocalDaemon.DocsSession;
        using var model = await f.OpenAsync(id);
        await Eventually(() => !f.Store.IsWorking(id), "docs session busy");
        f.Daemon.EmitForTests(id, new LocalEventBody.Message(LocalMessageSource.User, "Keep going"));
        f.Daemon.EmitForTests(id, new LocalEventBody.TurnStarted("tr"));
        f.Daemon.SetStateForTests(id, LocalSessionState.Running);
        await Eventually(() => model.IsWorking, "turn did not start");
        var connections = f.Daemon.OpenedConnectionCount;

        f.Daemon.DropConnections();

        await Eventually(() => f.Daemon.OpenedConnectionCount > connections && f.Store.Connection.IsConnected, "did not reconnect");
        await Task.Delay(200);
        Assert.True(f.Store.IsWorking(id));
        Assert.Equal("tr", f.Store.TranscriptState(id).RunningTurnId);
        Assert.DoesNotContain(model.Rows, s => s.Row is InterruptedRow);
    });

    [Fact]
    public void TheInterruptedNoticeIsMappedAfterTheRowsWithoutAStatusLine()
    {
        var transcript = new LocalTranscript("s1");
        transcript.Apply(new LocalEvent("s1", 1, 1000, LocalEvent.MainPath, new LocalEventBody.Message(LocalMessageSource.User, "go")));
        transcript.Apply(new LocalEvent("s1", 2, 2000, LocalEvent.MainPath, new LocalEventBody.TurnStarted("t1")));
        var context = new ConversationContext("s1", null, _ => true, false, true, _ => null, _ => null);
        Assert.Contains(ConversationRowMapper.MapTail(transcript, [], context), r => r is LiveStatusRow);

        transcript.EndOrphanedTurn();

        var tail = ConversationRowMapper.MapTail(transcript, [], context);
        var row = Assert.IsType<InterruptedRow>(Assert.Single(tail));
        Assert.Equal("go", row.RetryText);
        Assert.StartsWith(ConversationRowMapper.InterruptedKey, row.Key);
    }

    [Fact]
    public void LiveTextRowsCarryTheStreamAndOnlyHandOutWhatIsNew()
    {
        var transcript = new LocalTranscript("s1");
        transcript.Apply(new LocalStreamDelta("s1", "t1", "Hello "));
        var context = new ConversationContext("s1", null, _ => true, true, true, _ => null, _ => null);
        var slots = new ObservableCollection<RowSlot>();
        RowDiff.Apply(slots, ConversationRowMapper.MapTail(transcript, [], context));
        var first = (LiveTextRow)slots[0].Row;
        Assert.Equal("Hello ", first.Text);

        // The same frame mapped again: the slot does not change (no element update).
        Assert.Equal(0, RowDiff.Apply(slots, ConversationRowMapper.MapTail(transcript, [], context)).Updated);

        transcript.Apply(new LocalStreamDelta("s1", "t1", "world"));
        Assert.Equal(1, RowDiff.Apply(slots, ConversationRowMapper.MapTail(transcript, [], context)).Updated);
        var second = (LiveTextRow)slots[0].Row;
        Assert.Same(first.Stream, second.Stream);
        Assert.Equal("world", second.Appended(first.Length));
        Assert.Equal("", second.Appended(second.Length));
        Assert.Equal("Hello world", second.Text);
        // The earlier row still reads as it was when it was mapped.
        Assert.Equal("Hello ", first.Text);
    }

    [Fact]
    public void LongAnswersAreSplitOncePerText()
    {
        var text = string.Join("\n\n", Enumerable.Range(0, 40).Select(i => $"Paragraph {i} " + new string('w', 400)));
        var first = AssistantChunks.Split(text);
        Assert.True(first.Count > 1);
        Assert.Same(first, AssistantChunks.Split(text));
        Assert.Equal(text, string.Concat(first));
    }

    // MARK: Layout math (TranscriptLayout)

    [Theory]
    [InlineData(1400, 760, 24)]   // wide: the centred column keeps its own padding (the bar is far away)
    [InlineData(760, 760, 40)]    // the column reaches the edge: text keeps clear of the scroll bar
    [InlineData(500, 500, 40)]    // narrower than the column: never wider than the viewport
    public void TheColumnFitsTheViewportAndKeepsClearOfTheScrollBar(double viewport, double width, double right)
    {
        var (w, r) = TranscriptLayout.Column(viewport, 760);
        Assert.Equal(width, w);
        Assert.Equal(right, r);
        Assert.True(w <= viewport);
    }

    [Fact]
    public void AVeryNarrowColumnStillLeavesRoomForText()
    {
        var (w, r) = TranscriptLayout.Column(200, 760);
        Assert.Equal(200, w);
        Assert.True(w - TranscriptLayout.SidePadding - r >= 0);
        Assert.True(r >= 8);
    }

    [Fact]
    public void TheAnchorIsTheFirstRowReachingIntoTheViewport()
    {
        var rows = new[]
        {
            new TranscriptLayout.VisibleRow("a", -300, 200),  // above the viewport
            new TranscriptLayout.VisibleRow("b", -60, 200),   // partly visible: the reader is in it
            new TranscriptLayout.VisibleRow("c", 160, 80),
            new TranscriptLayout.VisibleRow("d", 900, 80),    // below
        };
        var anchor = TranscriptLayout.Pick(rows, 800, 1000);
        Assert.Equal(new TranscriptLayout.Anchor("b", -60, 1000) { Height = 200 }, anchor);
        Assert.Null(TranscriptLayout.Pick([], 800, 1000));
    }

    [Fact]
    public void RestoringPutsTheAnchorBackWhereItWas()
    {
        var anchor = new TranscriptLayout.Anchor("b", -60, 1000);
        // Narrower: rows above grew taller and pushed the anchor down by 240 px.
        Assert.Equal(1240, TranscriptLayout.Restore(anchor, 180, 1000, 5000));
        // Clamped to the content.
        Assert.Equal(1100, TranscriptLayout.Restore(anchor, 180, 1000, 1100));
        // Did not move: nothing to do.
        Assert.Null(TranscriptLayout.Restore(anchor, -60.2, 1000, 5000));
    }

    [Fact]
    public void ScrollingToTheEndTriesAgainUntilItIsAtTheEnd()
    {
        Assert.True(TranscriptLayout.NeedsAnotherPass(4000, 6200));   // the list measured more rows near the end
        Assert.False(TranscriptLayout.NeedsAnotherPass(6200, 6200));
        Assert.False(TranscriptLayout.NeedsAnotherPass(6199.5, 6200));
        Assert.True(TranscriptLayout.SettlePasses > 1);
    }
}
