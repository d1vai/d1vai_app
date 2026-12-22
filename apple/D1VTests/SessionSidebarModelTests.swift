#if os(macOS)
import XCTest
@testable import D1V

/// The pure model behind the local sessions in the main sidebar: grouping by folder, ordering,
/// nesting, search, keyboard targets and the persisted collapse state.
final class SessionSidebarModelTests: XCTestCase {
    func testClosingParentKeepsItsChildInTheVisibleOrder() {
        let groups = SessionSidebarModel.groups(sessions: sessions.filter { $0.id != "a" })
        let order = SessionSidebarModel.visibleOrder(groups, collapse: SidebarCollapseState(storage: ""), expandAll: true)
        XCTAssertFalse(order.contains("a"))
        XCTAssertTrue(order.contains("a1"))
        XCTAssertTrue(order.contains("a2"))
    }

    private func session(_ id: String, title: String? = nil, cwd: String = "/w/shop", root: String? = nil, parent: String? = nil,
                         updated: LocalMillis, branch: String? = nil, emoji: String? = nil) -> LocalSessionInfo {
        LocalSessionInfo(id: id, title: title ?? id, cwd: cwd, parentId: parent, state: .idle, model: "m", color: 0, lastSeq: 0,
                         createdAt: 0, updatedAt: updated, emoji: emoji, projectRoot: root, branch: branch)
    }

    /// shop: a (100, with child a1 at 300 and grandchild a2), b (50); docs: d (200); cli: c (10).
    private lazy var sessions: [LocalSessionInfo] = [
        session("a", title: "Apple Pay", root: "/w/shop", updated: 100, branch: "feature/pay"),
        session("a1", title: "Map intents", cwd: "/w/shop/.wt/x", root: "/w/shop", parent: "a", updated: 300, branch: "explore"),
        session("a2", title: "Read server", cwd: "/w/other", parent: "a1", updated: 20),
        session("b", title: "Emails", root: "/w/shop/", updated: 50, branch: "main"),
        session("d", title: "Docs links", cwd: "/w/docs", updated: 200, branch: "main"),
        session("c", title: "Release build", cwd: "/w/cli/", updated: 10, branch: "perf/release"),
    ]

    private func ids(_ nodes: [SessionSidebarNode]) -> [String] { nodes.map(\.id) }

    func testGroupsByProjectRootOrCwdOrderedByLatestActivity() {
        let groups = SessionSidebarModel.groups(sessions: sessions)
        // shop's latest activity is its nested a1 (300), above docs (200).
        XCTAssertEqual(groups.map(\.folder), ["/w/shop", "/w/docs", "/w/cli"])
        XCTAssertEqual(groups.map(\.title), ["shop", "docs", "cli"])
        XCTAssertEqual(groups[0].lastActivity, 300)
        XCTAssertEqual(ids(groups[0].nodes), ["a", "b"], "updatedAt, newest first; a trailing slash is the same folder")
        XCTAssertEqual(SessionSidebarModel.allIds(groups[0]), ["a", "a1", "a2", "b"])
    }

    func testChildrenNestUnderTheirParentEvenFromAnotherFolder() {
        let groups = SessionSidebarModel.groups(sessions: sessions)
        let a = groups[0].nodes[0]
        XCTAssertEqual(ids(a.children), ["a1"])
        XCTAssertEqual(ids(a.children[0].children), ["a2"], "a2 works in /w/other but stays under its parent")
        XCTAssertFalse(groups.contains { $0.folder == "/w/other" })
    }

    func testFlatRowsListParentsBeforeTheirChildrenAndHideCollapsedOnes() {
        let nodes = SessionSidebarModel.groups(sessions: sessions)[0].nodes
        let all = SessionRowsFlattener.rows(nodes, expanded: { _ in true })
        XCTAssertEqual(all.map { $0.id }, ["a", "a1", "a2", "b"])
        XCTAssertEqual(all.map(\.depth), [0, 1, 2, 0])
        XCTAssertEqual(all.map(\.hasChildren), [true, true, false, false])
        let collapsedA1 = SessionRowsFlattener.rows(nodes, expanded: { $0 != "a1" })
        XCTAssertEqual(collapsedA1.map { $0.id }, ["a", "a1", "b"])
        let collapsedA = SessionRowsFlattener.rows(nodes, expanded: { $0 != "a" })
        XCTAssertEqual(collapsedA.map { $0.id }, ["a", "b"])
    }

    func testChildWithoutItsParentStandsAlone() {
        let orphan = [session("x", parent: "gone", updated: 5), session("y", cwd: "/w/docs", updated: 6)]
        let groups = SessionSidebarModel.groups(sessions: orphan)
        XCTAssertEqual(groups.map(\.folder), ["/w/docs", "/w/shop"])
        XCTAssertEqual(ids(groups[1].nodes), ["x"])
    }

