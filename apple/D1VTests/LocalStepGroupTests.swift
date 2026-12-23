#if os(macOS)
import XCTest
@testable import D1V

/// Quiet steps of a turn (thinking, reads, searches, commands) collapse into one summary row;
/// edits, approvals, subagent work and text end the group.
final class LocalStepGroupTests: XCTestCase {
    private let sid = "s1"

    private func ev(_ seq: UInt64, _ body: LocalEventBody, agent: [String] = ["main"], at: LocalMillis? = nil) -> LocalEvent {
        LocalEvent(sessionId: sid, seq: seq, at: at ?? LocalMillis(seq) * 1000, agentPath: agent, body: body)
    }

    private func call(_ seq: UInt64, _ id: String, _ name: String, _ arguments: JSONValue, turn: String = "t1", agent: [String] = ["main"]) -> LocalEvent {
        ev(seq, .toolCall(turnId: turn, callId: id, name: name, arguments: arguments), agent: agent)
    }

    private func result(_ seq: UInt64, _ id: String, _ status: LocalToolStatus = .ok, output: String = "", detail: JSONValue? = nil,
                        turn: String = "t1", agent: [String] = ["main"]) -> LocalEvent {
        ev(seq, .toolResult(turnId: turn, callId: id, status: status, output: output, detail: detail), agent: agent)
    }

    /// (isStepGroup, seqs) of each segment.
    private func shape(_ transcript: LocalTranscript) -> [(Bool, [UInt64])] {
        transcript.segments.map { segment in (segment.isStepGroup, transcript.items[segment.range].map(\.seq)) }
    }

    private func assertShape(_ transcript: LocalTranscript, _ expected: [(Bool, [UInt64])], file: StaticString = #filePath, line: UInt = #line) {
        let actual = shape(transcript)
        XCTAssertEqual(actual.map(\.0), expected.map(\.0), "group flags", file: file, line: line)
        XCTAssertEqual(actual.map(\.1), expected.map(\.1), "rows", file: file, line: line)
    }

    private func group(_ transcript: LocalTranscript, _ index: Int) -> LocalStepGroup {
        let segment = transcript.segments[index]
        let previous = segment.range.lowerBound > 0 ? transcript.items[segment.range.lowerBound - 1].at : nil
        return LocalStepGroup(items: transcript.items[segment.range], previousAt: previous)
    }

    /// The edits of a run share one card; anything between them starts another.
    func testConsecutiveEditsAreOneSegment() {
        var transcript = LocalTranscript(sessionId: sid)
        let diff: JSONValue = ["diff": "--- a/a.txt\n+++ b/a.txt\n@@ -1 +1,2 @@\n-one\n+two\n+three\n", "path": "a.txt"]
        transcript.apply([
            ev(1, .turnStarted(turnId: "t1")),
            call(2, "c1", "edit", ["path": "a.txt"]), result(3, "c1", detail: diff),
            call(4, "c2", "write", ["path": "b.txt"]), result(5, "c2", .error),
            call(6, "c3", "apply_patch", ["input": ""]),
            ev(7, .assistantText(turnId: "t1", text: "Next.")),
            call(8, "c4", "edit", ["path": "a.txt"]),
        ])
        XCTAssertEqual(transcript.segments.map(\.kind), [.row, .edits, .row, .edits].suffix(transcript.segments.count))
        XCTAssertEqual(transcript.segments.filter { $0.kind == .edits }.map(\.range.count), [3, 1])
        guard case .tool(let first)? = transcript.items.first(where: { $0.seq == 2 })?.kind else { return XCTFail("no edit") }
        XCTAssertEqual(first.result?.lines.added, 2)
        XCTAssertEqual(first.result?.lines.removed, 1)

        // A command whose result carries a diff becomes an edit and joins the one before it.
        transcript.apply([call(9, "c5", "shell", ["command": "sed -i s/a/b/ a.txt"])])
        XCTAssertEqual(transcript.segments.last?.kind, .steps)
        transcript.apply([result(10, "c5", detail: diff)])
        XCTAssertEqual(transcript.segments.last?.kind, .edits)
        XCTAssertEqual(transcript.segments.last?.range.count, 2)
    }

