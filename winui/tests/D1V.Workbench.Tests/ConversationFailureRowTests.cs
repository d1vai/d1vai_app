using D1V.Core.Demo;
using D1V.Core.Json;
using D1V.Core.Localization;
using D1V.Core.Protocol;
using D1V.Core.Transcript;
using D1V.Workbench.Conversation;
using static D1V.Workbench.Tests.ConversationFixture;

namespace D1V.Workbench.Tests;

/// <summary>
/// Desktop QA, second pass: partial answers of turns that stopped, concise connection errors with
/// the raw text behind "Details", Retry on a failed turn, readable exit codes in task notes, and
/// a resize that keeps the paragraph being read in place.
/// </summary>
public sealed class ConversationFailureRowTests
{
    private const string Sid = "s1";
    private static LocalEvent Ev(long seq, LocalEventBody body) => new(Sid, seq, seq * 1000, LocalEvent.MainPath, body);
    private static LocalEventBody Msg(string text) => new LocalEventBody.Message(LocalMessageSource.User, text, LocalMessageExtras.None);
    private static LocalEventBody Finish(string turn, LocalTurnOutcome outcome) => new LocalEventBody.TurnFinished(turn, outcome, null, new LocalUsage());

    private static ConversationContext Context(bool working = false) =>
        new(Sid, null, _ => true, IsWorking: working, IsConnected: true, _ => null, _ => null);

    private static LocalTranscript Failed(string streamed = "Half of it", string? error = "connection failed: tcp connect error: 由于目标计算机积极拒绝，无法连接。 (os error 10061)")
    {
        var transcript = new LocalTranscript(Sid);
        transcript.Apply([Ev(1, Msg("Explain the parser")), Ev(2, new LocalEventBody.TurnStarted("t1"))]);
        if (streamed.Length > 0) transcript.Apply(new LocalStreamDelta(Sid, "t1", streamed));
        // Events apply in seq order with no gaps.
        var seq = 3L;
        if (error is not null) transcript.Apply(Ev(seq++, new LocalEventBody.Error(error)));
        transcript.Apply(Ev(seq, Finish("t1", LocalTurnOutcome.Failed)));
        return transcript;
    }

    [Fact]
    public void APartialAnswerIsAnAnswerRowMarkedPartialWithItsOwnKey()
    {
        var rows = ConversationRowMapper.MapItems(Failed(), Context());
        var answer = Assert.Single(rows.OfType<AssistantRow>());
        Assert.True(answer.IsPartial);
        Assert.True(answer.ShowsPartialNote);
        Assert.Equal("Half of it", answer.FullText);
        Assert.Equal(ConversationRowMapper.PartialKey + "3", answer.Key);
        // Keys stay unique: the error row has the same seq.
        Assert.Equal(rows.Count, rows.Select(r => r.Key).Distinct().Count());
        var order = rows.Select(r => r.GetType()).ToList();
        Assert.True(order.IndexOf(typeof(AssistantRow)) < order.IndexOf(typeof(MarkerRow)));
    }

    [Fact]
    public void ALongPartialAnswerShowsItsNoteOnlyUnderItsLastPart()
    {
        var text = string.Join("\n\n", Enumerable.Range(0, 40).Select(i => $"Paragraph {i} " + new string('w', 400)));
        var rows = ConversationRowMapper.MapItems(Failed(text, error: null), Context()).OfType<AssistantRow>().ToList();
        Assert.True(rows.Count > 1);
        Assert.All(rows, r => Assert.True(r.IsPartial));
        Assert.Equal([rows[^1]], rows.Where(r => r.ShowsPartialNote));
        Assert.All(rows, r => Assert.Equal(text, r.FullText));
    }

    [Fact]
    public void AConnectionErrorIsOneLocalizedLineWithTheRawTextAsDetail()
    {
        using var _ = L.Use("en");
        var marker = Assert.Single(ConversationRowMapper.MapItems(Failed(), Context()).OfType<MarkerRow>(), m => m.MarkerKind == ConversationMarkerKind.Error);
        Assert.StartsWith("Could not connect to the model server", marker.Text);
        Assert.DoesNotContain("目标计算机", marker.Text);
        Assert.Contains("os error 10061", marker.Detail);
    }

