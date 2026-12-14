#if os(macOS)
import XCTest
@testable import D1V

/// `rewound` events in the transcript reducer: a tail cut plus the undo of later in-place changes
/// must give exactly the transcript of the events still in effect, live, replayed, nested.
final class LocalRewindTests: XCTestCase {
    private let sid = "s1"

    private func ev(_ seq: UInt64, _ body: LocalEventBody, agent: [String] = ["main"]) -> LocalEvent {
        LocalEvent(sessionId: sid, seq: seq, at: LocalMillis(seq) * 1000, agentPath: agent, body: body)
    }

    /// The definition (as the daemon has it): an event is in effect unless a later `rewound` event
    /// has a `throughSeq` below it. `rewound` events themselves never are.
    private func inEffect(_ events: [LocalEvent]) -> [LocalEvent] {
        let rewinds = events.compactMap { event -> (at: UInt64, through: UInt64)? in
            if case .rewound(let through) = event.body { return (event.seq, through) }
            return nil
        }
        return events.map { event in
            if case .rewound = event.body { return LocalEvent(sessionId: event.sessionId, seq: event.seq, at: event.at, body: .unknown(type: "x")) }
            let hidden = rewinds.contains { $0.through < event.seq && event.seq < $0.at }
            return hidden ? LocalEvent(sessionId: event.sessionId, seq: event.seq, at: event.at, body: .unknown(type: "x")) : event
        }
    }

    /// Everything the views read off a transcript.
    private func assertSameView(_ a: LocalTranscript, _ b: LocalTranscript, _ message: String = "", file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(a.items, b.items, "items \(message)", file: file, line: line)
        XCTAssertEqual(a.segments, b.segments, "segments \(message)", file: file, line: line)
        XCTAssertEqual(a.todo, b.todo, "todo \(message)", file: file, line: line)
        XCTAssertEqual(a.runningTurnId, b.runningTurnId, "running turn \(message)", file: file, line: line)
        XCTAssertEqual(a.runningTurnStartedAt, b.runningTurnStartedAt, "running since \(message)", file: file, line: line)
        XCTAssertEqual(a.pendingApprovals, b.pendingApprovals, "approvals \(message)", file: file, line: line)
        XCTAssertEqual(a.changes, b.changes, "changes \(message)", file: file, line: line)
        XCTAssertEqual(a.latestWrapUp, b.latestWrapUp, "wrap-up \(message)", file: file, line: line)
        XCTAssertEqual(a.lastSeq, b.lastSeq, "last seq \(message)", file: file, line: line)
    }

    private func transcript(_ events: [LocalEvent]) -> LocalTranscript {
        var transcript = LocalTranscript(sessionId: sid)
        transcript.apply(events)
        return transcript
    }

    /// Two turns with reads (a step group), an edit with a diff, an approval, a step list; then a
    /// rewind to before the second message.
    private func twoTurns() -> [LocalEvent] {
        let approval = LocalApproval(id: "a1", callId: "c3", tool: "shell", summary: "Run", subject: "make")
        return [
            ev(1, .message(source: .user, text: "first")),
            ev(2, .turnStarted(turnId: "t1")),
            ev(3, .toolCall(turnId: "t1", callId: "c1", name: "read", arguments: ["path": "a"])),
            ev(4, .toolResult(turnId: "t1", callId: "c1", status: .ok, output: "A", detail: nil)),
            ev(5, .todo(turnId: "t1", items: [LocalTodoItem(content: "one", status: .inProgress)])),
            ev(6, .assistantText(turnId: "t1", text: "one")),
            ev(7, .todo(turnId: "t1", items: [LocalTodoItem(content: "one", status: .completed)])),
            ev(8, .turnFinished(turnId: "t1", outcome: .completed, wrapUp: LocalWrapUp(recap: "done", ask: nil, actions: []), usage: LocalUsage())),
            ev(9, .message(source: .user, text: "second")),
            ev(10, .turnStarted(turnId: "t2")),
            ev(11, .toolCall(turnId: "t2", callId: "c2", name: "edit", arguments: ["path": "b"])),
            ev(12, .toolResult(turnId: "t2", callId: "c2", status: .ok, output: "ok", detail: ["diff": "+b", "path": "b"])),
            ev(13, .toolCall(turnId: "t2", callId: "c3", name: "shell", arguments: ["command": "make"])),
            ev(14, .approvalRequested(turnId: "t2", approval: approval)),
            ev(15, .approvalResolved(approvalId: "a1", decision: .allowOnce, by: .user)),
            ev(16, .toolResult(turnId: "t2", callId: "c3", status: .ok, output: "built", detail: nil)),
            ev(17, .turnFinished(turnId: "t2", outcome: .completed, wrapUp: nil, usage: LocalUsage())),
        ]
    }

