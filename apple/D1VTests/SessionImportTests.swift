#if os(macOS)
import XCTest
@testable import D1V

final class SessionImportTests: XCTestCase {
    func testCandidatesSayWhetherTheyWantAnImport() throws {
        let json = Data("""
        {"candidates":[
          {"source_id":"a","title":"New one","cwd":"/w","updated_at":3},
          {"source_id":"b","title":"Imported","cwd":"/w","updated_at":2,"session_id":"ses_1","new_messages":0},
          {"source_id":"c","title":"Grew","cwd":"/w","updated_at":1,"session_id":"ses_2","new_messages":4}
        ]}
        """.utf8)
        let candidates = try JSONDecoder().decode(LocalImportScanResult.self, from: json).candidates
        XCTAssertEqual(candidates.map(\.wantsImport), [true, false, true])
        XCTAssertEqual(candidates.map(\.hasNew), [false, false, true])
        XCTAssertEqual(candidates[2].sessionId, "ses_2")
    }

    func testParamsUseTheDaemonsNames() throws {
        let params = LocalSessionsImportParams(source: .claudeCode, sourceIds: ["a"], model: "m")
        let object = try JSONSerialization.jsonObject(with: JSONEncoder().encode(params)) as? [String: Any]
        XCTAssertEqual(object?["source"] as? String, "claude_code")
        XCTAssertEqual(object?["source_ids"] as? [String], ["a"])
    }

    func testTheSummaryCountsEachOutcomeAndPointsAtTheFirstSession() throws {
        let json = Data("""
        {"results":[
          {"source_id":"a","status":"unchanged","session_id":"ses_0"},
          {"source_id":"b","status":"created","session_id":"ses_1","messages":20},
          {"source_id":"c","status":"updated","session_id":"ses_2","messages":4},
          {"source_id":"d","status":"failed","error":"nothing to import"}
        ]}
        """.utf8)
        var summary = SessionImportSummary()
        summary.add(try JSONDecoder().decode(LocalSessionsImportResult.self, from: json).results)
        XCTAssertEqual([summary.created, summary.updated, summary.unchanged, summary.failed], [1, 1, 1, 1])
        XCTAssertEqual(summary.newMessages, 4)
        XCTAssertEqual(summary.firstSession, "ses_1")
        XCTAssertEqual(summary.lastError, "nothing to import")
    }
}
#endif
