using D1V.Core.Workbench;
using L = D1V.Core.Workbench.InspectorTabStripLayout;

namespace D1V.Core.Tests;

/// <summary>
/// Port of InspectorTabModelTests.swift: the side panel's tabs: opening, selecting, closing,
/// slash-command requests, and keeping them per session across launches.
/// </summary>
public class InspectorTabModelTests
{
    private readonly InMemorySettingsStore _settings = new();

    [Fact]
    public void ANewSessionStartsWithChangesAndTerminal()
    {
        var store = new InspectorTabStore(_settings);
        Assert.Equal([InspectorPane.Changes, InspectorPane.Terminal], store.TabsFor("ses_a").Tabs);
        Assert.Equal(InspectorPane.Changes, store.TabsFor("ses_a").Selected);
    }

    [Fact]
    public void OpeningAddsAfterTheSelectedTabOrSelectsAnOpenOne()
    {
        var tabs = InspectorTabs.Initial.Open(InspectorPane.Files);
        Assert.Equal([InspectorPane.Changes, InspectorPane.Files, InspectorPane.Terminal], tabs.Tabs); // added after the selected tab
        Assert.Equal(InspectorPane.Files, tabs.Selected);
        tabs = tabs.Open(InspectorPane.Tasks);
        Assert.Equal([InspectorPane.Changes, InspectorPane.Files, InspectorPane.Tasks, InspectorPane.Terminal], tabs.Tabs);
        tabs = tabs.Open(InspectorPane.Changes);
        Assert.Equal([InspectorPane.Changes, InspectorPane.Files, InspectorPane.Tasks, InspectorPane.Terminal], tabs.Tabs); // an open tab is only selected
        Assert.Equal(InspectorPane.Changes, tabs.Selected);
        tabs = tabs.Select(InspectorPane.SideChat);
        Assert.Equal(InspectorPane.Changes, tabs.Selected); // selecting a pane without a tab does nothing
        Assert.Equal([InspectorPane.Changes, InspectorPane.Terminal], InspectorTabs.Initial.Tabs); // the shared initial value is untouched
    }

    [Fact]
    public void ClosingSelectsANeighbourAndTheLastLeavesNone()
    {
        var tabs = new InspectorTabs([InspectorPane.Changes, InspectorPane.Files, InspectorPane.Terminal], InspectorPane.Files);
        tabs = tabs.Close(InspectorPane.Files);
        Assert.Equal([InspectorPane.Changes, InspectorPane.Terminal], tabs.Tabs);
        Assert.Equal(InspectorPane.Terminal, tabs.Selected); // the next tab
        tabs = tabs.Close(InspectorPane.Terminal);
        Assert.Equal(InspectorPane.Changes, tabs.Selected); // the previous one when it was the last
        tabs = tabs.Close(InspectorPane.Tasks);
        Assert.Equal([InspectorPane.Changes], tabs.Tabs); // closing a pane without a tab does nothing
        tabs = tabs.Open(InspectorPane.Files).Select(InspectorPane.Changes).Close(InspectorPane.Files);
        Assert.Equal(InspectorPane.Changes, tabs.Selected); // closing another tab keeps the selection
        tabs = tabs.Close(InspectorPane.Changes);
        Assert.Empty(tabs.Tabs);
        Assert.Null(tabs.Selected);
        tabs = tabs.Open(InspectorPane.Terminal);
        Assert.Equal([InspectorPane.Terminal], tabs.Tabs);
        Assert.Equal(InspectorPane.Terminal, tabs.Selected);
    }

    [Fact]
    public void TabsAreKeptPerSessionAcrossLaunches()
    {
        var store = new InspectorTabStore(_settings);
        store.Open(InspectorPane.Files, "ses_a");
        store.Close(InspectorPane.Changes, "ses_a");
        store.Open(InspectorPane.Tasks, "ses_b");
        store.Select(InspectorPane.Changes, "ses_b");
        Assert.Equal(InspectorTabs.Initial, store.TabsFor("ses_c")); // other sessions are untouched

        var relaunched = new InspectorTabStore(_settings);
        Assert.Equal([InspectorPane.Files, InspectorPane.Terminal], relaunched.TabsFor("ses_a").Tabs);
        Assert.Equal(InspectorPane.Files, relaunched.TabsFor("ses_a").Selected);
        Assert.Equal([InspectorPane.Changes, InspectorPane.Tasks, InspectorPane.Terminal], relaunched.TabsFor("ses_b").Tabs);
        Assert.Equal(InspectorPane.Changes, relaunched.TabsFor("ses_b").Selected);
    }

