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
