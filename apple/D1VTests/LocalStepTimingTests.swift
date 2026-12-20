#if os(macOS)
import XCTest
@testable import D1V

/// How long steps took: the steps of a turn's step list (from the times of its updates), step
/// groups (from their tool calls), whole turns, and how durations are written.
final class LocalStepTimingTests: XCTestCase {
    private let sid = "s1"
    private let second: LocalMillis = 1_000

    private func ev(_ seq: UInt64, _ body: LocalEventBody, at seconds: LocalMillis, agent: [String] = ["main"]) -> LocalEvent {
        LocalEvent(sessionId: sid, seq: seq, at: seconds * second, agentPath: agent, body: body)
    }

    private func todo(_ seq: UInt64, at seconds: LocalMillis, turn: String = "t1", _ steps: [(String, LocalTodoStatus)]) -> LocalEvent {
        ev(seq, .todo(turnId: turn, items: steps.map { LocalTodoItem(content: $0.0, status: $0.1) }), at: seconds)
    }

    private func plans(_ transcript: LocalTranscript) -> [LocalTodoList] {
        transcript.items.compactMap { item in
            if case .plan(let list) = item.kind { return list }
            return nil
        }
    }

    /// A plan whose steps go pending → in progress → completed, one skipping "in progress".
    private func planEvents() -> [LocalEvent] {
        [
            ev(1, .message(source: .user, text: "go"), at: 0),
            ev(2, .turnStarted(turnId: "t1"), at: 1),
            todo(3, at: 10, [("Read", .inProgress), ("Edit", .pending), ("Test", .pending)]),
            ev(4, .toolCall(turnId: "t1", callId: "c1", name: "read", arguments: ["path": "a.txt"]), at: 12),
            ev(5, .toolResult(turnId: "t1", callId: "c1", status: .ok, output: "", detail: nil), at: 14),
            todo(6, at: 40, [("Read", .completed), ("Edit", .inProgress), ("Test", .pending)]),
            todo(7, at: 100, [("Read", .completed), ("Edit", .completed), ("Test", .pending)]),
            // "Test" was never seen in progress: timed from the step before it.
            todo(8, at: 130, [("Read", .completed), ("Edit", .completed), ("Test", .completed)]),
            ev(9, .turnFinished(turnId: "t1", outcome: .completed, wrapUp: nil, usage: LocalUsage(inputTokens: 13_000, outputTokens: 74)), at: 133),
        ]
    }

    func testStepDurationsFromSuccessiveLists() throws {
        var transcript = LocalTranscript(sessionId: sid)
        transcript.apply(planEvents())
        let lists = plans(transcript)
        XCTAssertEqual(lists.count, 1, "one card per turn, updated in place")
        let list = try XCTUnwrap(lists.first)
        XCTAssertEqual(list, transcript.todo)
        XCTAssertEqual(list.items.map(\.status), [.completed, .completed, .completed])
        let later: LocalMillis = 9_999 * second
        XCTAssertEqual(list.duration(of: 0, now: later), 30 * second)
        XCTAssertEqual(list.duration(of: 1, now: later), 60 * second)
        XCTAssertEqual(list.duration(of: 2, now: later), 30 * second)
        XCTAssertEqual(list.endedAt, 133 * second)
        XCTAssertFalse(list.isTicking)

        // The card sits where the turn first wrote its steps, before the read that followed.
        let planRow = try XCTUnwrap(transcript.items.firstIndex { if case .plan = $0.kind { return true }; return false })
        XCTAssertEqual(transcript.items[planRow].seq, 3)
        XCTAssertEqual(transcript.items.map(\.seq), [1, 3, 4, 9])
    }

