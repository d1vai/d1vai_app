#if os(macOS)
import XCTest
@testable import D1V

/// The session's Background Tasks tab and the compact "task ended" row in the transcript.
final class SessionTasksTests: XCTestCase {
    private let now: LocalMillis = 1_765_000_000_000

    private func task(_ id: String, _ state: LocalTaskState, ended: LocalMillis? = nil) -> LocalTaskInfo {
        LocalTaskInfo(id: id, kind: .shell, title: id, origin: LocalOrigin(sessionId: "s", agentPath: ["main"]),
                      state: state, createdAt: now - 10_000, startedAt: now - 9_000, endedAt: ended)
    }

    func testSummarySplitsRunningFromFinishedAndCountsFailures() {
        let summary = SessionTaskSummary([
            task("old", .succeeded, ended: now - 5_000),
            task("run", .running),
            task("queued", .queued),
            task("bad", .failed, ended: now - 1_000),
            task("gone", .lost, ended: now - 3_000),
            task("stopped", .stopped, ended: now - 2_000),
        ])
        XCTAssertEqual(Set(summary.running.map(\.id)), ["run", "queued"])
        // Most recently ended first.
        XCTAssertEqual(summary.finished.map(\.id), ["bad", "stopped", "gone", "old"])
        XCTAssertEqual(summary.failedCount, 2)
        XCTAssertFalse(summary.isEmpty)
        XCTAssertTrue(SessionTaskSummary([]).isEmpty)
    }

    func testTaskNoteSplitsTitleStatusAndOutput() {
        let note = TaskNoteSummary("Background task \"在 Chrome 搜索 \"X\" (beta)\" (task_01a2) succeeded with exit code 0 after 0.1s.\n/tmp/a.html 11127\n/tmp/b.html 27419")
        XCTAssertEqual(note.title, "在 Chrome 搜索 \"X\" (beta)")
        XCTAssertEqual(note.status, "succeeded with exit code 0 after 0.1s")
        XCTAssertEqual(note.detail, "/tmp/a.html 11127\n/tmp/b.html 27419")
    }

    func testTaskNoteWithoutOutputOrKnownShape() {
        let plain = TaskNoteSummary("Background task \"Build\" (task_9) failed.")
        XCTAssertEqual(plain.title, "Build")
        XCTAssertEqual(plain.status, "failed")
        XCTAssertEqual(plain.detail, "")

        let other = TaskNoteSummary("Something else happened")
        XCTAssertNil(other.title)
        XCTAssertEqual(other.status, "Something else happened")
    }
}
#endif