    /// The heartbeats of a long command in logs from before the daemon left them out.
    func testHeartbeatsOfALongCallAreNotRows() {
        var transcript = LocalTranscript(sessionId: sid)
        transcript.apply([
            ev(1, .turnStarted(turnId: "t1")),
            call(2, "c1", "shell", ["command": "sleep 90"]),
            call(3, "c1-heartbeat-0", "claude", [:]),
            call(4, "c1-heartbeat-1", "claude", [:]),
            result(5, "c1"),
            // The end of the turn closes the calls that never ended.
            result(6, "c1-heartbeat-0", .error),
        ])
        XCTAssertEqual(transcript.lastSeq, 6)
        XCTAssertEqual(transcript.items.filter { if case .tool = $0.kind { return true } else { return false } }.map(\.seq), [2])
        XCTAssertFalse(LocalStepGroup(items: transcript.items, previousAt: nil).isRunning)
    }

    /// The reported case: thoughts, reads and globs before the answer are one group.
    func testReadsSearchesAndThoughtsGroupUntilText() {
        var transcript = LocalTranscript(sessionId: sid)
        transcript.apply([
            ev(1, .message(source: .user, text: "what is this project")),
            ev(2, .turnStarted(turnId: "t1")),
            ev(3, .reasoning(turnId: "t1", text: "Look around first.")),
            call(4, "c1", "read", ["path": "."]),
            result(5, "c1", output: "README.md\nsrc/"),
            call(6, "c2", "glob", ["pattern": "*.md", "path": "."]),
            result(7, "c2"),
            call(8, "c3", "grep", ["pattern": "TODO"]),
            result(9, "c3"),
            ev(10, .reasoning(turnId: "t1", text: "Read the design docs.")),
            call(11, "c4", "read", ["path": "docs/CLOUD_FUNCTION_DESIGN.md"]),
            result(12, "c4"),
            call(13, "c5", "shell", ["command": "ls -la && cat README*"]),
            result(14, "c5"),
            call(15, "c6", "todo", ["items": []]),
            call(16, "c7", "chrome_read_page", ["tab_id": "1"]),
            ev(17, .assistantText(turnId: "t1", text: "It is a docs site.")),
            ev(18, .turnFinished(turnId: "t1", outcome: .completed, wrapUp: nil, usage: LocalUsage())),
        ])
        assertShape(transcript, [(false, [1]), (true, [3, 4, 6, 8, 10, 11, 13, 15, 16]), (false, [17]), (false, [18])])

        let steps = group(transcript, 1)
        XCTAssertEqual(steps.counts, [.thought: 2, .read: 2, .search: 2, .command: 1, .todo: 1, .browse: 1])
        XCTAssertEqual(steps.summary,
                       "Read 2 files, ran 2 searches, ran ls -la && cat README*, used the browser, updated the steps, and thought")
        XCTAssertEqual(steps.steps.map { $0.title() }, [
            "Thought for 2s", "Read .", "Searched for *.md", "Searched for TODO", "Thought for 2s",
            "Read CLOUD_FUNCTION_DESIGN.md", "Ran ls -la && cat README*", "Updated the steps", "Used the browser",
        ])
        XCTAssertNil(steps.failureSummary)
        XCTAssertFalse(transcript.endsWithLiveStepGroup)
    }

    /// A message from another session folds into the steps that answer it, like the Claude app's
    /// "Received a message, ran 2 commands".
    func testSessionMessageJoinsTheStepsThatAnswerIt() {
        var transcript = LocalTranscript(sessionId: sid)
        transcript.apply([
            ev(1, .message(source: .user, text: "hi")),
            ev(2, .message(source: .session(sessionId: "lead", title: "Lead"), text: "Please run the tests.")),
            ev(3, .turnStarted(turnId: "t1")),
            call(4, "c1", "shell", ["command": "make test"]),
            result(5, "c1"),
            call(6, "c2", "shell", ["command": "git status"]),
            result(7, "c2"),
            ev(8, .assistantText(turnId: "t1", text: "All green.")),
        ])
        assertShape(transcript, [(false, [1]), (true, [2, 4, 6]), (false, [8])])
        let steps = group(transcript, 1)
        XCTAssertEqual(steps.summary, "Received a message and ran 2 commands")
        XCTAssertEqual(steps.steps.first?.title(), "Received a message")
        XCTAssertEqual(steps.steps.first?.item.messageSender?.id, "lead")

        // A subagent's steps do not join it, and a background result keeps its own row.
        var other = LocalTranscript(sessionId: sid)
        other.apply([
            ev(1, .message(source: .session(sessionId: "lead", title: nil), text: "Check this.")),
            ev(2, .turnStarted(turnId: "t1")),
            call(3, "c1", "read", ["path": "a.txt"], agent: ["main", "sub"]),
        ])
        assertShape(other, [(true, [1]), (true, [3])])
        XCTAssertEqual(group(other, 0).summary, "Received a message")
        XCTAssertTrue(other.endsWithLiveStepGroup == false || other.runningTurnId != nil)
    }

