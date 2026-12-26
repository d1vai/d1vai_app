#if os(macOS)
import Darwin
import XCTest
@testable import D1V

/// Collects the transports a client opened, so tests can drive and inspect each connection.
private final class Connections: @unchecked Sendable {
    private let lock = NSLock()
    private var opened: [ScriptedLocalTransport] = []
    let responder: ScriptedLocalTransport.Responder

    init(responder: @escaping ScriptedLocalTransport.Responder) {
        self.responder = responder
    }

    func open() -> ScriptedLocalTransport {
        let transport = ScriptedLocalTransport(responder: responder)
        lock.lock(); opened.append(transport); lock.unlock()
        return transport
    }

    var all: [ScriptedLocalTransport] {
        lock.lock(); defer { lock.unlock() }
        return opened
    }

    var last: ScriptedLocalTransport? { all.last }
}

/// Collects notifications from a client.
private final class Inbox: @unchecked Sendable {
    private let lock = NSLock()
    private var received: [LocalNotification] = []
    private var task: Task<Void, Never>?

    init(_ client: LocalClient) {
        task = Task { [weak self] in
            for await notification in client.notifications {
                self?.append(notification)
            }
        }
    }

    private func append(_ notification: LocalNotification) {
        lock.lock(); received.append(notification); lock.unlock()
    }

    var all: [LocalNotification] {
        lock.lock(); defer { lock.unlock() }
        return received
    }

    var withoutConnection: [LocalNotification] {
        all.filter { if case .connection = $0 { return false }; return true }
    }

    deinit { task?.cancel() }
}

private func requestOf(_ line: String) -> (id: UInt64, method: String, params: [String: Any])? {
    guard case let .request(id, method)? = try? LocalFrame.classify(Data(line.utf8)),
          let object = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any] else { return nil }
    return (id, method, object["params"] as? [String: Any] ?? [:])
}

