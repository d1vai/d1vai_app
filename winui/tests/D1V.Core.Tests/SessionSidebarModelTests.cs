using D1V.Core.Json;
using D1V.Core.Protocol;
using D1V.Core.Workbench;

namespace D1V.Core.Tests;

/// <summary>
/// Port of SessionSidebarModelTests.swift: grouping by folder, ordering, nesting, search,
/// keyboard targets and the persisted collapse state.
/// </summary>
public class SessionSidebarModelTests
{
    private static LocalSessionInfo Session(string id, string? title = null, string cwd = "/w/shop", string? root = null, string? parent = null,
        long updated = 0, string? branch = null, string? emoji = null) => new()
    {
        Id = id, Title = title ?? id, Cwd = cwd, ParentId = parent, State = LocalSessionState.Idle, Model = "m", UpdatedAt = updated,
        Emoji = emoji, ProjectRoot = root, Branch = branch,
    };

    /// <summary>shop: a (100, with child a1 at 300 and grandchild a2), b (50); docs: d (200); cli: c (10).</summary>
    private readonly List<LocalSessionInfo> _sessions =
    [
        Session("a", "Apple Pay", root: "/w/shop", updated: 100, branch: "feature/pay"),
        Session("a1", "Map intents", cwd: "/w/shop/.wt/x", root: "/w/shop", parent: "a", updated: 300, branch: "explore"),
        Session("a2", "Read server", cwd: "/w/other", parent: "a1", updated: 20),
        Session("b", "Emails", root: "/w/shop/", updated: 50, branch: "main"),
        Session("d", "Docs links", cwd: "/w/docs", updated: 200, branch: "main"),
        Session("c", "Release build", cwd: "/w/cli/", updated: 10, branch: "perf/release"),
    ];

    private static IEnumerable<string> Ids(IEnumerable<SessionSidebarNode> nodes) => nodes.Select(n => n.Id);

    [Fact]
    public void GroupsByProjectRootOrCwdOrderedByLatestActivity()
    {
        var groups = SessionSidebarModel.Groups(_sessions);
        // shop's latest activity is its nested a1 (300), above docs (200).
        Assert.Equal(["/w/shop", "/w/docs", "/w/cli"], groups.Select(g => g.Folder));
        Assert.Equal(["shop", "docs", "cli"], groups.Select(g => g.Title));
        Assert.Equal(300, groups[0].LastActivity);
        Assert.Equal(["a", "b"], Ids(groups[0].Nodes)); // updatedAt, newest first; a trailing slash is the same folder
        Assert.Equal(["a", "a1", "a2", "b"], SessionSidebarModel.AllIds(groups[0]));
    }

    [Fact]
    public void ChildrenNestUnderTheirParentEvenFromAnotherFolder()
    {
        var groups = SessionSidebarModel.Groups(_sessions);
        var a = groups[0].Nodes[0];
        Assert.Equal(["a1"], Ids(a.Children));
        Assert.Equal(["a2"], Ids(a.Children[0].Children)); // a2 works in /w/other but stays under its parent
        Assert.DoesNotContain(groups, g => g.Folder == "/w/other");
    }

    [Fact]
    public void ChildWithoutItsParentStandsAlone()
    {
        var groups = SessionSidebarModel.Groups([Session("x", parent: "gone", updated: 5), Session("y", cwd: "/w/docs", updated: 6)]);
        Assert.Equal(["/w/docs", "/w/shop"], groups.Select(g => g.Folder));
        Assert.Equal(["x"], Ids(groups[1].Nodes));
    }

    [Fact]
    public void ParentCyclesDoNotHideSessions()
    {
        var groups = SessionSidebarModel.Groups([Session("p", parent: "q", updated: 1), Session("q", parent: "p", updated: 2)]);
        Assert.Single(groups);
        Assert.Equal(new HashSet<string> { "p", "q" }, SessionSidebarModel.AllIds(groups[0]).ToHashSet());
    }

    [Fact]
    public void OrderingTiesAreStable()
    {
        var groups = SessionSidebarModel.Groups([Session("m", updated: 1), Session("k", updated: 1), Session("z", cwd: "/a", updated: 1)]);
        Assert.Equal(["/a", "/w/shop"], groups.Select(g => g.Folder)); // equal activity: by path
        Assert.Equal(["k", "m"], Ids(groups[1].Nodes)); // equal updatedAt: by id
    }