    func testInProgressStepTicksUntilTheTurnEnds() throws {
        var transcript = LocalTranscript(sessionId: sid)
        transcript.apply(Array(planEvents().prefix(6)))
        var list = try XCTUnwrap(transcript.todo)
        XCTAssertTrue(list.isTicking)
        XCTAssertEqual(list.duration(of: 1, now: 52 * second), 12 * second, "the step in progress counts up to now")
        XCTAssertNil(list.duration(of: 2, now: 52 * second), "a pending step has no time")

        // Interrupted: the step in progress stops counting at the turn's end.
        transcript.apply(ev(7, .turnFinished(turnId: "t1", outcome: .interrupted, wrapUp: nil, usage: LocalUsage()), at: 70))
        list = try XCTUnwrap(plans(transcript).first)
        XCTAssertEqual(list.endedAt, 70 * second)
        XCTAssertFalse(list.isTicking)
        XCTAssertEqual(list.duration(of: 1, now: 9_999 * second), 30 * second)
        XCTAssertEqual(transcript.todo, list)
    }

    func testStepCompletedInTheFirstListHasNoTime() throws {
        var transcript = LocalTranscript(sessionId: sid)
        transcript.apply([
            ev(1, .turnStarted(turnId: "t1"), at: 0),
            todo(2, at: 5, [("Plan", .completed), ("Build", .inProgress)]),
            todo(3, at: 25, [("Plan", .completed), ("Build", .completed), ("Ship", .completed)]),
        ])
        let list = try XCTUnwrap(transcript.todo)
        XCTAssertEqual(list.duration(of: 0, now: 100 * second), 0)
        XCTAssertNil(LocalDurationFormat.shown(list.duration(of: 0, now: 100 * second)), "under a second is not shown")
        XCTAssertEqual(list.duration(of: 1, now: 100 * second), 20 * second)
        // Completed together with the step before it: nothing measurable.
        XCTAssertEqual(list.duration(of: 2, now: 100 * second), 0)
    }

    /// Replaying the log (after a relaunch, in other batches, with duplicates, out of order)
    /// gives the same times.
    func testReplayIsDeterministic() {
        let events = planEvents()
        var once = LocalTranscript(sessionId: sid)
        once.apply(events)

        var oneByOne = LocalTranscript(sessionId: sid)
        for event in events { oneByOne.apply(event) }
        oneByOne.apply(events)
        XCTAssertEqual(oneByOne, once)

        var shuffled = LocalTranscript(sessionId: sid)
        shuffled.apply(Array(events.reversed()))
        XCTAssertEqual(shuffled.items, once.items)
        XCTAssertEqual(shuffled.todo, once.todo)

        var resumed = LocalTranscript(sessionId: sid)
        resumed.apply(Array(events.prefix(5)))
        resumed.apply(Array(events.dropFirst(3)))
        XCTAssertEqual(resumed.items, once.items)
    }

    /// A later turn gets its own card; finished steps carried over keep their times, and a step
    /// still open from the earlier turn starts again with the new one.
    func testANewTurnGetsItsOwnCard() throws {
        var transcript = LocalTranscript(sessionId: sid)
        transcript.apply(Array(planEvents().prefix(6)))
        transcript.apply([
            ev(7, .turnFinished(turnId: "t1", outcome: .interrupted, wrapUp: nil, usage: LocalUsage()), at: 50),
            ev(8, .message(source: .user, text: "go on"), at: 200),
            ev(9, .turnStarted(turnId: "t2"), at: 201),
            todo(10, at: 205, turn: "t2", [("Read", .completed), ("Edit", .inProgress), ("Test", .pending)]),
        ])
        let lists = plans(transcript)
        XCTAssertEqual(lists.map(\.turnId), ["t1", "t2"])
        XCTAssertEqual(lists[0].endedAt, 50 * second)
        XCTAssertEqual(lists[1].duration(of: 0, now: 300 * second), 30 * second, "a finished step keeps its time")
        XCTAssertEqual(lists[1].duration(of: 1, now: 215 * second), 10 * second, "the open step restarts with the turn")
        XCTAssertTrue(lists[1].isTicking)
    }

    func testTurnDuration() throws {
        var transcript = LocalTranscript(sessionId: sid)
        transcript.apply(planEvents())
        XCTAssertNil(transcript.runningTurnStartedAt)
        let end = try XCTUnwrap(transcript.items.last)
        XCTAssertEqual(end.turnDuration, 132 * second)
        XCTAssertEqual(LocalAgentStyle.turnDetail(duration: end.turnDuration, usage: LocalUsage(inputTokens: 13_000, outputTokens: 74)),
                       "2m 12s · 13,074 tokens")
        XCTAssertEqual(LocalAgentStyle.turnDetail(duration: 400, usage: LocalUsage()), nil)

        var running = LocalTranscript(sessionId: sid)
        running.apply(Array(planEvents().prefix(4)))
        XCTAssertEqual(running.runningTurnStartedAt, 1 * second)
    }

