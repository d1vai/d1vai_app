using D1V.Core.Composer;
using D1V.Core.Demo;
using D1V.Core.Protocol;
using D1V.Core.Store;
using D1V.Core.Workbench;
using D1V.Workbench.Conversation;
using D1V.Workbench.Inspector;
using static D1V.Workbench.Tests.ConversationFixture;

namespace D1V.Workbench.Tests;

/// <summary>A daemon that lists its methods in <c>hello</c>: actions it lacks are hidden from the first rows, without trying them.</summary>
public sealed class DaemonMethodsWorkbenchTests
{
    private static async Task<(LocalAgentStore Store, DemoLocalDaemon Daemon)> StartAsync(IUiDispatcher ui, bool? listsMethods, params string[] without)
    {
        var daemon = new DemoLocalDaemon(TimeSpan.FromSeconds(0.01), null, null, listsMethods: listsMethods, withoutMethods: without);
        var store = LocalAgentStore.Scripted(daemon.Connect, ui);
        store.Connect(launchDaemon: false);
        await Eventually(() => store.Connection.IsConnected && store.Sessions.Count == 5, "not connected");
        return (store, daemon);
    }

    private static readonly string[] Lacking = [LocalMethod.SessionsRewind, LocalMethod.SessionsFork, LocalMethod.SessionsSide];

    [Fact]
    public Task ListedDaemonHidesRewindEditForkAndSideChatFromTheFirstRows() => OnUi(async ui =>
    {
        var (store, daemon) = await StartAsync(ui, listsMethods: true, Lacking);
        try
        {
            // A center that has not seen this connection yet, as when the first conversation opens.
            var center = new ComposerCenter();
            using var model = new ConversationViewModel(store, DemoLocalDaemon.DocsSession, center);
            Assert.NotNull(center.Methods);
            await Eventually(() => model.RowList().OfType<TurnEndRow>().Any(), "transcript did not load");
            var user = model.RowList().OfType<UserMessageRow>().Last().Actions;
            Assert.False(user.ShowsFork || user.ShowsRewind || user.ShowsEdit);
            var end = model.RowList().OfType<TurnEndRow>().Last().Actions!;
            Assert.False(end.ShowsFork || end.ShowsSideChat);
            Assert.True(center.Supports(LocalMethod.SessionsCompact));

            var inspector = new InspectorModel(store, new InMemorySettingsStore());
            Assert.DoesNotContain(inspector.AddMenu(DemoLocalDaemon.DocsSession), i => i.IsNewSideChat);

            // Nothing was tried to find out.
            Assert.Empty(daemon.ReceivedParams<LocalSessionsRewindParams>(LocalMethod.SessionsRewind));
            Assert.Empty(center.Unsupported);
        }
        finally
        {
            store.Disconnect();
            daemon.Dispose();
        }
    });

    [Fact]
    public Task UnlistedDaemonShowsTheActionsUntilTheyFail() => OnUi(async ui =>
    {
        var (store, daemon) = await StartAsync(ui, listsMethods: false, Lacking);
        try
        {
            var center = new ComposerCenter();
            using var model = new ConversationViewModel(store, DemoLocalDaemon.DocsSession, center);
            Assert.Null(center.Methods);
            await Eventually(() => model.RowList().OfType<TurnEndRow>().Any(), "transcript did not load");
            var user = model.RowList().OfType<UserMessageRow>().Last().Actions;
            Assert.True(user.ShowsFork && user.ShowsRewind && user.ShowsEdit);
            Assert.Contains(new InspectorModel(store, new InMemorySettingsStore()).AddMenu(DemoLocalDaemon.DocsSession), i => i.IsNewSideChat);

            // The first fork answers method_not_found: from then on it is hidden.
            await model.ForkAsync(model.RowList().OfType<UserMessageRow>().Last().Actions.ForkEndSeq ?? 1, fromAnswer: false);
            Assert.False(center.Supports(LocalMethod.SessionsFork));
            Assert.False(model.RowList().OfType<UserMessageRow>().Last().Actions.ShowsFork);
        }
        finally
        {
            store.Disconnect();
            daemon.Dispose();
        }
    });
}
