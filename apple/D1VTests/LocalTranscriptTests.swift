#if os(macOS)
import XCTest
@testable import D1V

/// The pure reducers behind the workbench: transcript, session list, task board.
final class LocalTranscriptTests: XCTestCase {
    private let sid = "s1"

    private func ev(_ seq: UInt64, _ body: LocalEventBody, agent: [String] = ["main"]) -> LocalEvent {
        LocalEvent(sessionId: sid, seq: seq, at: LocalMillis(seq) * 1000, agentPath: agent, body: body)
    }

    /// A short turn: message, tool call and result, approval, todo, text, finish.
    private func turn() -> [LocalEvent] {
        let approval = LocalApproval(id: "a1", callId: "c2", tool: "edit_file", summary: "Edit x", subject: "x.ts", diff: "+a", grantPattern: "*.ts")
        return [
            ev(1, .message(source: .user, text: "do it")),
            ev(2, .turnStarted(turnId: "t1")),
            ev(3, .toolCall(turnId: "t1", callId: "c1", name: "run", arguments: ["command": "ls"])),
            ev(4, .toolResult(turnId: "t1", callId: "c1", status: .ok, output: "a b", detail: nil)),
            ev(5, .toolCall(turnId: "t1", callId: "c2", name: "edit_file", arguments: ["path": "x.ts"])),
            ev(6, .approvalRequested(turnId: "t1", approval: approval)),
            ev(7, .todo(turnId: "t1", items: [LocalTodoItem(content: "edit", status: .inProgress)])),
        ]
    }

    /// A message from another session keeps its sender and title; an idle notice stays a system
    /// message the view shows compactly; bus tool calls read as "sent to" rows.
    func testSessionBusMessagesAndCalls() throws {
        var transcript = LocalTranscript(sessionId: sid)
        let notice = #"<session-idle session="s2" title="Helper" state="idle" outcome="completed">\nidle\n</session-idle>"#
        transcript.apply([
            ev(1, .message(source: .session(sessionId: "s2", title: "Helper"), text: "What is 2+2?")),
            ev(2, .turnStarted(turnId: "t1")),
            ev(3, .toolCall(turnId: "t1", callId: "c1", name: "sessions_list", arguments: [:])),
            ev(4, .toolResult(turnId: "t1", callId: "c1", status: .ok, output: "1 other session:",
                              detail: ["sessions": [["id": "s2", "title": "Helper", "state": "idle"]]])),
            ev(5, .toolCall(turnId: "t1", callId: "c2", name: "session_send", arguments: ["to": "s2", "message": "It is 4."])),
        ])
        XCTAssertEqual(transcript.items.map(\.seq), [1, 3, 5])
        guard case let .message(source, text) = transcript.items[0].kind else { return XCTFail("expected message") }
        XCTAssertEqual(source, .session(sessionId: "s2", title: "Helper"))
        XCTAssertFalse(source.canAuthorize)
        XCTAssertEqual(text, "What is 2+2?")
        XCTAssertNil(LocalSessionIdleNotice.parse(text))

        guard case .tool(let list) = transcript.items[1].kind else { return XCTFail("expected tool row") }
        XCTAssertEqual(list.sessionBus, .list(count: 1))
        guard case .tool(let pending) = transcript.items[2].kind else { return XCTFail("expected tool row") }
        XCTAssertEqual(pending.sessionBus, .send(to: "s2", title: nil, delivery: .pending, message: "It is 4."))

        transcript.apply([
            ev(6, .toolResult(turnId: "t1", callId: "c2", status: .ok, output: "Delivered",
                              detail: ["to": "s2", "to_title": "Helper", "delivery": "queued", "notify_when_idle": true])),
            ev(7, .turnFinished(turnId: "t1", outcome: .completed, wrapUp: nil, usage: LocalUsage())),
            ev(8, .message(source: .system, text: notice)),
        ])
        guard case .tool(let sent) = transcript.items[2].kind else { return XCTFail("expected tool row") }
        XCTAssertEqual(sent.sessionBus, .send(to: "s2", title: "Helper", delivery: .queued, message: "It is 4."))
        guard case let .message(.system, noticeText) = transcript.items.last?.kind else { return XCTFail("expected notice") }
        XCTAssertEqual(LocalSessionIdleNotice.parse(noticeText), LocalSessionIdleNotice(sessionId: "s2", title: "Helper", state: .idle, outcome: "completed"))
    }

