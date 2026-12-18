using D1V.Core.Json;
using D1V.Core.Protocol;
using D1V.Core.Transcript;
using D1V.Core.Workbench;

namespace D1V.Core.Tests;

/// <summary>
/// The logic taken out of WorkbenchTurnActions.swift and WorkbenchPendingMessages.swift (views in
/// the Swift app, so without Swift tests of their own): which actions show, when they are enabled,
/// and what editing a message sends.
/// </summary>
public class WorkbenchActionsTests
{
    private static LocalSessionInfo Session(string id, string? parent = null, string? sideOf = null) => new()
    {
        Id = id, Title = id, Cwd = "/", ParentId = parent, SideOf = sideOf, State = LocalSessionState.Idle, Model = "m",
    };

    private static readonly Func<string, bool> All = _ => true;
    private static readonly Func<string, bool> None = _ => false;

    private static List<LocalTranscriptItem> Items(bool finished = true)
    {
        var events = new List<LocalEvent> { T.Ev(1, T.Msg("Add Apple Pay")), T.Ev(2, T.Start("t1")), T.Ev(3, T.Text("t1", "Done. **Tests** pass.")) };
        if (finished) events.Add(T.Ev(4, T.Finish("t1")));
        return T.Reduce(events).Items.ToList();
    }

    [Fact]
    public void AnswerBarOffersForkAndSideChatOnlyInAMainSession()
    {
        var main = new TurnActionBarModel(Session("s1"), All, IsConnected: true);
        Assert.True(main.ShowsFork && main.ShowsSideChat && main.ForkEnabled);
        Assert.False(main.Visible);
        Assert.True((main with { Hovered = true }).Visible);
        Assert.True((main with { Speaking = true }).Visible);
        Assert.Equal("Stop reading", (main with { Speaking = true }).ReadAloudTitle);
        Assert.False((main with { Forking = true }).ForkEnabled);
        Assert.False((main with { IsConnected = false }).ForkEnabled);

        Assert.False(new TurnActionBarModel(Session("c", parent: "s1"), All, true).ShowsFork); // a subagent's session
        Assert.False(new TurnActionBarModel(Session("b", sideOf: "s1"), All, true).ShowsSideChat); // a side chat
        Assert.False(new TurnActionBarModel(null, All, true).ShowsFork); // unknown session
        Assert.False(new TurnActionBarModel(Session("s1"), None, true).ShowsFork); // an older daemon

        var items = Items();
        Assert.Equal("Done. **Tests** pass.", TurnActionBarModel.AnswerText(4, items));
    }

    [Fact]
    public void UserMessageActionsWaitForTheAgent()
    {
        var items = Items();
        var message = items[0];
        var model = new UserMessageActionsModel(message, Session("s1"), All, items, IsWorking: false, IsConnected: true);
        Assert.True(model.CanFork && model.CanRewind);
        Assert.Equal(4, model.ForkEndSeq);
        Assert.True(model.ForkEnabled && model.RewindEnabled && model.EditEnabled);
        Assert.Equal(0, model.RewindThroughSeq);

        var running = Items(finished: false);
        var working = new UserMessageActionsModel(running[0], Session("s1"), All, running, IsWorking: true, IsConnected: true);
        Assert.Null(working.ForkEndSeq);
        Assert.False(working.ForkEnabled || working.RewindEnabled);
        Assert.Equal("Fork is unavailable while the agent is working", working.ForkDetail);
        Assert.Equal("Rewind is unavailable while the agent is working", working.RewindDetail);
        Assert.False(new UserMessageActionsModel(message, Session("s1"), None, items, false, true).CanRewind);
    }

