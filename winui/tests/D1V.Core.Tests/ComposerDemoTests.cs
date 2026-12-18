using D1V.Core.Composer;
using D1V.Core.Demo;
using D1V.Core.Store;
using D1V.Core.Workbench;
using Xunit;

namespace D1V.Core.Tests;

/// <summary>The composer tests of ComposerTests.swift that run against the store and the scripted demo daemon.</summary>
public sealed class ComposerDemoTests
{
    private static (LocalAgentStore Store, DemoLocalDaemon Daemon) MakeStore(Store.IUiDispatcher ui)
    {
        var daemon = new DemoLocalDaemon(TimeSpan.FromSeconds(0.01));
        var store = LocalAgentStore.Scripted(daemon.Connect, ui);
        store.Connect(launchDaemon: false);
        return (store, daemon);
    }

    [Fact]
    public Task DemoDaemonAnswersTheNewMethods() => StoreTesting.OnUi(async ui =>
    {
        var (store, daemon) = MakeStore(ui);
        using var _ = daemon;
        await StoreTesting.Eventually(() => store.Connection.IsConnected && store.Sessions.Count == 5, "not connected");
        var cwd = store.Session("ses_checkout")!.Cwd;
        var top = await store.SearchFilesAsync(cwd, "");
        Assert.Equal("docs/", top.Items[0].Path); // folders first
        var inside = await store.SearchFilesAsync(cwd, "src/lib/");
        Assert.Equal(["src/lib/components/", "src/lib/payments/"], inside.Items.Select(i => i.Path));
        var found = await store.SearchFilesAsync(cwd, "pars");
        Assert.Equal("src/lib/payments/parser.ts", found.Items[0].Path);
        var commands = await store.ListCommandsAsync(cwd);
        Assert.Equal(["review", "release:notes"], commands.Select(c => c.Name));
        var expanded = await store.ExpandCommandAsync(cwd, "review", "src/");
        Assert.Contains("src/", expanded);
        store.Disconnect();
    });

    [Fact]
    public Task BtwOpensASideChatThatTheSidebarNeverLists() => StoreTesting.OnUi(async ui =>
    {
        var (store, daemon) = MakeStore(ui);
        using var _ = daemon;
        await StoreTesting.Eventually(() => store.Connection.IsConnected && store.Sessions.Count == 5, "not connected");
        var center = new ComposerCenter();
        var state = center.State("ses_docs", store);
        state.SetPlainText("/btw why sqlite?");
        state.Submit();
        await StoreTesting.Eventually(() => store.Directory.SideSessions("ses_docs").Count > 0, "no side session");
        var side = store.Directory.SideSessions("ses_docs")[0];
        Assert.Equal("why sqlite?", side.Title);
        Assert.Equal(Protocol.LocalPermissionPreset.ReadOnly, side.Preset);
        await StoreTesting.Eventually(() => center.PaneRequest?.Pane == InspectorPane.SideChat, "no side chat pane");
        Assert.Equal(side.Id, center.SideSelection("ses_docs"));
        Assert.DoesNotContain(store.Sessions, s => s.Id == side.Id); // side sessions are not listed
        Assert.True(state.IsEmpty); // the command left the field
        await StoreTesting.Eventually(() => store.LastAssistantText(side.Id) == DemoLocalDaemon.SideAnswer, "no answer");
        store.Disconnect();
    });
}