    func testARewindLeavesTheTranscriptOfWhatIsStillInEffect() {
        var events = twoTurns()
        events.append(ev(18, .rewound(throughSeq: 8)))
        let rewound = transcript(events)
        XCTAssertEqual(rewound.items.map(\.seq), [1, 3, 5, 6, 8], "only the first turn's rows")
        XCTAssertTrue(rewound.changes.isEmpty)
        XCTAssertEqual(rewound.latestWrapUp?.recap, "done", "the first turn's recap is the latest again")
        assertSameView(rewound, transcript(inEffect(events)))

        // The conversation goes on after the rewind.
        events.append(ev(19, .message(source: .user, text: "second, edited")))
        events.append(ev(20, .turnStarted(turnId: "t3")))
        var live = rewound
        live.apply(Array(events.suffix(2)))
        XCTAssertEqual(live.runningTurnId, "t3")
        assertSameView(live, transcript(inEffect(events)))
        assertSameView(live, transcript(events), "live and replayed")
    }

    /// A rewind into a turn: the rows the turn added later go, and so do the changes later events
    /// made to rows that stay (a result, a resolved approval, a step list's progress, the end).
    func testARewindInsideATurnUndoesLaterChangesToEarlierRows() {
        var events = twoTurns()
        events.append(ev(18, .rewound(throughSeq: 14)))
        let rewound = transcript(events)
        XCTAssertEqual(rewound.items.last?.seq, 14)
        XCTAssertEqual(rewound.pendingApprovals.map(\.approval.id), ["a1"], "the approval waits again")
        guard case .tool(let call) = rewound.items.first(where: { $0.seq == 13 })?.kind else { return XCTFail("no call row") }
        XCTAssertNil(call.result, "its result was undone")
        XCTAssertEqual(rewound.runningTurnId, "t2", "the turn's end was undone")
        XCTAssertEqual(rewound.changes.map(\.path), ["b"])
        assertSameView(rewound, transcript(inEffect(events)))

        // Back into the first turn: the step list's completion goes too.
        var earlier = twoTurns()
        earlier.append(ev(18, .rewound(throughSeq: 5)))
        let inFirst = transcript(earlier)
        guard case .plan(let list) = inFirst.items.last?.kind else { return XCTFail("no plan") }
        XCTAssertEqual(list.items.first?.status, .inProgress)
        XCTAssertNil(list.endedAt)
        XCTAssertEqual(inFirst.todo, list)
        XCTAssertEqual(inFirst.runningTurnId, "t1")
        assertSameView(inFirst, transcript(inEffect(earlier)))
    }

