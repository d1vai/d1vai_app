using D1V.Core.Composer;
using D1V.Core.Demo;
using D1V.Core.Protocol;
using D1V.Workbench.Common;
using D1V.Workbench.Conversation;
using D1V.Workbench.NewSession;

namespace D1V.Workbench.Tests;

/// <summary>The plan card's rows and actions, and a New Session that starts by planning.</summary>
public sealed class ProposedPlanWorkbenchTests
{
    [Fact]
    public Task TheOpenPlanHasActionsAndStartWorkingSendsOnce() => ConversationFixture.OnUi(async ui =>
    {
        using var f = await ConversationFixture.StartAsync(ui);
        using var model = await f.OpenAsync("ses_docs");
        f.Daemon.ShowPlan("ses_docs");
        await ConversationFixture.Eventually(() => model.RowList().OfType<ProposedPlanRow>().Any(r => r.Actions is not null), "no open plan");
        var row = model.Single<ProposedPlanRow>();
        Assert.StartsWith("## Let customers save a card", row.Proposed.Plan);
        Assert.DoesNotContain("proposed_plan", row.FullText);
        Assert.True(row.Actions!.Enabled);
        Assert.DoesNotContain("proposed_plan", model.AnswerText(row.AnswerEndSeq!.Value));

        model.ChangePlan();
        Assert.Empty(f.Daemon.ReceivedParams<LocalSessionsSendParams>(LocalMethod.SessionsSend));

        await Task.WhenAll(model.StartPlanAsync(), model.StartPlanAsync());
        Assert.Single(f.Daemon.ReceivedParams<LocalSessionsSendParams>(LocalMethod.SessionsSend));
        await ConversationFixture.Eventually(() => model.Single<ProposedPlanRow>().Actions is null, "actions stayed");
    });

    [Fact]
    public Task ANewSessionStartsByPlanning() => SideFixture.OnUi(async ui =>
    {
        using var f = await SideFixture.StartAsync(ui);
        var model = new NewSessionModel(f.Store, f.Settings, DemoFiles.Create(), true, true);
        var composer = new ComposerCenter().DraftState(f.Store, model);
        model.AttachComposer(composer);
        model.Request(DemoFiles.Shop);
        await model.PrepareAsync();
        string? started = null;
        Task? sending = null;
        model.SubmitRequested += () => sending = Send();
        async Task Send() => started = (await model.SendAsync()).SessionId;

        composer.SetPlainText("/plan Let customers save a card");
        composer.Submit();
        Assert.NotNull(sending);
        await sending!;
        Assert.NotNull(started);
        Assert.True(f.Store.Session(started!)!.Plan);
        var sent = f.Daemon.ReceivedParams<LocalSessionsSendParams>(LocalMethod.SessionsSend)[^1];
        Assert.Equal((started, "Let customers save a card"), (sent.SessionId, sent.Text.Trim()));
        Assert.False(model.ComposerPlan);
    });
}