    [Fact]
    public void TheLatestFailedTurnOffersRetryWithTheMessageThatStartedIt()
    {
        var end = Assert.Single(ConversationRowMapper.MapItems(Failed(), Context()).OfType<TurnEndRow>());
        Assert.True(end.CanRetry);
        Assert.Equal("Explain the parser", end.RetryText);
        Assert.NotNull(end.OutcomeMarker);
    }

    [Fact]
    public void OnlyTheLatestFailedTurnOffersRetryAndNotWhileATurnRuns()
    {
        var transcript = Failed();
        transcript.Apply([Ev(5, Msg("Try something else")), Ev(6, new LocalEventBody.TurnStarted("t2"))]);
        var running = ConversationRowMapper.MapItems(transcript, Context(working: true)).OfType<TurnEndRow>().Single();
        Assert.False(running.CanRetry);

        transcript.Apply([Ev(7, new LocalEventBody.AssistantText("t2", "Done.")), Ev(8, Finish("t2", LocalTurnOutcome.Completed))]);
        var ends = ConversationRowMapper.MapItems(transcript, Context()).OfType<TurnEndRow>().ToList();
        Assert.Equal(2, ends.Count);
        Assert.All(ends, e => Assert.False(e.CanRetry));
    }

    [Fact]
    public void TaskNoteRowsShowReadableExitCodes()
    {
        using var _ = L.Use("en");
        var transcript = new LocalTranscript(Sid);
        transcript.Apply(Ev(1, new LocalEventBody.TaskNote("t_1", "Background task \"dev\" (t_1) stopped with exit code -1073741510.")));
        // A task note folds into a step group; its readable exit code is in the parsed status.
        var group = Assert.Single(ConversationRowMapper.MapItems(transcript, Context()).OfType<StepGroupRow>());
        var note = Assert.IsType<LocalTranscriptKind.TaskNote>(Assert.Single(group.Items).Kind);
        Assert.Equal("stopped with exit code 0xC000013A (Stopped by Ctrl+C or closed)",
            LocalTaskNote.Parse(D1V.Core.Workbench.TaskBoardModel.ReadableNote(note.Text)).Status);
    }

    /// <summary>Retry on a failed turn sends its message again (through the demo daemon).</summary>
    [Fact]
    public Task RetryOnAFailedTurnSendsItsMessageAgain() => OnUi(async ui =>
    {
        using var f = await StartAsync(ui);
        var id = DemoLocalDaemon.DocsSession;
        using var model = await f.OpenAsync(id);
        await Eventually(() => !f.Store.IsWorking(id), "docs session busy");

        f.Daemon.EmitForTests(id, new LocalEventBody.Message(LocalMessageSource.User, "Summarize the docs", LocalMessageExtras.None));
        f.Daemon.EmitForTests(id, new LocalEventBody.TurnStarted("tf"));
        f.Daemon.EmitForTests(id, new LocalEventBody.Error("connection failed: operation timed out"));
        f.Daemon.EmitForTests(id, new LocalEventBody.TurnFinished("tf", LocalTurnOutcome.Failed, null, new LocalUsage()));
        await Eventually(() => model.Rows.Any(s => s.Row is TurnEndRow { CanRetry: true }), "no Retry on the failed turn");
        var end = (TurnEndRow)model.Rows.Last(s => s.Row is TurnEndRow).Row;
        Assert.Equal("Summarize the docs", end.RetryText);

        Assert.True(model.Retry(end));
        await Eventually(() => f.Store.UserMessages(id, "Summarize the docs") == 2, "retry not sent");
    });