    [Fact]
    public void EditingSendsTheTextWithTheMentionsStillNamed()
    {
        var extras = new LocalMessageExtras([new LocalAttachment("/tmp/a.png", "a.png", Kind: LocalAttachmentKind.Image)],
            [LocalMention.File("src/app.ts"), LocalMention.Session("ses_2", "Docs")]);
        var item = new LocalTranscriptItem(7, 0, ["main"], new LocalTranscriptKind.Message(LocalMessageSource.User, "Fix @src/app.ts like @Docs"), extras);
        var plan = MessageEdit.Plan(item, "  Fix @src/app.ts only  ");
        Assert.NotNull(plan);
        Assert.Equal(6, plan.RewindThroughSeq);
        Assert.Equal("Fix @src/app.ts only", plan.Text);
        Assert.Single(plan.Attachments);
        Assert.Equal(["src/app.ts"], plan.Mentions.Select(m => m.Value));
        Assert.Equal("Fix @src/app.ts only", plan.Fallback.Text);

        var bare = item with { Extras = null };
        Assert.Null(MessageEdit.Plan(bare, "   "));
        Assert.NotNull(MessageEdit.Plan(item, "   ")); // the attachment alone is a message
        Assert.True(MessageEdit.CanSave("x", null, busy: false, isWorking: false, isConnected: true));
        Assert.False(MessageEdit.CanSave(" ", null, false, false, true));
        Assert.True(MessageEdit.CanSave(" ", extras, false, false, true));
        Assert.False(MessageEdit.CanSave("x", null, false, isWorking: true, isConnected: true));
    }

    [Fact]
    public void PendingMessageActions()
    {
        var queued = new LocalInboxEntry { Id = "i1", Text = "/review now", Delivery = LocalDelivery.Queue };
        var row = new PendingMessageRowModel(queued, IsWorking: true, IsConnected: true, TypedCommand: "Review: now");
        Assert.Equal("Queued", row.Caption);
        Assert.True(row.ShowsSendNow && row.SendNowEnabled && row.CancelEnabled);
        Assert.Equal("Review: now", row.CopyText);
        Assert.Equal("/review now", row.Tooltip);
        Assert.False((row with { IsWorking = false }).ShowsSendNow);
        Assert.False((row with { Busy = true }).SendNowEnabled);
        var steer = new PendingMessageRowModel(queued with { Delivery = LocalDelivery.Steer }, true, false);
        Assert.Equal("Sending…", steer.Caption);
        Assert.False(steer.ShowsSendNow);
        Assert.False(steer.CancelEnabled);
        Assert.Null(steer.Tooltip);
    }

    [Fact]
    public async Task HoverHidesAfterADelayUnlessThePointerComesBack()
    {
        var gates = new List<TaskCompletionSource>();
        var hover = new TurnHoverState(async (_, token) =>
        {
            var gate = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
            gates.Add(gate);
            using (token.Register(() => gate.TrySetCanceled()))
                await gate.Task;
        });
        hover.Set(4, inside: true);
        Assert.Equal(4, hover.EndSeq);
        hover.Set(4, inside: false);
        Assert.Equal(4, hover.EndSeq); // not at once
        hover.Set(4, inside: true); // back over the answer: the hide is cancelled
        gates[0].TrySetResult();
        await Task.Delay(20);
        Assert.Equal(4, hover.EndSeq);
        hover.Set(4, inside: false);
        gates[1].TrySetResult();
        for (var i = 0; i < 100 && hover.EndSeq is not null; i++) await Task.Delay(5);
        Assert.Null(hover.EndSeq);
    }

    private sealed class FakeSpeech : ISpeechOutput
    {
        public List<(string Text, string? Language)> Spoken { get; } = [];
        public int Stops { get; private set; }
        public void Speak(string text, string? language) => Spoken.Add((text, language));
        public void Stop() => Stops++;
    }

    [Fact]
    public void SpeakerReadsOneAnswerAtATime()
    {
        var output = new FakeSpeech();
        var speaker = new AnswerSpeaker(output);
        var first = new AnswerSpeaker.Key("s1", 4);
        speaker.Toggle(first, "## Done\nTests **pass**.");
        Assert.Equal(first, speaker.Speaking);
        Assert.Equal("Done\nTests pass .", output.Spoken[0].Text.Replace("  ", " "));
        speaker.Toggle(new AnswerSpeaker.Key("s1", 9), "改好了，测试都通过了。");
        Assert.Equal("zh-CN", output.Spoken[1].Language);
        speaker.Toggle(new AnswerSpeaker.Key("s1", 9), "");
        Assert.Null(speaker.Speaking); // the same answer again stops it
        speaker.Toggle(first, "```\ncode only\n```");
        Assert.Null(speaker.Speaking); // nothing to read
        Assert.Equal(2, output.Spoken.Count);
    }
}