    func testNestedAndOverlappingRewinds() {
        let base = twoTurns()
        // (first rewind, events after it, second rewind)
        for (first, second) in [(UInt64(8), UInt64(3)), (8, 19), (14, 10), (8, 12), (8, 0), (16, 18)] {
            var events = base
            events.append(ev(18, .rewound(throughSeq: first)))
            events.append(ev(19, .message(source: .user, text: "again")))
            events.append(ev(20, .turnStarted(turnId: "t9")))
            events.append(ev(21, .toolCall(turnId: "t9", callId: "c9", name: "read", arguments: ["path": "z"])))
            events.append(ev(22, .toolResult(turnId: "t9", callId: "c9", status: .ok, output: "Z", detail: nil)))
            events.append(ev(23, .turnFinished(turnId: "t9", outcome: .completed, wrapUp: nil, usage: LocalUsage())))
            events.append(ev(24, .rewound(throughSeq: second)))
            let expected = transcript(inEffect(events))
            assertSameView(transcript(events), expected, "rewinds to \(first) then \(second)")
            // One event at a time, as notifications arrive.
            var live = LocalTranscript(sessionId: sid)
            for event in events { live.apply(event) }
            assertSameView(live, expected, "live, rewinds to \(first) then \(second)")
        }
    }

    /// Many random logs: turns with grouped reads, edits, approvals, step lists, subagent calls whose
    /// results land after later messages, and rewinds anywhere. Applied whole, one by one and in
    /// shuffled chunks (the buffer for gaps), the transcript is always that of the events in effect.
    func testRandomLogsMatchTheDefinition() {
        var rng = SplitMix(seed: 0x5EED)
        for round in 0..<300 {
            let events = randomLog(&rng, length: 20 + Int(rng.next() % 60))
            let expected = transcript(inEffect(events))
            assertSameView(transcript(events), expected, "round \(round)")
            var chunked = LocalTranscript(sessionId: sid)
            var chunks: [[LocalEvent]] = stride(from: 0, to: events.count, by: 5).map { Array(events[$0..<min($0 + 5, events.count)]) }
            chunks.shuffle(using: &rng)
            for chunk in chunks { chunked.apply(chunk) }
            assertSameView(chunked, expected, "round \(round), out of order")
            if testRun?.failureCount ?? 0 > 0 { return }
        }
    }

    private func randomLog(_ rng: inout SplitMix, length: Int) -> [LocalEvent] {
        var events: [LocalEvent] = []
        var seq: UInt64 = 0
        var turn = 0
        var openTurn: String?
        var openCalls: [(id: String, turn: String, agent: [String])] = []
        var openApproval: String?
        var todoStep = 0
        func add(_ body: LocalEventBody, agent: [String] = ["main"]) {
            seq += 1
            events.append(ev(seq, body, agent: agent))
        }
        while events.count < length {
            switch rng.next() % 11 {
            case 0:
                if openTurn == nil { add(.message(source: .user, text: "m\(seq)")); turn += 1; openTurn = "t\(turn)"; add(.turnStarted(turnId: openTurn!)) }
            case 1, 2:
                guard let t = openTurn else { continue }
                let id = "c\(seq)"
                let agent = rng.next() % 4 == 0 ? ["main", "explore#1"] : ["main"]
                add(.toolCall(turnId: t, callId: id, name: ["read", "grep", "edit", "shell"][Int(rng.next() % 4)], arguments: ["path": .string("p\(seq)")]),
                    agent: agent)
                openCalls.append((id, t, agent))
            case 3, 4:
                guard !openCalls.isEmpty else { continue }
                let call = openCalls.remove(at: Int(rng.next() % UInt64(openCalls.count)))
                let detail: JSONValue? = rng.next() % 3 == 0 ? ["diff": "+x", "path": .string("f\(seq)")] : nil
                add(.toolResult(turnId: call.turn, callId: call.id, status: .ok, output: "o", detail: detail), agent: call.agent)
            case 5:
                guard let t = openTurn, openApproval == nil else { continue }
                let id = "a\(seq)"
                add(.approvalRequested(turnId: t, approval: LocalApproval(id: id, callId: "x", tool: "shell", summary: "s", subject: "c")))
                openApproval = id
            case 6:
                guard let id = openApproval else { continue }
                add(.approvalResolved(approvalId: id, decision: .allowOnce, by: .user))
                openApproval = nil
            case 7:
                guard let t = openTurn else { continue }
                todoStep += 1
                add(.todo(turnId: t, items: [LocalTodoItem(content: "a", status: todoStep % 2 == 0 ? .completed : .inProgress),
                                             LocalTodoItem(content: "b", status: .pending)]))
            case 8:
                guard let t = openTurn else { continue }
                add(rng.next() % 2 == 0 ? .assistantText(turnId: t, text: "x") : .reasoning(turnId: t, text: "r"))
            case 9:
                guard let t = openTurn else { continue }
                add(.turnFinished(turnId: t, outcome: .completed, wrapUp: rng.next() % 2 == 0 ? LocalWrapUp(recap: "r\(seq)", ask: nil, actions: []) : nil,
                                  usage: LocalUsage()))
                openTurn = nil
            default:
                guard seq > 0 else { continue }
                add(.rewound(throughSeq: rng.next() % seq))
                // What the transcript has open after it does not matter to the generator: later
                // events may close things the rewind took back, as the daemon's closing events do.
            }
        }
        return events
    }