    // MARK: Step groups

    func testGroupDurationAndSingleNames() throws {
        var transcript = LocalTranscript(sessionId: sid)
        transcript.apply([
            ev(1, .message(source: .user, text: "go"), at: 0),
            ev(2, .turnStarted(turnId: "t1"), at: 0),
            ev(3, .reasoning(turnId: "t1", text: "hm"), at: 4),
            ev(4, .toolCall(turnId: "t1", callId: "c1", name: "read", arguments: ["path": "docs/desktop-key-guide.png"]), at: 5),
            ev(5, .toolResult(turnId: "t1", callId: "c1", status: .ok, output: "", detail: nil), at: 6),
            ev(6, .toolCall(turnId: "t1", callId: "c2", name: "shell", arguments: ["command": "npm test"]), at: 7),
            ev(7, .toolResult(turnId: "t1", callId: "c2", status: .error, output: "1 failed", detail: nil), at: 52),
        ])
        let segment = try XCTUnwrap(transcript.segments.last)
        XCTAssertTrue(segment.isStepGroup)
        let group = LocalStepGroup(items: transcript.items[segment.range], previousAt: transcript.items[segment.range.lowerBound - 1].at)
        XCTAssertEqual(group.summary, "Read desktop-key-guide.png, ran npm test, and thought")
        XCTAssertEqual(group.fullSummary, "Read desktop-key-guide.png, ran npm test, and thought (1 failed)")
        XCTAssertEqual(group.startedAt, 0, "a leading thought began with the row before it")
        XCTAssertEqual(group.duration, 52 * second)
        XCTAssertEqual(LocalDurationFormat.shown(group.duration), "52s")

        guard case .tool(let call) = transcript.items.last?.kind else { return XCTFail("expected a tool row") }
        XCTAssertEqual(call.finishedAt, 52 * second)
    }

    func testLongOrMultilineCommandsAndFoldersAreNotNamed() {
        func summary(_ arguments: JSONValue, _ name: String) -> String {
            var transcript = LocalTranscript(sessionId: sid)
            transcript.apply([
                ev(1, .turnStarted(turnId: "t1"), at: 0),
                ev(2, .toolCall(turnId: "t1", callId: "c1", name: name, arguments: arguments), at: 1),
                ev(3, .toolResult(turnId: "t1", callId: "c1", status: .ok, output: "", detail: nil), at: 2),
            ])
            return LocalStepGroup(items: transcript.items, previousAt: nil).summary
        }
        XCTAssertEqual(summary(["command": "cargo build --release --timings --features all,extra,more"], "shell"), "Ran a command")
        XCTAssertEqual(summary(["command": "cd src\nls"], "shell"), "Ran a command")
        XCTAssertEqual(summary(["path": "."], "read"), "Read a file")
        XCTAssertEqual(summary(["path": "src/main.rs"], "read"), "Read main.rs")
    }

    // MARK: Format

    func testCompactDurations() {
        XCTAssertEqual(LocalDurationFormat.compact(0), "0s")
        XCTAssertEqual(LocalDurationFormat.compact(42_400), "42s")
        XCTAssertEqual(LocalDurationFormat.compact(60_000), "1m 00s")
        XCTAssertEqual(LocalDurationFormat.compact(185_000), "3m 05s")
        XCTAssertEqual(LocalDurationFormat.compact(867_000), "14m 27s")
        XCTAssertEqual(LocalDurationFormat.compact(3_720_000), "1h 02m")
        XCTAssertEqual(LocalDurationFormat.compact(-5_000), "0s")
        XCTAssertNil(LocalDurationFormat.shown(999))
        XCTAssertNil(LocalDurationFormat.shown(nil))
        XCTAssertEqual(LocalDurationFormat.shown(1_000), "1s")
    }
}
#endif
