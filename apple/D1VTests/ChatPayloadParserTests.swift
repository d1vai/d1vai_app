import XCTest
@testable import D1V

/// Payload parsing and history preparation.
final class ChatPayloadParserTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    private func json(_ text: String) -> JSONValue {
        guard let value = JSONValue.parse(text) else {
            XCTFail("Invalid JSON in test: \(text)")
            return .null
        }
        return value
    }

    private func entry(_ id: String, _ direction: String = "assistant", type: String? = nil, text: String? = nil,
                       payload: String = "null", at offset: TimeInterval = 0) -> ChatHistoryEntry {
        ChatHistoryEntry(id: id, projectId: "p1", direction: direction, messageType: type, messageText: text,
                         payload: json(payload), createdAt: t0.addingTimeInterval(offset))
    }

    // MARK: - Small helpers

    func testTurnId() {
        XCTAssertEqual(ChatPayloadParser.turnId(json(#"{"turn_id":" t1 "}"#)), "t1")
        XCTAssertEqual(ChatPayloadParser.turnId(json(#"{"client_turn_id":"c1","turn_id":"t1"}"#)), "c1")
        XCTAssertEqual(ChatPayloadParser.turnId(json(#"{"message":{"turn_id":"m1"}}"#)), "m1")
        XCTAssertEqual(ChatPayloadParser.turnId(.string(#"{"turn_id":"s1"}"#)), "s1")
        XCTAssertNil(ChatPayloadParser.turnId(json(#"{"turn_id":""}"#)))
        XCTAssertNil(ChatPayloadParser.turnId(.string("plain text")))
    }

    func testTerminalTypes() {
        for type in ["complete", "result", "error", "cancelled", " Result "] {
            XCTAssertTrue(ChatPayloadParser.isTerminalType(type), type)
        }
        for type in ["assistant", "tool_result", "deployment_success", "git_push", "", nil] as [String?] {
            XCTAssertFalse(ChatPayloadParser.isTerminalType(type), type ?? "nil")
        }
    }

    func testFrameTypeLocations() {
        XCTAssertEqual(ChatPayloadParser.frameType(json(#"{"type":"assistant"}"#)), "assistant")
        XCTAssertEqual(ChatPayloadParser.frameType(json(#"{"payload":{"type":"result"}}"#)), "result")
        XCTAssertEqual(ChatPayloadParser.frameType(json(#"{"message":{"type":"message"}}"#)), "message")
        XCTAssertEqual(ChatPayloadParser.frameType(json(#"{"message_type":"prompt"}"#)), "prompt")
        XCTAssertNil(ChatPayloadParser.frameType(json(#"{"type":" "}"#)))
        XCTAssertNil(ChatPayloadParser.frameType(json(#"{"data":1}"#)))
    }

    func testDeltaText() {
        XCTAssertEqual(ChatPayloadParser.deltaText(json(#"{"type":"content_block_delta","delta":{"type":"text_delta","text":"a"}}"#)), "a")
        XCTAssertNil(ChatPayloadParser.deltaText(json(#"{"type":"content_block_delta","delta":{"type":"input_json_delta","partial_json":"{"}}"#)))
        XCTAssertEqual(ChatPayloadParser.deltaText(json(#"{"type":"message_delta","delta":{"text":"b"}}"#)), "b")
        XCTAssertEqual(ChatPayloadParser.deltaText(json(#"{"type":"assistant_message","content":[{"type":"text","text":"x"},{"type":"tool_use","name":"n"},{"type":"text","text":"y"}]}"#)), "x\ny")
        XCTAssertEqual(ChatPayloadParser.deltaText(json(#"{"type":"notice","message":"hello"}"#)), "hello")
        XCTAssertEqual(ChatPayloadParser.deltaText(json(#"{"detail":"why"}"#)), "why")
    }

    func testSystemPayload() {
        XCTAssertTrue(ChatPayloadParser.isSystemPayload(json(#"{"type":"system","subtype":"init"}"#)))
        XCTAssertTrue(ChatPayloadParser.isSystemPayload(json(#"{"role":"system"}"#)))
        XCTAssertTrue(ChatPayloadParser.isSystemPayload(json(#"{"type":"x","message":{"role":"system"}}"#)))
        XCTAssertFalse(ChatPayloadParser.isSystemPayload(json(#"{"type":"assistant"}"#)))
    }

    func testPreviewURLPriority() {
        XCTAssertEqual(ChatPayloadParser.previewURL(from: json(#"{"url":"https://c","vercel_url":"https://b","custom_url":"https://a"}"#)), "https://a")
        XCTAssertEqual(ChatPayloadParser.previewURL(from: json(#"{"custom_url":null,"latest_preview_url":" https://p "}"#)), "https://p")
        XCTAssertNil(ChatPayloadParser.previewURL(from: json(#"{"other":"x"}"#)))
        XCTAssertNil(ChatPayloadParser.previewURL(from: nil))
    }

    func testResultText() {
        XCTAssertEqual(ChatPayloadParser.resultText(json(#"{"type":"result","result":" Done. \n"}"#)), "Done.")
        XCTAssertEqual(ChatPayloadParser.resultText(json(#"{"type":"result","output":"Out"}"#)), "Out")
        XCTAssertEqual(ChatPayloadParser.resultText(json(#"{"type":"result","message":"Msg"}"#)), "Msg")
        XCTAssertEqual(ChatPayloadParser.resultText(.string("plain")), "plain")
        XCTAssertEqual(ChatPayloadParser.resultText(json(#"{"type":"result","duration_ms":12}"#)), "")
    }

    // MARK: - Payload → contents

    func testAssistantBlocks() {
        let contents = ChatPayloadParser.contents(fromPayload: json(#"""
        {"type":"assistant","message":{"role":"assistant","content":[
          {"type":"thinking","thinking":"Plan first."},
          {"type":"text","text":"Reading the files."},
          {"type":"tool_use","id":"t1","name":"Read","input":{"file_path":"a.ts"}},
          {"type":"tool_use","id":"t2","name":"Grep","input":{"pattern":"x"}},
          {"type":"image","source":{}}]}}
        """#))
        XCTAssertEqual(contents.count, 4)
        XCTAssertEqual(contents[0], .thinking("Plan first."))
        XCTAssertEqual(contents[1], .text("Reading the files."))
        // Only the newest call of a message can still be running.
        XCTAssertEqual(contents[2].toolCall?.status, .done)
        XCTAssertEqual(contents[3].toolCall?.status, .processing)
        XCTAssertEqual(contents[3].toolCall?.name, "Grep")
        XCTAssertEqual(contents[3].toolCall?.id, "t2")
        XCTAssertEqual(contents[2].toolCall?.input, .object(["file_path": .string("a.ts")]))
    }

    func testRenderAsThinking() {
        let contents = ChatPayloadParser.contents(fromPayload: json(#"{"type":"assistant_message","render_as":"thinking","content":[{"type":"text","text":"hmm"}]}"#))
        XCTAssertEqual(contents, [.thinking("hmm")])
    }

    func testAssistantWrappedUnderAnotherType() {
        let contents = ChatPayloadParser.contents(fromPayload: json(#"{"type":"session_message","message":{"role":"assistant","content":[{"type":"text","text":"Hi"}]}}"#))
        XCTAssertEqual(contents, [.text("Hi")])
    }

    func testUserToolResults() {
        let contents = ChatPayloadParser.contents(fromPayload: json(#"""
        {"type":"user","message":{"role":"user","content":[
          {"type":"tool_result","tool_use_id":"t1","content":"plain"},
          {"type":"tool_result","tool_use_id":"t2","is_error":true,"content":[{"type":"text","text":"line 1"},{"type":"text","text":"line 2"}]},
          {"type":"tool_result","content":"no id"}]}}
        """#))
        XCTAssertEqual(contents, [
            .code("plain", subtype: "tool_result:t1"),
            .code("line 1\nline 2", subtype: "tool_result_error:t2"),
            .code("no id", subtype: "tool_result"),
        ])
    }

    func testSimplePayloads() {
        XCTAssertEqual(ChatPayloadParser.contents(fromPayload: json(#"{"type":"git_commit","project_id":"p","message":"fix: x","files":["a","b"]}"#)),
                       [.gitCommit(projectId: "p", message: "fix: x", files: ["a", "b"])])
        XCTAssertEqual(ChatPayloadParser.contents(fromPayload: json(#"{"type":"git_push","project_id":"p","branch":"dev","success":false,"error":"rejected"}"#)),
                       [.gitPush(projectId: "p", branch: "dev", success: false, error: "rejected")])
        XCTAssertEqual(ChatPayloadParser.contents(fromPayload: json(#"{"type":"error","error":"bad"}"#)), [.failure("bad")])
        XCTAssertEqual(ChatPayloadParser.contents(fromPayload: json(#"{"type":"session_failure","message":"worse"}"#)), [.failure("worse")])
        XCTAssertEqual(ChatPayloadParser.contents(fromPayload: json(#"{"type":"cancelled"}"#)), [.cancelled])
        XCTAssertEqual(ChatPayloadParser.contents(fromPayload: json(#"{"type":"complete"}"#)), [])
        XCTAssertEqual(ChatPayloadParser.contents(fromPayload: json(#"{"type":"system","subtype":"init"}"#)), [])
        XCTAssertEqual(ChatPayloadParser.contents(fromPayload: json(#"{"prompt":"Build a shop"}"#)), [.text("Build a shop")])
        XCTAssertEqual(ChatPayloadParser.contents(fromPayload: .string("just text")), [.text("just text")])
        XCTAssertEqual(ChatPayloadParser.contents(fromPayload: json(#"{"type":"task_update","content":"step 2","is_error":true}"#)),
                       [.code("step 2", subtype: "tool_result_error")])
        XCTAssertEqual(ChatPayloadParser.contents(fromPayload: json(#"{"type":"tool_result","tool_use_id":"t9","content":"out"}"#)),
                       [.code("out", subtype: "tool_result:t9")])
    }

    func testResultAndUnknownPayloads() {
        let result = json(#"{"type":"result","result":"Done"}"#)
        XCTAssertEqual(ChatPayloadParser.contents(fromPayload: result), [.result(result)])
        let unknown = json(#"{"type":"telemetry","value":3}"#)
        XCTAssertEqual(ChatPayloadParser.contents(fromPayload: unknown), [.raw(unknown)])
        XCTAssertEqual(ChatPayloadParser.contents(fromPayload: json(#"{"type":"note","message":{"content":"inline"}}"#)), [.text("inline")])
    }

    func testDeploymentPayloads() {
        XCTAssertEqual(ChatPayloadParser.contents(fromPayload: json(#"{"type":"deployment_checking","payload":{"retry_count":2}}"#)),
                       [.deployment(DeploymentStatus(phase: .checking, retryCount: 2))])
        XCTAssertEqual(ChatPayloadParser.contents(fromPayload: json(#"{"type":"deployment_failed","payload":{"retry_count":1,"max_retries":3,"error_logs":"boom"}}"#)),
                       [.deployment(DeploymentStatus(phase: .failed, retryCount: 1, maxRetries: 3, detail: "boom"))])
        XCTAssertEqual(ChatPayloadParser.contents(fromPayload: json(#"{"type":"deployment_success","payload":{"custom_url":"https://shop.example.com","vercel_url":"https://v.example.app"}}"#)),
                       [.deployment(DeploymentStatus(phase: .succeeded, url: "https://shop.example.com"))])
        XCTAssertEqual(ChatPayloadParser.contents(fromPayload: json(#"{"type":"deployment_complete","url":"https://top.example.app"}"#)),
                       [.deployment(DeploymentStatus(phase: .succeeded, url: "https://top.example.app"))])
        let long = String(repeating: "e", count: 2000)
        let failed = ChatPayloadParser.contents(fromPayload: .object(["type": .string("deployment_failed"), "payload": .object(["error_logs": .string(long)])]))
        XCTAssertEqual(failed.first?.deployment?.detail?.count, 800)
    }

    func testStructuredPayloadWinsOverMessageText() {
        let tool = #"{"type":"assistant","message":{"role":"assistant","content":[{"type":"tool_use","id":"t1","name":"Bash","input":{}}]}}"#
        XCTAssertEqual(ChatPayloadParser.contents(messageText: "Bash", payload: json(tool)).first?.toolCall?.name, "Bash")
        XCTAssertEqual(ChatPayloadParser.contents(messageText: "  Stored text ", payload: json(#"{"type":"note","value":1}"#)), [.text("Stored text")])
        XCTAssertEqual(ChatPayloadParser.contents(messageText: "ignored", payload: json(#"{"type":"complete"}"#)), [])
        XCTAssertEqual(ChatPayloadParser.contents(messageText: nil, payload: json(#"{"prompt":"From payload"}"#)), [.text("From payload")])
    }

    // MARK: - History rows

    func testHistoryRowRoles() {
        XCTAssertEqual(ChatPayloadParser.message(from: entry("1", "user", type: "prompt", text: "Hi", payload: #"{"prompt":"Hi"}"#))?.role, .user)
        XCTAssertEqual(ChatPayloadParser.message(from: entry("2", "assistant", text: "Hello"))?.role, .assistant)
        XCTAssertEqual(ChatPayloadParser.message(from: entry("3", "agent", payload: #"{"type":"error","message":"x"}"#))?.role, .error)
        XCTAssertEqual(ChatPayloadParser.message(from: entry("4", "agent", payload: #"{"type":"cancelled"}"#))?.role, .warning)
    }

    func testHistoryRowsWithNothingToShow() {
        XCTAssertNil(ChatPayloadParser.message(from: entry("1", payload: #"{"type":"complete"}"#)))
        XCTAssertNil(ChatPayloadParser.message(from: entry("2", payload: #"{"type":"system","subtype":"init"}"#)))
        XCTAssertNil(ChatPayloadParser.message(from: entry("3", type: "history_complete")))
        XCTAssertNil(ChatPayloadParser.message(from: entry("4", text: "   ")))
        XCTAssertNil(ChatPayloadParser.message(from: entry("5", payload: #"{"type":"assistant","message":{"role":"assistant","content":[]}}"#)))
    }

    func testHistoryToolCallsNeverLookRunning() {
        let message = ChatPayloadParser.message(from: entry("1", payload: #"""
        {"type":"assistant","turn_id":"t1","message":{"role":"assistant","content":[{"type":"tool_use","id":"x","name":"Bash","input":{}}]}}
        """#))
        XCTAssertEqual(message?.contents.first?.toolCall?.status, .done)
        XCTAssertEqual(message?.turnId, "t1")
        XCTAssertEqual(message?.id, "1")
        XCTAssertEqual(message?.createdAt, t0)
    }

    func testHistoryRowTypeOnlyOnTheRow() {
        let message = ChatPayloadParser.message(from: entry("1", type: "git_commit", text: "feat: a", payload: #"{"message":"feat: a","files":["a.ts"]}"#))
        XCTAssertEqual(message?.contents, [.gitCommit(projectId: nil, message: "feat: a", files: ["a.ts"])])
    }

    func testHistoryPayloadStoredAsText() {
        let row = ChatHistoryEntry(id: "1", direction: "assistant", payload: .string(#"{"type":"result","result":"Done"}"#), createdAt: t0)
        XCTAssertEqual(ChatPayloadParser.message(from: row)?.contents.first?.resultPayload, json(#"{"type":"result","result":"Done"}"#))
    }

    // MARK: - Attachments

    func testComposeAndSplitAttachments() {
        let urls = ["https://img.example/a.png", "https://img.example/b.jpg"]
        let prompt = ChatPayloadParser.composePrompt("  Match this design \n", imageURLs: urls)
        XCTAssertEqual(prompt, "Match this design\n\n![image](https://img.example/a.png)\n![image](https://img.example/b.jpg)")
        let split = ChatPayloadParser.splitAttachments(prompt)
        XCTAssertEqual(split.prompt, "Match this design")
        XCTAssertEqual(split.urls, urls)

        XCTAssertEqual(ChatPayloadParser.composePrompt("Only text", imageURLs: []), "Only text")
        let onlyImage = ChatPayloadParser.composePrompt("", imageURLs: [urls[0]])
        XCTAssertEqual(onlyImage, "![image](https://img.example/a.png)")
        XCTAssertEqual(ChatPayloadParser.splitAttachments(onlyImage).prompt, "")
        XCTAssertEqual(ChatPayloadParser.splitAttachments(onlyImage).urls, [urls[0]])
    }

    func testSplitLeavesOtherTextAlone() {
        let inline = "See ![shot](https://img.example/a.png) above\nand fix it"
        XCTAssertEqual(ChatPayloadParser.splitAttachments(inline).prompt, inline)
        XCTAssertTrue(ChatPayloadParser.splitAttachments(inline).urls.isEmpty)
        let local = "Fix\n\n![image](file:///tmp/a.png)"
        XCTAssertTrue(ChatPayloadParser.splitAttachments(local).urls.isEmpty)
        XCTAssertEqual(ChatPayloadParser.splitAttachments("No images\n").prompt, "No images\n")
    }

    func testUserHistoryRowShowsAttachments() {
        let text = "Match this\n\n![image](https://img.example/a.png)"
        let message = ChatPayloadParser.message(from: entry("1", "user", type: "prompt", text: text))
        XCTAssertEqual(message?.contents, [.text("Match this")])
        XCTAssertEqual(message?.attachments, ["https://img.example/a.png"])
    }

    // MARK: - History preparation

    func testPrepareHistoryPairsToolsAndDropsRepeatedResult() {
        let rows = [
            entry("1", "user", type: "prompt", text: "Add a slot picker", payload: #"{"prompt":"Add a slot picker","turn_id":"t1","session_id":"s1"}"#, at: 0),
            entry("2", payload: #"{"type":"system","subtype":"init","turn_id":"t1"}"#, at: 1),
            entry("3", payload: #"{"type":"assistant","turn_id":"t1","message":{"role":"assistant","content":[{"type":"tool_use","id":"tu1","name":"Edit","input":{"file_path":"a.tsx"}}]}}"#, at: 2),
            entry("4", "user", payload: #"{"type":"user","turn_id":"t1","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"tu1","content":"File updated"}]}}"#, at: 3),
            entry("5", payload: #"{"type":"assistant","turn_id":"t1","message":{"role":"assistant","content":[{"type":"text","text":"The picker is in place."}]}}"#, at: 4),
            entry("6", payload: #"{"type":"result","turn_id":"t1","result":"The picker is in place."}"#, at: 5),
            entry("7", payload: #"{"type":"complete","turn_id":"t1"}"#, at: 6),
        ]
        let messages = ChatPayloadParser.prepareHistory(rows)
        XCTAssertEqual(messages.map(\.id), ["1", "3", "5"])
        XCTAssertEqual(messages.map(\.role), [.user, .assistant, .assistant])
        let call = messages[1].contents.first?.toolCall
        XCTAssertEqual(call?.name, "Edit")
        XCTAssertEqual(call?.output, "File updated")
        XCTAssertEqual(call?.status, .done)
    }

    func testResultWithNewTextIsKept() {
        let rows = [
            entry("1", "user", type: "prompt", text: "Go", payload: #"{"prompt":"Go","turn_id":"t1"}"#, at: 0),
            entry("2", payload: #"{"type":"assistant","turn_id":"t1","message":{"role":"assistant","content":[{"type":"text","text":"Working."}]}}"#, at: 1),
            entry("3", payload: #"{"type":"result","turn_id":"t1","result":"Summary of changes."}"#, at: 2),
            entry("4", payload: #"{"type":"result","turn_id":"t1","result":"Summary of changes."}"#, at: 3),
        ]
        XCTAssertEqual(ChatPayloadParser.prepareHistory(rows).map(\.id), ["1", "2", "3"])
    }

    func testRegroupTurnsKeepsATurnTogetherAndDropsADoubledPrompt() {
        let rows = [
            entry("p1", "user", type: "prompt", text: "First", payload: #"{"turn_id":"t1"}"#, at: 0),
            entry("p2", "user", type: "prompt", text: "Second", payload: #"{"turn_id":"t2"}"#, at: 1),
            entry("a1", text: "Answer one", payload: #"{"type":"note","turn_id":"t1"}"#, at: 2),
            entry("p1b", "user", type: "prompt", text: "First", payload: #"{"turn_id":"t1"}"#, at: 3),
            entry("a2", text: "Answer two", payload: #"{"type":"note","turn_id":"t2"}"#, at: 4),
            entry("x", text: "No turn", at: 5),
        ]
        XCTAssertEqual(ChatPayloadParser.regroupTurns(rows).map(\.id), ["p1", "a1", "p2", "a2", "x"])
    }

    func testOrphanToolResultBecomesOutputCard() {
        let messages = ChatPayloadParser.mergeToolResults([
            ChatMessage(id: "1", role: .user, createdAt: t0, contents: [.code("stderr text  \n", subtype: "tool_result_error:gone")]),
        ])
        XCTAssertEqual(messages.count, 1)
        XCTAssertEqual(messages[0].role, .assistant)
        let call = messages[0].contents.first?.toolCall
        XCTAssertEqual(call?.name, "output")
        XCTAssertEqual(call?.id, "gone")
        XCTAssertEqual(call?.output, "stderr text")
        XCTAssertEqual(call?.status, .error)
        XCTAssertEqual(call?.outputIsError, true)
    }

    func testResultWithoutIdGoesToTheNearestTool() {
        let messages = ChatPayloadParser.mergeToolResults([
            ChatMessage(id: "1", role: .assistant, createdAt: t0, contents: [.tool(ToolCall(id: "a", name: "Read", status: .done))]),
            ChatMessage(id: "2", role: .assistant, createdAt: t0, contents: [.tool(ToolCall(id: "b", name: "Bash"))]),
            ChatMessage(id: "3", role: .assistant, createdAt: t0, contents: [.code("first", subtype: "tool_result")]),
            ChatMessage(id: "4", role: .assistant, createdAt: t0, contents: [.code("second", subtype: "tool_result")]),
        ])
        XCTAssertEqual(messages.map(\.id), ["1", "2"])
        XCTAssertNil(messages[0].contents.first?.toolCall?.output)
        XCTAssertEqual(messages[1].contents.first?.toolCall?.output, "first\n\nsecond")
        XCTAssertEqual(messages[1].contents.first?.toolCall?.status, .done)
    }

    func testToolOutputIsCapped() {
        let big = String(repeating: "x", count: ChatPayloadParser.toolOutputLimit + 500) + "END"
        let messages = ChatPayloadParser.mergeToolResults([
            ChatMessage(id: "1", role: .assistant, createdAt: t0, contents: [.tool(ToolCall(id: "a", name: "Bash"))]),
            ChatMessage(id: "2", role: .user, createdAt: t0, contents: [.code(big, subtype: "tool_result:a")]),
        ])
        let output = messages[0].contents.first?.toolCall?.output ?? ""
        XCTAssertEqual(output.count, ChatPayloadParser.toolOutputLimit)
        XCTAssertTrue(output.hasSuffix("END"))
    }

    func testMessagesThatAreNotResultsAreUntouched() {
        let original = [
            ChatMessage(id: "1", role: .assistant, createdAt: t0, contents: [.text("Here is code"), .code("let a = 1", subtype: "swift")]),
            ChatMessage(id: "2", role: .user, createdAt: t0, contents: [.text("Thanks")]),
        ]
        XCTAssertEqual(ChatPayloadParser.mergeToolResults(original), original)
    }

    func testDeploymentRowsInHistory() {
        let rows = [
            entry("1", "user", type: "prompt", text: "Deploy", at: 0),
            entry("2", payload: #"{"type":"deployment_start"}"#, at: 1),
            entry("3", payload: #"{"type":"deployment_checking","payload":{"retry_count":0}}"#, at: 2),
            entry("4", payload: #"{"type":"deployment_failed","payload":{"retry_count":1,"error_logs":"x"}}"#, at: 3),
            entry("5", payload: #"{"type":"deployment_success","payload":{"vercel_url":"https://a.example.app"}}"#, at: 4),
            entry("6", payload: #"{"type":"deployment_complete"}"#, at: 5),
        ]
        let messages = ChatPayloadParser.prepareHistory(rows)
        XCTAssertEqual(messages.map(\.id), ["1", "5"])
        XCTAssertEqual(messages[1].contents, [.deployment(DeploymentStatus(phase: .succeeded, url: "https://a.example.app"))])
    }

    func testDedupeRepeatedAssistantTextWithinATurn() {
        let messages = [
            ChatMessage(id: "1", role: .assistant, createdAt: t0, contents: [.text("Same")], turnId: "t1"),
            ChatMessage(id: "2", role: .assistant, createdAt: t0, contents: [.text("Same")], turnId: "t1"),
            ChatMessage(id: "3", role: .assistant, createdAt: t0, contents: [.text("Same")], turnId: "t2"),
            ChatMessage(id: "4", role: .assistant, createdAt: t0, contents: [.text("Same")]),
            ChatMessage(id: "5", role: .assistant, createdAt: t0, contents: [.text("Same")]),
        ]
        XCTAssertEqual(ChatPayloadParser.dedupeRepeatedResults(messages).map(\.id), ["1", "3", "4", "5"])
    }

    // MARK: - Merging pages

    func testRefreshKeepsUnsentPrompts() {
        let history = [
            ChatMessage(id: "h1", role: .user, createdAt: t0, contents: [.text("Stored prompt")]),
            ChatMessage(id: "h2", role: .assistant, createdAt: t0.addingTimeInterval(5), contents: [.text("Answer")]),
        ]
        let local = [
            ChatMessage(id: "l0", role: .user, createdAt: t0.addingTimeInterval(-2), contents: [.text("Stored prompt")], delivery: .pending),
            ChatMessage(id: "l1", role: .user, createdAt: t0.addingTimeInterval(8), contents: [.text("Not stored yet")], delivery: .pending),
            ChatMessage(id: "l2", role: .user, createdAt: t0.addingTimeInterval(9), contents: [.text("Failed one")], delivery: .failed),
            ChatMessage(id: "l3", role: .user, createdAt: t0.addingTimeInterval(10), contents: [.text("Already sent")], delivery: .sent),
            ChatMessage(id: "l4", role: .assistant, createdAt: t0.addingTimeInterval(11), contents: [.text("Streaming")]),
        ]
        let merged = ChatPayloadParser.mergeRefreshedHistory(history, local: local)
        XCTAssertEqual(merged.map(\.id), ["h1", "h2", "l1", "l2"])
        XCTAssertEqual(ChatPayloadParser.mergeRefreshedHistory(history, local: []), history)
    }

    func testRefreshTreatsSameTextMuchLaterAsANewPrompt() {
        let history = [ChatMessage(id: "h1", role: .user, createdAt: t0, contents: [.text("yes")])]
        let local = [ChatMessage(id: "l1", role: .user, createdAt: t0.addingTimeInterval(3600), contents: [.text("yes")], delivery: .pending)]
        XCTAssertEqual(ChatPayloadParser.mergeRefreshedHistory(history, local: local).map(\.id), ["h1", "l1"])
    }

    func testPrependOlderDropsOverlap() {
        let a = ChatMessage(id: "a", role: .user, createdAt: t0, contents: [.text("A")])
        let b = ChatMessage(id: "b", role: .assistant, createdAt: t0.addingTimeInterval(1), contents: [.text("B")])
        let c = ChatMessage(id: "c", role: .user, createdAt: t0.addingTimeInterval(2), contents: [.text("C")])
        XCTAssertEqual(ChatPayloadParser.prependOlder([a, b], current: [b, c]).map(\.id), ["a", "b", "c"])
        XCTAssertEqual(ChatPayloadParser.prependOlder([], current: [b, c]).map(\.id), ["b", "c"])
    }

    // MARK: - History tail

    func testTailOfAFinishedRun() {
        let rows = [
            entry("1", "user", type: "prompt", text: "Go", payload: #"{"prompt":"Go","session_id":"s1","model":"gpt-5","engine":"codex"}"#, at: 0),
            entry("2", payload: #"{"type":"assistant","session_id":"s1","message":{"role":"assistant","content":[{"type":"text","text":"ok"}]}}"#, at: 1),
            entry("3", payload: #"{"type":"result","session_id":"s1","result":"ok"}"#, at: 2),
            entry("4", payload: #"{"type":"deployment_complete"}"#, at: 3),
        ]
        let tail = ChatPayloadParser.historyTail(rows)
        XCTAssertEqual(tail.latestType, "deployment_complete")
        XCTAssertEqual(tail.lastMeaningfulType, "result")
        XCTAssertEqual(tail.lastMeaningfulAt, t0.addingTimeInterval(2))
        XCTAssertTrue(tail.endedRun)
        XCTAssertEqual(tail.sessionId, "s1")
        XCTAssertEqual(tail.sessionAt, t0.addingTimeInterval(2))
        XCTAssertEqual(tail.model, "gpt-5")
        XCTAssertEqual(tail.engine, "codex")
    }

    func testTailOfARunStillInProgress() {
        let rows = [
            entry("2", payload: #"{"type":"assistant","session_id":"s2","message":{"role":"assistant","content":[]}}"#, at: 5),
            entry("1", "user", type: "prompt", text: "Go", payload: #"{"prompt":"Go","session_id":"s2"}"#, at: 0),
            entry("0", payload: #"{"type":"result","session_id":"s1","result":"earlier"}"#, at: -50),
        ]
        let tail = ChatPayloadParser.historyTail(rows)
        XCTAssertEqual(tail.latestType, "assistant")
        XCTAssertFalse(tail.endedRun)
        XCTAssertEqual(tail.sessionId, "s2")
        XCTAssertNil(tail.model)
        XCTAssertEqual(ChatPayloadParser.historyTail([]), ChatPayloadParser.HistoryTail())
    }

    // MARK: - Stream identity

    func testStreamKey() {
        XCTAssertEqual(ChatPayloadParser.streamKey(json(#"{"type":"assistant","uuid":"u1","message":{"id":"m1","content":[{"type":"text","text":"x"}]}}"#), type: "assistant"), "u1")
        XCTAssertEqual(ChatPayloadParser.streamKey(json(#"{"type":"assistant","message":{"id":"m1","content":[]}}"#), type: "assistant"), "m1")
        XCTAssertEqual(ChatPayloadParser.streamKey(json(#"{"type":"note","id":"i1"}"#), type: "note"), "i1")
        XCTAssertEqual(ChatPayloadParser.streamKey(json(#"{"type":"assistant","uuid":"u1","message":{"content":[{"type":"tool_use","id":"t1","name":"n"}]}}"#), type: "assistant"), "tool_use:t1")
        XCTAssertEqual(ChatPayloadParser.streamKey(json(#"{"type":"assistant_message","content":[{"type":"tool_use","id":"t2","name":"n"}]}"#), type: "assistant_message"), "tool_use:t2")
        XCTAssertEqual(ChatPayloadParser.streamKey(json(#"{"type":"tool_result","uuid":"u","tool_use_id":"t3"}"#), type: "tool_result"), "tool_result:t3")
        XCTAssertEqual(ChatPayloadParser.streamKey(json(#"{"type":"cancelled","session_id":"s1"}"#), type: "cancelled"), "cancelled:s1")
        XCTAssertNil(ChatPayloadParser.streamKey(json(#"{"type":"content_block_delta"}"#), type: "content_block_delta"))
    }

    func testFingerprintIgnoresIdsAndKeyOrder() {
        let a = json(#"{"type":"assistant","uuid":"u1","session_id":"s","message":{"content":[{"type":"text","text":"x"}]}}"#)
        let b = json(#"{"session_id":"s","uuid":"u2","type":"assistant","message":{"content":[{"text":"x","type":"text"}]}}"#)
        let c = json(#"{"type":"assistant","uuid":"u3","session_id":"s","message":{"content":[{"type":"text","text":"y"}]}}"#)
        let fa = ChatPayloadParser.eventFingerprint(a, type: "assistant")
        XCTAssertNotNil(fa)
        XCTAssertEqual(fa, ChatPayloadParser.eventFingerprint(b, type: "assistant"))
        XCTAssertNotEqual(fa, ChatPayloadParser.eventFingerprint(c, type: "assistant"))
        XCTAssertNil(ChatPayloadParser.eventFingerprint(json(#"{"type":"content_block_delta","delta":{"text":"x"}}"#), type: "content_block_delta"))
        XCTAssertNil(ChatPayloadParser.eventFingerprint(json(#"{"type":"error","message":"x"}"#), type: "error"))
    }

    // MARK: - Decoding

    func testHistoryPageAcceptsListOrWrapper() throws {
        let list = #"""
        [{"id":7,"project_id":"p1","direction":"user","message_type":"prompt","message_text":"Hi","payload":{"prompt":"Hi"},"created_at":"2026-12-01T08:00:00Z"},
         "garbage",
         {"id":"8","direction":"assistant","payload":"{\"type\":\"complete\"}","created_at":"2026-12-01T08:00:05.123456"}]
        """#
        let page = try JSONDecoder().decode(ChatHistoryPage.self, from: Data(list.utf8))
        XCTAssertEqual(page.entries.map(\.id), ["7", "8"])
        XCTAssertEqual(page.entries[0].messageType, "prompt")
        XCTAssertEqual(page.entries[0].payload, json(#"{"prompt":"Hi"}"#))
        XCTAssertNotEqual(page.entries[0].createdAt, .distantPast)
        XCTAssertNotEqual(page.entries[1].createdAt, .distantPast)
        XCTAssertLessThan(page.entries[0].createdAt, page.entries[1].createdAt)

        let wrapped = try JSONDecoder().decode(ChatHistoryPage.self, from: Data(#"{"items":\#(list),"total":2}"#.utf8))
        XCTAssertEqual(wrapped.entries.map(\.id), ["7", "8"])
        let empty = try JSONDecoder().decode(ChatHistoryPage.self, from: Data(#"{"total":0}"#.utf8))
        XCTAssertTrue(empty.entries.isEmpty)
    }

    func testCopyText() {
        let message = ChatMessage(id: "1", role: .assistant, contents: [
            .thinking("thought"), .text("answer"), .tool(ToolCall(name: "Bash", output: "out")), .cancelled, .text("  "),
            .gitCommit(projectId: nil, message: "feat: x", files: []),
        ])
        XCTAssertEqual(message.copyText, "thought\n\nanswer\n\nout\n\nfeat: x")
    }

    func testStableJSON() {
        XCTAssertEqual(json(#"{"b":[1,2.5,true,null],"a":"x\"y"}"#).stableJSON, #"{"a":"x\"y","b":[1,2.5,true,null]}"#)
        XCTAssertEqual(JSONValue.string(#"{"a":1}"#).coercedPayload, json(#"{"a":1}"#))
        XCTAssertEqual(JSONValue.string("{broken").coercedPayload, .string("{broken"))
    }
}
