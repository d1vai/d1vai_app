using D1V.Core.Localization;
using D1V.Core.Protocol;
using D1V.Core.Transcript;
using D1V.Core.Workbench;
using static D1V.Core.Tests.T;

namespace D1V.Core.Tests;

/// <summary>
/// Desktop QA, second pass: a turn that stopped mid-answer lost the text that had streamed; an
/// offline model server ended a turn with the HTTP client's English and Windows' own message in the
/// system language; task notes said "exit code -1073741510".
/// </summary>
public sealed class ConversationFailureTests
{
    private static LocalTranscript Streaming(string text = "The first half of the answer")
    {
        var transcript = Reduce([Ev(1, Msg("Explain the parser")), Ev(2, Start("t1"))]);
        transcript.Apply(new LocalStreamDelta(Sid, "t1", text));
        return transcript;
    }

    private static LocalTranscriptKind.PartialAnswer Partial(LocalTranscript transcript) =>
        Assert.Single(transcript.Items.Select(i => i.Kind).OfType<LocalTranscriptKind.PartialAnswer>());

    [Theory]
    [InlineData(LocalTurnOutcome.Interrupted)]
    [InlineData(LocalTurnOutcome.Failed)]
    public void ATurnThatStopsMidAnswerKeepsWhatStreamedAboveItsEnd(LocalTurnOutcome outcome)
    {
        var transcript = Streaming();
        transcript.Apply(Ev(3, Finish("t1", outcome: outcome)));

        var partial = Partial(transcript);
        Assert.Equal("The first half of the answer", partial.Text);
        Assert.Equal(outcome, partial.Outcome);
        Assert.Equal("t1", partial.TurnId);
        Assert.Empty(transcript.Live);
        // Right before the turn's end, at the seq of the event that ended it.
        var index = transcript.Items.ToList().FindIndex(i => i.Kind is LocalTranscriptKind.PartialAnswer);
        Assert.Equal(3, transcript.Items[index].Seq);
        Assert.IsType<LocalTranscriptKind.TurnFinished>(transcript.Items[index + 1].Kind);
    }

    [Fact]
    public void AnErrorKeepsTheStreamedTextAboveTheErrorRow()
    {
        var transcript = Streaming();
        transcript.Apply(Ev(3, new LocalEventBody.Error("connection failed: tcp connect error (os error 10061)")));
        transcript.Apply(Ev(4, Finish("t1", outcome: LocalTurnOutcome.Failed)));

        var kinds = transcript.Items.Select(i => i.Kind).ToList();
        var partial = kinds.FindIndex(k => k is LocalTranscriptKind.PartialAnswer);
        var error = kinds.FindIndex(k => k is LocalTranscriptKind.Error);
        Assert.True(partial >= 0 && partial < error);
        Assert.Equal(LocalTurnOutcome.Failed, Partial(transcript).Outcome);
    }

    [Fact]
    public void ACompletedTurnHasNoPartialAnswer()
    {
        var transcript = Streaming();
        transcript.Apply(Ev(3, Text("t1", "The first half of the answer, and the rest.")));
        transcript.Apply(Ev(4, Finish("t1")));
        Assert.DoesNotContain(transcript.Items, i => i.Kind is LocalTranscriptKind.PartialAnswer);
    }

    [Fact]
    public void NothingIsKeptWhenNothingStreamedOrOnlyASubagentStreamed()
    {
        var quiet = Reduce([Ev(1, Msg("go")), Ev(2, Start("t1")), Ev(3, Finish("t1", outcome: LocalTurnOutcome.Failed))]);
        Assert.DoesNotContain(quiet.Items, i => i.Kind is LocalTranscriptKind.PartialAnswer);

        var sub = Reduce([Ev(1, Msg("go")), Ev(2, Start("t1"))]);
        D1V.Core.Json.ValueList<string> path = ["main", "explore#1"];
        sub.Apply(new LocalStreamDelta(Sid, "t1", path, LocalStreamChannel.Text, "subagent text"));
        sub.Apply(Ev(3, Finish("t1", outcome: LocalTurnOutcome.Interrupted)));
        Assert.DoesNotContain(sub.Items, i => i.Kind is LocalTranscriptKind.PartialAnswer);
    }

    [Fact]
    public void ATurnOrphanedByADaemonRestartKeepsItsTextBeforeTheNotice()
    {
        var transcript = Streaming("Half an answer");
        Assert.True(transcript.EndOrphanedTurn());
        var partial = Partial(transcript);
        Assert.Equal("Half an answer", partial.Text);
        Assert.Equal(LocalTurnOutcome.Interrupted, partial.Outcome);
        Assert.NotNull(transcript.InterruptedTurn);
        Assert.Empty(transcript.Live);
    }

    [Fact]
    public void ARewindBeforeThePartialAnswerTakesItAway()
    {
        var transcript = Streaming();
        transcript.Apply(Ev(3, Finish("t1", outcome: LocalTurnOutcome.Interrupted)));
        transcript.Apply(Ev(4, Rewound(1)));
        Assert.DoesNotContain(transcript.Items, i => i.Kind is LocalTranscriptKind.PartialAnswer);
        Assert.Single(transcript.Items);
    }

    [Fact]
    public void TheExportSaysTheAnswerWasInterrupted()
    {
        using var _ = L.Use("en");
        var transcript = Streaming("Half an answer");
        transcript.Apply(Ev(3, Finish("t1", outcome: LocalTurnOutcome.Interrupted)));
        var markdown = D1V.Core.Composer.ComposerTranscriptExport.Markdown("Parser", transcript.Items);
        Assert.Contains("## Agent (Interrupted)\n\nHalf an answer", markdown.Replace("\r\n", "\n"));
    }