    [Fact]
    public void SearchMatchesTitleFolderAndBranchAndKeepsParents()
    {
        List<string> Found(string query) => SessionSidebarModel.Groups(_sessions, query).SelectMany(SessionSidebarModel.AllIds).ToList();
        Assert.Equal(["d"], Found("docs")); // title
        Assert.Equal(["c"], Found("CLI")); // folder, case-insensitive
        Assert.Equal(["c"], Found("perf/")); // branch
        Assert.Equal(["a", "a1"], Found("explore")); // a match keeps the session it is nested under
        Assert.Equal(["a", "a1", "a2"], Found("read server"));
        Assert.Equal(SessionSidebarModel.Groups(_sessions).SelectMany(SessionSidebarModel.AllIds), Found("  ")); // blank query: everything
        Assert.Empty(Found("nothing like this"));
        Assert.True(SessionSidebarModel.Matches(Session("e", "Café menu"), "cafe")); // diacritic-insensitive
    }

    [Fact]
    public void EmojiFallbackAndEmojiDetection()
    {
        Assert.Equal("🐛", SessionSidebarModel.Emoji(Session("e", emoji: "🐛")));
        Assert.Equal("💬", SessionSidebarModel.Emoji(Session("e")));
        Assert.Equal("💬", SessionSidebarModel.Emoji(Session("e", emoji: " ")));
        Assert.True(SessionSidebarModel.IsEmoji("🚀"));
        Assert.True(SessionSidebarModel.IsEmoji("⚡️"));
        Assert.True(SessionSidebarModel.IsEmoji("👩‍💻"));
        Assert.True(SessionSidebarModel.IsEmoji("1️⃣"));
        Assert.True(SessionSidebarModel.IsEmoji("❤️"));
        Assert.False(SessionSidebarModel.IsEmoji("❤")); // text-default on its own
        Assert.False(SessionSidebarModel.IsEmoji("a"));
        Assert.False(SessionSidebarModel.IsEmoji("1"));
        Assert.False(SessionSidebarModel.IsEmoji("#"));
    }