    /// <summary>The daemon killed mid-answer: the text that had streamed stays, as a partial answer above the notice.</summary>
    [Fact]
    public Task ADaemonRestartMidAnswerKeepsTheStreamedTextAsAPartialAnswer() => OnUi(async ui =>
    {
        using var f = await StartAsync(ui);
        var id = DemoLocalDaemon.DocsSession;
        using var model = await f.OpenAsync(id);
        await Eventually(() => !f.Store.IsWorking(id), "docs session busy");

        f.Daemon.EmitForTests(id, new LocalEventBody.Message(LocalMessageSource.User, "Explain the loader", LocalMessageExtras.None));
        f.Daemon.EmitForTests(id, new LocalEventBody.TurnStarted("tk"));
        f.Daemon.SetStateForTests(id, LocalSessionState.Running);
        f.Daemon.DeltaForTests(id, "tk", "The loader reads the config first");
        await Eventually(() => model.Rows.Any(s => s.Row is LiveTextRow), "no live text");
        var connections = f.Daemon.OpenedConnectionCount;

        f.Daemon.RestartMidTurnForTests(id);

        await Eventually(() => f.Daemon.OpenedConnectionCount > connections && f.Store.Connection.IsConnected, "did not reconnect");
        await Eventually(() => model.Rows.Any(s => s.Row is InterruptedRow), "no interrupted notice");
        var partial = Assert.Single(model.RowList().OfType<AssistantRow>(), r => r.IsPartial);
        Assert.Equal("The loader reads the config first", partial.FullText);
        Assert.True(partial.ShowsPartialNote);
        Assert.DoesNotContain(model.Rows, s => s.Row is LiveTextRow);
        var rows = model.RowList();
        Assert.True(rows.IndexOf(partial) < rows.FindIndex(r => r is InterruptedRow));
    });

    // MARK: Resize anchoring

    [Fact]
    public void ResizeKeepsTheInnerBlockBeingReadInPlace()
    {
        // A long answer's row starts 900 px above the viewport; the paragraph at the top edge is 20 px above it.
        var anchor = new TranscriptLayout.Anchor("e5", -900, 1000) { Height = 2400, Inner = new TranscriptLayout.InnerAnchor("0/1/0/31", -20) };
        // Narrower: the row's top barely moved (+10) but the paragraphs above the one being read grew by 180 px.
        Assert.Equal(1000 + 180, TranscriptLayout.Restore(anchor, -890, 2700, 160, 1000, 10_000));
        // The paragraph is where it was: nothing to do.
        Assert.Null(TranscriptLayout.Restore(anchor, -890, 2700, -20.2, 1000, 10_000));
    }

    [Fact]
    public void WithoutTheInnerBlockTheSameShareOfTheRowStaysAtTheTop()
    {
        // 900 of 2400 px were above the top edge (37.5 %); the row is now 3200 px tall and starts at -880.
        var anchor = new TranscriptLayout.Anchor("e5", -900, 1000) { Height = 2400 };
        Assert.Equal(1000 - 880 + 0.375 * 3200, TranscriptLayout.Restore(anchor, -880, 3200, null, 1000, 10_000));
        // A row whose top was in view keeps its top where it was (the old rule).
        var visible = new TranscriptLayout.Anchor("e6", 40, 1000) { Height = 300 };
        Assert.Equal(1000 + 60, TranscriptLayout.Restore(visible, 100, 340, null, 1000, 10_000));
    }

    [Fact]
    public void TheInnerBlockIsTheOneTheTopEdgeCrossesElseTheFirstBelowIt()
    {
        var crossing = TranscriptLayout.PickBlock(
            [new("0", -500, 300), new("1", -200, 260), new("2", 60, 300), new("3", 900, 100)], 800);
        Assert.Equal("1", crossing?.Path);
        var below = TranscriptLayout.PickBlock([new("0", -500, 300), new("1", 30, 0), new("2", 60, 300)], 800);
        Assert.Equal("2", below?.Path);
        Assert.Null(TranscriptLayout.PickBlock([new("0", -500, 300)], 800));
    }
}