    // MARK: Errors

    [Theory]
    // The HTTP client's English, then Windows' message in the system's language and the Winsock code.
    [InlineData("connection failed: error sending request for url (http://127.0.0.1:18080/v1/chat/completions): client error (Connect): tcp connect error: 由于目标计算机积极拒绝，无法连接。 (os error 10061)", LocalErrorCategory.ConnectionRefused)]
    [InlineData("connection failed: tcp connect error: Connection refused (os error 111)", LocalErrorCategory.ConnectionRefused)]
    [InlineData("connection failed: tcp connect error: 由于连接方在一段时间后没有正确答复或连接的主机没有反应，连接尝试失败。 (os error 10060)", LocalErrorCategory.Timeout)]
    [InlineData("connection failed: operation timed out", LocalErrorCategory.Timeout)]
    [InlineData("connection failed: dns error: 不知道这样的主机。 (os error 11001)", LocalErrorCategory.HostUnreachable)]
    [InlineData("connection failed: tcp connect error: 无法连接到网络。 (os error 10051)", LocalErrorCategory.HostUnreachable)]
    [InlineData("connection failed: error sending request: dns error: failed to lookup address information", LocalErrorCategory.HostUnreachable)]
    [InlineData("provider returned 500: {\"error\":\"fake failure\"}", LocalErrorCategory.Other)]
    [InlineData("rate limited", LocalErrorCategory.Other)]
    [InlineData("", LocalErrorCategory.Other)]
    public void ErrorsAreSortedIntoConnectionCategories(string raw, LocalErrorCategory expected) =>
        Assert.Equal(expected, LocalErrorText.Classify(raw));

    [Fact]
    public void AConnectionFailureReadsAsOneLocalizedLineWithTheRawTextAsDetail()
    {
        const string raw = "connection failed: tcp connect error: 由于目标计算机积极拒绝，无法连接。 (os error 10061)";
        using (L.Use("en"))
        {
            var (text, detail) = LocalErrorText.Describe(raw);
            Assert.StartsWith("Could not connect to the model server", text);
            Assert.DoesNotContain("os error", text);
            Assert.Equal(raw, detail);
        }
        using (L.Use("zh-Hans"))
        {
            var (text, _) = LocalErrorText.Describe(raw);
            Assert.StartsWith("无法连接模型服务器", text);
            Assert.Equal("模型服务器未能及时响应。", LocalErrorText.Summary(LocalErrorCategory.Timeout));
            Assert.StartsWith("无法访问模型服务器", LocalErrorText.Summary(LocalErrorCategory.HostUnreachable));
        }
    }

    [Fact]
    public void OtherErrorsAreShownAsTheDaemonWroteThem()
    {
        var (text, detail) = LocalErrorText.Describe("provider returned 401: invalid api key");
        Assert.Equal("provider returned 401: invalid api key", text);
        Assert.Null(detail);
    }

    // MARK: Task notes

    [Fact]
    public void ExitCodesInTaskNotesBecomeReadable()
    {
        using var _ = L.Use("en");
        const string note = "Background task \"npm run dev\" (t_3) stopped with exit code -1073741510 after 2m 03s.";
        Assert.Equal("Background task \"npm run dev\" (t_3) stopped with exit code 0xC000013A (Stopped by Ctrl+C or closed) after 2m 03s.",
            TaskBoardModel.ReadableNote(note));
        // The same status written unsigned, an unnamed status, and ordinary codes.
        Assert.Contains("exit code 0xC000013A (Stopped by Ctrl+C or closed)", TaskBoardModel.ReadableNote("failed with exit code 3221225786."));
        Assert.Contains("exit code 0xC0000123.", TaskBoardModel.ReadableNote("failed with exit code -1073741533."));
        Assert.Equal("succeeded with exit code 0.", TaskBoardModel.ReadableNote("succeeded with exit code 0."));
        Assert.Equal("failed with exit code 1 after 3s.", TaskBoardModel.ReadableNote("failed with exit code 1 after 3s."));
        Assert.Equal("no code here", TaskBoardModel.ReadableNote("no code here"));
        using (L.Use("zh-Hans"))
            Assert.Contains("0xC0000005 (崩溃（访问冲突）)", TaskBoardModel.ReadableNote("failed with exit code -1073741819."));
    }

    [Fact]
    public void TheTaskTimelineShowsReadableExitCodes()
    {
        using var _ = L.Use("en");
        var task = new LocalTaskInfo
        {
            Id = "t_3", Kind = LocalTaskKind.Shell, Title = "npm run dev", State = LocalTaskState.Stopped, ExitCode = -1073741510,
            CreatedAt = 1000, StartedAt = 2000, EndedAt = 5000,
            Origin = new LocalOrigin(Sid),
        };
        var note = new LocalTranscriptItem(9, 5000, LocalEvent.MainPath,
            new LocalTranscriptKind.TaskNote("t_3", "Background task \"npm run dev\" (t_3) stopped with exit code -1073741510 after 3s."));
        var entries = TaskTimeline.Entries(task, new Dictionary<string, LocalSessionInfo>(), [note]);
        Assert.DoesNotContain(entries, e => e.Text.Contains("-1073741510", StringComparison.Ordinal));
        Assert.Contains(entries, e => e.Kind == TaskTimelineEntryKind.Note && e.Text.Contains("0xC000013A (Stopped by Ctrl+C or closed)", StringComparison.Ordinal));
        Assert.Contains(entries, e => e.Kind == TaskTimelineEntryKind.Ended && e.Text.Contains("0xC000013A (Stopped by Ctrl+C or closed)", StringComparison.Ordinal));
    }
}