    func testSummaryCounts() {
        func summary(_ names: [String]) -> String {
            var events: [LocalEvent] = [ev(1, .turnStarted(turnId: "t1"))]
            var seq: UInt64 = 2
            for (index, name) in names.enumerated() {
                if name == "think" {
                    events.append(ev(seq, .reasoning(turnId: "t1", text: "hm")))
                    seq += 1
                } else {
                    events.append(call(seq, "c\(index)", name, ["path": "a.txt", "command": "ls", "pattern": "x"]))
                    events.append(result(seq + 1, "c\(index)"))
                    seq += 2
                }
            }
            var transcript = LocalTranscript(sessionId: sid)
            transcript.apply(events)
            XCTAssertEqual(transcript.segments.count, 1)
            return group(transcript, 0).summary
        }
        XCTAssertEqual(summary(["shell"]), "Ran ls", "a lone short command is named")
        XCTAssertEqual(summary(["read", "read", "read"]), "Read 3 files")
        XCTAssertEqual(summary(["read"]), "Read a.txt", "a lone read names its file")
        XCTAssertEqual(summary(["glob", "shell", "shell"]), "Ran a search and ran 2 commands")
        XCTAssertEqual(summary(["think"]), "Thought")
        XCTAssertEqual(summary(["read", "think", "grep", "read"]), "Read 2 files, ran a search, and thought")
        XCTAssertEqual(summary(["chrome_navigate", "chrome_get_text"]), "Used the browser 2 times")
        XCTAssertEqual(summary(["sessions_list"]), "Used a tool")
    }

    /// Edits, writes, patches, subagents, background tasks, questions, session messages and
    /// unknown tools get their own rows and split the group around them.
    func testMutatingAndOtherToolsBreakTheGroup() {
        for name in ["edit", "write", "apply_patch", "edit_file", "subagent", "spawn_agent", "start_task", "task_stop",
                     "question", "session_send", "wrap_up", "mystery_tool"] {
            var transcript = LocalTranscript(sessionId: sid)
            transcript.apply([
                ev(1, .turnStarted(turnId: "t1")),
                call(2, "c1", "read", ["path": "a"]),
                result(3, "c1"),
                call(4, "c2", name, ["path": "a"]),
                result(5, "c2"),
                call(6, "c3", "read", ["path": "b"]),
            ])
            assertShape(transcript, [(true, [2]), (false, [4]), (true, [6])])
        }
    }

    /// A tool result that carries a diff is a file change, whatever the tool's name.
    func testResultWithDiffLeavesTheGroup() {
        var transcript = LocalTranscript(sessionId: sid)
        transcript.apply([
            ev(1, .turnStarted(turnId: "t1")),
            call(2, "c1", "read", ["path": "a"]),
            call(3, "c2", "shell", ["command": "sed -i s/a/b/ a"]),
            call(4, "c3", "read", ["path": "a"]),
        ])
        assertShape(transcript, [(true, [2, 3, 4])])
        transcript.apply(result(5, "c2", detail: ["path": "a", "diff": "-a\n+b"]))
        assertShape(transcript, [(true, [2]), (false, [3]), (true, [4])])
    }

