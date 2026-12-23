using D1V.Core.Demo;
using D1V.Core.Protocol;
using D1V.Core.Transcript;
using D1V.Workbench.Conversation;
using static D1V.Workbench.Tests.ConversationFixture;

namespace D1V.Workbench.Tests;

/// <summary>Row mapping, the live flag of step groups and the hover-action matrix, against the demo daemon.</summary>
public sealed class ConversationRowTests
{
    [Fact]
    public Task CheckoutMapsEveryKindOfRow() => OnUi(async ui =>
    {
        using var f = await StartAsync(ui);
        using var model = await f.OpenAsync(DemoLocalDaemon.CheckoutSession);
        var rows = model.RowList();

        var user = Assert.IsType<UserMessageRow>(rows[0]);
        Assert.StartsWith("Add Apple Pay", user.ShownText);
        Assert.False(user.IsRemote);
        Assert.Contains(rows, r => r is StepGroupRow);
        var plan = Assert.Single(rows.OfType<PlanRow>());
        Assert.Equal(4, plan.List.Items.Count);
        Assert.Contains(rows, r => r is BackgroundResultRow b && b.Result.TaskId == "task_stripe_check");
        Assert.Contains(rows, r => r is StepGroupRow g && g.Items.Any(i => i.Kind is D1V.Core.Transcript.LocalTranscriptKind.TaskNote { TaskId: "task_build" }));
        var approval = Assert.Single(rows.OfType<ApprovalRow>());
        Assert.True(approval.Entry.IsPending);

        // The subagent's rows are indented, and its answer carries its tag.
        var sub = Assert.Single(rows.OfType<AssistantRow>(), r => r.IsIndented);
        Assert.Equal("explore#2", sub.AgentTag);
        Assert.All(rows.OfType<AssistantRow>().Where(r => !r.IsIndented), r => Assert.Null(r.AgentTag));

        // Keys are unique and stable across a refresh: the list never replaces a slot needlessly.
        Assert.Equal(rows.Count, rows.Select(r => r.Key).Distinct().Count());
        var before = model.Rows.ToList();
        model.Refresh();
        Assert.Equal(before, model.Rows.ToList());
    });

    [Fact]
    public Task DocsHasCompactionWrapUpAndLatestTurnActions() => OnUi(async ui =>
    {
        using var f = await StartAsync(ui);
        using var model = await f.OpenAsync(DemoLocalDaemon.DocsSession);
        var rows = model.RowList();
        var compaction = Assert.Single(rows.OfType<MarkerRow>(), r => r.MarkerKind == ConversationMarkerKind.Compaction);
        Assert.Contains("Starlight", compaction.Detail);
        var end = Assert.Single(rows.OfType<TurnEndRow>());
        Assert.True(end.IsLatest); // its wrap-up offers its buttons
        Assert.NotNull(end.WrapUp);
        Assert.Null(end.OutcomeMarker);
        Assert.NotNull(end.Actions);
        Assert.True(end.Actions!.ShowsFork && end.Actions.ForkEnabled && end.Actions.ShowsSideChat);
        Assert.Contains("tokens", end.Detail);
        // Rows of the finished turn point at its end, so hovering any of them shows its actions.
        Assert.Contains(rows, r => r is AssistantRow && r.AnswerEndSeq == end.Item.Seq);
        Assert.All(rows.OfType<UserMessageRow>(), r => Assert.Null(r.AnswerEndSeq));
        Assert.Equal("Fixed six broken links in the install and deploy guides. The preview server is still running on port 4321.",
            model.AnswerText(end.Item.Seq));
        Assert.DoesNotContain(rows, r => r is LiveStatusRow);
    });

    [Fact]
    public Task TrailingGroupOfARunningTurnIsLiveAndHidesTheStatusLine() => OnUi(async ui =>
    {
        using var f = await StartAsync(ui);
        using var model = await f.OpenAsync(DemoLocalDaemon.ReleaseSession);
        await Eventually(() => model.State.RunningTurnId is not null, "release is not running");
        await Eventually(() =>
        {
            model.Refresh();
            return model.RowList().OfType<StepGroupRow>().Count() >= 2;
        }, "running transcript did not load both step groups");
        var groups = model.RowList().OfType<StepGroupRow>().ToList();
        Assert.True(groups.Count >= 2);
        Assert.True(groups[^1].IsLive);
        Assert.True(groups[^1].Group.IsRunning);
        Assert.All(groups.Take(groups.Count - 1), g => Assert.False(g.IsLive));
        Assert.True(model.State.Transcript.EndsWithLiveStepGroup);
        Assert.DoesNotContain(model.RowList(), r => r is LiveStatusRow);
    });

    [Fact]
    public Task FinishedSessionHasNoLiveGroup() => OnUi(async ui =>
    {
        using var f = await StartAsync(ui);
        using var model = await f.OpenAsync(DemoLocalDaemon.DocsSession);
        Assert.All(model.RowList().OfType<StepGroupRow>(), g => Assert.False(g.IsLive));
    });