    func testSessionBusCallsWithoutAMessageOrThatFailed() {
        let subscribe = LocalToolCallEntry(callId: "c", turnId: "t", name: "session_send", arguments: ["to": "s3", "notify_when_idle": true],
                                           result: .init(status: .ok, output: "ok", detail: ["to": "s3", "to_title": "Build", "delivery": "subscribed"]))
        XCTAssertEqual(subscribe.sessionBus, .send(to: "s3", title: "Build", delivery: .subscribed, message: nil))
        let refused = LocalToolCallEntry(callId: "c", turnId: "t", name: "session_send", arguments: ["to": "ses_nope", "message": "hi"],
                                         result: .init(status: .error, output: "No session", detail: nil))
        XCTAssertEqual(refused.sessionBus, .send(to: "ses_nope", title: nil, delivery: .failed, message: "hi"))
        let other = LocalToolCallEntry(callId: "c", turnId: "t", name: "read", arguments: [:], result: nil)
        XCTAssertNil(other.sessionBus)
        XCTAssertEqual(LocalToolCallEntry(callId: "c", turnId: "t", name: "sessions_list", arguments: [:], result: nil).sessionBus, .list(count: nil))
    }

    func testReducesATurn() {
        var transcript = LocalTranscript(sessionId: sid)
        transcript.apply(turn())
        XCTAssertEqual(transcript.lastSeq, 7)
        XCTAssertEqual(transcript.runningTurnId, "t1")
        // turn_started adds no row; the step list is a row of its own; the call and its result share one row.
        XCTAssertEqual(transcript.items.map(\.seq), [1, 3, 5, 6, 7])
        guard case .tool(let ls) = transcript.items[1].kind else { return XCTFail("expected tool row") }
        XCTAssertEqual(ls.name, "run")
        XCTAssertEqual(ls.subject, "ls")
        XCTAssertEqual(ls.result?.output, "a b")
        XCTAssertFalse(ls.isRunning)
        guard case .tool(let edit) = transcript.items[2].kind else { return XCTFail("expected tool row") }
        XCTAssertTrue(edit.isRunning)
        XCTAssertEqual(transcript.pendingApprovals.map(\.approval.id), ["a1"])
        XCTAssertEqual(transcript.todo?.items.first?.status, .inProgress)

        transcript.apply([
            ev(8, .approvalResolved(approvalId: "a1", decision: .allowOnce, by: .user)),
            ev(9, .toolResult(turnId: "t1", callId: "c2", status: .ok, output: "edited", detail: ["path": "x.ts", "diff": "--- a\n+++ b\n+new\n-old\n+more"])),
            ev(10, .todo(turnId: "t1", items: [LocalTodoItem(content: "edit", status: .completed)])),
            ev(11, .assistantText(turnId: "t1", text: "Done")),
            ev(12, .turnFinished(turnId: "t1", outcome: .completed, wrapUp: LocalWrapUp(recap: "All good", actions: ["Ship"]), usage: LocalUsage())),
        ])
        XCTAssertTrue(transcript.pendingApprovals.isEmpty)
        guard case .approval(let resolved) = transcript.items[3].kind else { return XCTFail("expected approval row") }
        XCTAssertEqual(resolved.decision, .allowOnce)
        XCTAssertEqual(resolved.decidedBy, .user)
        XCTAssertNil(transcript.runningTurnId)
        XCTAssertEqual(transcript.todo?.completedCount, 1, "the step list is replaced, not merged")
        XCTAssertEqual(transcript.latestWrapUp?.actions, ["Ship"])
        XCTAssertEqual(transcript.changes.map(\.path), ["x.ts"])
        XCTAssertEqual(transcript.changes.first?.stats.added, 2)
        XCTAssertEqual(transcript.changes.first?.stats.removed, 1)
    }

    func testDuplicateEventsAfterReconnectAreDropped() {
        var transcript = LocalTranscript(sessionId: sid)
        transcript.apply(turn())
        let before = transcript
        // The replay after a reconnect, and the same events through the all-sessions subscription.
        transcript.apply(turn())
        transcript.apply(turn()[3])
        XCTAssertEqual(transcript, before)
        XCTAssertFalse(transcript.apply(turn()[0]))
    }

