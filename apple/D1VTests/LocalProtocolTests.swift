#if os(macOS)
import XCTest
@testable import D1V

/// Fixtures written by hand from the serde definitions in `d1v-cli/d1v-proto/src/*.rs`. Each one
/// must decode, and encode back to the same JSON object the Rust side produces.
final class LocalProtocolTests: XCTestCase {
    // MARK: Helpers

    private func object(_ data: Data) throws -> NSObject {
        try XCTUnwrap(JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]) as? NSObject)
    }

    /// Decodes `json` as `T`, then checks that encoding gives the same JSON object.
    @discardableResult
    private func roundTrip<T: Codable & Equatable>(_ type: T.Type, _ json: String, file: StaticString = #filePath, line: UInt = #line) throws -> T {
        let value = try JSONDecoder().decode(T.self, from: Data(json.utf8))
        let encoded = try LocalFrameEncoder.makeEncoder().encode(value)
        XCTAssertEqual(try object(encoded), try object(Data(json.utf8)), "re-encoded \(T.self) differs", file: file, line: line)
        XCTAssertEqual(try JSONDecoder().decode(T.self, from: encoded), value, file: file, line: line)
        return value
    }

    private func encodes<T: Encodable>(_ value: T, as json: String, file: StaticString = #filePath, line: UInt = #line) throws {
        let encoded = try LocalFrameEncoder.makeEncoder().encode(value)
        XCTAssertEqual(try object(encoded), try object(Data(json.utf8)), file: file, line: line)
    }

    private func event(_ body: String, seq: Int = 1, agent: String = #"["main"]"#) -> String {
        #"{"session_id":"s1","seq":\#(seq),"at":1765000000123,"agent_path":\#(agent),\#(body)}"#
    }

    // MARK: session.rs

    func testSessionInfoRoundTrips() throws {
        let full = try roundTrip(LocalSessionInfo.self, """
        {"id":"s1","title":"Checkout","cwd":"/Users/a/shop","parent_id":"s0","state":"waiting","preset":"accept_edits",
         "engine":"claude_code","provider":"openrouter","model":"m-1","color":11,"last_seq":42,
         "created_at":1765000000000,"updated_at":1765000000500,"emoji":"🛒","title_source":"user",
         "project_root":"/Users/a/shop","branch":"feature/apple-pay","effort":"high","worktree":true,"plan":true}
        """)
        XCTAssertEqual(full.effort, .high)
        XCTAssertTrue(full.worktree)
        XCTAssertTrue(full.plan)
        XCTAssertEqual(full.parentId, "s0")
        XCTAssertEqual(full.emoji, "🛒")
        XCTAssertEqual(full.titleSource, .user)
        XCTAssertEqual(full.projectRoot, "/Users/a/shop")
        XCTAssertEqual(full.branch, "feature/apple-pay")
        XCTAssertEqual(full.state, .waiting)
        XCTAssertEqual(full.preset, .acceptEdits)
        XCTAssertEqual(full.engine, .claudeCode)
        XCTAssertEqual(full.color, 11)
        XCTAssertEqual(full.lastSeq, 42)

        let minimal = try roundTrip(LocalSessionInfo.self, """
        {"id":"s2","title":"","cwd":"/","state":"idle","preset":"read_only","engine":"native","model":"m","color":0,
         "last_seq":0,"created_at":1,"updated_at":2,"title_source":"placeholder","worktree":false,"plan":false}
        """)
        XCTAssertNil(minimal.parentId)
        XCTAssertNil(minimal.provider)
        XCTAssertNil(minimal.emoji)
        XCTAssertNil(minimal.projectRoot)
        XCTAssertNil(minimal.branch)
        XCTAssertEqual(minimal.folder, "/", "grouped under cwd without a project root")
    }

    func testSessionInfoFromAnOlderDaemonUsesDefaults() throws {
        // A daemon from before emoji / title_source / project_root / branch.
        let old = try JSONDecoder().decode(LocalSessionInfo.self, from: Data("""
        {"id":"s3","title":"Old","cwd":"/w/app/sub","state":"idle","preset":"ask","engine":"native","model":"m","color":2,
         "last_seq":3,"created_at":1,"updated_at":2}
        """.utf8))
        XCTAssertNil(old.emoji)
        XCTAssertEqual(old.titleSource, .placeholder)
        XCTAssertNil(old.projectRoot)
        XCTAssertNil(old.branch)
        XCTAssertEqual(old.folder, "/w/app/sub")
        // Explicit nulls read as absent, and a newer title source as `unknown`.
        let newer = try JSONDecoder().decode(LocalSessionInfo.self, from: Data("""
        {"id":"s4","title":"New","cwd":"/w","state":"idle","preset":"ask","engine":"native","model":"m","color":2,
         "last_seq":3,"created_at":1,"updated_at":2,"emoji":null,"title_source":"imported","project_root":null,"branch":null}
        """.utf8))
        XCTAssertEqual(newer.titleSource, .unknown)
        XCTAssertNil(newer.emoji)
        for source in ["placeholder", "auto", "user"] {
            XCTAssertNotEqual(try JSONDecoder().decode(LocalTitleSource.self, from: Data("\"\(source)\"".utf8)), .unknown)
        }
    }

    func testEverySessionEnumValue() throws {
        for state in ["idle", "running", "waiting", "interrupted", "archived"] {
            XCTAssertNotEqual(try JSONDecoder().decode(LocalSessionState.self, from: Data("\"\(state)\"".utf8)), .unknown)
        }
        for preset in ["read_only", "ask", "accept_edits", "full_access"] {
            XCTAssertNotEqual(try JSONDecoder().decode(LocalPermissionPreset.self, from: Data("\"\(preset)\"".utf8)), .unknown)
        }
        for engine in ["native", "codex", "claude_code"] {
            XCTAssertNotEqual(try JSONDecoder().decode(LocalEngine.self, from: Data("\"\(engine)\"".utf8)), .unknown)
        }
        XCTAssertEqual(try roundTrip([LocalDelivery].self, #"["steer","queue"]"#), [.steer, .queue])
        XCTAssertEqual(try roundTrip([LocalSessionContext].self, #"["fork","fresh"]"#), [.fork, .fresh])
        XCTAssertEqual(try roundTrip([LocalIsolation].self, #"["worktree","shared"]"#), [.worktree, .shared])
    }

    func testMessageSourceVariants() throws {
        XCTAssertEqual(try roundTrip(LocalMessageSource.self, #"{"kind":"user"}"#), .user)
        XCTAssertEqual(try roundTrip(LocalMessageSource.self, #"{"kind":"remote_user"}"#), .remoteUser)
        XCTAssertEqual(try roundTrip(LocalMessageSource.self, #"{"kind":"session","session_id":"s9"}"#), .session(sessionId: "s9"))
        XCTAssertEqual(try roundTrip(LocalMessageSource.self, #"{"kind":"session","session_id":"s9","title":"Fix login"}"#),
                       .session(sessionId: "s9", title: "Fix login"))
        XCTAssertFalse(LocalMessageSource.session(sessionId: "s", title: "Lead").canAuthorize)
        XCTAssertEqual(try roundTrip(LocalMessageSource.self, #"{"kind":"system"}"#), .system)
        XCTAssertEqual(try JSONDecoder().decode(LocalMessageSource.self, from: Data(#"{"kind":"webhook","url":"x"}"#.utf8)), .unknown(kind: "webhook"))
        XCTAssertTrue(LocalMessageSource.user.canAuthorize)
        XCTAssertTrue(LocalMessageSource.remoteUser.canAuthorize)
        XCTAssertFalse(LocalMessageSource.session(sessionId: "s").canAuthorize)
        XCTAssertFalse(LocalMessageSource.system.canAuthorize)
    }

    func testGrantRoundTrips() throws {
        let grant = try roundTrip(LocalGrant.self, #"{"id":"g1","session_id":"s1","cwd":"/x","tool":"edit_file","pattern":"src/**","created_at":5}"#)
        XCTAssertEqual(grant.pattern, "src/**")
        XCTAssertNil(try roundTrip(LocalGrant.self, #"{"id":"g2","cwd":"/x","tool":"run","pattern":"pnpm *","created_at":6}"#).sessionId)
    }

    // MARK: task.rs

    func testTaskInfoRoundTrips() throws {
        let task = try roundTrip(LocalTaskInfo.self, """
        {"id":"t1","kind":"dev_server","title":"pnpm dev","origin":{"session_id":"s1","turn_id":"u1","agent_path":["main","explore#2"]},
         "command":"pnpm dev","cwd":"/x","state":"running","exit_code":0,"pid":4242,"ports":[3000,24678],"cpu":12.5,"rss":314572800,
         "wake":{"kind":"session","session_id":"s2"},"lifetime":"pinned","created_at":1,"started_at":2,"ended_at":3}
        """)
        XCTAssertEqual(task.kind, .devServer)
        XCTAssertEqual(task.origin.agentPath, ["main", "explore#2"])
        XCTAssertEqual(task.ports, [3000, 24678])
        XCTAssertEqual(task.cpu, 12.5)
        XCTAssertEqual(task.rss, 314_572_800)
        XCTAssertEqual(task.wake, .session(sessionId: "s2"))
        XCTAssertEqual(task.lifetime, .pinned)

        // Optional fields are skipped when absent; ports, cpu and rss are always written.
        let minimal = try roundTrip(LocalTaskInfo.self, """
        {"id":"t2","kind":"subagent","title":"explore#2","origin":{"session_id":"s1","agent_path":["main"]},"state":"queued",
         "ports":[],"cpu":0.0,"rss":0,"wake":{"kind":"origin"},"lifetime":"turn","created_at":1}
        """)
        XCTAssertNil(minimal.command)
        XCTAssertNil(minimal.origin.turnId)
        XCTAssertNil(minimal.startedAt)

        // `#[serde(default)]` fields may be missing on input.
        let sparse = try JSONDecoder().decode(LocalTaskInfo.self, from: Data("""
        {"id":"t3","kind":"cloud","title":"deploy","origin":{"session_id":"s1","agent_path":["main"]},"state":"waiting",
         "wake":{"kind":"none"},"lifetime":"session","created_at":1}
        """.utf8))
        XCTAssertEqual(sparse.ports, [])
        XCTAssertEqual(sparse.rss, 0)
        XCTAssertEqual(sparse.wake, LocalWake.none)
    }

    func testTaskEnums() throws {
        let kinds = ["shell", "dev_server", "subagent", "session", "monitor", "schedule", "build", "simulator", "mcp", "cloud"]
        let decodedKinds = try JSONDecoder().decode([LocalTaskKind].self, from: Data(("[" + kinds.map { "\"\($0)\"" }.joined(separator: ",") + "]").utf8))
        XCTAssertFalse(decodedKinds.contains(.unknown))
        XCTAssertEqual(decodedKinds.map(\.rawValue), kinds)

        let states = ["queued", "running", "waiting", "succeeded", "failed", "stopped", "lost"]
        let decodedStates = try JSONDecoder().decode([LocalTaskState].self, from: Data(("[" + states.map { "\"\($0)\"" }.joined(separator: ",") + "]").utf8))
        XCTAssertEqual(decodedStates.filter(\.isTerminal), [.succeeded, .failed, .stopped, .lost])
        XCTAssertEqual(decodedStates.filter(\.isActive), [.queued, .running, .waiting])

        XCTAssertEqual(try roundTrip(LocalWake.self, #"{"kind":"origin"}"#), .origin)
        XCTAssertEqual(try roundTrip(LocalWake.self, #"{"kind":"none"}"#), LocalWake.none)
        XCTAssertEqual(try JSONDecoder().decode(LocalWake.self, from: Data(#"{"kind":"later"}"#.utf8)), .unknown(kind: "later"))
        XCTAssertEqual(try roundTrip([LocalLifetime].self, #"["turn","session","pinned"]"#), [.turn, .session, .pinned])
    }

    func testTaskSpecEnvironmentIsArrayOfPairs() throws {
        let spec = try roundTrip(LocalTaskSpec.self, """
        {"kind":"shell","title":"t","origin":{"session_id":"s","agent_path":["main"]},"command":"make","cwd":"/x",
         "env":[["PORT","3000"],["NODE_ENV","development"]],"wake":{"kind":"origin"},"lifetime":"turn"}
        """)
        XCTAssertEqual(spec.env, [LocalEnvironmentVariable(name: "PORT", value: "3000"), LocalEnvironmentVariable(name: "NODE_ENV", value: "development")])
    }

    // MARK: event.rs

    func testMessageEvents() throws {
        let user = try roundTrip(LocalEvent.self, event(#""type":"message","source":{"kind":"user"},"text":"hi""#))
        XCTAssertEqual(user.body, .message(source: .user, text: "hi"))
        XCTAssertEqual(user.seq, 1)
        XCTAssertEqual(user.at, 1_765_000_000_123)
        let fromSession = try roundTrip(LocalEvent.self, event(#""type":"message","source":{"kind":"session","session_id":"s2"},"text":"done""#))
        XCTAssertEqual(fromSession.body, .message(source: .session(sessionId: "s2"), text: "done"))
        // `session_send` from a daemon that names the sender.
        let titled = try roundTrip(LocalEvent.self, event(#""type":"message","source":{"kind":"session","session_id":"s2","title":"Lead"},"text":"What is 2+2?""#))
        XCTAssertEqual(titled.body, .message(source: .session(sessionId: "s2", title: "Lead"), text: "What is 2+2?"))
    }

    func testTurnAndTextEvents() throws {
        XCTAssertEqual(try roundTrip(LocalEvent.self, event(#""type":"turn_started","turn_id":"t1""#)).body, .turnStarted(turnId: "t1"))
        XCTAssertEqual(try roundTrip(LocalEvent.self, event(#""type":"assistant_text","turn_id":"t1","text":"**ok**""#)).body,
                       .assistantText(turnId: "t1", text: "**ok**"))
        let reasoning = try roundTrip(LocalEvent.self, event(#""type":"reasoning","turn_id":"t1","text":"hmm""#, agent: #"["main","explore#2"]"#))
        XCTAssertEqual(reasoning.body, .reasoning(turnId: "t1", text: "hmm"))
        XCTAssertTrue(reasoning.isFromSubagent)
        XCTAssertEqual(reasoning.agentLabel, "explore#2")
    }

    func testToolEvents() throws {
        let call = try roundTrip(LocalEvent.self, event(#""type":"tool_call","turn_id":"t1","call_id":"c1","name":"run","arguments":{"command":"ls -la","timeout":30,"env":{"A":"1"},"flags":[true,null]}"#))
        guard case let .toolCall(turnId, callId, name, arguments) = call.body else { return XCTFail("not a tool call") }
        XCTAssertEqual([turnId, callId, name], ["t1", "c1", "run"])
        XCTAssertEqual(arguments["command"]?.stringValue, "ls -la")
        XCTAssertEqual(arguments["timeout"]?.intValue, 30)

        let result = try roundTrip(LocalEvent.self, event(#""type":"tool_result","turn_id":"t1","call_id":"c1","status":"ok","output":"done","detail":{"diff":"+a","task_id":"k1"}"#))
        guard case let .toolResult(_, _, status, output, detail) = result.body else { return XCTFail("not a tool result") }
        XCTAssertEqual(status, .ok)
        XCTAssertEqual(output, "done")
        XCTAssertEqual(detail?["task_id"]?.stringValue, "k1")

        let bare = try roundTrip(LocalEvent.self, event(#""type":"tool_result","turn_id":"t1","call_id":"c2","status":"denied","output":"no""#))
        guard case let .toolResult(_, _, bareStatus, _, bareDetail) = bare.body else { return XCTFail("not a tool result") }
        XCTAssertEqual(bareStatus, .denied)
        XCTAssertNil(bareDetail)

        XCTAssertEqual(try roundTrip([LocalToolStatus].self, #"["ok","error","denied","interrupted"]"#), [.ok, .error, .denied, .interrupted])
    }

    /// A project's MCP server is allowed until its definition changes; one of its tools is not.
    func testOnlyAnMCPServerApprovalIsLasting() throws {
        let json = #"{"id":"apr_1","call_id":"","tool":"mcp","summary":"Use it?","subject":".mcp.json","local_only":true}"#
        XCTAssertTrue(try JSONDecoder().decode(LocalApproval.self, from: Data(json.utf8)).isLasting)
        XCTAssertFalse(LocalApproval(id: "a", callId: "c", tool: "mcp__db__query", summary: "", subject: "").isLasting)
        XCTAssertFalse(LocalApproval(id: "a", callId: "c", tool: "shell", summary: "", subject: "").isLasting)
    }

    func testApprovalEvents() throws {
        let requested = try roundTrip(LocalEvent.self, event("""
        "type":"approval_requested","turn_id":"t1","approval":{"id":"a1","call_id":"c1","tool":"edit_file","summary":"Edit x","subject":"src/x.ts",
        "diff":"--- a\\n+++ b","grant_pattern":"src/**","local_only":true}
        """))
        guard case let .approvalRequested(_, approval) = requested.body else { return XCTFail("not an approval") }
        XCTAssertEqual(approval.diff, "--- a\n+++ b")
        XCTAssertEqual(approval.grantPattern, "src/**")
        XCTAssertTrue(approval.localOnly)

        // `local_only` is always written; `diff` and `grant_pattern` only when set.
        try roundTrip(LocalApproval.self, #"{"id":"a2","call_id":"c2","tool":"run","summary":"Run","subject":"rm -rf build","local_only":false}"#)

        let resolved = try roundTrip(LocalEvent.self, event(#""type":"approval_resolved","approval_id":"a1","decision":"allow_always","by":{"kind":"remote_user"}"#))
        XCTAssertEqual(resolved.body, .approvalResolved(approvalId: "a1", decision: .allowAlways, by: .remoteUser))
        // `by: None` is written as null (no skip_serializing_if on that field).
        let timedOut = try roundTrip(LocalEvent.self, event(#""type":"approval_resolved","approval_id":"a1","decision":"unavailable","by":null"#))
        XCTAssertEqual(timedOut.body, .approvalResolved(approvalId: "a1", decision: .unavailable, by: nil))

        let decisions = try roundTrip([LocalDecision].self, #"["allow_once","allow_always","reject","cancelled","unavailable"]"#)
        XCTAssertEqual(decisions.filter(\.allows), [.allowOnce, .allowAlways])
    }

    func testTodoCompactedNoteAndErrorEvents() throws {
        let todo = try roundTrip(LocalEvent.self, event(#""type":"todo","turn_id":"t1","items":[{"content":"a","status":"pending"},{"content":"b","status":"in_progress"},{"content":"c","status":"completed"}]"#))
        XCTAssertEqual(todo.body, .todo(turnId: "t1", items: [
            LocalTodoItem(content: "a", status: .pending), LocalTodoItem(content: "b", status: .inProgress), LocalTodoItem(content: "c", status: .completed),
        ]))
        XCTAssertEqual(try roundTrip(LocalEvent.self, event(#""type":"compacted","through_seq":40,"summary":"so far""#)).body,
                       .compacted(throughSeq: 40, summary: "so far"))
        XCTAssertEqual(try roundTrip(LocalEvent.self, event(#""type":"task_note","task_id":"k1","text":"exited 0""#)).body,
                       .taskNote(taskId: "k1", text: "exited 0"))
        XCTAssertEqual(try roundTrip(LocalEvent.self, event(#""type":"error","message":"model unavailable""#)).body,
                       .error(message: "model unavailable"))
    }

    func testTurnFinishedEvents() throws {
        let withWrapUp = try roundTrip(LocalEvent.self, event("""
        "type":"turn_finished","turn_id":"t1","outcome":"completed","wrap_up":{"recap":"Done.","ask":"Ship it?","actions":["Ship","Wait"]},
        "usage":{"input_tokens":100,"output_tokens":20,"cached_tokens":50}
        """))
        XCTAssertEqual(withWrapUp.body, .turnFinished(turnId: "t1", outcome: .completed,
                                                      wrapUp: LocalWrapUp(recap: "Done.", ask: "Ship it?", actions: ["Ship", "Wait"]),
                                                      usage: LocalUsage(inputTokens: 100, outputTokens: 20, cachedTokens: 50)))
        // `actions` is always written; `ask` only when set; no `wrap_up` at all when none.
        try roundTrip(LocalWrapUp.self, #"{"recap":"r","actions":[]}"#)
        let bare = try roundTrip(LocalEvent.self, event(#""type":"turn_finished","turn_id":"t2","outcome":"step_limit","usage":{"input_tokens":0,"output_tokens":0,"cached_tokens":0}"#))
        XCTAssertEqual(bare.body, .turnFinished(turnId: "t2", outcome: .stepLimit, wrapUp: nil, usage: LocalUsage()))
        XCTAssertEqual(try roundTrip([LocalTurnOutcome].self, #"["completed","interrupted","failed","step_limit"]"#), [.completed, .interrupted, .failed, .stepLimit])
    }

    func testStreamDeltaRoundTrips() throws {
        let delta = try roundTrip(LocalStreamDelta.self, #"{"session_id":"s1","turn_id":"t1","agent_path":["main"],"channel":"reasoning","text":"Thin"}"#)
        XCTAssertEqual(delta.channel, .reasoning)
        XCTAssertEqual(try roundTrip(LocalStreamDelta.self, #"{"session_id":"s1","turn_id":"t1","agent_path":["main"],"channel":"text","text":"x"}"#).channel, .text)
    }

    // MARK: Unknown values

    func testUnknownValuesDecodeInsteadOfThrowing() throws {
        let decoder = JSONDecoder()
        XCTAssertEqual(try decoder.decode(LocalSessionState.self, from: Data(#""hibernating""#.utf8)), .unknown)
        XCTAssertEqual(try decoder.decode(LocalTaskKind.self, from: Data(#""gpu_job""#.utf8)), .unknown)
        XCTAssertEqual(try decoder.decode(LocalTaskState.self, from: Data(#""paused""#.utf8)), .unknown)
        XCTAssertFalse(LocalTaskState.unknown.isActive)
        XCTAssertFalse(LocalTaskState.unknown.isTerminal)
        XCTAssertEqual(try decoder.decode(LocalDecision.self, from: Data(#""defer""#.utf8)), .unknown)
        XCTAssertEqual(try decoder.decode(LocalErrorCode.self, from: Data(#""rate_limited""#.utf8)), .unknown)

        let future = try decoder.decode(LocalEvent.self, from: Data(event(#""type":"file_snapshot","path":"a.ts","hash":"abc""#, seq: 7).utf8))
        XCTAssertEqual(future.seq, 7)
        XCTAssertEqual(future.body, .unknown(type: "file_snapshot"))
        XCTAssertEqual(future.body.type, "file_snapshot")

        // A known event type with a new enum value inside still decodes.
        let task = try decoder.decode(LocalTaskInfo.self, from: Data("""
        {"id":"t","kind":"quantum","title":"q","origin":{"session_id":"s","agent_path":["main"]},"state":"teleporting",
         "wake":{"kind":"carrier_pigeon"},"lifetime":"forever","created_at":1}
        """.utf8))
        XCTAssertEqual(task.kind, .unknown)
        XCTAssertEqual(task.state, .unknown)
        XCTAssertEqual(task.wake, .unknown(kind: "carrier_pigeon"))
        XCTAssertEqual(task.lifetime, .unknown)
    }

    // MARK: rpc.rs

    func testFrameClassification() throws {
        XCTAssertEqual(try LocalFrame.classify(Data(#"{"jsonrpc":"2.0","id":7,"method":"provider.call","params":{}}"#.utf8)),
                       .request(id: 7, method: "provider.call"))
        XCTAssertEqual(try LocalFrame.classify(Data(#"{"jsonrpc":"2.0","id":7,"result":{"ok":true}}"#.utf8)), .response(id: 7, error: nil))
        XCTAssertEqual(try LocalFrame.classify(Data(#"{"jsonrpc":"2.0","id":8}"#.utf8)), .response(id: 8, error: nil))
        XCTAssertEqual(try LocalFrame.classify(Data(#"{"jsonrpc":"2.0","id":9,"error":{"code":"not_found","message":"no session"}}"#.utf8)),
                       .response(id: 9, error: LocalRPCError(code: .notFound, message: "no session")))
        XCTAssertEqual(try LocalFrame.classify(Data(#"{"jsonrpc":"2.0","method":"event","params":{}}"#.utf8)), .notification(method: "event"))
        XCTAssertThrowsError(try LocalFrame.classify(Data(#"{"jsonrpc":"1.0","id":1,"result":null}"#.utf8)))
        XCTAssertThrowsError(try LocalFrame.classify(Data(#"{"jsonrpc":"2.0"}"#.utf8)))
        XCTAssertThrowsError(try LocalFrame.classify(Data("not json".utf8)))
    }

    func testRPCErrorCodes() throws {
        let codes = ["parse_error", "invalid_request", "method_not_found", "invalid_params", "internal", "version_mismatch", "not_found",
                     "conflict", "unavailable", "permission_denied"]
        for code in codes {
            let error = try roundTrip(LocalRPCError.self, #"{"code":"\#(code)","message":"m"}"#)
            XCTAssertNotEqual(error.code, .unknown, code)
            XCTAssertEqual(error.code.rawValue, code)
        }
        XCTAssertEqual(try roundTrip(LocalRPCError.self, #"{"code":"conflict","message":"m","data":{"holder":"s2"}}"#).data?["holder"]?.stringValue, "s2")
    }

    func testOutgoingFramesAreSingleLines() throws {
        let request = try LocalFrameEncoder.request(id: 3, method: LocalMethod.sessionsSend,
                                                    params: LocalSessionsSendParams(sessionId: "s1", text: "line one\nline two", delivery: .steer))
        XCTAssertFalse(request.contains("\n"))
        XCTAssertEqual(try object(Data(request.utf8)), try object(Data("""
        {"jsonrpc":"2.0","id":3,"method":"sessions.send","params":{"session_id":"s1","text":"line one\\nline two","delivery":"steer"}}
        """.utf8)))
        // Without params the member is left out, which the daemon reads as null.
        XCTAssertEqual(try object(Data(try LocalFrameEncoder.request(id: 4, method: "grants.list", params: Optional<LocalEmpty>.none).utf8)),
                       try object(Data(#"{"jsonrpc":"2.0","id":4,"method":"grants.list"}"#.utf8)))
        XCTAssertEqual(try object(Data(try LocalFrameEncoder.response(id: 5, result: LocalProviderResult(ok: true, output: "done")).utf8)),
                       try object(Data(#"{"jsonrpc":"2.0","id":5,"result":{"ok":true,"output":"done"}}"#.utf8)))
        XCTAssertEqual(try object(Data(try LocalFrameEncoder.errorResponse(id: 6, error: LocalRPCError(code: .unavailable, message: "x")).utf8)),
                       try object(Data(#"{"jsonrpc":"2.0","id":6,"error":{"code":"unavailable","message":"x"}}"#.utf8)))
    }

    // MARK: method.rs

    func testRequestParamsEncodeLikeSerde() throws {
        try encodes(LocalHelloParams(clientVersion: "2.0.0"), as: #"{"protocol":1,"client":"app","client_version":"2.0.0"}"#)
        try encodes(LocalSessionsListParams(), as: #"{"include_archived":false}"#)
        try encodes(LocalSessionsCreateParams(cwd: "/x"), as: #"{"cwd":"/x","preset":"ask","engine":"native"}"#)
        try encodes(LocalSessionsCreateParams(cwd: "/x", title: "T", preset: .fullAccess, engine: .codex, provider: "p", model: "m"),
                    as: #"{"cwd":"/x","title":"T","preset":"full_access","engine":"codex","provider":"p","model":"m"}"#)
        try encodes(LocalSessionRef(sessionId: "s1"), as: #"{"session_id":"s1"}"#)
        try encodes(LocalSessionsSendParams(sessionId: "s1", text: "hi"), as: #"{"session_id":"s1","text":"hi","delivery":"queue"}"#)
        try encodes(LocalSessionsUpdateParams(sessionId: "s1", preset: .readOnly), as: #"{"session_id":"s1","preset":"read_only"}"#)
        try encodes(LocalSessionsUpdateParams(sessionId: "s1", title: "T", emoji: "🐛"), as: #"{"session_id":"s1","title":"T","emoji":"🐛"}"#)
        try encodes(LocalEventsSubscribeParams(), as: #"{"after_seq":0}"#)
        try encodes(LocalEventsSubscribeParams(sessionId: "s1", afterSeq: 9), as: #"{"session_id":"s1","after_seq":9}"#)
        try encodes(LocalEventsListParams(sessionId: "s1", afterSeq: 3, limit: 100), as: #"{"session_id":"s1","after_seq":3,"limit":100}"#)
        try encodes(LocalApprovalsRespondParams(sessionId: "s1", approvalId: "a1", decision: .reject),
                    as: #"{"session_id":"s1","approval_id":"a1","decision":"reject"}"#)
        try encodes(LocalApprovalsRespondParams(sessionId: "s1", approvalId: "a1", decision: .reject, feedback: "  Put it in Cart.svelte \n"),
                    as: #"{"session_id":"s1","approval_id":"a1","decision":"reject","feedback":"Put it in Cart.svelte"}"#)
        try encodes(LocalApprovalsRespondParams(sessionId: "s1", approvalId: "a1", decision: .reject, feedback: ""),
                    as: #"{"session_id":"s1","approval_id":"a1","decision":"reject"}"#)
        try encodes(LocalApprovalsRespondParams(sessionId: "s1", approvalId: "a1", decision: .reject, feedback: " \n\t"),
                    as: #"{"session_id":"s1","approval_id":"a1","decision":"reject"}"#)
        var blank = LocalApprovalsRespondParams(sessionId: "s1", approvalId: "a1", decision: .reject)
        blank.feedback = "   "
        try encodes(blank, as: #"{"session_id":"s1","approval_id":"a1","decision":"reject"}"#)
        try encodes(LocalTasksListParams(includeFinished: true), as: #"{"include_finished":true}"#)
        try encodes(LocalTasksListParams(sessionId: "s1", kind: .build, state: .failed),
                    as: #"{"session_id":"s1","kind":"build","state":"failed","include_finished":false}"#)
        try encodes(LocalTaskRef(taskId: "k1"), as: #"{"task_id":"k1"}"#)
        try encodes(LocalTasksTailParams(taskId: "k1"), as: #"{"task_id":"k1","max_bytes":65536}"#)
        try encodes(LocalTasksTailParams(taskId: "k1", offset: 120, maxBytes: 10), as: #"{"task_id":"k1","offset":120,"max_bytes":10}"#)
        try encodes(LocalTasksPinParams(taskId: "k1", pinned: true), as: #"{"task_id":"k1","pinned":true}"#)
        try encodes(LocalGrantsRevokeParams(grantId: "g1"), as: #"{"grant_id":"g1"}"#)
        try encodes(LocalProvidersRegisterParams(provider: "simulator", tools: [
            LocalToolDescriptor(name: "tap", description: "Tap a point", parameters: ["type": "object"], readOnly: false),
        ]), as: #"{"provider":"simulator","tools":[{"name":"tap","description":"Tap a point","parameters":{"type":"object"},"read_only":false}]}"#)
    }

    func testResultsDecode() throws {
        XCTAssertEqual(try roundTrip(LocalHelloResult.self, #"{"protocol":1,"daemon_version":"0.3.0","pid":812}"#).pid, 812)
        let get = try JSONDecoder().decode(LocalSessionsGetResult.self, from: Data("""
        {"session":{"id":"s1","title":"t","cwd":"/","state":"running","preset":"ask","engine":"native","model":"m","color":2,"last_seq":3,"created_at":1,"updated_at":2}}
        """.utf8))
        XCTAssertEqual(get.liveText, "")
        let list = try roundTrip(LocalEventsListResult.self, "{\"events\":[\(event(#""type":"turn_started","turn_id":"t1""#))],\"has_more\":true}")
        XCTAssertTrue(list.hasMore)
        XCTAssertEqual(list.events.count, 1)
        XCTAssertEqual(try roundTrip(LocalTasksTailResult.self, #"{"text":"ready\n","next_offset":2048}"#).nextOffset, 2048)
        XCTAssertEqual(try roundTrip(LocalGrantsListResult.self, #"{"grants":[{"id":"g","cwd":"/","tool":"run","pattern":"*","created_at":1}]}"#).grants.count, 1)
        XCTAssertEqual(try roundTrip(LocalSessionsListResult.self, #"{"sessions":[]}"#).sessions, [])
        XCTAssertEqual(try roundTrip(LocalTasksListResult.self, #"{"tasks":[]}"#).tasks, [])
        let call = try roundTrip(LocalProviderCall.self, #"{"session_id":"s1","tool":"screenshot","arguments":{"full":true}}"#)
        XCTAssertEqual(call.arguments["full"]?.boolValue, true)
        try roundTrip(LocalProviderResult.self, #"{"ok":false,"output":"denied","image":"iVBORw0KGgo="}"#)
        XCTAssertNil(try roundTrip(LocalProviderResult.self, #"{"ok":true,"output":"ok"}"#).image)
        XCTAssertFalse(try JSONDecoder().decode(LocalToolDescriptor.self, from: Data(#"{"name":"n","description":"d","parameters":{}}"#.utf8)).readOnly)
    }

    func testResultEnvelopeForMethodsWithoutResult() throws {
        XCTAssertEqual(try LocalResult<LocalEmpty>.decode(Data(#"{"jsonrpc":"2.0","id":1,"result":null}"#.utf8)), LocalEmpty())
        XCTAssertEqual(try LocalResult<LocalEmpty>.decode(Data(#"{"jsonrpc":"2.0","id":1}"#.utf8)), LocalEmpty())
        XCTAssertThrowsError(try LocalResult<LocalHelloResult>.decode(Data(#"{"jsonrpc":"2.0","id":1}"#.utf8)))
    }

    func testMethodNamesMatchMethodRs() {
        XCTAssertEqual(LocalMethod.all, [
            "hello", "sessions.list", "sessions.create", "sessions.get", "sessions.send", "sessions.interrupt", "sessions.archive",
            "sessions.update", "events.subscribe", "events.list", "approvals.respond", "tasks.list", "tasks.get", "tasks.stop",
            "tasks.stop_session", "tasks.restart", "tasks.tail", "tasks.pin", "grants.list", "grants.revoke", "providers.register",
        ])
        XCTAssertEqual([LocalNotificationMethod.event, LocalNotificationMethod.streamDelta, LocalNotificationMethod.sessionChanged,
                        LocalNotificationMethod.taskChanged], ["event", "stream.delta", "session.changed", "task.changed"])
        XCTAssertEqual(LocalProviderMethod.call, "provider.call")
        XCTAssertEqual(LocalProtocol.version, 1)
    }

    // MARK: inbox.rs

    func testInboxShapesRoundTrip() throws {
        let entry = try roundTrip(LocalInboxEntry.self, """
        {"id":"inb_1","text":"also check the docs","delivery":"queue","source":{"kind":"user"},"created_at":5}
        """)
        XCTAssertEqual(entry.delivery, .queue)
        XCTAssertTrue(entry.isFromUser)
        XCTAssertTrue(entry.extras.isEmpty)
        let full = try roundTrip(LocalInboxEntry.self, """
        {"id":"inb_2","text":"see @src/a.rs","delivery":"steer","source":{"kind":"remote_user"},"created_at":6,
         "attachments":[{"path":"/h/attachments/s1/ab.png","name":"a.png","mime":"image/png","kind":"image","size":12}],
         "mentions":[{"kind":"file","path":"src/a.rs","exists":true}]}
        """)
        XCTAssertEqual(full.attachments.first?.size, 12)
        XCTAssertEqual(full.mentions.count, 1)
        let system = try JSONDecoder().decode(LocalInboxEntry.self, from: Data("""
        {"id":"inb_3","text":"<task-note>","delivery":"queue","source":{"kind":"system"},"created_at":7,"later_field":1}
        """.utf8))
        XCTAssertFalse(system.isFromUser)

        let changed = try roundTrip(LocalInboxChanged.self, """
        {"session_id":"s1","items":[{"id":"inb_1","text":"x","delivery":"queue","source":{"kind":"user"},"created_at":5}]}
        """)
        XCTAssertEqual(changed.items.map(\.id), ["inb_1"])
        try roundTrip(LocalInboxListResult.self, #"{"items":[]}"#)
        try encodes(LocalInboxItemRef(sessionId: "s1", id: "inb_1"), as: #"{"session_id":"s1","id":"inb_1"}"#)
        XCTAssertEqual(try JSONDecoder().decode(LocalSessionsSendResult.self, from: Data(#"{"inbox_id":"inb_9"}"#.utf8)).inboxId, "inb_9")
        XCTAssertNil(try JSONDecoder().decode(LocalSessionsSendResult.self, from: Data("{}".utf8)).inboxId, "older daemons answer {}")
        XCTAssertNil(try JSONDecoder().decode(LocalSessionsSendResult.self, from: Data("null".utf8)).inboxId)

        XCTAssertEqual(LocalMethod.inboxList, "inbox.list")
        XCTAssertEqual(LocalMethod.inboxCancel, "inbox.cancel")
        XCTAssertEqual(LocalMethod.inboxPromote, "inbox.promote")
        XCTAssertEqual(LocalNotificationMethod.inboxChanged, "inbox.changed")
        let line = Data(#"{"jsonrpc":"2.0","method":"inbox.changed","params":{"session_id":"s1","items":[]}}"#.utf8)
        XCTAssertEqual(LocalClient.decodeIncoming(line), .inboxChanged(LocalInboxChanged(sessionId: "s1", items: [])))
        XCTAssertEqual(LocalClient.decodeNotification(method: "inbox.changed", line: line),
                       .inboxChanged(LocalInboxChanged(sessionId: "s1", items: [])))
    }

    func testAStaleApprovalCardClosesAndTheReplyStatusIsLenient() throws {
        var transcript = LocalTranscript(sessionId: "s1")
        let requested = try JSONDecoder().decode(LocalEvent.self, from: Data(event("""
        "type":"approval_requested","turn_id":"t1","approval":{"id":"a1","call_id":"c1","tool":"run","summary":"Run","subject":"ls","local_only":false}
        """).utf8))
        transcript.apply([requested])
        XCTAssertEqual(transcript.pendingApprovals.map(\.approval.id), ["a1"])
        XCTAssertFalse(transcript.closeApproval("nope"))
        XCTAssertTrue(transcript.closeApproval("a1"))
        XCTAssertTrue(transcript.pendingApprovals.isEmpty)
        // Closing twice changes nothing.
        XCTAssertFalse(transcript.closeApproval("a1"))

        func status(_ json: String) throws -> LocalApprovalReply {
            try JSONDecoder().decode(LocalApprovalsRespondResult.self, from: Data(json.utf8)).status
        }
        XCTAssertEqual(try status(#"{"status":"expired"}"#), .expired)
        XCTAssertEqual(try status(#"{"status":"already_answered"}"#), .alreadyAnswered)
        // A daemon from before the status, and a status from the future.
        XCTAssertEqual(try status("{}"), .answered)
        XCTAssertEqual(try status(#"{"status":"later"}"#), .unknown)
    }
}
#endif
