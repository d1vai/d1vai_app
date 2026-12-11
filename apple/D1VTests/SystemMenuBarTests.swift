#if os(macOS)
import XCTest
@testable import D1V

/// Values shared by the System*Tests.
enum SystemFixture {
    static let now: LocalMillis = 1_765_000_000_000

    static func session(_ id: String, title: String = "", state: LocalSessionState = .idle, updated: LocalMillis = now,
                        emoji: String? = nil, cwd: String = "/Users/me/app", root: String? = nil, branch: String? = nil,
                        lastSeq: UInt64 = 0, color: UInt8 = 0) -> LocalSessionInfo {
        LocalSessionInfo(id: id, title: title.isEmpty ? id : title, cwd: cwd, state: state, model: "m", color: color, lastSeq: lastSeq,
                         createdAt: 0, updatedAt: updated, emoji: emoji, titleSource: .auto, projectRoot: root, branch: branch)
    }

    static func task(_ id: String, session: String = "a", state: LocalTaskState = .running, kind: LocalTaskKind = .shell,
                     started: LocalMillis? = now, ports: [UInt16] = [], exit: Int32? = nil) -> LocalTaskInfo {
        LocalTaskInfo(id: id, kind: kind, title: "Task \(id)", origin: LocalOrigin(sessionId: session, agentPath: ["main"]),
                      state: state, exitCode: exit, ports: ports, createdAt: (started ?? now) - 1000, startedAt: started)
    }

    static func approval(_ id: String, session: String = "a", subject: String = "npm test", summary: String = "Run a command",
                         localOnly: Bool = false) -> SystemPendingApproval {
        SystemPendingApproval(sessionId: session, approval: LocalApproval(id: id, callId: "c-\(id)", tool: "shell", summary: summary,
                                                                          subject: subject, localOnly: localOnly))
    }
}

/// The menu bar extra's model and the Dock badge / menu.
final class SystemMenuBarTests: XCTestCase {
    private typealias F = SystemFixture

    private var snapshot: SystemSnapshot {
        SystemSnapshot(
            sessions: [F.session("b", title: "Docs", updated: F.now, emoji: "📚"),
                       F.session("a", title: "Checkout", updated: F.now - 100, emoji: "🛒"),
                       F.session("old", state: .archived, updated: F.now - 500)],
            tasks: [F.task("dev", session: "a", started: F.now - 60_000, ports: [3000]),
                    F.task("queued", session: "a", state: .queued, started: nil),
                    F.task("new", session: "a", started: F.now - 1_000),
                    F.task("done", session: "b", state: .succeeded),
                    F.task("docs", session: "b", kind: .devServer, ports: [4321]),
                    F.task("orphan", session: "gone1234567")],
            approvals: [F.approval("p1", session: "a")])
    }

    func testGroupsActiveTasksBySessionWithApprovalsFirst() {
        let model = MenuBarModel.make(snapshot)
        XCTAssertEqual(model.groups.map(\.id), ["a", "b", "gone1234567"], "waiting session first, then list order, unknown last")
        XCTAssertEqual(model.groups[0].label, "🛒 Checkout")
        XCTAssertEqual(model.groups[0].tasks.map(\.id), ["new", "dev", "queued"], "running newest first, then the rest")
        XCTAssertEqual(model.groups[0].approvals.map(\.id), ["p1"])
        XCTAssertEqual(model.groups[1].tasks.map(\.id), ["docs"], "finished tasks are left out")
        XCTAssertEqual(model.groups[2].label, "gone1234", "a session that is gone shows its short id")
        XCTAssertFalse(model.groups[2].isKnown)
        XCTAssertNil(model.groups[2].color)
        XCTAssertEqual(model.activeTaskCount, 5)
        XCTAssertEqual(model.approvalCount, 1)
    }

    func testIconAndBadge() {
        XCTAssertEqual(MenuBarModel.make(snapshot).symbolName, "hand.raised.circle.fill")
        XCTAssertEqual(MenuBarModel.make(snapshot).badgeText, "5")
        var quiet = snapshot
        quiet.approvals = []
        XCTAssertEqual(MenuBarModel.make(quiet).symbolName, "bolt.horizontal.circle.fill")
        let empty = MenuBarModel.make(SystemSnapshot())
        XCTAssertTrue(empty.isEmpty)
        XCTAssertNil(empty.badgeText)
        XCTAssertEqual(empty.symbolName, "bolt.horizontal.circle")
        XCTAssertEqual(MenuBarModel.badgeText(120), "99+")
    }

    func testPortURL() {
        XCTAssertEqual(MenuBarModel.url(forPort: 3000)?.absoluteString, "http://localhost:3000")
    }

    func testDockBadgeCountsSessionsWaitingForTheUser() {
        var snap = snapshot
        XCTAssertEqual(DockModel.waitingSessionCount(snap), 1)
        snap.sessions.append(F.session("w", state: .waiting))
        snap.sessions.append(F.session("x", state: .archived))
        snap.approvals.append(F.approval("p2", session: "a"))
        snap.approvals.append(F.approval("p3", session: "w"))
        XCTAssertEqual(DockModel.waitingSessionCount(snap), 2, "one per session, archived ones ignored")
        XCTAssertEqual(DockModel.badgeLabel(snap), "2")
        XCTAssertNil(DockModel.badgeLabel(SystemSnapshot()))
    }

    func testDockMenuListsRecentVisibleSessions() {
        var snap = snapshot
        snap.sessions.append(F.session("c", updated: F.now + 10))
        XCTAssertEqual(DockModel.recentSessions(snap).map(\.id), ["c", "b", "a"])
        XCTAssertEqual(DockModel.recentSessions(snap, limit: 2).map(\.id), ["c", "b"])
    }

    func testSessionLabel() {
        XCTAssertEqual(SystemSessionLabel.text(F.session("abc", title: "Fix login", emoji: "🔐")), "🔐 Fix login")
        XCTAssertEqual(SystemSessionLabel.text(F.session("abc", title: "Fix login")), "Fix login")
        XCTAssertEqual(SystemSessionLabel.text(nil, id: "0123456789"), "01234567")
        XCTAssertEqual(SystemSessionLabel.folderName(F.session("a", cwd: "/w/tree", root: "/Users/me/app")), "app")
    }

    @MainActor
    func testSnapshotFromStore() {
        let store = LocalAgentStore.scripted { throw LocalClientError.notConnected }
        store.apply(.sessionChanged(F.session("a", title: "One")))
        store.apply(.taskChanged(F.task("t1", session: "a")))
        let approval = LocalApproval(id: "ap", callId: "c1", tool: "shell", summary: "Run", subject: "ls")
        store.apply(.event(LocalEvent(sessionId: "a", seq: 1, at: 0, agentPath: ["main"], body: .turnStarted(turnId: "t"))))
        store.apply(.event(LocalEvent(sessionId: "a", seq: 2, at: 0, agentPath: ["main"], body: .approvalRequested(turnId: "t", approval: approval))))
        let snap = store.systemSnapshot
        XCTAssertEqual(snap.sessions.map(\.id), ["a"])
        XCTAssertEqual(snap.tasks.map(\.id), ["t1"])
        XCTAssertEqual(snap.approvals.map(\.id), ["ap"])
        XCTAssertFalse(snap.isConnected)
        XCTAssertEqual(store.pendingApproval("ap", in: "a")?.subject, "ls")
        XCTAssertNil(store.pendingApproval("ap", in: "b"))
    }
}
#endif
