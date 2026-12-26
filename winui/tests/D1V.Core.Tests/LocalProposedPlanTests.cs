using D1V.Core.Composer;
using D1V.Core.Demo;
using D1V.Core.Json;
using D1V.Core.Localization;
using D1V.Core.Protocol;
using D1V.Core.Store;
using D1V.Core.Transcript;
using Xunit;

namespace D1V.Core.Tests;

/// <summary>LocalProposedPlanTests.swift, and the <c>/plan</c> tests of ComposerViewDrivingTests.swift at the state level.</summary>
public sealed class LocalProposedPlanTests
{
    [Fact]
    public void TheTagsMustStandOnLinesOfTheirOwn()
    {
        const string text = "Looked around.\n\n<proposed_plan>\n# Do it\n\n1. One\n</proposed_plan>\nBye";
        var plan = LocalProposedPlan.Parse(text);
        Assert.Equal("Looked around.", plan?.Before);
        Assert.Equal("# Do it\n\n1. One", plan?.Plan);
        Assert.Equal("Bye", plan?.After);
        Assert.Equal("Looked around.\n\n# Do it\n\n1. One\nBye", LocalProposedPlan.Plain(text));
        Assert.Null(LocalProposedPlan.Parse("Use `<proposed_plan>` and `</proposed_plan>`."));
        Assert.Null(LocalProposedPlan.Parse("<proposed_plan>\nstill writing"));
        Assert.Null(LocalProposedPlan.Parse("<proposed_plan>\n\n</proposed_plan>"));
        Assert.Equal("still writing", LocalProposedPlan.Plain("<proposed_plan>\nstill writing"));
    }

    [Theory]
    [InlineData(1)]
    [InlineData(3)]
    [InlineData(1000)]
    public void StreamedTextLosesTheTagLinesAsItArrives(int size)
    {
        const string text = "Looked <around>.\n  <proposed_plan> \n# Do it\n<p>\n</proposed_plan>\n<proposed_plans>\nBye";
        var filter = new LocalPlanTagFilter();
        var shown = string.Concat(text.Chunk(size).Select(chunk => filter.Feed(new string(chunk))));
        Assert.Equal(LocalProposedPlan.Plain(text), shown);
    }

    [Fact]
    public void APlanIsOpenUntilTheUserSaysSomething()
    {
        static LocalTranscriptItem Item(long seq, LocalTranscriptKind kind) => new(seq, 0, ["main"], kind);
        var first = Item(2, new LocalTranscriptKind.Assistant("t1", "<proposed_plan>\na\n</proposed_plan>"));
        var second = Item(4, new LocalTranscriptKind.Assistant("t2", "<proposed_plan>\nb\n</proposed_plan>"));
        var ask = Item(3, new LocalTranscriptKind.Message(LocalMessageSource.User, "shorter"));
        Assert.Equal(2, new[] { first }.OpenPlanSeq());
        Assert.Null(new[] { first, ask }.OpenPlanSeq());
        Assert.Equal(4, new[] { first, ask, second }.OpenPlanSeq());
    }

    [Fact]
    public void AnOlderDaemonLeavesPlanningOut()
    {
        const string json = """{"id":"s","title":"","cwd":"/","state":"idle","preset":"full_access","engine":"native","model":"m","color":0,"last_seq":0,"created_at":0,"updated_at":0""";
        Assert.False(Wire.Decode<LocalSessionInfo>(json + "}").Plan);
        var planning = Wire.Decode<LocalSessionInfo>(json + ",\"plan\":true}");
        Assert.True(planning.Plan);
        Assert.Equal(LocalPermissionPreset.FullAccess, planning.PresetAfterPlan());
    }

    private static async Task<(LocalAgentStore Store, DemoLocalDaemon Daemon)> ConnectAsync(IUiDispatcher ui, bool supportsPlanning = true)
    {
        var daemon = new DemoLocalDaemon(TimeSpan.FromSeconds(0.01), supportsPlanning: supportsPlanning);
        var store = LocalAgentStore.Scripted(daemon.Connect, ui);
        store.Connect(launchDaemon: false);
        await StoreTesting.Eventually(() => store.Connection.IsConnected && store.Sessions.Count == 5, "not connected");
        store.Open("ses_docs");
        await StoreTesting.Eventually(() => store.TranscriptState("ses_docs").IsLoaded, "not loaded");
        return (store, daemon);
    }

    private static IReadOnlyList<string> Sent(DemoLocalDaemon daemon) =>
        daemon.ReceivedParams<LocalSessionsSendParams>(LocalMethod.SessionsSend).Select(s => s.Text.Trim()).ToList();

