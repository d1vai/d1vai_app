import XCTest
@testable import D1V

/// API models, the socket URL, the Markdown block parser and the syntax highlighter.
final class ChatSupportTests: XCTestCase {
    private func decode<T: Decodable>(_ type: T.Type, _ json: String) throws -> T {
        try Envelope.decode(T.self, from: Data(json.utf8))
    }

    // MARK: - Workspace

    func testWorkspaceHoursExhausted() throws {
        let state = try decode(WorkspaceState.self, #"""
        {"code":0,"msg":"success","data":{"status":"ARCHIVED","ip":null,"port":null,"error_code":"workspace_hours_exhausted",
         "error_message":"Monthly cloud workspace hours used up"}}
        """#)
        XCTAssertEqual(state.phase, .hoursExhausted)
        XCTAssertFalse(state.isReady)
    }

    func testWorkspacePhases() throws {
        XCTAssertEqual(try decode(WorkspaceState.self, #"{"status":"ACTIVE","ip":"10.0.0.8","port":"8080"}"#).phase, .ready)
        XCTAssertTrue(try decode(WorkspaceState.self, #"{"status":"SYNCING","workspace_ready":true}"#).isReady)
        XCTAssertEqual(WorkspaceState(status: "running").phase, .ready)
        XCTAssertEqual(WorkspaceState(status: "SYNCING").phase, .syncing)
        XCTAssertEqual(WorkspaceState(status: "STANDBY").phase, .standby)
        XCTAssertEqual(WorkspaceState(status: "ARCHIVED").phase, .archived)
        XCTAssertEqual(WorkspaceState(status: "PENDING_CREATE").phase, .starting)
        XCTAssertEqual(WorkspaceState(status: "start_failed").phase, .starting)
        XCTAssertEqual(WorkspaceState(status: "FAILED").phase, .error)
        XCTAssertEqual(WorkspaceState(status: nil).phase, .unknown)
        XCTAssertEqual(WorkspaceState(status: "SOMETHING").phase, .unknown)
        XCTAssertFalse(WorkspaceState(status: "ACTIVE", ip: "10.0.0.8", port: 0).isReady)
    }

    func testWorkspacePollingSlowsDownAfterThirtySeconds() {
        XCTAssertEqual(WorkspaceService.pollDelay(elapsed: 0), 3)
        XCTAssertEqual(WorkspaceService.pollDelay(elapsed: 29.9), 3)
        XCTAssertEqual(WorkspaceService.pollDelay(elapsed: 30), 5)
        XCTAssertEqual(WorkspaceService.pollDelay(elapsed: 300), 5)
    }

    // MARK: - Sessions

    func testExecuteRequestForANewSession() throws {
        let request = ExecuteSessionRequest(prompt: "Build it", continueSession: "  ", model: " ", engine: .codex)
        let object = try JSONSerialization.jsonObject(with: JSONEncoder().encode(request)) as? [String: Any]
        XCTAssertEqual(object?["prompt"] as? String, "Build it")
        XCTAssertEqual(object?["engine"] as? String, "codex")
        XCTAssertEqual(object?["optimistic_message"] as? String, "Build it")
        XCTAssertNil(object?["session_type"])
        XCTAssertNil(object?["session_id"])
        XCTAssertNil(object?["model"])
    }

    func testExecuteRequestContinuingASession() throws {
        let request = ExecuteSessionRequest(prompt: "More", continueSession: "s-1", model: "gpt-5", engine: .claude)
        let object = try JSONSerialization.jsonObject(with: JSONEncoder().encode(request)) as? [String: Any]
        XCTAssertEqual(object?["session_type"] as? String, "continue")
        XCTAssertEqual(object?["session_id"] as? String, "s-1")
        XCTAssertEqual(object?["model"] as? String, "gpt-5")
        XCTAssertEqual(object?["engine"] as? String, "claude")
    }

    func testExecuteResponse() throws {
        let flat = try decode(ExecuteSessionResponse.self, #"{"code":0,"msg":"success","data":{"session_id":"s-1","websocket_url":"/api/projects/ws/session/s-1","turn_id":"t-1"}}"#)
        XCTAssertEqual(flat, ExecuteSessionResponse(sessionId: "s-1", websocketURL: "/api/projects/ws/session/s-1", turnId: "t-1"))
        let nested = try decode(ExecuteSessionResponse.self, #"{"session":{"session_id":"s-2"}}"#)
        XCTAssertEqual(nested.sessionId, "s-2")
        XCTAssertNil(nested.turnId)
        XCTAssertThrowsError(try decode(ExecuteSessionResponse.self, #"{"status":"queued"}"#))
    }

    func testExecuteResponseContextHandoff() throws {
        func handoff(_ json: String) throws -> ContextHandoff? {
            try decode(ExecuteSessionResponse.self, #"{"session_id":"s-2","context_handoff":\#(json)}"#).contextHandoff
        }
        XCTAssertNil(try decode(ExecuteSessionResponse.self, #"{"session_id":"s-2"}"#).contextHandoff)
        XCTAssertNil(try handoff("null"))
        XCTAssertNil(try handoff(#""unexpected""#))

        let condensed = try handoff(#"{"reason":"model_changed","mode":"trimmed","source_session_id":"s-1","omitted_turns":3}"#)
        XCTAssertEqual(condensed, ContextHandoff(reason: "model_changed", mode: "trimmed"))
        XCTAssertEqual(condensed?.notice, .condensed)
        XCTAssertEqual(ContextHandoff(reason: "session_expired", mode: "summarized").notice, .condensed)
        XCTAssertEqual(ContextHandoff(reason: "session_unavailable", mode: "full").notice, .carried)
        XCTAssertEqual(ContextHandoff(reason: "model_changed", mode: "dropped").notice, .dropped)
        XCTAssertNil(ContextHandoff(reason: "engine_changed", mode: "full").notice)
        XCTAssertNil(ContextHandoff(reason: "something_new", mode: "something_new").notice)
    }

    func testActiveSession() throws {
        XCTAssertTrue(try decode(ActiveSession.self, #"{"session_id":"s-1","status":"running"}"#).isRunning)
        XCTAssertFalse(try decode(ActiveSession.self, #"{"session_id":"s-1","status":"completed"}"#).isRunning)
        XCTAssertFalse(try decode(ActiveSession.self, #"{"session_id":"","status":"running"}"#).isRunning)
    }

    func testEngineStoredValues() {
        XCTAssertEqual(ChatEngine(stored: "fast"), .claude)
        XCTAssertEqual(ChatEngine(stored: "Claude"), .claude)
        XCTAssertEqual(ChatEngine(stored: "think_hard"), .codex)
        XCTAssertEqual(ChatEngine(stored: nil), .codex)
        XCTAssertEqual(ChatEngine.claude.storedValue, "fast")
        XCTAssertEqual(ChatEngine.codex.storedValue, "think_hard")
    }

    // MARK: - Models

    func testModelNames() {
        XCTAssertEqual(ChatModel(id: "openai/gpt-5-codex", name: "GPT-5 Codex").displayName, "gpt-5-codex")
        XCTAssertFalse(ChatModel(id: "openai/gpt-5-codex", name: "GPT-5 Codex").isFreeTier)
        XCTAssertEqual(ChatModel(id: "glm-4.6-free", name: "GLM").displayName, "glm-4.6")
        XCTAssertTrue(ChatModel(id: "glm-4.6-free", name: "GLM").isFreeTier)
        XCTAssertEqual(ChatModel(id: "sonnet", name: "Claude Sonnet").displayName, "Claude Sonnet")
        XCTAssertEqual(ChatModel(id: "sonnet", name: " ").displayName, "sonnet")
    }

    func testModelConfigSkipsBadEntries() throws {
        let config = try decode(ModelConfig.self, #"""
        {"model":" gpt-5 ","available_models":[{"id":"gpt-5","name":"GPT-5","description":"Default"},{"name":"No id"},"junk",{"id":"glm-free"}]}
        """#)
        XCTAssertEqual(config.model, "gpt-5")
        XCTAssertEqual(config.availableModels.map(\.id), ["gpt-5", "glm-free"])
        XCTAssertEqual(config.availableModels[0].summary, "Default")
        XCTAssertEqual(config.availableModels[1].name, "glm-free")
        XCTAssertTrue(try decode(ModelConfig.self, #"{"model":"x"}"#).availableModels.isEmpty)
    }

    // MARK: - Files

    private func tree() throws -> ProjectFileNode {
        try decode(ProjectFileNode.self, #"""
        {"name":"project","is_directory":true,"children":[
          {"name":"package.json","is_directory":false,"size":512},
          {"name":"src","is_directory":true,"children":[
            {"name":"main.tsx","is_directory":false,"size":"2048"},
            {"name":"assets","is_directory":true,"children":[{"name":"Logo.PNG","is_directory":false,"size":9000}]},
            {"name":"App.tsx","is_directory":false}]},
          {"name":".env","is_directory":false},
          {"name":"empty","is_directory":true}]}
        """#).normalized()
    }

    func testFileTreePathsAndOrder() throws {
        let root = try tree()
        XCTAssertEqual(root.path, "")
        XCTAssertEqual(root.id, "/")
        XCTAssertEqual(root.children?.map(\.name), ["empty", "src", ".env", "package.json"])
        let src = try XCTUnwrap(root.children?[1])
        XCTAssertEqual(src.children?.map(\.path), ["src/assets", "src/App.tsx", "src/main.tsx"])
        XCTAssertEqual(src.children?[2].size, 2048)
        XCTAssertNil(src.children?[1].children)
        XCTAssertEqual(root.children?[0].children, [])
        XCTAssertEqual(root.fileCount, 5)
        let logo = try XCTUnwrap(src.children?[0].children?[0])
        XCTAssertEqual(logo.path, "src/assets/Logo.PNG")
        XCTAssertEqual(logo.fileExtension, "png")
        XCTAssertTrue(logo.isImage)
        XCTAssertEqual(root.children?[2].fileExtension, "")
        XCTAssertFalse(src.children?[1].isImage ?? true)
    }

    func testFileTreeFilter() throws {
        let root = try tree()
        let filtered = try XCTUnwrap(root.filtered(by: " TSX "))
        XCTAssertEqual(filtered.children?.map(\.name), ["src"])
        XCTAssertEqual(filtered.children?[0].children?.map(\.name), ["App.tsx", "main.tsx"])
        // Matching a folder name keeps what is inside it.
        XCTAssertEqual(root.filtered(by: "assets")?.fileCount, 1)
        // The root stays so the list can show "no results".
        XCTAssertEqual(root.filtered(by: "zzz")?.children, [])
        XCTAssertEqual(root.filtered(by: ""), root)
    }

    func testFileContent() throws {
        let text = try decode(ProjectFileContent.self, #"{"path":"src/a.ts","content":"export {}","size":9,"is_binary":false}"#)
        XCTAssertTrue(text.isEditable)
        XCTAssertNil(text.binaryData)
        let image = try decode(ProjectFileContent.self, #"{"path":"a.png","content":"aGVsbG8=","size":5,"is_binary":true,"encoding":"base64"}"#)
        XCTAssertFalse(image.isEditable)
        XCTAssertEqual(image.binaryData, Data("hello".utf8))
        XCTAssertFalse(ProjectFileContent(path: "big.json", content: "{}", size: ProjectFileContent.editableLimit + 1).isEditable)
        XCTAssertEqual(ProjectFileContent(path: "a", content: "héllo").size, 6)
    }

    func testFilePathEncoding() {
        XCTAssertEqual(ProjectFilesService.encodedPath("src/app/page.tsx"), "src/app/page.tsx")
        XCTAssertEqual(ProjectFilesService.encodedPath("docs/My File #1?.md"), "docs/My%20File%20%231%3F.md")
        XCTAssertEqual(ProjectFilesService.encodedPath("app/[id]/100%.tsx"), "app/%5Bid%5D/100%25.tsx")
    }

    // MARK: - Socket URL

    func testSocketURLFromBase() throws {
        let base = try XCTUnwrap(URL(string: "https://api.example.com"))
        XCTAssertEqual(ChatSocket.url(baseURL: base, sessionId: "s-1", token: "tok")?.absoluteString,
                       "wss://api.example.com/api/projects/ws/session/s-1?token=tok")
        let local = try XCTUnwrap(URL(string: "http://localhost:8000/"))
        XCTAssertEqual(ChatSocket.url(baseURL: local, sessionId: "s-1", token: "tok", override: "  ")?.absoluteString,
                       "ws://localhost:8000/api/projects/ws/session/s-1?token=tok")
    }

    func testSocketURLFromServerValue() throws {
        let base = try XCTUnwrap(URL(string: "https://api.example.com"))
        XCTAssertEqual(ChatSocket.url(baseURL: base, sessionId: "s-1", token: "tok", override: "/api/projects/ws/session/s-9")?.absoluteString,
                       "wss://api.example.com/api/projects/ws/session/s-9?token=tok")
        XCTAssertEqual(ChatSocket.url(baseURL: base, sessionId: "s-1", token: "tok", override: "ws/session/s-9?mode=tail")?.absoluteString,
                       "wss://api.example.com/ws/session/s-9?mode=tail&token=tok")
        XCTAssertEqual(ChatSocket.url(baseURL: base, sessionId: "s-1", token: "tok", override: "https://edge.example.net/ws/s-9")?.absoluteString,
                       "wss://edge.example.net/ws/s-9?token=tok")
        XCTAssertEqual(ChatSocket.url(baseURL: base, sessionId: "s-1", token: "tok", override: "http://10.0.0.2:9000/ws/s-9")?.absoluteString,
                       "ws://10.0.0.2:9000/ws/s-9?token=tok")
        // A token the server already put in the URL is kept.
        XCTAssertEqual(ChatSocket.url(baseURL: base, sessionId: "s-1", token: "tok", override: "wss://edge.example.net/ws/s-9?token=server")?.absoluteString,
                       "wss://edge.example.net/ws/s-9?token=server")
    }

    // MARK: - Markdown

    func testMarkdownBlocks() {
        let blocks = MarkdownDocument.parse("""
        # Title ##

        First line
        second line

        ---
        > quoted **text**
        > more

        Done.
        """)
        XCTAssertEqual(blocks, [
            .heading(level: 1, text: "Title"),
            .paragraph("First line\nsecond line"),
            .rule,
            .quote([.paragraph("quoted **text**\nmore")]),
            .paragraph("Done."),
        ])
    }

    func testMarkdownCodeFences() {
        let closed = MarkdownDocument.parse("Before\n```swift\nlet a = 1\n\n  # not a heading\n```\nAfter")
        XCTAssertEqual(closed, [
            .paragraph("Before"),
            .code(language: "swift", code: "let a = 1\n\n  # not a heading", closed: true),
            .paragraph("After"),
        ])
        // While streaming, the fence has not been closed yet.
        XCTAssertEqual(MarkdownDocument.parse("```ts\nconst a ="), [.code(language: "ts", code: "const a =", closed: false)])
        XCTAssertEqual(MarkdownDocument.parse("~~~\nplain\n~~~"), [.code(language: nil, code: "plain", closed: true)])
        XCTAssertEqual(MarkdownDocument.parse("```inline```"), [.paragraph("```inline```")])
    }

    func testMarkdownLists() {
        let blocks = MarkdownDocument.parse("""
        - one
        - two
          continued
          - nested
        - [x] done
        - [ ] todo

        3. third
        4. fourth
        """)
        XCTAssertEqual(blocks.count, 2)
        guard case .list(let ordered, _, let items) = blocks[0] else { return XCTFail("Expected a list") }
        XCTAssertFalse(ordered)
        XCTAssertEqual(items.count, 4)
        XCTAssertEqual(items[0], MarkdownListItem(blocks: [.paragraph("one")]))
        XCTAssertEqual(items[1].blocks, [
            .paragraph("two\ncontinued"),
            .list(ordered: false, start: 1, items: [MarkdownListItem(blocks: [.paragraph("nested")])]),
        ])
        XCTAssertEqual(items[2], MarkdownListItem(checked: true, blocks: [.paragraph("done")]))
        XCTAssertEqual(items[3], MarkdownListItem(checked: false, blocks: [.paragraph("todo")]))
        XCTAssertEqual(blocks[1], .list(ordered: true, start: 3, items: [
            MarkdownListItem(blocks: [.paragraph("third")]),
            MarkdownListItem(blocks: [.paragraph("fourth")]),
        ]))
    }

    func testMarkdownThingsThatAreNotLists() {
        XCTAssertEqual(MarkdownDocument.parse("-not a list"), [.paragraph("-not a list")])
        XCTAssertEqual(MarkdownDocument.parse("2026. A year"), [.list(ordered: true, start: 2026, items: [MarkdownListItem(blocks: [.paragraph("A year")])])])
        XCTAssertEqual(MarkdownDocument.parse("* * *"), [.rule])
        XCTAssertEqual(MarkdownDocument.parse("#hashtag"), [.paragraph("#hashtag")])
    }

    func testMarkdownTables() {
        let blocks = MarkdownDocument.parse("""
        | File | Change |
        |:-----|-------:|
        | `a|b.ts` | added \\| moved |
        | short |
        after
        """)
        XCTAssertEqual(blocks, [
            .table(header: ["File", "Change"], rows: [["`a|b.ts`", "added | moved"], ["short", ""]], alignments: [.leading, .trailing]),
            .paragraph("after"),
        ])
        // Half a table, as it looks mid-stream, stays text.
        XCTAssertEqual(MarkdownDocument.parse("| File | Change |"), [.paragraph("| File | Change |")])
        XCTAssertEqual(MarkdownDocument.parse("a | b\n--- | --- | ---"), [.paragraph("a | b\n--- | --- | ---")])
    }

    func testMarkdownLineEndingsAndEmptyInput() {
        XCTAssertEqual(MarkdownDocument.parse("a\r\n\r\nb"), [.paragraph("a"), .paragraph("b")])
        XCTAssertEqual(MarkdownDocument.parse(""), [])
        XCTAssertEqual(MarkdownDocument.parse(" \n\n "), [])
    }

    // MARK: - Syntax highlighting

    private func kinds(_ code: String, _ language: String?) -> [(String, SyntaxHighlighter.Kind)] {
        SyntaxHighlighter.tokens(in: code, language: language).map { (String(code[$0.range]), $0.kind) }
    }

    func testHighlighterLanguages() {
        XCTAssertEqual(SyntaxHighlighter.language(for: "TSX"), "javascript")
        XCTAssertEqual(SyntaxHighlighter.language(for: "py"), "python")
        XCTAssertEqual(SyntaxHighlighter.language(for: "yml"), "config")
        XCTAssertEqual(SyntaxHighlighter.language(for: "kt"), "clike")
        XCTAssertNil(SyntaxHighlighter.language(for: "unknownlang"))
        XCTAssertNil(SyntaxHighlighter.language(for: nil))
    }

    func testHighlighterTokens() {
        let tokens = kinds("let count = 42 // total\nprint(\"a \\\" b\", URLSession.shared)", "swift")
        XCTAssertEqual(tokens.map(\.0), ["let", "42", "// total", "\"a \\\" b\"", "URLSession"])
        XCTAssertEqual(tokens.map(\.1), [.keyword, .number, .comment, .string, .type])
    }

    func testHighlighterCommentsAndStrings() {
        let js = kinds("/* a\n b */ const s = `x\ny`;", "ts")
        XCTAssertEqual(js.map(\.0), ["/* a\n b */", "const", "`x\ny`"])
        XCTAssertEqual(js.map(\.1), [.comment, .keyword, .string])

        let css = kinds("a { color: #fff; }", "css")
        XCTAssertFalse(css.contains { $0.1 == .comment })

        let shell = kinds("# install\nnpm i 'x'", "sh")
        XCTAssertEqual(shell.first?.0, "# install")
        XCTAssertEqual(shell.last?.0, "'x'")
        // An unterminated string stops at the end of the line.
        XCTAssertEqual(kinds("let s = \"open\nlet t = 1", "swift").map(\.0), ["let", "\"open", "let", "1"])
    }

    func testHighlighterSkipsUnknownAndHugeInput() {
        XCTAssertTrue(SyntaxHighlighter.tokens(in: "let a = 1", language: "brainfuck").isEmpty)
        let huge = String(repeating: "let a = 1\n", count: SyntaxHighlighter.maxLength / 10 + 1)
        XCTAssertTrue(SyntaxHighlighter.tokens(in: huge, language: "swift").isEmpty)
        XCTAssertTrue(SyntaxHighlighter.tokens(in: "", language: "swift").isEmpty)
    }
}
