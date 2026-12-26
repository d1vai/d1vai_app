@testable import D1V
import XCTest

final class LocalProposedPlanTests: XCTestCase {
    func testTheTagsMustStandOnLinesOfTheirOwn() {
        let text = "Looked around.\n\n<proposed_plan>\n# Do it\n\n1. One\n</proposed_plan>\nBye"
        let plan = LocalProposedPlan(text)
        XCTAssertEqual(plan?.before, "Looked around.")
        XCTAssertEqual(plan?.plan, "# Do it\n\n1. One")
        XCTAssertEqual(plan?.after, "Bye")
        XCTAssertEqual(LocalProposedPlan.plain(text), "Looked around.\n\n# Do it\n\n1. One\nBye")
        XCTAssertNil(LocalProposedPlan("Use `<proposed_plan>` and `</proposed_plan>`."))
        XCTAssertNil(LocalProposedPlan("<proposed_plan>\nstill writing"))
        XCTAssertNil(LocalProposedPlan("<proposed_plan>\n\n</proposed_plan>"))
        XCTAssertEqual(LocalProposedPlan.plain("<proposed_plan>\nstill writing"), "still writing")
    }

    func testAPlanIsOpenUntilTheUserSaysSomething() {
        func item(_ seq: UInt64, _ kind: LocalTranscriptItem.Kind) -> LocalTranscriptItem {
            LocalTranscriptItem(seq: seq, at: 0, agentPath: ["main"], kind: kind)
        }
        let first = item(2, .assistant(turnId: "t1", text: "<proposed_plan>\na\n</proposed_plan>"))
        let second = item(4, .assistant(turnId: "t2", text: "<proposed_plan>\nb\n</proposed_plan>"))
        let ask = item(3, .message(source: .user, text: "shorter"))
        XCTAssertEqual([first].openPlanSeq, 2)
        XCTAssertNil([first, ask].openPlanSeq)
        XCTAssertEqual([first, ask, second].openPlanSeq, 4)
    }

    func testAnOlderDaemonLeavesPlanningOut() throws {
        let json = #"{"id":"s","title":"","cwd":"/","state":"idle","preset":"full_access","engine":"native","model":"m","color":0,"last_seq":0,"created_at":0,"updated_at":0"#
        let old = try JSONDecoder().decode(LocalSessionInfo.self, from: Data((json + "}").utf8))
        XCTAssertFalse(old.plan)
        let new = try JSONDecoder().decode(LocalSessionInfo.self, from: Data((json + #","plan":true}"#).utf8))
        XCTAssertTrue(new.plan)
        XCTAssertEqual(new.presetAfterPlan, .fullAccess)
    }
}