    [Fact]
    public Task PlanIsProposedApprovedAndCarriedOut() => StoreTesting.OnUi(async ui =>
    {
        var (store, daemon) = await ConnectAsync(ui);
        using var _ = daemon;
        var state = new ComposerCenter().State("ses_docs", store);
        var preset = store.Session("ses_docs")!.Preset;
        state.SetPlainText("/plan Let customers save a card");
        state.Submit();
        await StoreTesting.Eventually(() => store.TranscriptItems("ses_docs").OpenPlanSeq() is not null
            && store.Session("ses_docs")?.State == LocalSessionState.Idle, "no plan");
        Assert.Equal("Let customers save a card", Sent(daemon)[^1]);
        Assert.True(store.Session("ses_docs")!.Plan);
        Assert.Equal(preset, store.Session("ses_docs")!.Preset); // planning leaves the permission mode alone
        Assert.True(state.IsEmpty);
        Assert.DoesNotContain("proposed_plan", store.LastAssistantText("ses_docs"));

        int Finished() => store.TranscriptItems("ses_docs").Count(i => i.Kind is LocalTranscriptKind.TurnFinished);
        var finished = Finished();
        await store.CarryOutPlanAsync("ses_docs");
        Assert.False(store.Session("ses_docs")!.Plan);
        Assert.Equal(preset, store.Session("ses_docs")!.Preset);
        Assert.Equal(L.T("Carry out the plan."), Sent(daemon)[^1]);
        await StoreTesting.Eventually(() => store.TranscriptItems("ses_docs").OpenPlanSeq() is null, "still open");

        // Alone, it turns planning on and off.
        await StoreTesting.Eventually(() => Finished() > finished && !state.IsTurnRunning, "still running");
        var sends = Sent(daemon).Count;
        state.SetPlainText("/plan");
        state.Submit();
        await StoreTesting.Eventually(() => store.Session("ses_docs")?.Plan == true, "not planning");
        state.TogglePlanning();
        await StoreTesting.Eventually(() => store.Session("ses_docs")?.Plan == false, "still planning");
        Assert.Equal(sends, Sent(daemon).Count);
        store.Disconnect();
    });

    [Fact]
    public Task ASessionThatMayOnlyReadAsksWhenItCarriesOutThePlan() => StoreTesting.OnUi(async ui =>
    {
        var (store, daemon) = await ConnectAsync(ui);
        using var _ = daemon;
        store.SetPreset("ses_docs", LocalPermissionPreset.ReadOnly);
        await store.SetPlanningAsync("ses_docs", true);
        await store.CarryOutPlanAsync("ses_docs");
        Assert.Equal(LocalPermissionPreset.Ask, store.Session("ses_docs")!.Preset);
        var update = daemon.ReceivedParams<LocalSessionsUpdateParams>(LocalMethod.SessionsUpdate)[^1];
        Assert.Equal((LocalPermissionPreset.Ask, false), (update.Preset, update.Plan));
        store.Disconnect();
    });

    [Fact]
    public Task AnOlderDaemonDoesNotGetTheMessageAndTheDraftIsKept() => StoreTesting.OnUi(async ui =>
    {
        var (store, daemon) = await ConnectAsync(ui, supportsPlanning: false);
        using var _ = daemon;
        var state = new ComposerCenter().State("ses_docs", store);
        state.SetPlainText("/plan Let customers save a card");
        state.Submit();
        await state.WhenIdleAsync();
        Assert.Equal(new LocalPlanningUnsupportedException().Message, state.Error);
        Assert.Equal("/plan Let customers save a card", state.Text.String);
        Assert.False(state.IsSending);
        Assert.Empty(Sent(daemon));

        // A new session is made, but its message waits.
        string? returned = null;
        store.DraftReturned += (_, text) => returned = text;
        var session = await store.StartSessionAsync(new LocalSessionsCreateParams { Cwd = daemon.DemoPath("docs-site") }, "Plan it", plan: true);
        Assert.False(session.Plan);
        Assert.Equal("Plan it", returned);
        Assert.Equal(new LocalPlanningUnsupportedException().Message, store.DraftReturnedReason);
        Assert.Empty(Sent(daemon));
        store.Disconnect();
    });

    [Fact]
    public async Task PlanningCannotChangeWhileATurnRuns()
    {
        var host = new FakeComposerHost();
        var state = new ComposerCenter().State(FakeComposerHost.Release, host);
        foreach (var draft in new[] { "/plan", "/plan and then some" })
        {
            state.Error = null;
            state.SetPlainText(draft);
            state.Submit();
            await state.WhenIdleAsync();
            Assert.Equal("Planning can change once the running turn has ended.", state.Error);
        }
        Assert.Empty(host.Sends);
        Assert.DoesNotContain(host.Calls, c => c.StartsWith("plan:", StringComparison.Ordinal));
    }

    [Fact]
    public async Task PlanWithATaskKeepsItsMentions()
    {
        var host = new FakeComposerHost();
        var state = new ComposerCenter().State(FakeComposerHost.Docs, host);
        state.SetText(ComposerText.CommandToken("plan") + ComposerText.Plain("fix ") + ComposerText.Chip(LocalMention.File("a.rs")));
        state.Submit();
        await state.WhenIdleAsync();
        Assert.Equal($"plan:{FakeComposerHost.Docs}:True", host.Calls[^1]);
        var sent = Assert.Single(host.Sends);
        Assert.Equal("fix @a.rs", sent.Text.Trim());
        Assert.Equal([LocalMention.File("a.rs")], sent.Mentions);
    }
}
