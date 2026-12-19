#if os(macOS)
import XCTest
@testable import D1V

final class VoiceSessionTests: XCTestCase {
    private func session(_ id: String, title: String, parent: String? = nil, updated: Int64, archived: Bool = false) -> LocalSessionInfo {
        LocalSessionInfo(id: id, title: title, cwd: "/tmp/p", parentId: parent, state: archived ? .archived : .idle,
                         model: "m", color: 0, lastSeq: 0, createdAt: 0, updatedAt: LocalMillis(updated))
    }

    func testTheRememberedSessionIsUsedAndOlderVoiceSessionsAreAdoptedOtherwise() {
        let sessions = [
            session("a", title: "Voice Control", updated: 10),
            session("b", title: "语音控制", updated: 30),
            session("c", title: "Fix the build", updated: 50),
            session("d", title: "Voice Control", updated: 40, archived: true),
        ]
        XCTAssertEqual(VoiceSession.current(in: sessions, storedId: "a")?.id, "a")
        // None remembered (or the remembered one is gone): the latest live voice session.
        XCTAssertEqual(VoiceSession.current(in: sessions, storedId: nil)?.id, "b")
        XCTAssertEqual(VoiceSession.current(in: sessions, storedId: "gone")?.id, "b")
        // The remembered one could not answer: a new one is started.
        XCTAssertNil(VoiceSession.current(in: sessions, storedId: ""))
    }

    func testVoiceSessionsAndWhatTheyStartedAreNotListedUnderProjects() {
        let sessions = [
            session("v", title: "Voice Control", updated: 1),
            session("sub", title: "Look up the weather", parent: "v", updated: 2),
            session("p", title: "Fix the build", updated: 3),
            session("child", title: "Run the tests", parent: "p", updated: 4),
        ]
        XCTAssertEqual(VoiceSession.listed(sessions, storedId: nil).map(\.id), ["p", "child"])
    }
}
#endif