    [Fact]
    public void FolderTitles()
    {
        Assert.Equal("shop", SessionSidebarModel.FolderTitle("/Users/a/code/shop"));
        Assert.Equal("/Users/a/code/shop", SessionSidebarModel.NormalizedFolder("/Users/a/code/shop//"));
        Assert.Equal("/", SessionSidebarModel.NormalizedFolder("/"));
        Assert.Equal("/", SessionSidebarModel.FolderTitle("/"));
        Assert.Equal("shop", SessionSidebarModel.FolderTitle(@"C:\Users\a\code\shop"));
        Assert.Equal(@"C:\code", SessionSidebarModel.NormalizedFolder(@"C:\code\"));
        Assert.Equal(@"C:\", SessionSidebarModel.NormalizedFolder(@"C:\"));
    }

    // MARK: Visible order and keyboard

    [Fact]
    public void VisibleOrderFollowsCollapseState()
    {
        var groups = SessionSidebarModel.Groups(_sessions);
        var collapse = new SidebarCollapseState();
        Assert.Equal(["a", "b", "d", "c"], SessionSidebarModel.VisibleOrder(groups, collapse)); // children start hidden
        collapse = collapse.SetSessionExpanded("a", true);
        Assert.Equal(["a", "a1", "b", "d", "c"], SessionSidebarModel.VisibleOrder(groups, collapse));
        collapse = collapse.SetSessionExpanded("a1", true);
        Assert.Equal(["a", "a1", "a2", "b", "d", "c"], SessionSidebarModel.VisibleOrder(groups, collapse));
        collapse = collapse.SetFolderExpanded("/w/docs/", false);
        Assert.Equal(["a", "a1", "a2", "b", "c"], SessionSidebarModel.VisibleOrder(groups, collapse));
        Assert.Equal(["a", "a1", "a2", "b", "d", "c"],
            SessionSidebarModel.VisibleOrder(groups, new SidebarCollapseState(["/w/shop", "/w/docs", "/w/cli"]), expandAll: true)); // search shows everything
    }

    [Fact]
    public void ClosingGoesToTheNextSessionInTheListAcrossProjects()
    {
        // On screen: shop (a, b), docs (d), cli (c).
        var groups = SessionSidebarModel.Groups(_sessions).ToArray();
        string? Next(string id, string[]? collapsed = null, string[]? gone = null) =>
            SessionSidebarModel.AfterClosing(id, groups, new SidebarCollapseState(collapsed ?? []), isGone: candidate => gone?.Contains(candidate) == true);
        Assert.Equal("b", Next("a")); // hidden children are skipped
        Assert.Equal("d", Next("b")); // into the next project
        Assert.Equal("d", Next("c")); // nothing below: up
        Assert.Equal("c", Next("b", ["/w/docs"])); // a session on screen comes first
        Assert.Equal("d", Next("b", ["/w/docs", "/w/cli"])); // all collapsed below: the next project, not back up
        Assert.Equal("c", Next("d", ["/w/docs"])); // its own project is collapsed: from where it is, not from the top
        Assert.Equal("d", Next("a", gone: ["a1", "a2", "b"]));
        Assert.Null(Next("a", gone: ["a1", "a2", "b", "c", "d"]));
    }

    [Fact]
    public void KeyboardTargets()
    {
        string[] order = ["a", "b", "d", "c"];
        Assert.Equal("b", SessionSidebarNavigation.Next("a", order));
        Assert.Equal("c", SessionSidebarNavigation.Next("c", order)); // stays at the end
        Assert.Equal("a", SessionSidebarNavigation.Next(null, order));
        Assert.Equal("a", SessionSidebarNavigation.Next("hidden", order)); // a selection that is not visible starts over
        Assert.Equal("b", SessionSidebarNavigation.Previous("d", order));
        Assert.Equal("a", SessionSidebarNavigation.Previous("a", order)); // stays at the start
        Assert.Equal("c", SessionSidebarNavigation.Previous(null, order));
        Assert.Equal("a", SessionSidebarNavigation.Nth(1, order));
        Assert.Equal("c", SessionSidebarNavigation.Nth(4, order));
        Assert.Null(SessionSidebarNavigation.Nth(5, order));
        Assert.Null(SessionSidebarNavigation.Nth(0, order));
        Assert.Null(SessionSidebarNavigation.Next(null, []));
        Assert.Null(SessionSidebarNavigation.Previous("a", []));
    }

    // MARK: Collapse persistence

    [Fact]
    public void CollapseStateRoundTripsThroughStorage()
    {
        var state = new SidebarCollapseState()
            .SetFolderExpanded("/w/shop/", false)
            .SetFolderExpanded("/w/docs", false)
            .SetSessionExpanded("a", true);
        var stored = state.Storage;
        // Stable and sorted. (Swift's encoder also escapes "/" as "\/"; both read back the same.)
        Assert.Equal("""{"collapsedFolders":["/w/docs","/w/shop"],"expandedSessions":["a"]}""", stored);
        var restored = SidebarCollapseState.FromStorage(stored);
        Assert.Equal(state, restored);
        Assert.Equal(state, SidebarCollapseState.FromStorage("""{"collapsedFolders":["\/w\/docs","\/w\/shop"],"expandedSessions":["a"]}""")); // written by the Swift app
        Assert.False(restored.IsExpandedFolder("/w/shop"));
        Assert.True(restored.IsExpandedFolder("/w/cli"));
        Assert.True(restored.IsExpandedSession("a"));
        Assert.False(restored.IsExpandedSession("b"));
        Assert.Equal(new SidebarCollapseState(), SidebarCollapseState.FromStorage("")); // nothing stored yet
        Assert.Equal(new SidebarCollapseState(), SidebarCollapseState.FromStorage("not json"));
        Assert.Equal(new SidebarCollapseState(), SidebarCollapseState.FromStorage("{}"));
        Assert.Equal(new SidebarCollapseState(["/w/shop"], []), state.Pruned(["/w/shop"], []));
    }

    [Fact]
    public void RevealExpandsTheGroupAndParents()
    {
        var groups = SessionSidebarModel.Groups(_sessions);
        var state = new SidebarCollapseState(["/w/shop"]).Reveal("a2", groups);
        Assert.True(state.IsExpandedFolder("/w/shop"));
        Assert.Equal(new HashSet<string> { "a", "a1" }, state.ExpandedSessions.ToHashSet());
        Assert.Contains("a2", SessionSidebarModel.VisibleOrder(groups, state));
        Assert.Equal(new SidebarCollapseState(), new SidebarCollapseState().Reveal("unknown", groups));
    }
}