    func testParentCyclesDoNotHideSessions() {
        let cycle = [session("p", parent: "q", updated: 1), session("q", parent: "p", updated: 2)]
        let groups = SessionSidebarModel.groups(sessions: cycle)
        XCTAssertEqual(groups.count, 1)
        XCTAssertEqual(Set(SessionSidebarModel.allIds(groups[0])), ["p", "q"])
    }

    func testOrderingTiesAreStable() {
        let tied = [session("m", updated: 1), session("k", updated: 1), session("z", cwd: "/a", updated: 1)]
        let groups = SessionSidebarModel.groups(sessions: tied)
        XCTAssertEqual(groups.map(\.folder), ["/a", "/w/shop"], "equal activity: by path")
        XCTAssertEqual(ids(groups[1].nodes), ["k", "m"], "equal updatedAt: by id")
    }

    func testSearchMatchesTitleFolderAndBranchAndKeepsParents() {
        func found(_ query: String) -> [String] {
            SessionSidebarModel.groups(sessions: sessions, query: query).flatMap(SessionSidebarModel.allIds)
        }
        XCTAssertEqual(found("docs"), ["d"], "title")
        XCTAssertEqual(found("CLI"), ["c"], "folder, case-insensitive")
        XCTAssertEqual(found("perf/"), ["c"], "branch")
        XCTAssertEqual(found("explore"), ["a", "a1"], "a match keeps the session it is nested under")
        XCTAssertEqual(found("read server"), ["a", "a1", "a2"])
        XCTAssertEqual(found("  "), SessionSidebarModel.groups(sessions: sessions).flatMap(SessionSidebarModel.allIds), "blank query: everything")
        XCTAssertTrue(found("nothing like this").isEmpty)
        XCTAssertTrue(SessionSidebarModel.matches(session("e", title: "Café menu", updated: 0), query: "cafe"), "diacritic-insensitive")
    }

    func testEmojiFallbackAndEmojiDetection() {
        XCTAssertEqual(SessionSidebarModel.emoji(session("e", updated: 0, emoji: "🐛")), "🐛")
        XCTAssertEqual(SessionSidebarModel.emoji(session("e", updated: 0)), "💬")
        XCTAssertEqual(SessionSidebarModel.emoji(session("e", updated: 0, emoji: " ")), "💬")
        XCTAssertTrue(SessionSidebarModel.isEmoji("🚀"))
        XCTAssertTrue(SessionSidebarModel.isEmoji("⚡️"))
        XCTAssertTrue(SessionSidebarModel.isEmoji("👩‍💻"))
        XCTAssertTrue(SessionSidebarModel.isEmoji("1️⃣"))
        XCTAssertFalse(SessionSidebarModel.isEmoji("a"))
        XCTAssertFalse(SessionSidebarModel.isEmoji("1"))
        XCTAssertFalse(SessionSidebarModel.isEmoji("#"))
    }

    func testFolderTitles() {
        XCTAssertEqual(SessionSidebarModel.folderTitle("/Users/a/code/shop"), "shop")
        XCTAssertEqual(SessionSidebarModel.normalizedFolder("/Users/a/code/shop//"), "/Users/a/code/shop")
        XCTAssertEqual(SessionSidebarModel.normalizedFolder("/"), "/")
        XCTAssertEqual(SessionSidebarModel.folderTitle("/"), "/")
    }

    // MARK: Closing

    /// Order on screen: shop (a, b), docs (d), cli (c).
    func testClosingGoesToTheNextSessionInTheListAcrossProjects() {
        let groups = SessionSidebarModel.groups(sessions: sessions)
        func next(_ id: String, collapsed: Set<String> = [], expanded: Set<String> = [], gone: Set<String> = []) -> String? {
            SessionSidebarModel.afterClosing(id, in: groups, collapse: SidebarCollapseState(collapsedFolders: collapsed, expandedSessions: expanded),
                                             isGone: gone.contains)
        }
        XCTAssertEqual(next("a"), "b", "hidden children are skipped")
        XCTAssertEqual(next("a", expanded: ["a"]), "a1")
        XCTAssertEqual(next("b"), "d", "into the next project")
        XCTAssertEqual(next("c"), "d", "nothing below: up")
        XCTAssertEqual(next("b", collapsed: ["/w/docs"]), "c", "a session on screen comes first")
        XCTAssertEqual(next("b", collapsed: ["/w/docs", "/w/cli"]), "d", "all collapsed below: the next project, not back up")
        XCTAssertEqual(next("d", collapsed: ["/w/docs"]), "c", "its own project is collapsed: from where it is, not from the top")
        XCTAssertEqual(next("a", gone: ["a1", "a2", "b"]), "d", "the whole project is put away")
        XCTAssertNil(next("a", gone: ["a1", "a2", "b", "c", "d"]))
        XCTAssertEqual(next("missing"), "a")
    }