    [Fact]
    public void AllTabsClosedIsKept()
    {
        var store = new InspectorTabStore(_settings);
        store.Close(InspectorPane.Changes, "ses_a");
        store.Close(InspectorPane.Terminal, "ses_a");
        Assert.Null(new InspectorTabStore(_settings).TabsFor("ses_a").Selected);
        Assert.Empty(new InspectorTabStore(_settings).TabsFor("ses_a").Tabs);
    }

    [Fact]
    public void UnknownPanesAndDuplicatesAreDropped()
    {
        _settings.Set(InspectorTabStore.SettingsKey, """[{"id":"ses_a","tabs":{"tabs":["browser","files","files","terminal"],"selected":"browser"}}]""");
        var tabs = new InspectorTabStore(_settings).TabsFor("ses_a");
        Assert.Equal([InspectorPane.Files, InspectorPane.Terminal], tabs.Tabs);
        Assert.Equal(InspectorPane.Files, tabs.Selected);

        _settings.Set(InspectorTabStore.SettingsKey, "not json");
        Assert.Equal(InspectorTabs.Initial, new InspectorTabStore(_settings).TabsFor("ses_a"));
    }

    [Fact]
    public void OnlyTheMostRecentSessionsAreRemembered()
    {
        var store = new InspectorTabStore(_settings);
        for (var index = 0; index <= InspectorTabStore.Limit; index++) store.Open(InspectorPane.Files, $"ses_{index}");
        var relaunched = new InspectorTabStore(_settings);
        Assert.Equal(InspectorTabs.Initial, relaunched.TabsFor("ses_0")); // the oldest is forgotten
        Assert.Equal(InspectorPane.Files, relaunched.TabsFor("ses_1").Selected);
        Assert.Equal(InspectorPane.Files, relaunched.TabsFor($"ses_{InspectorTabStore.Limit}").Selected);
    }

    [Fact]
    public void PaneRequestsOpenTheirTab()
    {
        var store = new InspectorTabStore(_settings);
        var changed = new List<string>();
        store.Changed += changed.Add;
        store.Apply(new WorkbenchPaneRequest("ses_a", InspectorPane.Tasks, 1));
        Assert.Equal([InspectorPane.Changes, InspectorPane.Tasks, InspectorPane.Terminal], store.TabsFor("ses_a").Tabs);
        Assert.Equal(InspectorPane.Tasks, store.TabsFor("ses_a").Selected);
        store.Apply(new WorkbenchPaneRequest("ses_a", InspectorPane.SideChat, 2));
        Assert.Equal([InspectorPane.Changes, InspectorPane.Tasks, InspectorPane.SideChat, InspectorPane.Terminal], store.TabsFor("ses_a").Tabs);
        store.Apply(new WorkbenchPaneRequest("ses_a", InspectorPane.Changes, 3));
        Assert.Equal(InspectorPane.Changes, store.TabsFor("ses_a").Selected);
        Assert.Equal(InspectorTabs.Initial, store.TabsFor("ses_b"));
        Assert.Equal(["ses_a", "ses_a", "ses_a"], changed);
        store.Forget("ses_a");
        Assert.Equal(InspectorTabs.Initial, store.TabsFor("ses_a"));
    }

    [Fact]
    public void PaneNamesAndTitles()
    {
        foreach (var pane in InspectorPanes.All)
        {
            Assert.Equal(pane, InspectorPanes.FromRawValue(pane.RawValue()));
            Assert.NotEmpty(pane.Title());
            Assert.NotEmpty(pane.Symbol());
        }
        Assert.Equal("sideChat", InspectorPane.SideChat.RawValue());
        Assert.Equal("Close Files", InspectorPane.Files.CloseTitle());
    }

    [Fact]
    public void TabWidthsShrinkToFitTheStrip()
    {
        Assert.Equal([80, 60, 90], L.Widths([80, 60, 90], 0, 400)); // room for every title
        // Short of room: the selected tab keeps its title, the others share, the short one whole.
        Assert.Equal([90, 60, 65, 65], L.Widths([90, 60, 100, 100], 0, 280));
        // Very narrow: the others go down to their icon, the selected one to icon and ×.
        var narrow = L.Widths([90, 60, 100, 100, 95], 2, 200);
        Assert.Equal(200 - 4 * L.MinimumWidth, narrow[2]);
        Assert.Equal(4, narrow.Count(w => w == L.MinimumWidth));
        Assert.True(narrow.Sum() <= 200);
        Assert.Equal([L.MinimumWidth, L.SelectedMinimumWidth, L.MinimumWidth], L.Widths([90, 60, 100], 1, 50)); // never below the minimums (the strip clips)
        Assert.Equal([60, 60], L.Widths([90, 100], null, 120));
    }
}