    /// Approvals, assistant text, messages, another turn and another agent end a group; a task note does not.
    func testOtherRowsEndTheGroup() {
        let approval = LocalApproval(id: "a1", callId: "c9", tool: "shell", summary: "Run rm", subject: "rm -rf build")
        var transcript = LocalTranscript(sessionId: sid)
        transcript.apply([
            ev(1, .turnStarted(turnId: "t1")),
            call(2, "c1", "read", ["path": "a"]),
            ev(3, .approvalRequested(turnId: "t1", approval: approval)),
            call(4, "c2", "read", ["path": "b"]),
            ev(5, .assistantText(turnId: "t1", text: "ok")),
            call(6, "c3", "read", ["path": "c"]),
            call(7, "c4", "read", ["path": "d"], agent: ["main", "explore#1"]),
            call(8, "c5", "read", ["path": "e"], agent: ["main", "explore#1"]),
            call(9, "c6", "read", ["path": "f"]),
            ev(10, .taskNote(taskId: "task_1", text: "done")),
            call(11, "c7", "read", ["path": "g"], turn: "t1"),
            call(12, "c8", "read", ["path": "h"], turn: "t2"),
        ])
        assertShape(transcript, [(true, [2]), (false, [3]), (true, [4]), (false, [5]), (true, [6]), (true, [7, 8]),
                                 (true, [9, 10, 11]), (true, [12])])
        XCTAssertEqual(transcript.segments.map(\.id), [2, 3, 4, 5, 6, 7, 9, 12])
    }

    func testImageReadUsesResolvedPathAndSkipsNonImages() {
        var transcript = LocalTranscript(sessionId: sid)
        transcript.apply([
            call(1, "a", "read", ["path": "a.png"]),
            result(2, "a", output: "Image read successfully: /tmp/a.png\n[A picture came with this result.]", detail: ["media_type": "image/png"]),
            call(3, "b", "read", ["path": "b.pdf"]),
            result(4, "b", output: "PDF read successfully: /tmp/b.pdf", detail: ["media_type": "application/pdf"]),
            call(5, "c", "read", ["path": "c.png"]),
            result(6, "c", .denied),
        ])
        XCTAssertEqual(group(transcript, 0).imageRead?.url.path, "/tmp/a.png")
    }

    /// Failed and denied steps stay in the group, counted in the summary and listed as failed.
    func testFailuresAreSurfaced() {
        var transcript = LocalTranscript(sessionId: sid)
        transcript.apply([
            ev(1, .turnStarted(turnId: "t1")),
            call(2, "c1", "read", ["path": "a"]),
            result(3, "c1"),
            call(4, "c2", "shell", ["command": "pnpm test"]),
            result(5, "c2", .error, output: "1 test failed"),
            call(6, "c3", "read", ["path": "/etc/secret"]),
            result(7, "c3", .denied),
        ])
        assertShape(transcript, [(true, [2, 4, 6])])
        let steps = group(transcript, 0)
        XCTAssertEqual(steps.failedCount, 2)
        XCTAssertEqual(steps.failedSteps.map(\.id), [4, 6])
        XCTAssertEqual(steps.failureSummary, "2 failed")
        XCTAssertEqual(steps.fullSummary, "Read 2 files and ran pnpm test (2 failed)")
    }

    /// While a step runs the group shows it in the present tense; once done, the summary.
    func testLiveLabelWhileRunning() {
        var transcript = LocalTranscript(sessionId: sid)
        transcript.apply([
            ev(1, .message(source: .user, text: "what is this")),
            ev(2, .turnStarted(turnId: "t1")),
            call(3, "c1", "read", ["path": "README.md"]),
            result(4, "c1"),
            call(5, "c2", "read", ["path": "docs/CLOUD_FUNCTION_DESIGN.md"]),
        ])
        XCTAssertTrue(transcript.endsWithLiveStepGroup)
        var steps = group(transcript, 1)
        XCTAssertTrue(steps.isRunning)
        XCTAssertEqual(steps.liveLabel, "Reading CLOUD_FUNCTION_DESIGN.md…")

        transcript.apply([result(6, "c2"), call(7, "c3", "shell", ["command": "ls -la\ncat README.md"])])
        steps = group(transcript, 1)
        XCTAssertEqual(steps.liveLabel, "Running ls -la…")
        transcript.apply([call(8, "c4", "grep", ["pattern": "TODO"])])
        XCTAssertEqual(group(transcript, 1).liveLabel, "Searching for TODO…")

        transcript.apply([result(9, "c3"), result(10, "c4")])
        steps = group(transcript, 1)
        XCTAssertFalse(steps.isRunning)
        XCTAssertNil(steps.liveLabel)
        XCTAssertTrue(transcript.endsWithLiveStepGroup, "the turn still runs; the next step may join")

        transcript.apply(ev(11, .assistantText(turnId: "t1", text: "Done.")))
        XCTAssertFalse(transcript.endsWithLiveStepGroup)
        transcript.apply(ev(12, .turnFinished(turnId: "t1", outcome: .completed, wrapUp: nil, usage: LocalUsage())))
        XCTAssertNil(transcript.runningTurnId)
        XCTAssertEqual(group(transcript, 1).summary, "Read 2 files, ran a search, and ran a command")
    }

