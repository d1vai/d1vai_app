#if os(macOS)
import UserNotifications
import XCTest
@testable import D1V

/// Which notifications a change deserves, and what their buttons do.
final class SystemNotificationPolicyTests: XCTestCase {
    private typealias F = SystemFixture
    private let background = SystemNotificationContext(appIsActive: false)

    private var before: SystemSnapshot {
        SystemSnapshot(sessions: [F.session("a", title: "Checkout", state: .running, emoji: "🛒"), F.session("b", state: .running)],
                       tasks: [F.task("ok", session: "a"), F.task("bad", session: "b"), F.task("stopped", session: "a"), F.task("lost", session: "a")],
                       approvals: [F.approval("old", session: "a")])
    }

    private var after: SystemSnapshot {
        SystemSnapshot(sessions: [F.session("a", title: "Checkout", state: .idle, emoji: "🛒", lastSeq: 9), F.session("b", state: .waiting)],
                       tasks: [F.task("ok", session: "a", state: .succeeded, exit: 0), F.task("bad", session: "b", state: .failed, exit: 2),
                               F.task("stopped", session: "a", state: .stopped), F.task("lost", session: "a", state: .lost)],
                       approvals: [F.approval("old", session: "a"), F.approval("new", session: "b", subject: "rm -rf build", summary: "Run a command")],
                       recaps: ["a": "Added the checkout page."])
    }

    func testEverythingThatHappenedInTheBackground() {
        let requests = SystemNotificationPolicy.requests(from: before, to: after, context: background)
        XCTAssertEqual(requests.map(\.identifier), ["approval.new", "turn.a.9", "task.ok", "task.bad", "task.lost"])
        XCTAssertEqual(requests.map(\.kind), [.approval, .turnFinished, .taskFinished, .taskFailed, .taskFailed])

        let approval = requests[0]
        XCTAssertEqual(approval.payload, SystemNotificationPayload(kind: .approval, sessionId: "b", approvalId: "new"))
        XCTAssertEqual(approval.body, "Run a command\nrm -rf build")
        XCTAssertEqual(approval.threadIdentifier, "ai.d1v.session.b")

        XCTAssertEqual(requests[1].subtitle, "🛒 Checkout")
        XCTAssertEqual(requests[1].body, "Added the checkout page.", "the turn's recap")
        XCTAssertEqual(requests[1].threadIdentifier, "ai.d1v.session.a")
        XCTAssertEqual(requests[3].payload.taskId, "bad")
        XCTAssertTrue(requests[3].body.contains("Task bad"))
    }

    func testFirstSnapshotAndReconnectsAreABaseline() {
        XCTAssertTrue(SystemNotificationPolicy.requests(from: nil, to: after, context: background).isEmpty)
        var disconnected = before
        disconnected.isConnected = false
        XCTAssertTrue(SystemNotificationPolicy.requests(from: disconnected, to: after, context: background).isEmpty)
    }

    func testNothingAboutTheSessionOnScreen() {
        let watchingB = SystemNotificationContext(appIsActive: true, visibleSessionId: "b")
        let requests = SystemNotificationPolicy.requests(from: before, to: after, context: watchingB)
        // In front: no "finished" notices at all, and nothing about session b.
        XCTAssertEqual(requests.map(\.identifier), ["task.lost"])

        let watchingA = SystemNotificationContext(appIsActive: true, visibleSessionId: "a")
        XCTAssertEqual(SystemNotificationPolicy.requests(from: before, to: after, context: watchingA).map(\.identifier),
                       ["approval.new", "task.bad"])
    }

    func testShouldNotifyRules() {
        let front = SystemNotificationContext(appIsActive: true, visibleSessionId: "a")
        XCTAssertFalse(SystemNotificationPolicy.shouldNotify(.approval, sessionId: "a", context: front))
        XCTAssertTrue(SystemNotificationPolicy.shouldNotify(.approval, sessionId: "b", context: front))
        XCTAssertFalse(SystemNotificationPolicy.shouldNotify(.turnFinished, sessionId: "b", context: front))
        XCTAssertFalse(SystemNotificationPolicy.shouldNotify(.taskFinished, sessionId: "b", context: front))
        XCTAssertTrue(SystemNotificationPolicy.shouldNotify(.taskFailed, sessionId: "b", context: front))
        XCTAssertTrue(SystemNotificationPolicy.shouldNotify(.turnFinished, sessionId: "a", context: background))
        let off = SystemNotificationContext(appIsActive: false, enabled: false)
        XCTAssertFalse(SystemNotificationPolicy.shouldNotify(.approval, sessionId: "a", context: off))
    }

