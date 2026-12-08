import XCTest
@testable import D1V

/// Stream behavior: how WebSocket frames fold into the message list.
final class ChatTranscriptTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    private func frame(_ json: String) -> JSONValue {
        guard let value = JSONValue.parse(json) else {
            XCTFail("Invalid JSON in test: \(json)")
            return .null
        }
        return value
    }

    private func delta(_ text: String) -> JSONValue {
        .object(["type": .string("content_block_delta"), "delta": .object(["type": .string("text_delta"), "text": .string(text)])])
    }

    private func assistant(_ text: String, uuid: String? = nil, turn: String? = nil) -> JSONValue {
        var fields: [String: JSONValue] = [
            "type": .string("assistant"),
            "message": .object(["role": .string("assistant"), "content": .array([.object(["type": .string("text"), "text": .string(text)])])]),
        ]
        if let uuid { fields["uuid"] = .string(uuid) }
        if let turn { fields["turn_id"] = .string(turn) }
        return .object(fields)
    }

    private func toolUse(id: String, name: String = "Bash", uuid: String? = nil) -> JSONValue {
        frame(#"""
        {"type":"assistant","uuid":"\#(uuid ?? "u-\(id)")","message":{"role":"assistant","content":[
          {"type":"tool_use","id":"\#(id)","name":"\#(name)","input":{"command":"ls"}}]}}
        """#)
    }

    private func toolResult(id: String, text: String, isError: Bool = false) -> JSONValue {
        frame(#"""
        {"type":"user","message":{"role":"user","content":[
          {"type":"tool_result","tool_use_id":"\#(id)","content":"\#(text)","is_error":\#(isError)}]}}
        """#)
    }

    private func texts(_ transcript: ChatTranscript) -> [String] {
        transcript.messages.map { $0.contents.compactMap(\.plainText).joined(separator: "|") }
    }

    private func tools(_ transcript: ChatTranscript) -> [ToolCall] {
        transcript.messages.flatMap { $0.contents.compactMap(\.toolCall) }
    }

    // MARK: - Deltas

    func testDeltasAppendToOneMessage() {
        var transcript = ChatTranscript()
        XCTAssertEqual(transcript.apply(delta("Hel"), now: t0), [.activity])
        XCTAssertEqual(transcript.apply(delta("lo "), now: t0), [.activity])
        // The same chunk twice is real content, not a duplicate frame.
        transcript.apply(delta("ha"), now: t0)
        transcript.apply(delta("ha"), now: t0)
        XCTAssertEqual(transcript.messages.count, 1)
        XCTAssertEqual(transcript.messages[0].role, .assistant)
        XCTAssertEqual(texts(transcript), ["Hello haha"])
    }

    func testMessageDeltaAndEmptyDeltas() {
        var transcript = ChatTranscript()
        XCTAssertEqual(transcript.apply(frame(#"{"type":"message_delta","delta":{"text":"Hi"}}"#), now: t0), [.activity])
        XCTAssertEqual(transcript.apply(frame(#"{"type":"content_block_delta","delta":{"type":"text_delta","text":""}}"#), now: t0), [])
        XCTAssertEqual(transcript.apply(frame(#"{"type":"content_block_delta","delta":{"type":"input_json_delta","partial_json":"{"}}"#), now: t0), [])
        XCTAssertEqual(texts(transcript), ["Hi"])
    }

    func testDeltaAfterUserMessageStartsNewAssistantMessage() {
        var transcript = ChatTranscript()
        transcript.apply(delta("First answer"), now: t0)
        transcript.appendUserMessage("Next question", now: t0)
        transcript.apply(delta("Second"), now: t0)
        transcript.apply(delta(" answer"), now: t0)
        XCTAssertEqual(texts(transcript), ["First answer", "Next question", "Second answer"])
        XCTAssertEqual(transcript.messages.map(\.role), [.assistant, .user, .assistant])
    }

    // MARK: - Whole assistant messages

    func testAssistantMessageOverwritesStreamedText() {
        var transcript = ChatTranscript()
        transcript.apply(delta("Hel"), now: t0)
        transcript.apply(delta("lo"), now: t0)
        let whole = frame(#"{"type":"assistant_message","content":[{"type":"text","text":"Hello there, done."}]}"#)
        XCTAssertEqual(transcript.apply(whole, now: t0), [.activity])
        XCTAssertEqual(texts(transcript), ["Hello there, done."])
    }

    func testAssistantFrameOverwritesStreamedTextAndKeepsItsKey() {
        var transcript = ChatTranscript()
        transcript.apply(delta("Work"), now: t0)
        transcript.apply(assistant("Working on it.", uuid: "a-1"), now: t0)
        XCTAssertEqual(texts(transcript), ["Working on it."])
        XCTAssertEqual(transcript.messages[0].streamKey, "a-1")
        // New deltas after the whole message start a new message instead of growing the old one.
        transcript.apply(delta("Next"), now: t0)
        XCTAssertEqual(texts(transcript), ["Working on it.", "Next"])
    }

    func testAssistantSnapshotsThatGrowReplaceEachOther() {
        var transcript = ChatTranscript()
        for text in ["Hel", "Hello", "Hello world"] {
            transcript.apply(frame(#"{"type":"assistant_message","content":[{"type":"text","text":"\#(text)"}]}"#), now: t0)
        }
        XCTAssertEqual(texts(transcript), ["Hello world"])
    }

    func testDistinctAssistantMessagesAppend() {
        var transcript = ChatTranscript()
        transcript.apply(assistant("First.", uuid: "a-1"), now: t0)
        transcript.apply(assistant("Second.", uuid: "a-2"), now: t0)
        XCTAssertEqual(texts(transcript), ["First.", "Second."])
    }

    func testThinkingAndTextBlocks() {
        var transcript = ChatTranscript()
        transcript.apply(frame(#"""
        {"type":"assistant","uuid":"a-1","message":{"role":"assistant","content":[
          {"type":"thinking","thinking":"Let me look."},{"type":"text","text":"Found it."}]}}
        """#), now: t0)
        XCTAssertEqual(transcript.messages.count, 1)
        XCTAssertEqual(transcript.messages[0].contents, [.thinking("Let me look."), .text("Found it.")])
    }

    // MARK: - Duplicates

    func testSameKeyIsAppliedOnce() {
        var transcript = ChatTranscript()
        transcript.apply(assistant("Once.", uuid: "a-1"), now: t0)
        XCTAssertEqual(transcript.apply(assistant("Once.", uuid: "a-1"), now: t0.addingTimeInterval(20)), [])
        XCTAssertEqual(texts(transcript), ["Once."])
    }

    func testSameContentUnderAnotherIdIsDroppedWithinTheWindow() {
        var transcript = ChatTranscript()
        transcript.apply(assistant("Once.", uuid: "a-1"), now: t0)
        XCTAssertEqual(transcript.apply(assistant("Once.", uuid: "a-2"), now: t0.addingTimeInterval(2)), [])
        XCTAssertEqual(texts(transcript), ["Once."])
    }

    func testGitCommitIsShownOnce() {
        var transcript = ChatTranscript()
        let commit = frame(#"{"type":"git_commit","project_id":"p1","message":"feat: slots","files":["a.ts","b.ts"]}"#)
        XCTAssertEqual(transcript.apply(commit, now: t0), [.activity])
        XCTAssertEqual(transcript.apply(commit, now: t0.addingTimeInterval(1)), [])
        // Outside the fingerprint window the content key still recognizes it.
        transcript.apply(commit, now: t0.addingTimeInterval(30))
        XCTAssertEqual(transcript.messages.count, 1)
        XCTAssertEqual(transcript.messages[0].contents, [.gitCommit(projectId: "p1", message: "feat: slots", files: ["a.ts", "b.ts"])])
    }

    func testNewSessionForgetsSeenKeys() {
        var transcript = ChatTranscript()
        transcript.beginSession("s-1")
        transcript.apply(assistant("Hello.", uuid: "a-1"), now: t0)
        transcript.beginSession("s-1")
        XCTAssertEqual(transcript.apply(assistant("Hello.", uuid: "a-1"), now: t0.addingTimeInterval(60)), [])
        transcript.replaceMessages([])
        transcript.beginSession("s-2")
        XCTAssertEqual(transcript.apply(assistant("Hello.", uuid: "a-1"), now: t0.addingTimeInterval(61)), [.activity])
        XCTAssertEqual(texts(transcript), ["Hello."])
    }

    // MARK: - Tools

    func testToolResultIsPairedWithItsCall() {
        var transcript = ChatTranscript()
        transcript.apply(toolUse(id: "t1"), now: t0)
        XCTAssertEqual(tools(transcript).map(\.status), [.processing])
        XCTAssertEqual(transcript.apply(toolResult(id: "t1", text: "file-a"), now: t0), [.activity])
        XCTAssertEqual(transcript.messages.count, 1)
        let call = tools(transcript)[0]
        XCTAssertEqual(call.name, "Bash")
        XCTAssertEqual(call.status, .done)
        XCTAssertEqual(call.output, "file-a")
        XCTAssertFalse(call.outputIsError)
    }

    func testFailedToolResultMarksTheCall() {
        var transcript = ChatTranscript()
        transcript.apply(toolUse(id: "t1"), now: t0)
        transcript.apply(toolResult(id: "t1", text: "exit 1", isError: true), now: t0)
        let call = tools(transcript)[0]
        XCTAssertEqual(call.status, .error)
        XCTAssertTrue(call.outputIsError)
        XCTAssertEqual(call.output, "exit 1")
    }

    func testResultsPairByIdWhenToolsOverlap() {
        var transcript = ChatTranscript()
        transcript.apply(toolUse(id: "t1", name: "Read"), now: t0)
        transcript.apply(toolUse(id: "t2", name: "Grep"), now: t0)
        transcript.apply(toolResult(id: "t1", text: "one"), now: t0)
        transcript.apply(toolResult(id: "t2", text: "two"), now: t0)
        XCTAssertEqual(transcript.messages.count, 2)
        XCTAssertEqual(tools(transcript).map(\.name), ["Read", "Grep"])
        XCTAssertEqual(tools(transcript).map(\.output), ["one", "two"])
    }

    func testRepeatedToolUseDoesNotResetItsResult() {
        var transcript = ChatTranscript()
        transcript.apply(toolUse(id: "t1", uuid: "a-1"), now: t0)
        transcript.apply(toolResult(id: "t1", text: "done"), now: t0)
        transcript.apply(toolUse(id: "t1", uuid: "a-9"), now: t0.addingTimeInterval(20))
        XCTAssertEqual(transcript.messages.count, 1)
        XCTAssertEqual(tools(transcript)[0].output, "done")
        XCTAssertEqual(tools(transcript)[0].status, .done)
    }

    func testNextAssistantMessageFinishesARunningTool() {
        var transcript = ChatTranscript()
        transcript.apply(toolUse(id: "t1"), now: t0)
        transcript.apply(assistant("Moving on.", uuid: "a-2"), now: t0)
        XCTAssertEqual(tools(transcript)[0].status, .done)
    }

    func testToolStartOutputEndUpdateOneCall() {
        var transcript = ChatTranscript()
        transcript.apply(frame(#"{"type":"tool_start","tool_call_id":"c1","tool_name":"shell","input":{"cmd":"npm test"}}"#), now: t0)
        transcript.apply(frame(#"{"type":"tool_output_delta","tool_call_id":"c1","tool_name":"shell","delta":"PASS a\n"}"#), now: t0)
        transcript.apply(frame(#"{"type":"tool_output_delta","tool_call_id":"c1","tool_name":"shell","delta":"PASS b\n"}"#), now: t0)
        XCTAssertEqual(tools(transcript).map(\.status), [.processing])
        transcript.apply(frame(#"{"type":"tool_end","tool_call_id":"c1","tool_name":"shell","success":true}"#), now: t0)
        XCTAssertEqual(transcript.messages.count, 1)
        let call = tools(transcript)[0]
        XCTAssertEqual(call.status, .done)
        XCTAssertEqual(call.output, "PASS a\nPASS b\n")
        XCTAssertEqual(call.input, .object(["cmd": .string("npm test")]))
    }

    func testToolEndFailure() {
        var transcript = ChatTranscript()
        transcript.apply(frame(#"{"type":"tool_start","tool_call_id":"c1","tool_name":"shell"}"#), now: t0)
        transcript.apply(frame(#"{"type":"tool_end","tool_call_id":"c1","tool_name":"shell","success":false}"#), now: t0)
        XCTAssertEqual(tools(transcript).map(\.status), [.error])
    }

    func testCodexToolCallIsOneCard() {
        var transcript = ChatTranscript()
        transcript.apply(frame(#"""
        {"type":"codex_event","event":{"type":"item.started","item":{"id":"i1","type":"mcp_tool_call","tool":"read_file","arguments":{"path":"a.ts"}}}}
        """#), now: t0)
        transcript.apply(frame(#"""
        {"type":"codex_event","event":{"type":"item.completed","item":{"id":"i1","type":"mcp_tool_call","tool":"read_file",
          "arguments":{"path":"a.ts"},"result":{"content":[{"type":"text","text":"export {}"}]}}}}
        """#), now: t0)
        transcript.apply(frame(#"{"type":"codex_event","event":{"type":"item.completed","item":{"id":"i2","type":"agent_message","text":"All set."}}}"#), now: t0)
        transcript.apply(frame(#"{"type":"codex_event","event":{"type":"turn.completed"}}"#), now: t0)
        XCTAssertEqual(transcript.messages.count, 2)
        XCTAssertEqual(tools(transcript).map(\.status), [.done])
        XCTAssertEqual(tools(transcript)[0].output, "export {}")
        XCTAssertEqual(transcript.messages[1].contents, [.text("All set.")])
    }

    func testSettleRunningTools() {
        var transcript = ChatTranscript()
        transcript.apply(toolUse(id: "t1"), now: t0)
        transcript.settleRunningTools()
        XCTAssertEqual(tools(transcript).map(\.status), [.done])
    }

    // MARK: - End of a run

    func testResultEndsTheRunAndLaterFramesAreIgnored() {
        var transcript = ChatTranscript()
        transcript.apply(assistant("Working.", uuid: "a-1"), now: t0)
        XCTAssertEqual(transcript.apply(frame(#"{"type":"result","subtype":"success","result":"All done.","session_id":"s1"}"#), now: t0), [.finished])
        XCTAssertEqual(transcript.messages.count, 2)
        XCTAssertNotNil(transcript.messages[1].contents.first?.resultPayload)

        XCTAssertEqual(transcript.apply(assistant("Late.", uuid: "a-2"), now: t0), [])
        XCTAssertEqual(transcript.apply(delta("late"), now: t0), [])
        XCTAssertEqual(transcript.messages.count, 2)

        transcript.beginRun()
        XCTAssertEqual(transcript.apply(assistant("New run.", uuid: "a-3"), now: t0), [.activity])
        XCTAssertEqual(transcript.messages.count, 3)
    }

    func testResultRepeatingTheLastAnswerIsNotShownTwice() {
        var transcript = ChatTranscript()
        transcript.apply(assistant("The picker is in place.", uuid: "a-1"), now: t0)
        XCTAssertEqual(transcript.apply(frame(#"{"type":"result","result":"The picker is in place."}"#), now: t0), [.finished])
        XCTAssertEqual(texts(transcript), ["The picker is in place."])
    }

    func testCompleteEndsTheRun() {
        var transcript = ChatTranscript()
        transcript.apply(toolUse(id: "t1"), now: t0)
        XCTAssertEqual(transcript.apply(frame(#"{"type":"complete"}"#), now: t0), [.finished])
        XCTAssertEqual(tools(transcript).map(\.status), [.done])
        XCTAssertEqual(transcript.messages.count, 1)
    }

    func testErrorEndsTheRun() {
        var transcript = ChatTranscript()
        transcript.apply(toolUse(id: "t1"), now: t0)
        XCTAssertEqual(transcript.apply(frame(#"{"type":"error","message":"Agent crashed"}"#), now: t0), [.failed("Agent crashed")])
        XCTAssertEqual(transcript.messages.last?.role, .error)
        XCTAssertEqual(transcript.messages.last?.contents, [.failure("Agent crashed")])
        XCTAssertEqual(tools(transcript).map(\.status), [.error])
        XCTAssertEqual(transcript.apply(assistant("Late.", uuid: "a-2"), now: t0), [])
    }

    func testSessionFailureReadsNestedMessage() {
        var transcript = ChatTranscript()
        let events = transcript.apply(frame(#"{"type":"session_failure","error":{"message":"Out of credits"}}"#), now: t0)
        XCTAssertEqual(events, [.failed("Out of credits")])
    }

    func testCancelledFromServer() {
        var transcript = ChatTranscript()
        transcript.apply(toolUse(id: "t1"), now: t0)
        XCTAssertEqual(transcript.apply(frame(#"{"type":"cancelled","session_id":"s1"}"#), now: t0), [.cancelled])
        XCTAssertEqual(transcript.messages.last?.contents, [.cancelled])
        XCTAssertEqual(transcript.messages.last?.role, .warning)
        XCTAssertEqual(tools(transcript).map(\.status), [.warning])
    }

    func testLocalCancelIsNotRepeatedByTheServer() {
        var transcript = ChatTranscript()
        transcript.apply(delta("Half an ans"), now: t0)
        transcript.markCancelled(now: t0)
        XCTAssertEqual(transcript.apply(frame(#"{"type":"cancelled","session_id":"s1"}"#), now: t0), [])
        XCTAssertEqual(transcript.apply(delta("wer"), now: t0), [])
        XCTAssertEqual(transcript.messages.count, 2)
        XCTAssertEqual(texts(transcript)[0], "Half an ans")
        XCTAssertEqual(transcript.messages[1].contents, [.cancelled])
    }

    func testGitAndDeploymentStillArriveAfterTheRunEnded() {
        var transcript = ChatTranscript()
        transcript.apply(frame(#"{"type":"result","result":"Done."}"#), now: t0)
        XCTAssertEqual(transcript.apply(frame(#"{"type":"git_push","project_id":"p1","branch":"dev","success":true}"#), now: t0), [.activity])
        XCTAssertEqual(transcript.apply(frame(#"{"type":"deployment_start"}"#), now: t0), [.deployment(DeploymentStatus(phase: .started))])
        XCTAssertEqual(transcript.messages.count, 3)
    }

    // MARK: - Turns

    func testFramesOfAnotherTurnAreIgnored() {
        var transcript = ChatTranscript()
        transcript.beginRun(turnId: "turn-2")
        XCTAssertEqual(transcript.apply(assistant("Old turn.", uuid: "a-1", turn: "turn-1"), now: t0), [])
        XCTAssertEqual(transcript.apply(assistant("This turn.", uuid: "a-2", turn: "turn-2"), now: t0), [.activity])
        XCTAssertEqual(transcript.apply(assistant("No turn.", uuid: "a-3"), now: t0), [.activity])
        XCTAssertEqual(texts(transcript), ["This turn.", "No turn."])
        XCTAssertEqual(transcript.messages[0].turnId, "turn-2")
    }

    func testTurnStartedSetsTheCurrentTurn() {
        var transcript = ChatTranscript()
        XCTAssertEqual(transcript.apply(frame(#"{"type":"turn_started","turn_id":"turn-7"}"#), now: t0), [])
        XCTAssertEqual(transcript.apply(assistant("Other.", uuid: "a-1", turn: "turn-6"), now: t0), [])
        XCTAssertEqual(transcript.apply(assistant("Mine.", uuid: "a-2", turn: "turn-7"), now: t0), [.activity])
        XCTAssertEqual(texts(transcript), ["Mine."])
    }

    // MARK: - Bookkeeping frames

    func testBookkeepingFramesChangeNothing() {
        var transcript = ChatTranscript()
        for json in [
            #"{"type":"system","subtype":"init","session_id":"s1"}"#,
            #"{"type":"history","messages":[]}"#,
            #"{"type":"history_complete"}"#,
            #"{"type":"proxy_status","status":"connected"}"#,
            #"{"type":"deployment_status","status":"BUILDING"}"#,
            #"{"type":"user","message":{"role":"user","content":[{"type":"text","text":"my own prompt"}]}}"#,
            #"{"no_type":true}"#,
            #"[1,2,3]"#,
        ] {
            XCTAssertEqual(transcript.apply(frame(json), now: t0), [], json)
        }
        XCTAssertTrue(transcript.messages.isEmpty)
    }

    func testProxyFailureIsReported() {
        var transcript = ChatTranscript()
        XCTAssertEqual(transcript.apply(frame(#"{"type":"proxy_status","status":"remote_connect_failed"}"#), now: t0), [.connectionRefused])
    }

    func testFrameSentAsJSONText() {
        var transcript = ChatTranscript()
        let inner = #"{"type":"content_block_delta","delta":{"type":"text_delta","text":"Hi"}}"#
        XCTAssertEqual(transcript.apply(.string(inner), now: t0), [.activity])
        XCTAssertEqual(texts(transcript), ["Hi"])
    }

    // MARK: - Deployment

    func testDeploymentUpdatesOneCard() {
        var transcript = ChatTranscript()
        transcript.appendUserMessage("Deploy it", now: t0)
        XCTAssertEqual(transcript.apply(frame(#"{"type":"deployment_start"}"#), now: t0), [.deployment(DeploymentStatus(phase: .started))])
        transcript.apply(frame(#"{"type":"deployment_checking","payload":{"retry_count":0}}"#), now: t0.addingTimeInterval(1))
        transcript.apply(frame(#"{"type":"deployment_failed","payload":{"retry_count":1,"max_retries":3,"error_logs":"Type error in cart.ts"}}"#), now: t0.addingTimeInterval(2))
        transcript.apply(frame(#"{"type":"deployment_auto_fixing","payload":{"retry_count":1}}"#), now: t0.addingTimeInterval(3))
        XCTAssertEqual(transcript.messages.count, 2)
        XCTAssertEqual(transcript.messages[1].contents.first?.deployment?.phase, .autoFixing)

        let done = transcript.apply(frame(#"{"type":"deployment_success","payload":{"vercel_url":"https://shop-preview.example.app"}}"#), now: t0.addingTimeInterval(4))
        XCTAssertEqual(done, [.deployment(DeploymentStatus(phase: .succeeded, url: "https://shop-preview.example.app"))])
        XCTAssertEqual(transcript.messages.count, 2)
        XCTAssertEqual(transcript.messages[1].contents, [.deployment(DeploymentStatus(phase: .succeeded, url: "https://shop-preview.example.app"))])

        // A late "start" must not put the finished card back in progress.
        XCTAssertEqual(transcript.apply(frame(#"{"type":"deployment_start","late":true}"#), now: t0.addingTimeInterval(6)), [])
        XCTAssertEqual(transcript.messages[1].contents.first?.deployment?.phase, .succeeded)
    }

    func testNextPromptGetsItsOwnDeploymentCard() {
        var transcript = ChatTranscript()
        transcript.apply(frame(#"{"type":"deployment_start"}"#), now: t0)
        transcript.apply(frame(#"{"type":"deployment_success","payload":{"vercel_url":"https://a.example.app"}}"#), now: t0.addingTimeInterval(1))
        transcript.appendUserMessage("Again", now: t0.addingTimeInterval(60))
        transcript.beginRun()
        transcript.apply(frame(#"{"type":"deployment_start","n":2}"#), now: t0.addingTimeInterval(61))
        XCTAssertEqual(transcript.messages.count, 3)
        XCTAssertEqual(transcript.messages[0].contents.first?.deployment?.phase, .succeeded)
        XCTAssertEqual(transcript.messages[2].contents.first?.deployment?.phase, .started)
    }

    func testDeploymentGaveUp() {
        var transcript = ChatTranscript()
        let events = transcript.apply(frame(#"{"type":"deployment_max_retries_reached","payload":{"retry_count":3,"last_error":"Build failed"}}"#), now: t0)
        XCTAssertEqual(events, [.deployment(DeploymentStatus(phase: .gaveUp, retryCount: 3, detail: "Build failed"))])
    }

    // MARK: - Local edits

    func testUserMessageDeliveryAndRemoval() {
        var transcript = ChatTranscript()
        let id = transcript.appendUserMessage("Hello", attachments: ["https://img.example/a.png"], now: t0)
        XCTAssertEqual(transcript.messages[0].delivery, .pending)
        XCTAssertEqual(transcript.messages[0].attachments, ["https://img.example/a.png"])
        transcript.setDelivery(.sent, for: id)
        XCTAssertEqual(transcript.messages[0].delivery, .sent)
        transcript.setDelivery(.failed, for: "missing")
        XCTAssertEqual(transcript.messages[0].delivery, .sent)
        transcript.removeMessage(id: id)
        XCTAssertTrue(transcript.messages.isEmpty)
    }

    func testMessageIdsAreUnique() {
        var transcript = ChatTranscript()
        transcript.appendUserMessage("One", now: t0)
        transcript.apply(delta("a"), now: t0)
        transcript.appendUserMessage("Two", now: t0)
        transcript.apply(toolUse(id: "t1"), now: t0)
        transcript.apply(frame(#"{"type":"error","message":"x"}"#), now: t0)
        XCTAssertEqual(Set(transcript.messages.map(\.id)).count, transcript.messages.count)
    }
}
