#if os(macOS)
import XCTest
@testable import D1V

/// The actions under an answer work on the turn the answer belongs to.
final class LocalTurnAnswerTests: XCTestCase {
    private func ev(_ seq: UInt64, _ body: LocalEventBody, agent: [String] = ["main"]) -> LocalEvent {
        LocalEvent(sessionId: "s1", seq: seq, at: LocalMillis(seq) * 1000, agentPath: agent, body: body)
    }

    private func transcript() -> LocalTranscript {
        var transcript = LocalTranscript(sessionId: "s1")
        transcript.apply([
            ev(1, .message(source: .user, text: "hi")),
            ev(2, .turnStarted(turnId: "t1")),
            ev(3, .assistantText(turnId: "t1", text: "Hello.")),
            ev(4, .assistantText(turnId: "t1", text: "  How can I help?\n")),
            ev(5, .turnFinished(turnId: "t1", outcome: .completed, wrapUp: nil, usage: LocalUsage())),
            ev(6, .message(source: .user, text: "list files")),
            ev(7, .turnStarted(turnId: "t2")),
            ev(8, .assistantText(turnId: "t2", text: "From a helper."), agent: ["main", "helper"]),
            ev(9, .assistantText(turnId: "t2", text: "There are two files.")),
            ev(10, .turnFinished(turnId: "t2", outcome: .completed, wrapUp: nil, usage: LocalUsage())),
            ev(11, .message(source: .user, text: "and now?")),
            ev(12, .turnStarted(turnId: "t3")),
            ev(13, .assistantText(turnId: "t3", text: "Still working")),
        ])
        return transcript
    }

    func testRowsMapToTheTurnThatEndsThem() {
        let items = transcript().items
        let ends = LocalTurnAnswer.endSeqs(for: items)
        let bySeq = Dictionary(uniqueKeysWithValues: zip(items.map(\.seq), ends))
        XCTAssertNil(bySeq[1] ?? nil, "the user's message is not part of the answer")
        XCTAssertEqual(bySeq[3] ?? nil, 5)
        XCTAssertEqual(bySeq[5] ?? nil, 5)
        XCTAssertNil(bySeq[6] ?? nil)
        XCTAssertEqual(bySeq[9] ?? nil, 10)
        XCTAssertNil(bySeq[13] ?? nil, "a running turn has no actions yet")
    }

    func testAnswerTextIsTheMainAgentsTextOfThatTurn() {
        let items = transcript().items
        XCTAssertEqual(LocalTurnAnswer.text(endingAt: 5, in: items), "Hello.\n\nHow can I help?")
        XCTAssertEqual(LocalTurnAnswer.text(endingAt: 10, in: items), "There are two files.")
        XCTAssertEqual(LocalTurnAnswer.text(endingAt: 3, in: items), "", "not the end of a turn")
    }

    func testSpokenTextDropsMarkdown() {
        let text = "## Files\n\n- **api/** has `index.mjs`\n\n| a | b |\n|---|---|\n| 1 | 2 |\n\n```sh\nls -la\n```\nSee [the docs](https://example.com/x)."
        let spoken = LocalTurnAnswer.spoken(text)
        XCTAssertFalse(spoken.contains("ls -la"))
        XCTAssertFalse(spoken.contains("example.com"))
        XCTAssertNil(spoken.rangeOfCharacter(from: CharacterSet(charactersIn: "#*`|")))
        XCTAssertFalse(spoken.contains("---"))
        XCTAssertTrue(spoken.contains("Files") && spoken.contains("api/ has index.mjs") && spoken.contains("See the docs."))
    }

    func testForkFromHereSendsThePoint() throws {
        let encoder = LocalFrameEncoder.makeEncoder()
        let whole = try JSONSerialization.jsonObject(with: encoder.encode(LocalSessionsForkParams(sessionId: "s1"))) as? [String: Any]
        XCTAssertEqual(Set(whole?.keys.map { $0 } ?? []), ["session_id"], "an older daemon sees the same request as before")
        let partial = try JSONSerialization.jsonObject(with: encoder.encode(LocalSessionsForkParams(sessionId: "s1", throughSeq: 5))) as? [String: Any]
        XCTAssertEqual(partial?["through_seq"] as? Int, 5)
    }
}
#endif
