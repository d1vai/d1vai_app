#if os(macOS)
import XCTest
@testable import D1V

/// Detecting and reading the `<background-result>` envelope a background task (a subagent) sends
/// to the session that started it. The inner shape is not fixed, so several are tried.
final class LocalBackgroundResultTests: XCTestCase {
    func testDetectsOnlyTheEnvelope() {
        XCTAssertTrue(LocalBackgroundResult.isEnvelope("<background-result>done</background-result>"))
        XCTAssertTrue(LocalBackgroundResult.isEnvelope("\n  <background-result agent=\"explore#2\">x</background-result>"))
        XCTAssertTrue(LocalBackgroundResult.isEnvelope("<background-result\ntask_id=\"k1\">x"))
        XCTAssertFalse(LocalBackgroundResult.isEnvelope("Here is a <background-result>x</background-result>"), "only at the start")
        XCTAssertFalse(LocalBackgroundResult.isEnvelope("<background-results>x</background-results>"))
        XCTAssertFalse(LocalBackgroundResult.isEnvelope("<background-result-x>"))
        XCTAssertFalse(LocalBackgroundResult.isEnvelope("background-result"))
        XCTAssertFalse(LocalBackgroundResult.isEnvelope(""))
        XCTAssertNil(LocalBackgroundResult.parse("Plain message"))
    }

    func testReadsAttributes() throws {
        let result = try XCTUnwrap(LocalBackgroundResult.parse("""
        <background-result task_id="task_explore" agent="explore#2" status='completed'>
        Found **three** places &amp; one test.
        </background-result>
        """))
        XCTAssertEqual(result, LocalBackgroundResult(name: "explore#2", taskId: "task_explore", status: "completed",
                                                     body: "Found **three** places & one test."))
    }

    func testReadsChildElements() throws {
        let result = try XCTUnwrap(LocalBackgroundResult.parse("""
        <background-result>
          <task-id>k9</task-id>
          <subagent>review#1</subagent>
          <status>failed</status>
          <result>The <title> tag is missing.
        Line two.</result>
        </background-result>
        """))
        XCTAssertEqual(result.taskId, "k9")
        XCTAssertEqual(result.name, "review#1")
        XCTAssertEqual(result.status, "failed")
        XCTAssertEqual(result.body, "The <title> tag is missing.\nLine two.", "markup inside the result is not read as metadata")
    }

    func testAttributesWinAndLeftoverTextIsTheBody() throws {
        let result = try XCTUnwrap(LocalBackgroundResult.parse("""
        <background-result name="outer"><name>inner</name>
        Plain body text.
        """))
        XCTAssertEqual(result.name, "outer")
        XCTAssertEqual(result.body, "Plain body text.", "a missing closing tag still yields the body")
    }

    func testFallsBackWithoutNameOrBody() throws {
        let bare = try XCTUnwrap(LocalBackgroundResult.parse("<background-result></background-result>"))
        XCTAssertEqual(bare, LocalBackgroundResult(body: ""))
        let task = try XCTUnwrap(LocalBackgroundResult.parse(#"<background-result task="k1" id="x">ok</background-result>"#))
        XCTAssertNil(task.name)
        XCTAssertEqual(task.taskId, "k1", "`task` is read before `id`")
        XCTAssertEqual(task.body, "ok")
        let truncated = try XCTUnwrap(LocalBackgroundResult.parse("<background-result agent=\"a\""))
        XCTAssertEqual(truncated.body, "")
    }

    func testAttributeParsing() {
        XCTAssertEqual(LocalBackgroundResult.attributes(in: #" Agent-Name="x y" state=done  id='1' "#),
                       ["agent_name": "x y", "state": "done", "id": "1"])
        XCTAssertEqual(LocalBackgroundResult.attributes(in: ""), [:])
    }

    // MARK: <session-idle>

    func testReadsAnIdleNotice() throws {
        let notice = try XCTUnwrap(LocalSessionIdleNotice.parse("""
        <session-idle session="ses_b" title="Say &quot;hi&quot;" state="idle" outcome="completed">
        Session ses_b ("Say &quot;hi&quot;") ended its turn and is idle.
        </session-idle>
        """))
        XCTAssertEqual(notice, LocalSessionIdleNotice(sessionId: "ses_b", title: "Say \"hi\"", state: .idle, outcome: "completed"))
    }

    func testReadsADeletedNotice() throws {
        let notice = try XCTUnwrap(LocalSessionIdleNotice.parse(#"<session-idle session="ses_b" title="Old" state="deleted">\nwas archived\n</session-idle>"#))
        XCTAssertEqual(notice.state, .deleted)
        XCTAssertNil(notice.outcome)
        XCTAssertEqual(notice.title, "Old")
    }

    func testOnlyIdleNoticesWithASessionParse() {
        XCTAssertNil(LocalSessionIdleNotice.parse("Plain message"))
        XCTAssertNil(LocalSessionIdleNotice.parse("<session-idle title=\"x\">no session</session-idle>"))
        XCTAssertNil(LocalSessionIdleNotice.parse("<session-idler session=\"s\">"))
        XCTAssertNil(LocalSessionIdleNotice.parse("see <session-idle session=\"s\">"))
        XCTAssertNil(LocalBackgroundResult.parse("<session-idle session=\"s\" state=\"idle\">x</session-idle>"))
        // An unknown state reads as idle rather than dropping the notice.
        XCTAssertEqual(LocalSessionIdleNotice.parse("<session-idle session=\"s\" state=\"napping\">")?.state, .idle)
    }
}
#endif