    func testEventsAheadOfAGapWaitUntilItIsFilled() {
        var transcript = LocalTranscript(sessionId: sid)
        let events = turn()
        // The live subscription delivers 6 and 7 before the replay of 1…5 arrives.
        XCTAssertFalse(transcript.apply(events[5]))
        XCTAssertFalse(transcript.apply(events[6]))
        XCTAssertTrue(transcript.hasGap)
        XCTAssertEqual(transcript.lastSeq, 0)
        XCTAssertTrue(transcript.items.isEmpty)
        transcript.apply(Array(events[0..<5]))
        XCTAssertFalse(transcript.hasGap)
        XCTAssertEqual(transcript.lastSeq, 7)
        XCTAssertEqual(transcript.pendingApprovals.count, 1)
        var inOrder = LocalTranscript(sessionId: sid)
        inOrder.apply(events)
        XCTAssertEqual(transcript, inOrder)
    }

    func testEventsOfOtherSessionsAreIgnored() {
        var transcript = LocalTranscript(sessionId: sid)
        XCTAssertFalse(transcript.apply(LocalEvent(sessionId: "s2", seq: 1, at: 0, body: .error(message: "x"))))
        XCTAssertEqual(transcript.lastSeq, 0)
    }

    func testUnknownEventTypesAdvanceTheSequence() {
        var transcript = LocalTranscript(sessionId: sid)
        transcript.apply([ev(1, .message(source: .user, text: "hi")), ev(2, .unknown(type: "file_snapshot")), ev(3, .assistantText(turnId: "t1", text: "yo"))])
        XCTAssertEqual(transcript.lastSeq, 3)
        XCTAssertEqual(transcript.unknownEventCount, 1)
        XCTAssertEqual(transcript.items.map(\.seq), [1, 3])
    }

    func testDeltasThenEventMergeIntoOneMessage() {
        var transcript = LocalTranscript(sessionId: sid)
        transcript.apply(ev(1, .turnStarted(turnId: "t1")))
        transcript.apply(LocalStreamDelta(sessionId: sid, turnId: "t1", text: "Hel"))
        transcript.apply(LocalStreamDelta(sessionId: sid, turnId: "t1", text: "lo"))
        transcript.apply(LocalStreamDelta(sessionId: sid, turnId: "t1", channel: .reasoning, text: "think"))
        transcript.apply(LocalStreamDelta(sessionId: sid, turnId: "t1", agentPath: ["main", "explore#2"], text: "sub"))
        XCTAssertEqual(transcript.live.map(\.text), ["Hello", "think", "sub"])
        // The complete text arrives as an event: the live copy goes, the event's text stays.
        transcript.apply(ev(2, .assistantText(turnId: "t1", text: "Hello")))
        XCTAssertEqual(transcript.live.map(\.text), ["think", "sub"])
        transcript.apply(ev(3, .reasoning(turnId: "t1", text: "think")))
        XCTAssertEqual(transcript.live.map(\.text), ["sub"])
        transcript.apply(ev(4, .turnFinished(turnId: "t1", outcome: .completed, wrapUp: nil, usage: LocalUsage()), agent: ["main", "explore#2"]))
        XCTAssertTrue(transcript.live.isEmpty)
        XCTAssertEqual(transcript.runningTurnId, "t1", "a subagent finishing does not end the main turn")
        let texts = transcript.items.compactMap { item -> String? in
            if case .assistant(_, let text) = item.kind { return text }
            return nil
        }
        XCTAssertEqual(texts, ["Hello"])
    }

    func testDeltaForAnotherSessionOrEmptyIsIgnored() {
        var transcript = LocalTranscript(sessionId: sid)
        transcript.apply(LocalStreamDelta(sessionId: "s2", turnId: "t1", text: "x"))
        transcript.apply(LocalStreamDelta(sessionId: sid, turnId: "t1", text: ""))
        XCTAssertTrue(transcript.live.isEmpty)
    }