    // MARK: Store

    @MainActor
    func testRewindThroughTheStoreAndTheDemoDaemon() async throws {
        let daemon = DemoLocalDaemon(stepDelay: 0.01, tickInterval: nil)
        let store = LocalAgentStore.scripted { daemon.connect() }
        store.connect(launchDaemon: false)
        await eventually { store.connection.isConnected && store.sessions.count == 5 }
        let id = DemoLocalDaemon.docsSession
        store.open(id)
        // The whole history first: a `rewound` event past a gap waits for it, as any event does.
        await eventually { store.session(id)?.state == .idle && store.transcript(for: id).lastSeq >= (store.session(id)?.lastSeq ?? .max) }
        let firstMessage = try XCTUnwrap(store.transcriptItems(for: id).first { if case .message(.user, _) = $0.kind { return true }; return false })
        try await store.rewindSession(id, throughSeq: firstMessage.seq - 1)
        XCTAssertTrue(store.transcriptItems(for: id).allSatisfy { $0.seq < firstMessage.seq }, "gone before the call returns")

        // Refused while a turn runs (the release session's keeps running in the demo).
        do {
            store.open(DemoLocalDaemon.releaseSession)
            try await store.rewindSession(DemoLocalDaemon.releaseSession, throughSeq: 1)
            XCTFail("rewound a running session")
        } catch {
            XCTAssertTrue(LocalAgentStore.message(for: error).contains("turn"), "\(error)")
        }
    }

    @MainActor
    func testRewoundEventsRoundTripAndOlderClientsSeeAnUnknownKind() throws {
        let json = #"{"session_id":"s1","seq":9,"at":5,"agent_path":["main"],"type":"rewound","through_seq":4}"#
        let event = try JSONDecoder().decode(LocalEvent.self, from: Data(json.utf8))
        XCTAssertEqual(event.body, .rewound(throughSeq: 4))
        let again = try JSONDecoder().decode(LocalEvent.self, from: JSONEncoder().encode(event))
        XCTAssertEqual(again, event)
        // A kind this client does not know still decodes, and advances the transcript.
        let future = #"{"session_id":"s1","seq":1,"at":5,"agent_path":["main"],"type":"rewound_v2","through_seq":4}"#
        let unknown = try JSONDecoder().decode(LocalEvent.self, from: Data(future.utf8))
        XCTAssertEqual(unknown.body, .unknown(type: "rewound_v2"))
        var transcript = LocalTranscript(sessionId: "s1")
        transcript.apply(unknown)
        XCTAssertEqual(transcript.lastSeq, 1)
    }
}

/// A small deterministic generator for the random logs.
struct SplitMix: RandomNumberGenerator {
    private var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
#endif