    [Fact]
    public Task HoverActionMatrix() => OnUi(async ui =>
    {
        using var f = await StartAsync(ui);
        using var docs = await f.OpenAsync(DemoLocalDaemon.DocsSession);
        var transcript = docs.State.Transcript;
        var idle = docs.Context();

        UserMessageRow UserRow(ConversationContext context) =>
            ConversationRowMapper.MapItems(transcript, context).OfType<UserMessageRow>().Last();
        TurnEndRow End(ConversationContext context) => ConversationRowMapper.MapItems(transcript, context).OfType<TurnEndRow>().Single();

        // Idle, connected, a main session of a current daemon: everything shown and enabled.
        var a = UserRow(idle).Actions;
        Assert.True(a is { ShowsFork: true, ForkEnabled: true, ShowsRewind: true, RewindEnabled: true, ShowsEdit: true, EditEnabled: true });
        Assert.NotNull(a.ForkEndSeq);

        // Running: shown, but fork (its turn has no end yet stays enabled here), rewind and edit wait, with a reason.
        var running = idle with { IsWorking = true };
        a = UserRow(running).Actions;
        Assert.True(a.ShowsRewind && !a.RewindEnabled && !a.EditEnabled);
        Assert.Contains("while the agent is working", a.RewindDetail);
        Assert.Contains("while the agent is working", a.EditDetail);

        // Something in flight: nothing starts twice.
        a = UserRow(idle with { Busy = true }).Actions;
        Assert.False(a.ForkEnabled || a.RewindEnabled || a.EditEnabled);
        Assert.False(End(idle with { Busy = true }).Actions!.ForkEnabled);

        // Disconnected.
        a = UserRow(idle with { IsConnected = false }).Actions;
        Assert.False(a.ForkEnabled || a.RewindEnabled);

        // An old daemon without sessions.rewind / sessions.fork / sessions.side: those actions are hidden.
        var old = idle with { Supports = m => m is not (LocalMethod.SessionsRewind or LocalMethod.SessionsFork or LocalMethod.SessionsSide) };
        a = UserRow(old).Actions;
        Assert.False(a.ShowsFork || a.ShowsRewind || a.ShowsEdit);
        var oldEnd = End(old).Actions!;
        Assert.False(oldEnd.ShowsFork || oldEnd.ShowsSideChat);
        Assert.True(End(old with { SpeechAvailable = true }).Actions!.ShowsReadAloud); // reading aloud needs no daemon

        // A subagent's session (has a parent) and a side chat: no fork, rewind, edit or side chat.
        var child = idle with { Session = f.Store.Session(DemoLocalDaemon.ExploreSession) };
        Assert.Equal(UserMessageActions.None, UserRow(child).Actions);
        Assert.False(End(child).Actions!.ShowsFork || End(child).Actions!.ShowsSideChat);
        var side = idle with { Session = idle.Session! with { SideOf = DemoLocalDaemon.CheckoutSession } };
        Assert.Equal(UserMessageActions.None, UserRow(side).Actions);
    });

    [Fact]
    public Task RunningTurnUserMessageCannotForkYet() => OnUi(async ui =>
    {
        using var f = await StartAsync(ui);
        using var model = await f.OpenAsync(DemoLocalDaemon.ReleaseSession);
        await Eventually(() => model.State.RunningTurnId is not null);
        model.Refresh();
        var last = model.RowList().OfType<UserMessageRow>().Last();
        Assert.Null(last.Actions.ForkEndSeq);
        Assert.False(last.Actions.ForkEnabled);
        Assert.Contains("Fork is unavailable", last.Actions.ForkDetail);
        Assert.False(last.Actions.RewindEnabled);
    });

    [Fact]
    public Task SubagentTurnEndHasNoActionBar() => OnUi(async ui =>
    {
        using var f = await StartAsync(ui);
        using var model = await f.OpenAsync(DemoLocalDaemon.CheckoutSession);
        Assert.All(model.RowList().OfType<TurnEndRow>().Where(r => r.IsIndented), r => Assert.Null(r.Actions));
    });

    [Fact]
    public Task ReadAloudTogglesTheAnswerAndMarksTheRow() => OnUi(async ui =>
    {
        using var f = await StartAsync(ui);
        var speech = new AnswerSpeakerProbe();
        using var model = await f.OpenAsync(DemoLocalDaemon.DocsSession, speech);
        var end = model.Single<TurnEndRow>();
        model.ToggleReadAloud(end.Item.Seq);
        Assert.Single(speech.Spoken);
        Assert.StartsWith("Fixed six broken links", speech.Spoken[0].Text);
        Assert.True(model.Single<TurnEndRow>().Actions!.IsSpeaking);
        model.ToggleReadAloud(end.Item.Seq);
        Assert.False(model.Single<TurnEndRow>().Actions!.IsSpeaking);
    });

    [Fact]
    public void LiveReasoningPreviewKeepsTheLastThreeLines()
    {
        Assert.Equal("b\nc\nd", ConversationRowMapper.LastLines("a\n\nb\nc\r\nd\n", 3));
        Assert.Equal("only", ConversationRowMapper.LastLines("only", 3));
    }
}