    func testLiveSnapshotAfterReconnectContinuesWithDeltas() {
        var transcript = LocalTranscript(sessionId: sid)
        // History not loaded yet: the snapshot has no turn id.
        transcript.setLiveSnapshot("Partial ans")
        transcript.apply(LocalStreamDelta(sessionId: sid, turnId: "t9", text: "wer"))
        XCTAssertEqual(transcript.live.map(\.text), ["Partial answer"])
        XCTAssertEqual(transcript.live.first?.key.turnId, "t9")
        // A new snapshot replaces the text rather than appending to it.
        transcript.setLiveSnapshot("Partial answer, more")
        XCTAssertEqual(transcript.live.map(\.text), ["Partial answer, more"])
        transcript.setLiveSnapshot("")
        XCTAssertTrue(transcript.live.isEmpty)
    }

    func testToolResultWithoutItsCallStillShows() {
        var transcript = LocalTranscript(sessionId: sid)
        transcript.apply(ev(1, .toolResult(turnId: "t1", callId: "c9", status: .interrupted, output: "", detail: ["task_id": "k1"])))
        guard case .tool(let call) = transcript.items.first?.kind else { return XCTFail("expected a tool row") }
        XCTAssertNil(call.name)
        XCTAssertEqual(call.result?.status, .interrupted)
        XCTAssertEqual(call.taskId, "k1")
    }

    func testMarkersAndNotes() {
        var transcript = LocalTranscript(sessionId: sid)
        transcript.apply([
            ev(1, .compacted(throughSeq: 0, summary: "earlier")),
            ev(2, .taskNote(taskId: "k1", text: "done")),
            ev(3, .taskNote(taskId: "k2", text: "other")),
            ev(4, .error(message: "boom")),
        ])
        XCTAssertEqual(transcript.notes(for: "k1").map(\.seq), [2])
        XCTAssertEqual(transcript.items.count, 4)
        XCTAssertNil(transcript.latestWrapUp)
    }

    /// A finished background task is told twice, as a note and as the message that wakes the session.
    func testATaskNoteAndTheMessageThatWakesTheSessionAreOneRow() {
        let text = "Background task \"Run tests\" (task_01a) succeeded with exit code 0 after 27.7s.\nLast output:\n> Task :app\nBUILD SUCCESSFUL"
        var transcript = LocalTranscript(sessionId: sid)
        transcript.apply([
            ev(1, .taskNote(taskId: "task_01a", text: text)),
            ev(2, .turnStarted(turnId: "t")),
            ev(3, .message(source: .system, text: text)),
        ])
        XCTAssertEqual(transcript.items.map(\.kind), [.taskNote(taskId: "task_01a", text: text)])
        XCTAssertEqual(LocalTaskNote.parse(text).title, "Run tests")

        // Another session's task only sends the message.
        var other = LocalTranscript(sessionId: sid)
        other.apply([ev(1, .message(source: .system, text: text)), ev(2, .message(source: .system, text: "Something else\nmore"))])
        XCTAssertEqual(other.items.map(\.kind), [.taskNote(taskId: "task_01a", text: text), .message(source: .system, text: "Something else\nmore")])
    }

    // MARK: Sessions

    private func session(_ id: String, updated: LocalMillis, state: LocalSessionState = .idle, title: String = "") -> LocalSessionInfo {
        LocalSessionInfo(id: id, title: title.isEmpty ? id : title, cwd: "/", state: state, model: "m", color: 0, lastSeq: 0, createdAt: 0, updatedAt: updated)
    }

    func testSessionDirectorySortsAndIgnoresStaleUpdates() {
        var directory = LocalSessionDirectory([session("a", updated: 10), session("b", updated: 30), session("c", updated: 20, state: .archived)])
        XCTAssertEqual(directory.sorted.map(\.id), ["b", "a"])
        directory.upsert(session("a", updated: 40, state: .running))
        XCTAssertEqual(directory.sorted.map(\.id), ["a", "b"])
        directory.upsert(session("a", updated: 35, state: .idle))
        XCTAssertEqual(directory["a"]?.state, .running, "an older copy does not overwrite a newer one")
        // A list that crossed a newer `session.changed` keeps the newer copy.
        directory.replaceAll([session("a", updated: 39), session("b", updated: 30)])
        XCTAssertEqual(directory["a"]?.updatedAt, 40)
        XCTAssertNil(directory["c"])
    }

    // MARK: Tasks

