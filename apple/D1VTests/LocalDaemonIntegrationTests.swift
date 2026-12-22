#if os(macOS)
import ImageIO
import XCTest
@testable import D1V

/// Drives a real `d1vd` over its socket with the app's own client, to catch protocol drift.
///
/// Skipped unless `D1VD_BIN` points at a built daemon and the test host can start processes:
/// `TEST_RUNNER_D1VD_BIN=<path> xcodebuild test … D1V_DISTRIBUTION_FLAGS=DIRECT_DISTRIBUTION`.
final class LocalDaemonIntegrationTests: XCTestCase {
    private var processes: [Process] = []
    private var root: URL!

    override func tearDown() {
        processes.forEach { $0.terminate() }
        processes.forEach { $0.waitUntilExit() }
        if let root { try? FileManager.default.removeItem(at: root) }
    }

    /// A model that first asks for a shell command, then answers in text.
    private static let fakeModel = #"""
    import http.server, json, sys
    replies = [
        [{"choices": [{"index": 0, "delta": {"role": "assistant", "tool_calls": [{"index": 0, "id": "call_1", "type": "function",
            "function": {"name": "shell", "arguments": json.dumps({"command": "echo hello > out.txt"})}}]}}]},
         {"choices": [{"index": 0, "delta": {}, "finish_reason": "tool_calls"}], "usage": {"prompt_tokens": 9, "completion_tokens": 3}}],
        [{"choices": [{"index": 0, "delta": {"role": "assistant", "content": "Wrote out.txt."}}]},
         {"choices": [{"index": 0, "delta": {}, "finish_reason": "stop"}], "usage": {"prompt_tokens": 9, "completion_tokens": 3}}],
    ]
    class Handler(http.server.BaseHTTPRequestHandler):
        def do_POST(self):
            self.rfile.read(int(self.headers.get("content-length", 0)))
            chunks = replies.pop(0) if replies else replies_done
            body = "".join("data: " + json.dumps(c) + "\n\n" for c in chunks) + "data: [DONE]\n\n"
            self.send_response(200)
            self.send_header("content-type", "text/event-stream")
            self.send_header("connection", "close")
            self.end_headers()
            self.wfile.write(body.encode())
        def do_GET(self):
            body = json.dumps({"data": [{"id": "fake-model"}, {"id": "fake-model-mini"}]}).encode()
            self.send_response(200)
            self.send_header("content-type", "application/json")
            self.send_header("content-length", str(len(body)))
            self.send_header("connection", "close")
            self.end_headers()
            self.wfile.write(body)
        def log_message(self, *args):
            pass
    replies_done = [{"choices": [{"index": 0, "delta": {"content": "done"}, "finish_reason": "stop"}]}]
    server = http.server.HTTPServer(("127.0.0.1", 0), Handler)
    print(server.server_address[1], flush=True)
    server.serve_forever()
    """#

    private func spawn(_ path: String, _ arguments: [String], environment: [String: String] = [:]) throws -> (Process, Pipe) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        process.environment = ProcessInfo.processInfo.environment.merging(environment) { _, new in new }
        let output = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        try process.run()
        processes.append(process)
        return (process, output)
    }

    /// Pending messages against a real daemon: while a turn waits for an approval, two queued
    /// messages are listed and announced; one is cancelled and never reaches the session, the
    /// other is sent now and joins the running turn.
    func testQueuedMessagesCanBeCancelledAndSentNow() async throws {
        guard let daemon = ProcessInfo.processInfo.environment["D1VD_BIN"], FileManager.default.isExecutableFile(atPath: daemon) else {
            throw XCTSkip("Set D1VD_BIN to a built d1vd to run this test.")
        }
        root = URL(fileURLWithPath: "/tmp/d1v-iq-\(UUID().uuidString.prefix(8))")
        let project = root.appendingPathComponent("project")
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        let (_, modelOutput) = try spawn("/usr/bin/python3", ["-c", Self.fakeModel])
        var portText = ""
        while !portText.contains("\n") {
            let chunk = modelOutput.fileHandleForReading.availableData
            guard !chunk.isEmpty else { break }
            portText += String(decoding: chunk, as: UTF8.self)
        }
        let port = try XCTUnwrap(Int(portText.trimmingCharacters(in: .whitespacesAndNewlines)))
        let providers: [String: Any] = [
            "default": "fake",
            "profiles": [["id": "fake", "name": "Fake", "base_url": "http://127.0.0.1:\(port)/v1", "api_key": "k", "models": ["fake-model"]]],
        ]
        try JSONSerialization.data(withJSONObject: providers).write(to: root.appendingPathComponent("providers.json"))
        _ = try spawn(daemon, [], environment: ["D1V_LOCAL_HOME": root.path, "D1V_LOCAL_MODEL": "fake-model"])
        let socket = root.appendingPathComponent("run/d1vd.sock").path
        for _ in 0..<100 where !UnixSocketTransport.isListening(path: socket) {
            try await Task.sleep(for: .milliseconds(50))
        }
        let client = LocalClient(connector: { try await UnixSocketTransport.connect(path: socket) }, clientVersion: "test")
        let events = Recorder()
        let pump = Task {
            for await note in client.notifications { await events.add(note) }
        }
        defer { pump.cancel() }
        await client.start()
        _ = try await events.first { note -> Bool? in
            if case .connection(.connected) = note { return true }
            return nil
        }
        let session = try await client.createSession(LocalSessionsCreateParams(cwd: project.path, title: "Queue"))
        try await client.subscribe(sessionId: session.id)
        try await client.send(LocalSessionsSendParams(sessionId: session.id, text: "write the file"))
        let approval = try await events.first { note -> LocalApproval? in
            if case .event(let event) = note, case .approvalRequested(_, let approval) = event.body { return approval }
            return nil
        }

        let dropped = try await client.send(LocalSessionsSendParams(sessionId: session.id, text: "never mind", delivery: .queue))
        let urgent = try await client.send(LocalSessionsSendParams(sessionId: session.id, text: "use tabs", delivery: .queue))
        let droppedId = try XCTUnwrap(dropped.inboxId)
        let urgentId = try XCTUnwrap(urgent.inboxId)
        let announced = try await events.first { note -> [String]? in
            if case .inboxChanged(let changed) = note, changed.sessionId == session.id, changed.items.count == 2 { return changed.items.map(\.text) }
            return nil
        }
        XCTAssertEqual(announced, ["never mind", "use tabs"])
        let listed = try await client.listInbox(session.id)
        XCTAssertEqual(listed.map(\.id), [droppedId, urgentId])
        XCTAssertEqual(listed.map(\.delivery), [.queue, .queue])

        let cancelled = try await client.cancelInbox(LocalInboxItemRef(sessionId: session.id, id: droppedId))
        XCTAssertEqual(cancelled.text, "never mind")
        do {
            _ = try await client.cancelInbox(LocalInboxItemRef(sessionId: session.id, id: droppedId))
            XCTFail("a second cancel must be refused")
        } catch LocalClientError.rpc(let rpc) {
            XCTAssertEqual(rpc.code, .notFound)
        }
        let promoted = try await client.promoteInbox(LocalInboxItemRef(sessionId: session.id, id: urgentId))
        XCTAssertEqual(promoted.delivery, .steer)

        try await client.respond(LocalApprovalsRespondParams(sessionId: session.id, approvalId: approval.id, decision: .allowOnce))
        _ = try await events.first { note -> Bool? in
            if case .event(let event) = note, case .message(_, "use tabs", _) = event.body { return true }
            return nil
        }
        _ = try await events.first { note -> Bool? in
            if case .event(let event) = note, case .turnFinished = event.body { return true }
            return nil
        }
        let remaining = try await client.listInbox(session.id)
        XCTAssertTrue(remaining.isEmpty)
        let page = try await client.listEvents(LocalEventsListParams(sessionId: session.id))
        let texts = page.events.compactMap { event -> String? in
            if case .message(_, let text, _) = event.body { return text }
            return nil
        }
        XCTAssertEqual(texts, ["write the file", "use tabs"], "the cancelled message never reached the session")
    }

    func testAppClientDrivesARealDaemon() async throws {
        guard let daemon = ProcessInfo.processInfo.environment["D1VD_BIN"], FileManager.default.isExecutableFile(atPath: daemon) else {
            throw XCTSkip("Set D1VD_BIN to a built d1vd to run this test.")
        }
        // A short path: a Unix socket path must fit in 104 bytes.
        root = URL(fileURLWithPath: "/tmp/d1v-it-\(UUID().uuidString.prefix(8))")
        let project = root.appendingPathComponent("project")
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)

        let (_, modelOutput) = try spawn("/usr/bin/python3", ["-c", Self.fakeModel])
        var portText = ""
        while !portText.contains("\n") {
            let chunk = modelOutput.fileHandleForReading.availableData
            guard !chunk.isEmpty else { break }
            portText += String(decoding: chunk, as: UTF8.self)
        }
        let port = try XCTUnwrap(Int(portText.trimmingCharacters(in: .whitespacesAndNewlines)))

        let providers: [String: Any] = [
            "default": "fake",
            "profiles": [["id": "fake", "name": "Fake", "base_url": "http://127.0.0.1:\(port)/v1", "api_key": "k", "models": ["fake-model"]]],
        ]
        try JSONSerialization.data(withJSONObject: providers).write(to: root.appendingPathComponent("providers.json"))
        _ = try spawn(daemon, [], environment: ["D1V_LOCAL_HOME": root.path, "D1V_LOCAL_MODEL": "fake-model"])

        let socket = root.appendingPathComponent("run/d1vd.sock").path
        for _ in 0..<100 where !UnixSocketTransport.isListening(path: socket) {
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertTrue(UnixSocketTransport.isListening(path: socket))

        let client = LocalClient(connector: { try await UnixSocketTransport.connect(path: socket) }, clientVersion: "test")
        let events = Recorder()
        let pump = Task {
            for await note in client.notifications { await events.add(note) }
        }
        defer { pump.cancel() }
        await client.start()
        let version = try await events.first { note -> String? in
            if case .connection(.connected(let daemonVersion)) = note { return daemonVersion }
            return nil
        }
        XCTAssertFalse(version.isEmpty)

        let session = try await client.createSession(LocalSessionsCreateParams(cwd: project.path, title: "Integration"))
        XCTAssertEqual(session.title, "Integration")
        XCTAssertEqual(session.preset, .ask)
        let listed = try await client.listSessions()
        XCTAssertEqual(listed.map(\.id), [session.id])

        try await client.subscribe(sessionId: session.id)
        try await client.send(LocalSessionsSendParams(sessionId: session.id, text: "write the file"))

        let approval = try await events.first { note -> LocalApproval? in
            if case .event(let event) = note, case .approvalRequested(_, let approval) = event.body { return approval }
            return nil
        }
        XCTAssertEqual(approval.tool, "shell")
        XCTAssertFalse(FileManager.default.fileExists(atPath: project.appendingPathComponent("out.txt").path))
        try await client.respond(LocalApprovalsRespondParams(sessionId: session.id, approvalId: approval.id, decision: .allowOnce))

        let status = try await events.first { note -> LocalToolStatus? in
            if case .event(let event) = note, case .toolResult(_, _, let status, _, _) = event.body { return status }
            return nil
        }
        XCTAssertEqual(status, .ok)
        let outcome = try await events.first { note -> LocalTurnOutcome? in
            if case .event(let event) = note, case .turnFinished(_, let outcome, _, _) = event.body { return outcome }
            return nil
        }
        XCTAssertEqual(outcome, .completed)
        let written = try String(contentsOf: project.appendingPathComponent("out.txt"), encoding: .utf8)
        XCTAssertEqual(written.trimmingCharacters(in: .whitespacesAndNewlines), "hello")

        // The command ran as a task tagged with this session.
        let tasks = try await client.listTasks()
        let task = try XCTUnwrap(tasks.first)
        XCTAssertEqual(task.origin.sessionId, session.id)
        XCTAssertEqual(task.origin.agentPath, ["main"])
        XCTAssertEqual(task.state, .succeeded)
        let fetched = try await client.getTask(task.id)
        XCTAssertEqual(fetched.id, task.id)
        _ = try await client.tail(LocalTasksTailParams(taskId: task.id))

        let detail = try await client.getSession(session.id)
        XCTAssertEqual(detail.session.id, session.id)
        let page = try await client.listEvents(LocalEventsListParams(sessionId: session.id))
        XCTAssertFalse(page.events.isEmpty)
        XCTAssertFalse(page.events.contains { if case .unknown = $0.body { return true } else { return false } })

        // The command's file is not recorded: a rewind says a command ran and offers no file.
        let preview = try await client.previewRewind(LocalSessionsRewindPreviewParams(sessionId: session.id, throughSeq: 0))
        XCTAssertTrue(preview.conversation)
        XCTAssertEqual(preview.files, LocalFileRestoreReport(shellCommands: 1))

        try await client.updateSession(LocalSessionsUpdateParams(sessionId: session.id, title: "Renamed", emoji: "🐛"))
        let renamed = try await client.listSessions()
        XCTAssertEqual(renamed.first?.title, "Renamed")
        XCTAssertEqual(renamed.first?.titleSource, .user, "a title from the user is the user's")
        XCTAssertEqual(renamed.first?.emoji, "🐛")
        _ = try await client.listGrants()
        try await client.stopSessionTasks(session.id)
        try await client.archive(session.id)
        let remaining = try await client.listSessions()
        XCTAssertTrue(remaining.isEmpty)
        await client.stop()
    }

    /// Rewinding files against a real daemon: the preview names the file, the rewind puts its
    /// content back and keeps the conversation, and rewinding to before the restore undoes it.
    func testFilesGoBackAndTheRestoreCanBeUndone() async throws {
        guard let daemon = ProcessInfo.processInfo.environment["D1VD_BIN"], FileManager.default.isExecutableFile(atPath: daemon) else {
            throw XCTSkip("Set D1VD_BIN to a built d1vd to run this test.")
        }
        root = URL(fileURLWithPath: "/tmp/d1v-ir-\(UUID().uuidString.prefix(8))")
        let project = root.appendingPathComponent("project")
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        let file = project.appendingPathComponent("a.txt")
        try "old\n".write(to: file, atomically: true, encoding: .utf8)

        // The same model, asking to read the file and then to edit it instead of a shell command.
        let editModel = Self.fakeModel.replacingOccurrences(of: "class Handler(", with: #"""
        def ask(name, args):
            return [{"choices": [{"index": 0, "delta": {"role": "assistant", "tool_calls": [{"index": 0, "id": "call_" + name, "type": "function",
                      "function": {"name": name, "arguments": json.dumps(args)}}]}}]},
                    {"choices": [{"index": 0, "delta": {}, "finish_reason": "tool_calls"}], "usage": {"prompt_tokens": 9, "completion_tokens": 3}}]
        replies[0:1] = [ask("read", {"path": "a.txt"}), ask("edit", {"path": "a.txt", "old_string": "old", "new_string": "new"})]
        class Handler(
        """#)
        let (_, modelOutput) = try spawn("/usr/bin/python3", ["-c", editModel])
        var portText = ""
        while !portText.contains("\n") {
            let chunk = modelOutput.fileHandleForReading.availableData
            guard !chunk.isEmpty else { break }
            portText += String(decoding: chunk, as: UTF8.self)
        }
        let port = try XCTUnwrap(Int(portText.trimmingCharacters(in: .whitespacesAndNewlines)))
        let providers: [String: Any] = [
            "default": "fake",
            "profiles": [["id": "fake", "name": "Fake", "base_url": "http://127.0.0.1:\(port)/v1", "api_key": "k", "models": ["fake-model"]]],
        ]
        try JSONSerialization.data(withJSONObject: providers).write(to: root.appendingPathComponent("providers.json"))
        _ = try spawn(daemon, [], environment: ["D1V_LOCAL_HOME": root.path, "D1V_LOCAL_MODEL": "fake-model"])
        let socket = root.appendingPathComponent("run/d1vd.sock").path
        for _ in 0..<100 where !UnixSocketTransport.isListening(path: socket) {
            try await Task.sleep(for: .milliseconds(50))
        }
        let client = LocalClient(connector: { try await UnixSocketTransport.connect(path: socket) }, clientVersion: "test")
        let events = Recorder()
        let pump = Task {
            for await note in client.notifications { await events.add(note) }
        }
        defer { pump.cancel() }
        await client.start()
        _ = try await events.first { note -> Bool? in
            if case .connection(.connected) = note { return true }
            return nil
        }
        let session = try await client.createSession(LocalSessionsCreateParams(cwd: project.path, title: "Rewind", preset: .acceptEdits))
        try await client.subscribe(sessionId: session.id)
        try await client.send(LocalSessionsSendParams(sessionId: session.id, text: "edit the file"))
        _ = try await events.first { note -> Bool? in
            if case .event(let event) = note, case .turnFinished = event.body { return true }
            return nil
        }
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), "new\n")
        // The turn's last event comes just before the session is idle again.
        for _ in 0..<100 {
            if try await client.getSession(session.id).session.state == .idle { break }
            try await Task.sleep(for: .milliseconds(50))
        }

        let preview = try await client.previewRewind(LocalSessionsRewindPreviewParams(sessionId: session.id, throughSeq: 0))
        XCTAssertEqual(preview.files.files.map(\.action), [.restore])
        XCTAssertEqual(preview.files.files.first.map { FileRestoreText.shown($0.path, in: project.path) }, "a.txt")
        XCTAssertFalse(preview.files.hasUnrecorded)
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), "new\n", "a preview changes nothing")

        let result = try await client.rewindSession(LocalSessionsRewindParams(sessionId: session.id, throughSeq: 0, restore: .files))
        XCTAssertEqual(result.files, preview.files)
        guard case .filesRestored(let restored) = result.event.body else { return XCTFail("\(result.event.body)") }
        XCTAssertFalse(restored.conversation)
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), "old\n")

        let undone = try await client.rewindSession(LocalSessionsRewindParams(sessionId: session.id, throughSeq: result.event.seq - 1, restore: .files))
        XCTAssertEqual(undone.files?.files.count, 1)
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), "new\n")

        // The conversation alone, in the shape every daemon knows: files stay.
        let plain = try await client.rewindSession(LocalSessionsRewindParams(sessionId: session.id, throughSeq: 0))
        XCTAssertEqual(plain.event.body, .rewound(throughSeq: 0))
        XCTAssertNil(plain.files)
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), "new\n")
        await client.stop()
    }

    /// A model that answers by content, since two sessions share it: "ask the helper <id>" sends
    /// that session a message with `notify_when_idle`; a tool result gets "Done."; anything else
    /// (the helper's turn, the idle notice) gets "It is 4.".
    private static let busModel = #"""
    import http.server, json, re
    def text(t):
        return [{"choices": [{"index": 0, "delta": {"role": "assistant", "content": t}}]},
                {"choices": [{"index": 0, "delta": {}, "finish_reason": "stop"}], "usage": {"prompt_tokens": 9, "completion_tokens": 3}}]
    def call(name, args):
        return [{"choices": [{"index": 0, "delta": {"role": "assistant", "tool_calls": [{"index": 0, "id": "call_bus", "type": "function",
                  "function": {"name": name, "arguments": json.dumps(args)}}]}}]},
                {"choices": [{"index": 0, "delta": {}, "finish_reason": "tool_calls"}], "usage": {"prompt_tokens": 9, "completion_tokens": 3}}]
    def content(message):
        c = message.get("content") or ""
        return c if isinstance(c, str) else " ".join(part.get("text", "") for part in c if isinstance(part, dict))
    class Handler(http.server.BaseHTTPRequestHandler):
        def do_POST(self):
            body = json.loads(self.rfile.read(int(self.headers.get("content-length", 0))) or b"{}")
            messages = body.get("messages", [])
            users = [content(m) for m in messages if m.get("role") == "user"]
            user = users[-1] if users else ""
            target = re.search(r"ses_[A-Za-z0-9_]+", user)
            if messages and messages[-1].get("role") == "tool":
                chunks = text("Done.")
            elif "ask the helper" in user and target:
                chunks = call("session_send", {"to": target.group(0), "message": "What is 2+2?", "notify_when_idle": True})
            else:
                chunks = text("It is 4.")
            out = "".join("data: " + json.dumps(c) + "\n\n" for c in chunks) + "data: [DONE]\n\n"
            self.send_response(200)
            self.send_header("content-type", "text/event-stream")
            self.send_header("connection", "close")
            self.end_headers()
            self.wfile.write(out.encode())
        def log_message(self, *args):
            pass
    server = http.server.HTTPServer(("127.0.0.1", 0), Handler)
    print(server.server_address[1], flush=True)
    server.serve_forever()
    """#

    /// One session messages another through the daemon's session bus: the message reaches the
    /// other session with its sender and title, and the sender hears when it goes idle.
    func testOneSessionsMessageReachesAnother() async throws {
        guard let daemon = ProcessInfo.processInfo.environment["D1VD_BIN"], FileManager.default.isExecutableFile(atPath: daemon) else {
            throw XCTSkip("Set D1VD_BIN to a built d1vd to run this test.")
        }
        root = URL(fileURLWithPath: "/tmp/d1v-it-\(UUID().uuidString.prefix(8))")
        let project = root.appendingPathComponent("project")
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)

        let (_, modelOutput) = try spawn("/usr/bin/python3", ["-c", Self.busModel])
        var portText = ""
        while !portText.contains("\n") {
            let chunk = modelOutput.fileHandleForReading.availableData
            guard !chunk.isEmpty else { break }
            portText += String(decoding: chunk, as: UTF8.self)
        }
        let port = try XCTUnwrap(Int(portText.trimmingCharacters(in: .whitespacesAndNewlines)))
        let providers: [String: Any] = [
            "default": "fake",
            "profiles": [["id": "fake", "name": "Fake", "base_url": "http://127.0.0.1:\(port)/v1", "api_key": "k", "models": ["fake-model"]]],
        ]
        try JSONSerialization.data(withJSONObject: providers).write(to: root.appendingPathComponent("providers.json"))
        _ = try spawn(daemon, [], environment: ["D1V_LOCAL_HOME": root.path, "D1V_LOCAL_MODEL": "fake-model"])

        let socket = root.appendingPathComponent("run/d1vd.sock").path
        for _ in 0..<100 where !UnixSocketTransport.isListening(path: socket) {
            try await Task.sleep(for: .milliseconds(50))
        }
        let client = LocalClient(connector: { try await UnixSocketTransport.connect(path: socket) }, clientVersion: "test")
        let events = Recorder()
        let pump = Task {
            for await note in client.notifications { await events.add(note) }
        }
        defer { pump.cancel() }
        await client.start()
        _ = try await events.first { note -> Bool? in
            if case .connection(.connected) = note { return true }
            return nil
        }

        let lead = try await client.createSession(LocalSessionsCreateParams(cwd: project.path, title: "Lead"))
        let helper = try await client.createSession(LocalSessionsCreateParams(cwd: project.path, title: "Helper"))
        try await client.subscribe(sessionId: lead.id)
        try await client.subscribe(sessionId: helper.id)
        try await client.send(LocalSessionsSendParams(sessionId: lead.id, text: "ask the helper \(helper.id) what 2+2 is"))

        let leadId = lead.id
        let helperId = helper.id
        let received = try await events.first { note -> (LocalMessageSource, String)? in
            if case .event(let event) = note, event.sessionId == helperId, case let .message(source, text, _) = event.body,
               case .session = source {
                return (source, text)
            }
            return nil
        }
        XCTAssertEqual(received.0, .session(sessionId: leadId, title: "Lead"))
        XCTAssertFalse(received.0.canAuthorize)
        XCTAssertEqual(received.1, "What is 2+2?")

        let notice = try await events.first { note -> LocalSessionIdleNotice? in
            if case .event(let event) = note, event.sessionId == leadId, case let .message(.system, text, _) = event.body {
                return LocalSessionIdleNotice.parse(text)
            }
            return nil
        }
        XCTAssertEqual(notice.sessionId, helperId)
        XCTAssertEqual(notice.title, "Helper")
        XCTAssertEqual(notice.state, .idle)

        // The sender's row reads as a delivered send to the helper.
        let page = try await client.listEvents(LocalEventsListParams(sessionId: leadId))
        var transcript = LocalTranscript(sessionId: leadId)
        transcript.apply(page.events)
        let sends = transcript.items.compactMap { item -> LocalSessionBusCall? in
            if case .tool(let call) = item.kind { return call.sessionBus }
            return nil
        }
        XCTAssertEqual(sends, [.send(to: helperId, title: "Helper", delivery: .delivered, message: "What is 2+2?")])
        await client.stop()
    }

    /// With no provider and no key in the folder, the account's default project carries a turn.
    func testAccountDefaultProjectCarriesAFolderWithoutAKey() async throws {
        guard let daemon = ProcessInfo.processInfo.environment["D1VD_BIN"], FileManager.default.isExecutableFile(atPath: daemon) else {
            throw XCTSkip("Set D1VD_BIN to a built d1vd to run this test.")
        }
        root = URL(fileURLWithPath: "/tmp/d1v-it-\(UUID().uuidString.prefix(8))")
        let project = root.appendingPathComponent("project")
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)

        let (_, modelOutput) = try spawn("/usr/bin/python3", ["-c", Self.fakeModel])
        var portText = ""
        while !portText.contains("\n") {
            let chunk = modelOutput.fileHandleForReading.availableData
            guard !chunk.isEmpty else { break }
            portText += String(decoding: chunk, as: UTF8.self)
        }
        let port = try XCTUnwrap(Int(portText.trimmingCharacters(in: .whitespacesAndNewlines)))
        _ = try spawn(daemon, [], environment: ["D1V_LOCAL_HOME": root.path, "D1V_LOCAL_MODEL": "fake-model"])

        let socket = root.appendingPathComponent("run/d1vd.sock").path
        for _ in 0..<100 where !UnixSocketTransport.isListening(path: socket) {
            try await Task.sleep(for: .milliseconds(50))
        }
        let client = LocalClient(connector: { try await UnixSocketTransport.connect(path: socket) }, clientVersion: "test")
        let events = Recorder()
        let pump = Task {
            for await note in client.notifications { await events.add(note) }
        }
        defer { pump.cancel() }
        await client.start()
        _ = try await events.first { note -> Bool? in
            if case .connection(.connected) = note { return true }
            return nil
        }

        let before = try await client.accountStatus()
        XCTAssertNil(before.defaultEnv)
        try await client.setDefaultEnv(LocalSetDefaultEnvParams(projectId: "prj_device", paiApiKey: "test-key",
                                                                baseURL: "http://127.0.0.1:\(port)/v1"))
        let after = try await client.accountStatus()
        XCTAssertEqual(after.defaultEnv?.projectId, "prj_device")

        let session = try await client.createSession(LocalSessionsCreateParams(cwd: project.path, title: "Default", preset: .fullAccess))
        try await client.subscribe(sessionId: session.id)
        try await client.send(LocalSessionsSendParams(sessionId: session.id, text: "write the file"))
        let outcome = try await events.first { note -> LocalTurnOutcome? in
            if case .event(let event) = note, case .turnFinished(_, let outcome, _, _) = event.body { return outcome }
            return nil
        }
        XCTAssertEqual(outcome, .completed)

        try await client.clearDefaultEnv()
        let cleared = try await client.accountStatus()
        XCTAssertNil(cleared.defaultEnv)
        await client.stop()
    }
}

extension LocalDaemonIntegrationTests {
    /// The user's own provider: added, listed, tested with its saved key, used by a session, then
    /// removed, all through a real `d1vd` and a fake OpenAI-compatible endpoint.
    func testAProviderTheUserAddsRunsASessionAndCanBeRemoved() async throws {
        guard let daemon = ProcessInfo.processInfo.environment["D1VD_BIN"], FileManager.default.isExecutableFile(atPath: daemon) else {
            throw XCTSkip("Set D1VD_BIN to a built d1vd to run this test.")
        }
        root = URL(fileURLWithPath: "/tmp/d1v-it-\(UUID().uuidString.prefix(8))")
        let project = root.appendingPathComponent("project")
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        let (_, modelOutput) = try spawn("/usr/bin/python3", ["-c", Self.fakeModel])
        var portText = ""
        while !portText.contains("\n") {
            let chunk = modelOutput.fileHandleForReading.availableData
            guard !chunk.isEmpty else { break }
            portText += String(decoding: chunk, as: UTF8.self)
        }
        let port = try XCTUnwrap(Int(portText.trimmingCharacters(in: .whitespacesAndNewlines)))
        _ = try spawn(daemon, [], environment: ["D1V_LOCAL_HOME": root.path])
        let socket = root.appendingPathComponent("run/d1vd.sock").path
        for _ in 0..<100 where !UnixSocketTransport.isListening(path: socket) {
            try await Task.sleep(for: .milliseconds(50))
        }
        let client = LocalClient(connector: { try await UnixSocketTransport.connect(path: socket) }, clientVersion: "test")
        let events = Recorder()
        let pump = Task {
            for await note in client.notifications { await events.add(note) }
        }
        defer { pump.cancel() }
        await client.start()
        _ = try await events.first { note -> Bool? in
            if case .connection(.connected) = note { return true }
            return nil
        }

        let base = "http://127.0.0.1:\(port)/v1"
        let id = try await client.saveProvider(LocalProvidersSaveParams(name: "My Endpoint", baseURL: base,
                                                                        apiKey: "test-key", makeDefault: true))
        let listed = try await client.listModels(cwd: project.path).provider(id)
        XCTAssertEqual(listed?.baseURL, base)
        XCTAssertEqual(listed?.isDefault, true)
        XCTAssertEqual(listed?.models.map(\.id), ["fake-model", "fake-model-mini"])
        // The key never comes back.
        let raw = try await client.call(LocalMethod.modelsList, LocalModelsListParams(cwd: nil), as: JSONValue.self)
        XCTAssertFalse(String(describing: raw).contains("test-key"))

        let tested = try await client.testProvider(LocalProvidersTestParams(baseURL: base, id: id))
        XCTAssertTrue(tested.ok, tested.error ?? "")
        XCTAssertEqual(tested.models.count, 2)

        // Another host needs the key again.
        do {
            try await client.saveProvider(LocalProvidersSaveParams(id: id, name: "Moved", baseURL: "https://elsewhere.example/v1"))
            XCTFail("saving a new host without a key should fail")
        } catch {}

        let session = try await client.createSession(LocalSessionsCreateParams(cwd: project.path, title: "Own key", preset: .fullAccess,
                                                                               provider: id, model: "fake-model"))
        try await client.subscribe(sessionId: session.id)
        try await client.send(LocalSessionsSendParams(sessionId: session.id, text: "write the file"))
        let outcome = try await events.first { note -> LocalTurnOutcome? in
            if case .event(let event) = note, case .turnFinished(_, let outcome, _, _) = event.body { return outcome }
            return nil
        }
        XCTAssertEqual(outcome, .completed)

        try await client.removeProvider(id: id)
        let after = try await client.listModels(cwd: project.path)
        XCTAssertNil(after.provider(id))
        await client.stop()
    }
}

/// The session options (`models.list`, `env.status`, `env.merge`, create with options, a
/// mid-session `sessions.update`, archive of a worktree session) against a real `d1vd`.
/// Skipped like `LocalDaemonIntegrationTests` unless `D1VD_BIN` is set.
final class LocalDaemonSessionOptionsTests: XCTestCase {
    private var processes: [Process] = []
    private var root: URL!

    override func tearDown() {
        processes.forEach { $0.terminate() }
        processes.forEach { $0.waitUntilExit() }
        if let root { try? FileManager.default.removeItem(at: root) }
    }

    @discardableResult
    private func run(_ path: String, _ arguments: [String], in directory: URL? = nil, environment: [String: String] = [:],
                     wait: Bool = true) throws -> Process {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        process.currentDirectoryURL = directory
        process.environment = ProcessInfo.processInfo.environment.merging(environment) { _, new in new }
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        if wait { process.waitUntilExit() } else { processes.append(process) }
        return process
    }

    func testSessionOptionsAgainstARealDaemon() async throws {
        guard let daemon = ProcessInfo.processInfo.environment["D1VD_BIN"], FileManager.default.isExecutableFile(atPath: daemon) else {
            throw XCTSkip("Set D1VD_BIN to a built d1vd to run this test.")
        }
        root = URL(fileURLWithPath: "/tmp/d1v-it-\(UUID().uuidString.prefix(8))")
        let project = root.appendingPathComponent("project")
        let plain = root.appendingPathComponent("plain")
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: plain, withIntermediateDirectories: true)

        // A profile whose model takes an effort; nothing answers on its port, no turn runs here.
        let providers: [String: Any] = [
            "default": "fake",
            "profiles": [["id": "fake", "name": "Fake", "base_url": "http://127.0.0.1:9/v1", "api_key": "k", "models": ["o4-mini", "plain-model"]]],
        ]
        try JSONSerialization.data(withJSONObject: providers).write(to: root.appendingPathComponent("providers.json"))
        try run(daemon, [], environment: ["D1V_LOCAL_HOME": root.path, "D1V_LOCAL_MODEL": "o4-mini"], wait: false)
        let socket = root.appendingPathComponent("run/d1vd.sock").path
        for _ in 0..<100 where !UnixSocketTransport.isListening(path: socket) {
            try await Task.sleep(for: .milliseconds(50))
        }
        let client = LocalClient(connector: { try await UnixSocketTransport.connect(path: socket) }, clientVersion: "test")
        await client.start()
        for _ in 0..<100 where await !client.state.isConnected {
            try await Task.sleep(for: .milliseconds(50))
        }
        let connected = await client.state.isConnected
        XCTAssertTrue(connected)

        // models.list: the profile and the folder's PAI key, which a folder without .env lacks.
        let catalog = try await client.listModels(cwd: project.path)
        let fake = try XCTUnwrap(catalog.provider("fake"))
        XCTAssertTrue(fake.available)
        XCTAssertEqual(fake.kind, .profile)
        XCTAssertEqual(fake.model("o4-mini")?.supportsEffort, true)
        XCTAssertEqual(fake.model("plain-model")?.supportsEffort, false)
        if let pai = catalog.providers.first(where: \.isPAI) {
            XCTAssertEqual(pai.kind, .pai)
            XCTAssertFalse(pai.available)
            XCTAssertFalse((pai.reason ?? "").isEmpty)
        }
        XCTAssertNotNil(catalog.default)

        // env.status and env.merge, key names only.
        let none = try await client.envStatus(cwd: project.path)
        XCTAssertFalse(none.envFile)
        let first = try await client.mergeEnv(LocalEnvMergeParams(cwd: project.path, variables: [
            LocalEnvMergeVariable(key: "D1V_PROJECT_ID", value: "p-it"),
            LocalEnvMergeVariable(key: "D1V_PAI_API_KEY", value: "test-key-1"),
        ], mode: .fill))
        XCTAssertEqual(Set(first.added), ["D1V_PROJECT_ID", "D1V_PAI_API_KEY"])
        let bound = try await client.envStatus(cwd: project.path)
        XCTAssertTrue(bound.envFile && bound.hasPaiKey)
        XCTAssertEqual(bound.projectId, "p-it")
        XCTAssertTrue(Set(bound.keys).isSuperset(of: ["D1V_PROJECT_ID", "D1V_PAI_API_KEY"]))
        let fill = try await client.mergeEnv(LocalEnvMergeParams(cwd: project.path, variables: [
            LocalEnvMergeVariable(key: "D1V_PAI_API_KEY", value: "test-key-2"),
        ], mode: .fill))
        XCTAssertEqual(fill.kept, ["D1V_PAI_API_KEY"], "fill leaves a value that is set")
        let replace = try await client.mergeEnv(LocalEnvMergeParams(cwd: project.path, variables: [
            LocalEnvMergeVariable(key: "D1V_PAI_API_KEY", value: "test-key-2"),
            LocalEnvMergeVariable(key: "D1V_PROJECT_ID", value: "p-it"),
        ], mode: .replace))
        XCTAssertEqual(replace.replaced, ["D1V_PAI_API_KEY"])
        XCTAssertEqual(replace.kept, ["D1V_PROJECT_ID"], "an equal value is kept")

        // A worktree outside a repository is refused.
        do {
            _ = try await client.createSession(LocalSessionsCreateParams(cwd: plain.path, worktree: true))
            XCTFail("a worktree outside a git repository should be refused")
        } catch LocalClientError.rpc(let error) {
            XCTAssertFalse(error.message.isEmpty)
        }

        // Create with options in a repository with one commit.
        let git = "/usr/bin/git"
        try run(git, ["init", "-q"], in: project)
        try "hello\n".write(to: project.appendingPathComponent("README.md"), atomically: true, encoding: .utf8)
        try run(git, ["add", "README.md"], in: project)
        try run(git, ["-c", "user.name=t", "-c", "user.email=t@example.com", "commit", "-q", "-m", "init"], in: project)
        let session = try await client.createSession(LocalSessionsCreateParams(
            cwd: project.path, preset: .acceptEdits, provider: "fake", model: "o4-mini", effort: .high, worktree: true))
        XCTAssertTrue(session.worktree)
        XCTAssertEqual(session.effort, .high)
        XCTAssertEqual(session.provider, "fake")
        XCTAssertEqual(session.preset, .acceptEdits)
        XCTAssertNotNil(session.branch)
        XCTAssertNotEqual(session.cwd, project.path, "the session works in its own worktree")
        XCTAssertNotNil(session.projectRoot)

        // A mid-session change, then back to the folder's PAI key with an empty provider.
        try await client.updateSession(LocalSessionsUpdateParams(sessionId: session.id, preset: .fullAccess, effort: .low))
        var updated = try await client.getSession(session.id).session
        XCTAssertEqual(updated.preset, .fullAccess)
        XCTAssertEqual(updated.effort, .low)
        try await client.updateSession(LocalSessionsUpdateParams(sessionId: session.id, provider: "", model: "kimi-k2.6"))
        updated = try await client.getSession(session.id).session
        XCTAssertNil(updated.provider)
        XCTAssertEqual(updated.model, "kimi-k2.6")

        // Archive with uncommitted changes in the worktree keeps it.
        try "draft\n".write(to: URL(fileURLWithPath: session.cwd).appendingPathComponent("NOTES.md"), atomically: true, encoding: .utf8)
        let archived = try await client.archiveSession(session.id)
        XCTAssertTrue(archived.worktreeKept)
        XCTAssertNotNil(archived.path)
        XCTAssertFalse((archived.reason ?? "").isEmpty)
        await client.stop()
    }
}

/// Notifications seen so far, with a wait for the first one that matches.
/// The composer's calls against a real `d1vd`: `files.search`, `commands.list` / `commands.expand`,
/// a message with an image attachment and a mention, and `sessions.side`. Skipped like
/// `LocalDaemonIntegrationTests` unless `D1VD_BIN` is set; each part is skipped when the daemon
/// answers `method_not_found` (it predates the composer contract).
final class LocalDaemonComposerTests: XCTestCase {
    private var processes: [Process] = []
    private var root: URL!

    override func tearDown() {
        processes.forEach { $0.terminate() }
        processes.forEach { $0.waitUntilExit() }
        if let root { try? FileManager.default.removeItem(at: root) }
    }

    /// A model that answers every request with the same short text.
    private static let echoModel = #"""
    import http.server, json
    class Handler(http.server.BaseHTTPRequestHandler):
        def do_POST(self):
            self.rfile.read(int(self.headers.get("content-length", 0)))
            chunks = [{"choices": [{"index": 0, "delta": {"role": "assistant", "content": "Because it is one file."}}]},
                      {"choices": [{"index": 0, "delta": {}, "finish_reason": "stop"}], "usage": {"prompt_tokens": 9, "completion_tokens": 3}}]
            body = "".join("data: " + json.dumps(c) + "\n\n" for c in chunks) + "data: [DONE]\n\n"
            self.send_response(200)
            self.send_header("content-type", "text/event-stream")
            self.send_header("connection", "close")
            self.end_headers()
            self.wfile.write(body.encode())
        def log_message(self, *args):
            pass
    server = http.server.HTTPServer(("127.0.0.1", 0), Handler)
    print(server.server_address[1], flush=True)
    server.serve_forever()
    """#

    private func spawn(_ path: String, _ arguments: [String], environment: [String: String] = [:]) throws -> Pipe {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        process.environment = ProcessInfo.processInfo.environment.merging(environment) { _, new in new }
        let output = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        try process.run()
        processes.append(process)
        return output
    }

    /// Runs `body`; a `method_not_found` answer means an older daemon and skips the rest.
    private func newer<T>(_ method: String, _ body: () async throws -> T) async throws -> T {
        do {
            return try await body()
        } catch where error.isMethodNotFound {
            throw XCTSkip("This d1vd does not answer \(method) yet.")
        }
    }

    func testComposerCallsAgainstARealDaemon() async throws {
        guard let daemon = ProcessInfo.processInfo.environment["D1VD_BIN"], FileManager.default.isExecutableFile(atPath: daemon) else {
            throw XCTSkip("Set D1VD_BIN to a built d1vd to run this test.")
        }
        root = URL(fileURLWithPath: "/tmp/d1v-it-\(UUID().uuidString.prefix(8))")
        let project = root.appendingPathComponent("project")
        let fm = FileManager.default
        try fm.createDirectory(at: project.appendingPathComponent("src/parse"), withIntermediateDirectories: true)
        try fm.createDirectory(at: project.appendingPathComponent(".claude/commands"), withIntermediateDirectories: true)
        try "fn main() {}\n".write(to: project.appendingPathComponent("src/parser.rs"), atomically: true, encoding: .utf8)
        try "mod x;\n".write(to: project.appendingPathComponent("src/parse/mod.rs"), atomically: true, encoding: .utf8)
        try "# Readme\n".write(to: project.appendingPathComponent("README.md"), atomically: true, encoding: .utf8)
        try "---\ndescription: Review the diff\nargument-hint: [path]\n---\nReview the changes in $ARGUMENTS.\n"
            .write(to: project.appendingPathComponent(".claude/commands/review.md"), atomically: true, encoding: .utf8)
        // A small PNG made with ImageIO, sent as an image attachment.
        let image = root.appendingPathComponent("shot.png")
        let context = CGContext(data: nil, width: 8, height: 8, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        context.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 8, height: 8))
        let destination = CGImageDestinationCreateWithURL(image as CFURL, "public.png" as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, context.makeImage()!, nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))

        let modelOutput = try spawn("/usr/bin/python3", ["-c", Self.echoModel])
        var portText = ""
        while !portText.contains("\n") {
            let chunk = modelOutput.fileHandleForReading.availableData
            guard !chunk.isEmpty else { break }
            portText += String(decoding: chunk, as: UTF8.self)
        }
        let port = try XCTUnwrap(Int(portText.trimmingCharacters(in: .whitespacesAndNewlines)))
        let providers: [String: Any] = [
            "default": "fake",
            "profiles": [["id": "fake", "name": "Fake", "base_url": "http://127.0.0.1:\(port)/v1", "api_key": "k", "models": ["fake-model"]]],
        ]
        try JSONSerialization.data(withJSONObject: providers).write(to: root.appendingPathComponent("providers.json"))
        _ = try spawn(daemon, [], environment: ["D1V_LOCAL_HOME": root.path, "D1V_LOCAL_MODEL": "fake-model"])
        let socket = root.appendingPathComponent("run/d1vd.sock").path
        for _ in 0..<100 where !UnixSocketTransport.isListening(path: socket) {
            try await Task.sleep(for: .milliseconds(50))
        }
        let client = LocalClient(connector: { try await UnixSocketTransport.connect(path: socket) }, clientVersion: "test")
        let events = Recorder()
        let pump = Task {
            for await note in client.notifications { await events.add(note) }
        }
        defer { pump.cancel() }
        await client.start()
        _ = try await events.first { note -> Bool? in
            if case .connection(.connected) = note { return true }
            return nil
        }

        // files.search: the top level (folders first), a fuzzy query, and a folder's entries.
        let top = try await newer(LocalMethod.filesSearch) { try await client.searchFiles(LocalFilesSearchParams(cwd: project.path, query: "")) }
        XCTAssertEqual(top.items.first?.isDirectory, true, "folders first")
        XCTAssertTrue(top.items.contains { $0.path == "src/" }, "\(top.items)")
        XCTAssertTrue(top.items.contains { $0.path == "README.md" })
        XCTAssertFalse(top.items.contains { $0.path.hasPrefix(".git/") })
        let found = try await client.searchFiles(LocalFilesSearchParams(cwd: project.path, query: "pars"))
        XCTAssertTrue(found.items.contains { $0.path == "src/parser.rs" }, "\(found.items)")
        let inside = try await client.searchFiles(LocalFilesSearchParams(cwd: project.path, query: "src/"))
        XCTAssertTrue(inside.items.contains { $0.path == "src/parse/" && $0.isDirectory }, "\(inside.items)")

        // commands.list and commands.expand.
        let commands = try await newer(LocalMethod.commandsList) { try await client.listCommands(cwd: project.path) }
        let review = try XCTUnwrap(commands.first { $0.name == "review" })
        XCTAssertEqual(review.description, "Review the diff")
        XCTAssertEqual(review.argumentHint, "[path]")
        XCTAssertEqual(review.source, .project)
        let expanded = try await client.expandCommand(LocalCommandsExpandParams(cwd: project.path, name: "review", arguments: "src/"))
        XCTAssertTrue(expanded.contains("Review the changes in src/."), expanded)

        // sessions.send with an image and a file mention; the message event carries both.
        let session = try await client.createSession(LocalSessionsCreateParams(cwd: project.path, title: "Composer"))
        try await client.subscribe(sessionId: session.id)
        try await client.send(LocalSessionsSendParams(sessionId: session.id, text: "look at @src/parser.rs",
                                                      attachments: [LocalAttachment(path: image.path, name: "shot.png", mime: "image/png", kind: .image)],
                                                      mentions: [.file(path: "src/parser.rs")]))
        let extras = try await events.first { note -> LocalMessageExtras? in
            if case .event(let event) = note, event.sessionId == session.id, case let .message(.user, _, extras) = event.body { return extras }
            return nil
        }
        let stored = try XCTUnwrap(extras.attachments.first)
        XCTAssertEqual(stored.kind, .image)
        XCTAssertEqual(stored.name, "shot.png")
        XCTAssertNotNil(stored.size)
        XCTAssertTrue(fm.fileExists(atPath: stored.path), "the daemon's copy of the image exists")
        guard case let .file(path, resolved, exists)? = extras.mentions.first else { return XCTFail("expected a file mention") }
        XCTAssertEqual(path, "src/parser.rs")
        XCTAssertEqual(resolved.map { URL(fileURLWithPath: $0).resolvingSymlinksInPath().path },
                       project.appendingPathComponent("src/parser.rs").resolvingSymlinksInPath().path)
        XCTAssertEqual(exists, true)

        // sessions.side: a read-only side session, listed with side_of, answered by the model.
        let side = try await newer(LocalMethod.sessionsSide) {
            try await client.sideSession(LocalSessionsSideParams(sessionId: session.id, text: "why sqlite?"))
        }
        XCTAssertEqual(side.sideOf, session.id)
        XCTAssertEqual(side.preset, .readOnly)
        XCTAssertNotNil(side.seededThrough, "the parent's history is copied in")
        try await client.subscribe(sessionId: side.id)
        let note = try await events.first { note -> UInt64? in
            if case .event(let event) = note, event.sessionId == side.id, case .message(.system, _, _) = event.body { return event.seq }
            return nil
        }
        XCTAssertEqual(note, side.originNoteSeq, "the note for the model follows the copied history")

        // sessions.fork: same folder, linked back, history seeded.
        let fork = try await newer(LocalMethod.sessionsFork) { try await client.forkSession(LocalSessionsForkParams(sessionId: session.id)) }
        XCTAssertEqual(fork.forkedFrom, session.id)
        XCTAssertEqual(fork.cwd, session.cwd)
        XCTAssertNil(fork.sideOf)
        // A linked subtask records who it reports to.
        let subtask = try await client.createSession(LocalSessionsCreateParams(cwd: project.path, reportTo: session.id))
        XCTAssertEqual(subtask.reportTo, session.id)
        XCTAssertEqual(subtask.originNoteSeq, 1)
        let listed = try await client.listSessions()
        XCTAssertEqual(listed.first { $0.id == side.id }?.sideOf, session.id)
        let relisted = try await client.listSessions()
        XCTAssertFalse(LocalSessionDirectory(relisted).sorted.contains { $0.id == side.id }, "the app does not list side sessions")
        await client.stop()
    }
}

/// The computer_* tools end to end: the app registers them on its own connection, a scripted
/// model calls them through the real daemon, and access is per app and approved by the user.
extension LocalDaemonIntegrationTests {
    private static let computerModel = #"""
    import http.server, json
    def call(name, args, n):
        return [{"choices": [{"index": 0, "delta": {"role": "assistant", "tool_calls": [{"index": 0, "id": "call_%d" % n, "type": "function",
                  "function": {"name": name, "arguments": json.dumps(args)}}]}}]},
                {"choices": [{"index": 0, "delta": {}, "finish_reason": "tool_calls"}], "usage": {"prompt_tokens": 9, "completion_tokens": 3}}]
    replies = [
        call("computer_list_apps", {}, 1),
        call("computer_snapshot", {"app": "Finder"}, 2),
        call("computer_request_access", {"apps": ["Finder", "Terminal"], "reason": "look at a folder"}, 3),
        call("computer_act", {"app": "Finder", "action": "wait", "ms": 10}, 4),
    ]
    seen = []
    class Handler(http.server.BaseHTTPRequestHandler):
        def do_POST(self):
            body = json.loads(self.rfile.read(int(self.headers.get("content-length", 0))) or b"{}")
            seen.append(sorted(t["function"]["name"] for t in body.get("tools", []) if t["function"]["name"].startswith("computer_")))
            if replies:
                chunks = replies.pop(0)
            else:
                chunks = [{"choices": [{"index": 0, "delta": {"content": "tools:" + ",".join(seen[0])}, "finish_reason": "stop"}]}]
            out = "".join("data: " + json.dumps(c) + "\n\n" for c in chunks) + "data: [DONE]\n\n"
            self.send_response(200)
            self.send_header("content-type", "text/event-stream")
            self.send_header("connection", "close")
            self.end_headers()
            self.wfile.write(out.encode())
        def log_message(self, *args):
            pass
    server = http.server.HTTPServer(("127.0.0.1", 0), Handler)
    print(server.server_address[1], flush=True)
    server.serve_forever()
    """#

    func testComputerUseToolsGoThroughTheAppAndNeedAccessPerApp() async throws {
        guard let daemon = ProcessInfo.processInfo.environment["D1VD_BIN"], FileManager.default.isExecutableFile(atPath: daemon) else {
            throw XCTSkip("Set D1VD_BIN to a built d1vd to run this test.")
        }
        root = URL(fileURLWithPath: "/tmp/d1v-cu-\(UUID().uuidString.prefix(8))")
        let project = root.appendingPathComponent("project")
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        let (_, modelOutput) = try spawn("/usr/bin/python3", ["-c", Self.computerModel])
        var portText = ""
        while !portText.contains("\n") {
            let chunk = modelOutput.fileHandleForReading.availableData
            guard !chunk.isEmpty else { break }
            portText += String(decoding: chunk, as: UTF8.self)
        }
        let port = try XCTUnwrap(Int(portText.trimmingCharacters(in: .whitespacesAndNewlines)))
        let providers: [String: Any] = [
            "default": "fake",
            "profiles": [["id": "fake", "name": "Fake", "base_url": "http://127.0.0.1:\(port)/v1", "api_key": "k", "models": ["fake-model"]]],
        ]
        try JSONSerialization.data(withJSONObject: providers).write(to: root.appendingPathComponent("providers.json"))
        _ = try spawn(daemon, [], environment: ["D1V_LOCAL_HOME": root.path, "D1V_LOCAL_MODEL": "fake-model"])
        let socket = root.appendingPathComponent("run/d1vd.sock").path
        for _ in 0..<100 where !UnixSocketTransport.isListening(path: socket) {
            try await Task.sleep(for: .milliseconds(50))
        }

        // The app's computer connection, as ComputerUseProvider sets it up.
        let computer = LocalClient(connector: { try await UnixSocketTransport.connect(path: socket) }, clientName: "app-computer")
        await computer.setProviderHandler { call in await ComputerUseProvider.answer(call) }
        try? await computer.registerProvider(ComputerUseRules.registration)
        let drain = Task { for await _ in computer.notifications {} }
        defer { drain.cancel() }
        await computer.start()

        let client = LocalClient(connector: { try await UnixSocketTransport.connect(path: socket) }, clientVersion: "test")
        let events = Recorder()
        let pump = Task { for await note in client.notifications { await events.add(note) } }
        defer { pump.cancel() }
        await client.start()
        _ = try await events.first { note -> Bool? in
            if case .connection(.connected) = note { return true }
            return nil
        }
        // Let the computer connection register before the first model request.
        try await Task.sleep(for: .milliseconds(300))

        let session = try await client.createSession(LocalSessionsCreateParams(cwd: project.path, title: "Computer"))
        try await client.subscribe(sessionId: session.id)
        try await client.send(LocalSessionsSendParams(sessionId: session.id, text: "look at Finder"))

        func result() async throws -> (LocalToolStatus, String) {
            try await events.first { note -> (LocalToolStatus, String)? in
                if case .event(let event) = note, case .toolResult(_, _, let status, let output, _) = event.body { return (status, output) }
                return nil
            }
        }
        func approve(_ tool: String) async throws {
            let approval = try await events.first { note -> LocalApproval? in
                if case .event(let event) = note, case .approvalRequested(_, let approval) = event.body { return approval }
                return nil
            }
            XCTAssertEqual(approval.tool, tool)
            try await client.respond(LocalApprovalsRespondParams(sessionId: session.id, approvalId: approval.id, decision: .allowOnce))
        }

        // 1. Listing needs no approval and comes from the app.
        let (listStatus, list) = try await result()
        XCTAssertEqual(listStatus, .ok, list)
        XCTAssertTrue(list.contains("Apps running on this Mac") || list.contains("Accessibility"), list)
        // 2. Reading an app the session was not granted is refused.
        let (snapshotStatus, snapshot) = try await result()
        XCTAssertNotEqual(snapshotStatus, .ok)
        XCTAssertTrue(snapshot.contains("computer_request_access"), snapshot)
        // 3. Asking for access is approved by the user; terminals are never granted.
        try await approve(ComputerUseRules.requestAccess)
        let (accessStatus, access) = try await result()
        XCTAssertEqual(accessStatus, .ok, access)
        XCTAssertTrue(access.contains("Finder: granted for this session"), access)
        XCTAssertTrue(access.contains("Terminal: not available"), access)
        // 4. Acting asks too, then runs (or says which permission D1V still needs).
        try await approve(ComputerUseRules.act)
        let (actStatus, act) = try await result()
        if ComputerUseDriver.hasAccessibility {
            XCTAssertEqual(actStatus, .ok, act)
            XCTAssertTrue(act.contains("Waited 10 ms"), act)
        } else {
            XCTAssertTrue(act.contains("Accessibility permission"), act)
        }
        // The model was offered all five tools.
        let text = try await events.first { note -> String? in
            if case .event(let event) = note, case .assistantText(_, let text) = event.body, text.hasPrefix("tools:") { return text }
            return nil
        }
        XCTAssertEqual(text, "tools:" + ComputerUseRules.toolNames.sorted().joined(separator: ","))
        await computer.stop()
        await client.stop()
    }
}

private actor Recorder {
    private var notes: [LocalNotification] = []
    private var cursor = 0

    func add(_ note: LocalNotification) { notes.append(note) }

    private func next<T>(_ match: (LocalNotification) -> T?) -> T? {
        while cursor < notes.count {
            defer { cursor += 1 }
            if let found = match(notes[cursor]) { return found }
        }
        return nil
    }

    func first<T: Sendable>(timeout: Duration = .seconds(20), _ match: @Sendable (LocalNotification) -> T?) async throws -> T {
        let deadline = ContinuousClock.now + timeout
        while ContinuousClock.now < deadline {
            if let found = next(match) { return found }
            try await Task.sleep(for: .milliseconds(20))
        }
        throw LocalClientError.timedOut(method: "notification")
    }
}
#endif