    func testAnsweredApprovalsAreTakenBack() {
        var answered = after
        answered.approvals = [F.approval("new", session: "b")]
        XCTAssertEqual(SystemNotificationPolicy.resolvedApprovalIdentifiers(from: after, to: answered), ["approval.old"])
        XCTAssertTrue(SystemNotificationPolicy.resolvedApprovalIdentifiers(from: nil, to: answered).isEmpty)
    }

    func testPayloadRoundTrip() {
        let payload = SystemNotificationPayload(kind: .taskFailed, sessionId: "s1", taskId: "t1")
        let info: [AnyHashable: Any] = payload.userInfo.reduce(into: [:]) { $0[$1.key] = $1.value }
        XCTAssertEqual(SystemNotificationPayload(userInfo: info), payload)
        XCTAssertNil(SystemNotificationPayload(userInfo: [:]))
        XCTAssertNil(SystemNotificationPayload(userInfo: ["d1v.kind": "nope", "d1v.session": "s"]))
    }

    func testButtonsAndClicksMapToActions() {
        let approval = SystemNotificationPayload(kind: .approval, sessionId: "s", approvalId: "ap")
        XCTAssertEqual(SystemNotificationPolicy.response(actionIdentifier: SystemNotificationAction.allowOnce, payload: approval),
                       .respond(sessionId: "s", approvalId: "ap", decision: .allowOnce))
        XCTAssertEqual(SystemNotificationPolicy.response(actionIdentifier: SystemNotificationAction.reject, payload: approval),
                       .respond(sessionId: "s", approvalId: "ap", decision: .reject))
        XCTAssertEqual(SystemNotificationPolicy.response(actionIdentifier: SystemNotificationAction.rejectWithNote, payload: approval,
                                                         userText: "  Use the existing button  "),
                       .respond(sessionId: "s", approvalId: "ap", decision: .reject, feedback: "Use the existing button"))
        XCTAssertEqual(SystemNotificationPolicy.response(actionIdentifier: SystemNotificationAction.rejectWithNote, payload: approval, userText: " \n"),
                       .respond(sessionId: "s", approvalId: "ap", decision: .reject), "an empty note is a plain rejection")
        XCTAssertEqual(SystemNotificationPolicy.response(actionIdentifier: SystemNotificationAction.allowOnce, payload: approval, userText: "ignored"),
                       .respond(sessionId: "s", approvalId: "ap", decision: .allowOnce), "only a rejection carries a note")
        XCTAssertEqual(SystemNotificationPolicy.response(actionIdentifier: SystemNotificationAction.open, payload: approval), .openSession("s"))
        XCTAssertEqual(SystemNotificationPolicy.response(actionIdentifier: SystemNotificationAction.dismiss, payload: approval), SystemNotificationResponse.none)
        let task = SystemNotificationPayload(kind: .taskFailed, sessionId: "s", taskId: "t")
        XCTAssertEqual(SystemNotificationPolicy.response(actionIdentifier: SystemNotificationAction.allowOnce, payload: task), .openSession("s"),
                       "an approval button on another kind only opens the session")
        XCTAssertEqual(SystemNotificationPolicy.response(actionIdentifier: SystemNotificationAction.open, payload: nil), SystemNotificationResponse.none)
    }

    func testCategoriesAndActionIdentifiers() {
        XCTAssertEqual(SystemNotificationAction.open, UNNotificationDefaultActionIdentifier)
        XCTAssertEqual(SystemNotificationAction.dismiss, UNNotificationDismissActionIdentifier)
        let categories = SystemNotificationController.categories
        XCTAssertEqual(categories.first { $0.identifier == SystemNotificationKind.approval.rawValue }?.actions.map(\.identifier),
                       [SystemNotificationAction.allowOnce, SystemNotificationAction.reject, SystemNotificationAction.rejectWithNote])
        XCTAssertEqual(categories.first { $0.identifier == SystemNotificationKind.taskFailed.rawValue }?.actions.count, 0)
        XCTAssertEqual(Set(SystemNotificationKind.allCases.map(\.rawValue)).count, 4)
    }
}
#endif
