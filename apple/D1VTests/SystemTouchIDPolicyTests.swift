#if os(macOS)
import XCTest
@testable import D1V

/// When answering an approval needs Touch ID first.
final class SystemTouchIDPolicyTests: XCTestCase {
    private typealias F = SystemFixture
    private let home = "/Users/me"
    private let session = SystemFixture.session("a", cwd: "/Users/me/.d1v/worktrees/app-1", root: "/Users/me/app")

    private func approval(_ subject: String, localOnly: Bool = false) -> LocalApproval {
        F.approval("p", subject: subject, localOnly: localOnly).approval
    }

    private func requires(_ decision: LocalDecision, _ subject: String, enabled: Bool = true, localOnly: Bool = false,
                          session: LocalSessionInfo? = nil) -> Bool {
        ApprovalAuthenticationPolicy.requiresAuthentication(decision: decision, approval: approval(subject, localOnly: localOnly),
                                                            session: session ?? self.session, enabled: enabled, homeDirectory: home)
    }

    func testOffByDefaultMeansNever() {
        XCTAssertFalse(requires(.allowAlways, "rm -rf /", enabled: false))
    }

    func testAllowAlwaysAlwaysNeedsIt() {
        XCTAssertTrue(requires(.allowAlways, "npm test"))
    }

    func testRejectingNeverNeedsIt() {
        XCTAssertFalse(requires(.reject, "rm -rf /"))
        XCTAssertFalse(requires(.cancelled, "rm -rf /"))
    }

    func testCommandsInsideTheProjectDoNot() {
        XCTAssertFalse(requires(.allowOnce, "npm test"))
        XCTAssertFalse(requires(.allowOnce, "cat /Users/me/app/package.json"))
        XCTAssertFalse(requires(.allowOnce, "ls ./src ../app-1/src"), "relative paths that stay in the worktree")
        XCTAssertFalse(requires(.allowOnce, "swift test 2>/dev/null | tee /dev/stderr"))
        XCTAssertFalse(requires(.allowOnce, "curl https://example.com/a/b"))
        XCTAssertFalse(requires(.allowOnce, "/Users/me/.d1v/worktrees/app-1/script.sh"), "the worktree is the cwd")
    }

    func testPathsOutsideTheProjectDo() {
        XCTAssertTrue(requires(.allowOnce, "rm -rf ~/Documents"))
        XCTAssertTrue(requires(.allowOnce, "cat /etc/hosts"))
        XCTAssertTrue(requires(.allowOnce, "cp a.txt ../../other"))
        XCTAssertTrue(requires(.allowOnce, "echo x >>/Users/me/.zshrc"))
        XCTAssertTrue(requires(.allowOnce, "tool --out=/tmp/x"))
        XCTAssertTrue(requires(.allowOnce, "/Users/me/app-old/file.txt"), "a sibling whose name starts like the project")
    }

    func testDaemonFlaggedApprovalsDo() {
        XCTAssertTrue(requires(.allowOnce, "npm test", localOnly: true))
    }

    func testUnknownSessionOnlyChecksTheFlag() {
        XCTAssertFalse(ApprovalAuthenticationPolicy.requiresAuthentication(decision: .allowOnce, approval: approval("cat /etc/hosts"),
                                                                           session: nil, enabled: true, homeDirectory: home))
    }

    func testStandardize() {
        XCTAssertEqual(ApprovalAuthenticationPolicy.standardize("/a//b/./c/../d"), "/a/b/d")
        XCTAssertEqual(ApprovalAuthenticationPolicy.standardize("/../.."), "/")
        XCTAssertTrue(ApprovalAuthenticationPolicy.isInside("/a/b", root: "/a/"))
        XCTAssertFalse(ApprovalAuthenticationPolicy.isInside("/ab", root: "/a"))
    }
}
#endif