/// Answers `hello` with `protocolVersion` and other methods from `results` (raw JSON); methods
/// not listed get no answer.
private func daemon(protocolVersion: Int = 1, results: [String: String] = [:]) -> ScriptedLocalTransport.Responder {
    { line, _ in
        guard let request = requestOf(line) else { return [] }
        if request.method == LocalMethod.hello {
            return [#"{"jsonrpc":"2.0","id":\#(request.id),"result":{"protocol":\#(protocolVersion),"daemon_version":"0.9.0","pid":77}}"#]
        }
        if let result = results[request.method] {
            return [#"{"jsonrpc":"2.0","id":\#(request.id),"result":\#(result)}"#]
        }
        return []
    }
}

/// Polls `condition` until it holds or `timeout` passes.
func eventually(timeout: TimeInterval = 3, file: StaticString = #filePath, line: UInt = #line,
                _ message: String = "condition not met", _ condition: () async -> Bool) async {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
        if await condition() { return }
        try? await Task.sleep(for: .milliseconds(10))
    }
    XCTFail(message, file: file, line: line)
}

final class LocalClientTests: XCTestCase {
    private let sessionJSON = #"{"id":"s1","title":"T","cwd":"/x","state":"idle","preset":"ask","engine":"native","model":"m","color":4,"last_seq":0,"created_at":1,"updated_at":2}"#

    private func makeClient(_ connections: Connections, timeout: Duration = .seconds(2)) -> LocalClient {
        LocalClient(connector: { connections.open() }, clientVersion: "2.0.0", requestTimeout: timeout,
                    backoff: LocalBackoff(base: .milliseconds(10), maximum: .milliseconds(40)))
    }

    private func connected(_ client: LocalClient) async {
        await eventually("client did not connect") { await client.state.isConnected }
    }

    func testHelloHandshake() async throws {
        let connections = Connections(responder: daemon())
        let client = makeClient(connections)
        let inbox = Inbox(client)
        await client.start()
        await connected(client)
        let hello = try XCTUnwrap(connections.last?.sentLines.first.flatMap(requestOf))
        XCTAssertEqual(hello.method, "hello")
        XCTAssertEqual(hello.params["protocol"] as? Int, 1)
        XCTAssertEqual(hello.params["client"] as? String, "app")
        XCTAssertEqual(hello.params["client_version"] as? String, "2.0.0")
        let daemonInfo = await client.daemon
        XCTAssertEqual(daemonInfo?.daemonVersion, "0.9.0")
        await eventually { inbox.all.contains(.connection(.connected(daemonVersion: "0.9.0"))) }
        await client.stop()
    }

    func testProtocolMismatchStopsReconnecting() async throws {
        let connections = Connections(responder: daemon(protocolVersion: 2))
        let client = makeClient(connections)
        await client.start()
        await eventually("not marked incompatible") { await client.state == .incompatible(daemonProtocol: 2) }
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertEqual(connections.all.count, 1)
        XCTAssertTrue(connections.last?.closed ?? false)
    }

    func testResponsesAreMatchedById() async throws {
        let connections = Connections(responder: daemon())
        let client = makeClient(connections)
        await client.start()
        await connected(client)
        async let sessions = client.listSessions()
        async let tasks = client.listTasks()
        await eventually { connections.last?.sentLines.count == 3 }
        let transport = try XCTUnwrap(connections.last)
        let requests = transport.sentLines.dropFirst().compactMap(requestOf)
        let sessionsId = try XCTUnwrap(requests.first { $0.method == "sessions.list" }?.id)
        let tasksId = try XCTUnwrap(requests.first { $0.method == "tasks.list" }?.id)
        XCTAssertNotEqual(sessionsId, tasksId)
        // Answered in the opposite order.
        transport.push(#"{"jsonrpc":"2.0","id":\#(tasksId),"result":{"tasks":[]}}"#)
        transport.push(#"{"jsonrpc":"2.0","id":\#(sessionsId),"result":{"sessions":[\#(sessionJSON)]}}"#)
        let (s, t) = try await (sessions, tasks)
        XCTAssertEqual(s.map(\.id), ["s1"])
        XCTAssertEqual(t, [])
        XCTAssertEqual(requests.first { $0.method == "tasks.list" }?.params["include_finished"] as? Bool, true)
        await client.stop()
    }

    func testCallsTimeOut() async {
        let connections = Connections(responder: daemon())
        let client = makeClient(connections, timeout: .milliseconds(80))
        await client.start()
        await connected(client)
        do {
            _ = try await client.listSessions()
            XCTFail("expected a timeout")
        } catch {
            XCTAssertEqual(error as? LocalClientError, .timedOut(method: "sessions.list"))
        }
        await client.stop()
    }

    func testErrorsAndNotConnected() async {
        let connections = Connections(responder: { line, _ in
            guard let request = requestOf(line) else { return [] }
            if request.method == "hello" { return daemon()(line, ScriptedLocalTransport()) }
            return [#"{"jsonrpc":"2.0","id":\#(request.id),"error":{"code":"conflict","message":"task already finished"}}"#]
        })
        let client = makeClient(connections)
        do {
            try await client.stopTask("k1")
            XCTFail("expected notConnected")
        } catch {
            XCTAssertEqual(error as? LocalClientError, .notConnected)
        }
        await client.start()
        await connected(client)
        do {
            try await client.stopTask("k1")
            XCTFail("expected an RPC error")
        } catch {
            XCTAssertEqual(error as? LocalClientError, .rpc(LocalRPCError(code: .conflict, message: "task already finished")))
            XCTAssertEqual(LocalAgentStore.message(for: error), "task already finished")
        }
        await client.stop()
    }

    func testPendingCallsFailOnDisconnect() async throws {
        let connections = Connections(responder: daemon())
        let client = makeClient(connections)
        await client.start()
        await connected(client)
        async let pending: [LocalSessionInfo] = client.listSessions()
        await eventually { connections.last?.sentLines.count == 2 }
        connections.last?.disconnect()
        do {
            _ = try await pending
            XCTFail("expected a disconnect")
        } catch {
            XCTAssertEqual(error as? LocalClientError, .disconnected)
        }
        await client.stop()
    }

    func testNotificationsAreDecoded() async throws {
        let connections = Connections(responder: daemon())
        let client = makeClient(connections)
        let inbox = Inbox(client)
        await client.start()
        await connected(client)
        let transport = try XCTUnwrap(connections.last)
        transport.push(#"{"jsonrpc":"2.0","method":"event","params":{"session_id":"s1","seq":1,"at":5,"agent_path":["main"],"type":"turn_started","turn_id":"t1"}}"#)
        transport.push(#"{"jsonrpc":"2.0","method":"stream.delta","params":{"session_id":"s1","turn_id":"t1","agent_path":["main"],"channel":"text","text":"He"}}"#)
        transport.push(#"{"jsonrpc":"2.0","method":"session.changed","params":\#(sessionJSON)}"#)
        transport.push(#"{"jsonrpc":"2.0","method":"task.changed","params":{"id":"k1","kind":"shell","title":"x","origin":{"session_id":"s1","agent_path":["main"]},"state":"running","ports":[],"cpu":0,"rss":0,"wake":{"kind":"origin"},"lifetime":"turn","created_at":1}}"#)
        transport.push(#"{"jsonrpc":"2.0","method":"remote.status","params":{}}"#)
        // Malformed known notifications and garbage lines are dropped, not fatal.
        transport.push(#"{"jsonrpc":"2.0","method":"event","params":{"seq":"nope"}}"#)
        transport.push("not json at all")
        await eventually { inbox.withoutConnection.count == 5 }
        let received = inbox.withoutConnection
        XCTAssertEqual(received[0], .event(LocalEvent(sessionId: "s1", seq: 1, at: 5, body: .turnStarted(turnId: "t1"))))
        XCTAssertEqual(received[1], .streamDelta(LocalStreamDelta(sessionId: "s1", turnId: "t1", text: "He")))
        guard case .sessionChanged(let session) = received[2], case .taskChanged(let task) = received[3] else { return XCTFail("wrong order") }
        XCTAssertEqual(session.color, 4)
        XCTAssertEqual(task.id, "k1")
        XCTAssertEqual(received[4], .unknown(method: "remote.status"))
        let state = await client.state
        XCTAssertTrue(state.isConnected)
        await client.stop()
    }

    func testProviderCallsAreAnswered() async throws {
        let connections = Connections(responder: daemon())
        let client = makeClient(connections)
        await client.start()
        await connected(client)
        let transport = try XCTUnwrap(connections.last)

        func reply(to id: UInt64) async -> [String: Any]? {
            var found: [String: Any]?
            await eventually("no reply to \(id)") {
                found = transport.sentLines.compactMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] }
                    .first { ($0["id"] as? Int) == Int(id) && $0["method"] == nil }
                return found != nil
            }
            return found
        }

        // No handler yet: unavailable.
        transport.push(#"{"jsonrpc":"2.0","id":900,"method":"provider.call","params":{"session_id":"s1","tool":"tap","arguments":{"x":1}}}"#)
        let unavailable = await reply(to: 900)
        XCTAssertEqual((unavailable?["error"] as? [String: Any])?["code"] as? String, "unavailable")

        await client.setProviderHandler { call in
            LocalProviderResult(ok: true, output: "tapped \(call.arguments["x"]?.intValue ?? -1) in \(call.sessionId)")
        }
        transport.push(#"{"jsonrpc":"2.0","id":901,"method":"provider.call","params":{"session_id":"s1","tool":"tap","arguments":{"x":7}}}"#)
        let answered = await reply(to: 901)
        XCTAssertEqual((answered?["result"] as? [String: Any])?["output"] as? String, "tapped 7 in s1")
        XCTAssertNil(answered?["error"])

        transport.push(#"{"jsonrpc":"2.0","id":902,"method":"settings.ask","params":{}}"#)
        let unknown = await reply(to: 902)
        XCTAssertEqual((unknown?["error"] as? [String: Any])?["code"] as? String, "method_not_found")
        await client.stop()
    }

    func testReconnectResubscribesAfterLastSeenEvent() async throws {
        let connections = Connections(responder: daemon(results: ["events.subscribe": "null", "providers.register": "null"]))
        let client = makeClient(connections)
        let inbox = Inbox(client)
        await client.start()
        await connected(client)
        try await client.subscribe()
        try await client.subscribe(sessionId: "s1", afterSeq: 2)
        try await client.registerProvider(LocalProvidersRegisterParams(provider: "simulator", tools: []))
        let first = try XCTUnwrap(connections.last)
        for seq in 3...5 {
            first.push(#"{"jsonrpc":"2.0","method":"event","params":{"session_id":"s1","seq":\#(seq),"at":1,"agent_path":["main"],"type":"error","message":"x"}}"#)
        }
        // Events of sessions without their own subscription do not move any cursor.
        first.push(#"{"jsonrpc":"2.0","method":"event","params":{"session_id":"s2","seq":9,"at":1,"agent_path":["main"],"type":"error","message":"x"}}"#)
        await eventually { inbox.withoutConnection.count == 4 }
        let cursors = await client.activeSubscriptions
        XCTAssertEqual(cursors, ["": 0, "s1": 5])

        first.disconnect()
        await eventually("did not reconnect") {
            let isConnected = await client.state.isConnected
            return connections.all.count == 2 && isConnected
        }
        XCTAssertTrue(inbox.all.contains { if case .connection(.reconnecting) = $0 { return true }; return false })
        let second = try XCTUnwrap(connections.last)
        let requests = second.sentLines.compactMap(requestOf)
        XCTAssertEqual(requests.first?.method, "hello")
        let subscribes = requests.filter { $0.method == "events.subscribe" }
        XCTAssertEqual(subscribes.count, 2)
        XCTAssertTrue(subscribes.contains { $0.params["session_id"] == nil && $0.params["after_seq"] as? Int == 0 })
        XCTAssertTrue(subscribes.contains { $0.params["session_id"] as? String == "s1" && $0.params["after_seq"] as? Int == 5 })
        XCTAssertEqual(requests.filter { $0.method == "providers.register" }.count, 1)
        await client.stop()
    }

    func testCreateSessionAcceptsEveryResultShape() async throws {
        for result in [sessionJSON, #"{"session":\#(sessionJSON),"live_text":""}"#, #"{"session_id":"s1"}"#] {
            let connections = Connections(responder: daemon(results: ["sessions.create": result, "sessions.get": #"{"session":\#(sessionJSON)}"#]))
            let client = makeClient(connections)
            await client.start()
            await connected(client)
            let session = try await client.createSession(LocalSessionsCreateParams(cwd: "/x"))
            XCTAssertEqual(session.id, "s1", result)
            await client.stop()
        }
    }

    func testTaskGetAcceptsBareOrWrapped() async throws {
        let task = #"{"id":"k1","kind":"shell","title":"x","origin":{"session_id":"s1","agent_path":["main"]},"state":"running","ports":[],"cpu":0,"rss":0,"wake":{"kind":"origin"},"lifetime":"turn","created_at":1}"#
        for result in [task, #"{"task":\#(task)}"#] {
            let connections = Connections(responder: daemon(results: ["tasks.get": result]))
            let client = makeClient(connections)
            await client.start()
            await connected(client)
            let fetched = try await client.getTask("k1")
            XCTAssertEqual(fetched.id, "k1")
            await client.stop()
        }
    }

    func testBackoff() {
        let backoff = LocalBackoff(base: .milliseconds(250), maximum: .seconds(8))
        XCTAssertEqual(backoff.delay(forAttempt: 1), .milliseconds(250))
        XCTAssertEqual(backoff.delay(forAttempt: 2), .milliseconds(500))
        XCTAssertEqual(backoff.delay(forAttempt: 4), .seconds(2))
        XCTAssertEqual(backoff.delay(forAttempt: 6), .seconds(8))
        XCTAssertEqual(backoff.delay(forAttempt: 60), .seconds(8))
        XCTAssertEqual(backoff.delay(forAttempt: 0), .milliseconds(250))
    }
}

// MARK: - Transport

final class LocalTransportTests: XCTestCase {
    func testFramerHandlesPartialAndMultipleFrames() throws {
        var framer = LineFramer()
        XCTAssertEqual(try framer.append(Data(#"{"a":1}"#.utf8)), [])
        XCTAssertEqual(framer.pendingByteCount, 7)
        XCTAssertEqual(try framer.append(Data("\n{\"b\":2}\n{\"c\"".utf8)), [#"{"a":1}"#, #"{"b":2}"#])
        XCTAssertEqual(try framer.append(Data(":3}\r\n\n\n".utf8)), [#"{"c":3}"#])
        XCTAssertEqual(framer.pendingByteCount, 0)
    }

    func testFramerKeepsMultibyteCharactersSplitAcrossReads() throws {
        var framer = LineFramer()
        let bytes = Array("{\"t\":\"燕子\"}\n".utf8)
        XCTAssertEqual(try framer.append(Data(bytes[0..<8])), [])
        XCTAssertEqual(try framer.append(Data(bytes[8...])), ["{\"t\":\"燕子\"}"])
    }

    func testFramerRejectsRunawayFrames() {
        var framer = LineFramer(maxLineBytes: 16)
        XCTAssertThrowsError(try framer.append(Data(repeating: 0x41, count: 17))) {
            XCTAssertEqual($0 as? LocalTransportError, .frameTooLarge)
        }
        XCTAssertEqual(framer.pendingByteCount, 0)
    }

    func testScriptedTransport() async throws {
        let transport = ScriptedLocalTransport { line, _ in ["echo:" + line] }
        try await transport.send("ping")
        transport.push("hello")
        transport.disconnect()
        var lines: [String] = []
        for try await line in transport.lines() { lines.append(line) }
        XCTAssertEqual(lines, ["echo:ping", "hello"])
        XCTAssertEqual(transport.sentLines, ["ping"])
        do {
            try await transport.send("late")
            XCTFail("expected closed")
        } catch {
            XCTAssertEqual(error as? LocalTransportError, .closed)
        }
    }

    func testDaemonPaths() {
        XCTAssertEqual(LocalDaemonPaths.socket(environment: [:], home: "/Users/a").path,
                       "/Users/a/Library/Application Support/ai.d1v/local/run/d1vd.sock")
        XCTAssertEqual(LocalDaemonPaths.socket(environment: ["D1V_LOCAL_HOME": "/tmp/d1v"], home: "/Users/a").path, "/tmp/d1v/run/d1vd.sock")
        XCTAssertEqual(LocalDaemonPaths.root(environment: ["D1V_LOCAL_HOME": ""], home: "/Users/a").path,
                       "/Users/a/Library/Application Support/ai.d1v/local")
    }

    func testDaemonCommandPrefersTheBundledHelper() throws {
        let bundle = try XCTUnwrap(Bundle(path: NSTemporaryDirectory()))
        let home = NSTemporaryDirectory() + "no-home-\(UUID().uuidString)"
        let fakeFiles = FakeExecutables(executables: [])
        XCTAssertNil(LocalDaemonLauncher.command(bundle: bundle, fileManager: fakeFiles, environment: [:], home: home, cli: { nil }))
        let cli = URL(fileURLWithPath: "/somewhere/bin/d1v")
        XCTAssertEqual(LocalDaemonLauncher.command(bundle: bundle, fileManager: fakeFiles, environment: [:], home: home, cli: { cli }),
                       LocalDaemonLauncher.Command(executable: cli, arguments: ["daemon", "run"]))
    }

    func testDaemonCommandFindsAStandaloneDaemon() throws {
        let bundle = try XCTUnwrap(Bundle(path: NSTemporaryDirectory()))
        let cli = URL(fileURLWithPath: "/somewhere/bin/d1v")
        // A d1vd beside the CLI wins over `d1v daemon run` and over the usual install places.
        var files = FakeExecutables(executables: ["/somewhere/bin/d1vd", "/h/.local/bin/d1vd"])
        XCTAssertEqual(LocalDaemonLauncher.command(bundle: bundle, fileManager: files, environment: [:], home: "/h", cli: { cli }),
                       LocalDaemonLauncher.Command(executable: URL(fileURLWithPath: "/somewhere/bin/d1vd"), arguments: []))
        // Without a CLI, the usual install places are still searched.
        XCTAssertEqual(LocalDaemonLauncher.command(bundle: bundle, fileManager: files, environment: [:], home: "/h", cli: { nil }),
                       LocalDaemonLauncher.Command(executable: URL(fileURLWithPath: "/h/.local/bin/d1vd"), arguments: []))
        // $D1V_DAEMON_BIN comes before all of them.
        files = FakeExecutables(executables: ["/custom/d1vd", "/somewhere/bin/d1vd"])
        XCTAssertEqual(LocalDaemonLauncher.command(bundle: bundle, fileManager: files, environment: ["D1V_DAEMON_BIN": "/custom/d1vd"],
                                                   home: "/h", cli: { cli }),
                       LocalDaemonLauncher.Command(executable: URL(fileURLWithPath: "/custom/d1vd"), arguments: []))
    }

    /// A process that exits before its socket answers is reported at once, not after the timeout.
    func testLaunchGivesUpAsSoonAsTheProcessExits() async throws {
        var pid: pid_t = 0
        let argv: [UnsafeMutablePointer<CChar>?] = [strdup("/bin/sh"), strdup("-c"), strdup("exit 2"), nil]
        defer { argv.forEach { free($0) } }
        XCTAssertEqual(posix_spawn(&pid, "/bin/sh", nil, nil, argv, environ), 0)
        let socket = NSTemporaryDirectory() + "d1v-none-\(UUID().uuidString.prefix(8)).sock"
        let start = ContinuousClock.now
        do {
            try await LocalDaemonLauncher.waitForSocket(path: socket, timeout: .seconds(10), process: pid, executable: "/x/d1v")
            XCTFail("expected exitedEarly")
        } catch let error as LocalDaemonLauncher.LaunchError {
            guard case .exitedEarly(let executable, let status) = error else { return XCTFail("got \(error)") }
            XCTAssertEqual(executable, "/x/d1v")
            XCTAssertNotEqual(status, 0)
        }
        XCTAssertLessThan(ContinuousClock.now - start, .seconds(2))
    }

    func testLaunchProblemsAreExplained() {
        let old = LocalAgentStyle.launchProblemDescription(.exitedEarly(executable: "/Users/a/.local/bin/d1v", status: 512))
        XCTAssertTrue(old.contains("/Users/a/.local/bin/d1v"), old)
        XCTAssertTrue(old.contains("too old"), old)
        XCTAssertFalse(LocalAgentStyle.launchProblemDescription(.notInstalled).isEmpty)
        XCTAssertTrue(LocalAgentStyle.launchProblemDescription(.exitedEarly(executable: "/a/d1vd", status: 256)).contains("/a/d1vd"))
    }

    /// "Starting the local agent…" must not stay up when it is not starting.
    func testAStartThatFailsIsNotShownAsStarting() {
        XCTAssertNil(LocalAgentStyle.startFailure(nil, connection: .connecting))
        XCTAssertNil(LocalAgentStyle.startFailure(nil, connection: .reconnecting(attempt: 1)))
        XCTAssertNotNil(LocalAgentStyle.startFailure(nil, connection: .reconnecting(attempt: 4)))
        XCTAssertNotNil(LocalAgentStyle.startFailure(nil, connection: .incompatible(daemonProtocol: 2)))
        XCTAssertNotNil(LocalAgentStyle.startFailure(.notInstalled, connection: .reconnecting(attempt: 1)))
    }

    /// A store that first only attached starts the daemon once a caller asks for it.
    @MainActor
    func testConnectStartsTheDaemonAfterOnlyAttaching() async throws {
        let store = LocalAgentStore.live(socketPath: NSTemporaryDirectory() + "none-\(UUID().uuidString.prefix(6)).sock")
        defer { store.disconnect() }
        try XCTSkipIf(LocalDaemonLauncher.command() != nil, "would start this Mac's own daemon")
        store.connect(launchDaemon: false)
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertNil(store.launchProblem)
        store.connect(launchDaemon: true)
        for _ in 0..<50 where store.launchProblem == nil { try await Task.sleep(for: .milliseconds(100)) }
        XCTAssertEqual(store.launchProblem, .notInstalled)
    }

    func testUnixSocketPathTooLong() async {
        let path = "/tmp/" + String(repeating: "x", count: 120)
        do {
            _ = try await UnixSocketTransport.connect(path: path)
            XCTFail("expected pathTooLong")
        } catch {
            XCTAssertEqual(error as? LocalTransportError, .pathTooLong(path))
        }
        XCTAssertFalse(UnixSocketTransport.isListening(path: NSTemporaryDirectory() + "missing-\(UUID().uuidString.prefix(6)).sock"))
    }

    /// The live transport against a real Unix socket server that echoes lines in odd chunks.
    func testUnixSocketTransportRoundTrip() async throws {
        let path = NSTemporaryDirectory() + "d1vt-\(UUID().uuidString.prefix(6)).sock"
        try XCTSkipIf(path.utf8.count >= 104, "temporary directory path too long for a Unix socket")
        unlink(path)
        let server = socket(AF_UNIX, SOCK_STREAM, 0)
        XCTAssertGreaterThanOrEqual(server, 0)
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &address.sun_path) { raw in
            let bytes = Array(path.utf8)
            raw.copyBytes(from: bytes)
            raw[bytes.count] = 0
        }
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.bind(server, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        try XCTSkipIf(bound != 0, "cannot bind a Unix socket here (errno \(errno))")
        // Room for the probe below, which may not be accepted yet when the transport connects.
        XCTAssertEqual(listen(server, 4), 0)
        defer { close(server); unlink(path) }
        XCTAssertTrue(UnixSocketTransport.isListening(path: path))

        // The probe above used the first accept; serve the second connection.
        DispatchQueue.global().async {
            close(accept(server, nil, nil))
            let client = accept(server, nil, nil)
            var buffer = [UInt8](repeating: 0, count: 4096)
            var received: [UInt8] = []
            while !received.contains(0x0A) {
                let count = read(client, &buffer, buffer.count)
                if count <= 0 { break }
                received += buffer[0..<count]
            }
            // Reply in three writes: one frame split in two, then two frames at once.
            let reply = Array(#"{"jsonrpc":"2.0","id":1,"result":{"echo":true}}"#.utf8)
            _ = write(client, reply, 10)
            usleep(20_000)
            _ = write(client, Array(reply[10...]) + [0x0A], reply.count - 10 + 1)
            usleep(20_000)
            let tail = Array("{\"a\":1}\n{\"b\":2}\n".utf8) + received
            _ = write(client, tail, tail.count)
            close(client)
        }

        let transport = try await UnixSocketTransport.connect(path: path)
        try await transport.send(#"{"jsonrpc":"2.0","id":1,"method":"hello"}"#)
        var lines: [String] = []
        for try await line in transport.lines() { lines.append(line) }
        XCTAssertEqual(lines, [#"{"jsonrpc":"2.0","id":1,"result":{"echo":true}}"#, #"{"a":1}"#, #"{"b":2}"#, #"{"jsonrpc":"2.0","id":1,"method":"hello"}"#])
        transport.close()
    }
}

/// A file manager that reports only the given paths as executable.
private final class FakeExecutables: FileManager, @unchecked Sendable {
    let executables: Set<String>
    init(executables: Set<String>) {
        self.executables = executables
        super.init()
    }
    override func isExecutableFile(atPath path: String) -> Bool { executables.contains(path) }
}
#endif