    func testTaskBoard() {
        let origin = LocalOrigin(sessionId: "a")
        var board = LocalTaskBoard([
            LocalTaskInfo(id: "1", kind: .shell, title: "x", origin: origin, state: .running, createdAt: 0),
            LocalTaskInfo(id: "2", kind: .build, title: "y", origin: LocalOrigin(sessionId: "b"), state: .succeeded, createdAt: 0),
        ])
        XCTAssertEqual(board.activeCount, 1)
        board.upsert(LocalTaskInfo(id: "1", kind: .shell, title: "x", origin: origin, state: .failed, exitCode: 2, createdAt: 0))
        board.upsert(LocalTaskInfo(id: "3", kind: .devServer, title: "z", origin: origin, state: .queued, createdAt: 0))
        XCTAssertEqual(board.activeCount, 1)
        XCTAssertEqual(board["1"]?.exitCode, 2)
        XCTAssertEqual(Set(board.tasks(of: "a").map(\.id)), ["1", "3"])
        board.replaceAll([])
        XCTAssertEqual(board.all.count, 0)
    }

    /// Two finished turns (1-3, 4-6) and a running one (7-8), as a log.
    private func longLog() -> [LocalEvent] {
        [
            ev(1, .message(source: .user, text: "one")), ev(2, .turnStarted(turnId: "t1")),
            ev(3, .turnFinished(turnId: "t1", outcome: .completed, wrapUp: nil, usage: LocalUsage())),
            ev(4, .message(source: .user, text: "two")), ev(5, .turnStarted(turnId: "t2")),
            ev(6, .turnFinished(turnId: "t2", outcome: .completed, wrapUp: nil, usage: LocalUsage())),
            ev(7, .message(source: .user, text: "three")), ev(8, .turnStarted(turnId: "t3")),
        ]
    }

    /// A session opened at its latest turns shows those rows alone; the page before, put in
    /// front, gives exactly the transcript of the whole log; events that arrive in between are kept.
    func testAnEarlierPageJoinsTheTailToTheWholeLog() throws {
        let log = longLog()
        let whole = { () -> LocalTranscript in
            var t = LocalTranscript(sessionId: sid)
            t.apply(log)
            return t
        }()
        var tail = LocalTranscript(sessionId: sid)
        // An event of the log arrives before the page is read: it waits for the page to reach it.
        tail.apply(log[7])
        tail.begin(from: 7, hasEarlier: true)
        XCTAssertEqual(tail.lastSeq, 6)
        tail.apply(log[6])
        XCTAssertEqual(tail.lastSeq, 8)
        XCTAssertEqual(tail.items.map(\.seq), [7])
        XCTAssertTrue(tail.hasEarlier)
        XCTAssertEqual(tail.runningTurnId, "t3")

        // A live event after the page joins up, a page that does not join up is refused.
        tail.apply(ev(9, .assistantText(turnId: "t3", text: "working")))
        XCTAssertNil(tail.prepending(Array(log[0..<3]), hasEarlier: false))
        let middle = try XCTUnwrap(tail.prepending(Array(log[3..<6]), hasEarlier: true))
        XCTAssertEqual(middle.items.map(\.seq), [4, 6, 7, 9])
        XCTAssertTrue(middle.hasEarlier)
        XCTAssertEqual(middle.firstHeldSeq, 4)

        let full = try XCTUnwrap(middle.prepending(Array(log[0..<3]), hasEarlier: false))
        XCTAssertFalse(full.hasEarlier)
        var expected = whole
        expected.apply(ev(9, .assistantText(turnId: "t3", text: "working")))
        XCTAssertEqual(full.items.map(\.seq), expected.items.map(\.seq))
        XCTAssertEqual(full.runningTurnId, expected.runningTurnId)
        XCTAssertEqual(full.lastSeq, 9)
    }

    /// Streaming text survives the rebuild an earlier page causes.
    func testStreamingTextSurvivesAnEarlierPage() throws {
        let log = longLog()
        var tail = LocalTranscript(sessionId: sid)
        tail.begin(from: 7, hasEarlier: true)
        tail.apply(Array(log[6...]))
        tail.apply(LocalStreamDelta(sessionId: sid, turnId: "t3", agentPath: ["main"], channel: .text, text: "partial"))
        let joined = try XCTUnwrap(tail.prepending(Array(log[0..<6]), hasEarlier: false))
        XCTAssertEqual(joined.live.map(\.text), ["partial"])
    }
}
#endif
