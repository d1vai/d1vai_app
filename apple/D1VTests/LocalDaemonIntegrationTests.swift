#if os(macOS)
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
            if case .event(let event) = note, event.sessionId == helperId, case let .message(source, text) = event.body,
               case .session = source {
                return (source, text)
            }
            return nil
        }
        XCTAssertEqual(received.0, .session(sessionId: leadId, title: "Lead"))
        XCTAssertFalse(received.0.canAuthorize)
        XCTAssertEqual(received.1, "What is 2+2?")

        let notice = try await events.first { note -> LocalSessionIdleNotice? in
            if case .event(let event) = note, event.sessionId == leadId, case let .message(.system, text) = event.body {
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