    // MARK: Visible order and keyboard

    func testVisibleOrderFollowsCollapseState() {
        let groups = SessionSidebarModel.groups(sessions: sessions)
        var collapse = SidebarCollapseState()
        XCTAssertEqual(SessionSidebarModel.visibleOrder(groups, collapse: collapse), ["a", "b", "d", "c"], "children start hidden")
        collapse.setExpanded(true, session: "a")
        XCTAssertEqual(SessionSidebarModel.visibleOrder(groups, collapse: collapse), ["a", "a1", "b", "d", "c"])
        collapse.setExpanded(true, session: "a1")
        XCTAssertEqual(SessionSidebarModel.visibleOrder(groups, collapse: collapse), ["a", "a1", "a2", "b", "d", "c"])
        collapse.setExpanded(false, folder: "/w/docs/")
        XCTAssertEqual(SessionSidebarModel.visibleOrder(groups, collapse: collapse), ["a", "a1", "a2", "b", "c"])
        XCTAssertEqual(SessionSidebarModel.visibleOrder(groups, collapse: SidebarCollapseState(collapsedFolders: ["/w/shop", "/w/docs", "/w/cli"]),
                                                        expandAll: true),
                       ["a", "a1", "a2", "b", "d", "c"], "search shows everything")
    }

    func testKeyboardTargets() {
        let order = ["a", "b", "d", "c"]
        XCTAssertEqual(SessionSidebarNavigation.next(after: "a", in: order), "b")
        XCTAssertEqual(SessionSidebarNavigation.next(after: "c", in: order), "c", "stays at the end")
        XCTAssertEqual(SessionSidebarNavigation.next(after: nil, in: order), "a")
        XCTAssertEqual(SessionSidebarNavigation.next(after: "hidden", in: order), "a", "a selection that is not visible starts over")
        XCTAssertEqual(SessionSidebarNavigation.previous(before: "d", in: order), "b")
        XCTAssertEqual(SessionSidebarNavigation.previous(before: "a", in: order), "a", "stays at the start")
        XCTAssertEqual(SessionSidebarNavigation.previous(before: nil, in: order), "c")
        XCTAssertEqual(SessionSidebarNavigation.nth(1, in: order), "a")
        XCTAssertEqual(SessionSidebarNavigation.nth(4, in: order), "c")
        XCTAssertNil(SessionSidebarNavigation.nth(5, in: order))
        XCTAssertNil(SessionSidebarNavigation.nth(0, in: order))
        XCTAssertNil(SessionSidebarNavigation.next(after: nil, in: []))
        XCTAssertNil(SessionSidebarNavigation.previous(before: "a", in: []))
    }

    // MARK: Collapse persistence

    func testCollapseStateRoundTripsThroughStorage() {
        var state = SidebarCollapseState()
        state.setExpanded(false, folder: "/w/shop/")
        state.setExpanded(false, folder: "/w/docs")
        state.setExpanded(true, session: "a")
        let stored = state.storage
        XCTAssertEqual(stored, #"{"collapsedFolders":["\/w\/docs","\/w\/shop"],"expandedSessions":["a"]}"#, "stable, sorted")
        let restored = SidebarCollapseState(storage: stored)
        XCTAssertEqual(restored, state)
        XCTAssertFalse(restored.isExpanded(folder: "/w/shop"))
        XCTAssertTrue(restored.isExpanded(folder: "/w/cli"))
        XCTAssertTrue(restored.isExpanded(session: "a"))
        XCTAssertFalse(restored.isExpanded(session: "b"))
        XCTAssertEqual(SidebarCollapseState(storage: ""), SidebarCollapseState(), "nothing stored yet")
        XCTAssertEqual(SidebarCollapseState(storage: "not json"), SidebarCollapseState())
        XCTAssertEqual(state.pruned(keepingFolders: ["/w/shop"], sessions: []),
                       SidebarCollapseState(collapsedFolders: ["/w/shop"], expandedSessions: []))
    }

    func testRevealExpandsTheGroupAndParents() {
        let groups = SessionSidebarModel.groups(sessions: sessions)
        var state = SidebarCollapseState(collapsedFolders: ["/w/shop"])
        state.reveal("a2", in: groups)
        XCTAssertTrue(state.isExpanded(folder: "/w/shop"))
        XCTAssertEqual(state.expandedSessions, ["a", "a1"])
        XCTAssertTrue(SessionSidebarModel.visibleOrder(groups, collapse: state).contains("a2"))
        var untouched = SidebarCollapseState()
        untouched.reveal("unknown", in: groups)
        XCTAssertEqual(untouched, SidebarCollapseState())
    }
}
#endif