    /// A thought's duration is measured from the row before it.
    func testThoughtDuration() {
        var transcript = LocalTranscript(sessionId: sid)
        transcript.apply([
            ev(1, .message(source: .user, text: "go"), at: 10_000),
            ev(2, .reasoning(turnId: "t1", text: "a"), at: 13_400),
            call(3, "c1", "read", ["path": "a"]),
            ev(4, .reasoning(turnId: "t1", text: "b"), at: 3_500),
        ])
        let steps = group(transcript, 1)
        XCTAssertEqual(steps.steps.map { $0.title() }, ["Thought for 3s", "Read a", "Thought"])
    }

    /// A result that arrives before its call has no name: its own row until the call names it.
    func testLateCallNameRebuildsSegments() {
        var transcript = LocalTranscript(sessionId: sid)
        transcript.apply([
            ev(1, .turnStarted(turnId: "t1")),
            call(2, "c1", "read", ["path": "a"]),
            result(3, "c2"),
            call(4, "c3", "read", ["path": "b"]),
        ])
        assertShape(transcript, [(true, [2]), (false, [3]), (true, [4])])
        transcript.apply(call(5, "c2", "glob", ["pattern": "*"]))
        assertShape(transcript, [(true, [2, 3, 4])])
        XCTAssertEqual(transcript.segments, LocalTranscriptSegment.build(transcript.items))
    }

    /// The incremental segments equal a rebuild from scratch over a large mixed transcript.
    func testIncrementalSegmentsMatchRebuild() {
        var transcript = LocalTranscript(sessionId: sid)
        transcript.apply(PerfFixtures.events(count: 5_000))
        XCTAssertEqual(transcript.segments, LocalTranscriptSegment.build(transcript.items))
        XCTAssertEqual(transcript.segments.map(\.range.count).reduce(0, +), transcript.items.count)
    }

    /// A background task's note sits in the run of commands around it, counted in the summary,
    /// and a failed one is listed as failed.
    func testBackgroundTaskNotesJoinTheCommandsAroundThem() {
        var transcript = LocalTranscript(sessionId: sid)
        transcript.apply([
            ev(1, .turnStarted(turnId: "t1")),
            call(2, "c1", "shell", ["command": "npm run build"]),
            ev(3, .taskNote(taskId: "k1", text: "Background task \"Build\" (task_k1) succeeded with exit code 0 after 3s.\nok")),
            call(4, "c2", "shell", ["command": "npm test"]),
            ev(5, .taskNote(taskId: "k2", text: "Background task \"Tests\" (task_k2) failed with exit code 2 after 9s.\nboom")),
            ev(6, .assistantText(turnId: "t1", text: "done")),
        ])
        assertShape(transcript, [(true, [2, 3, 4, 5]), (false, [6])])
        let steps = group(transcript, 0)
        XCTAssertEqual(steps.summary, "Ran 2 commands and 2 background tasks ended")
        XCTAssertEqual(steps.failedSteps.map(\.id), [5])
        XCTAssertEqual(steps.steps[1].title(), "Build")
        XCTAssertTrue(LocalTaskNote.failed("Background task \"T\" (task_1) timed out after 60s."))
        XCTAssertFalse(LocalTaskNote.failed("Background task \"T\" (task_1) succeeded with exit code 0 after 1s."))
    }
}
#endif
