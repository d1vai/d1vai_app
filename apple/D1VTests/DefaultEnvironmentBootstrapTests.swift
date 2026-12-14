#if os(macOS)
import XCTest
@testable import D1V

/// A device with a fixed tag.
private struct FakeDevice: DeviceIdentityProviding {
    var tag: String
    var displayName: String
}

/// The project API as the bootstrap uses it: per-user project lists, project lookup, creating a
/// project environment (slow, so concurrent runs overlap) and the `.env` export. Records every
/// request.
private final class FakeProjectsBackend: HTTPTransport, @unchecked Sendable {
    struct Recorded {
        var method: String
        var path: String
        var body: String
    }

    private let lock = NSLock()
    private var projects: [Project] = []
    private var recorded: [Recorded] = []
    private var counter = 0
    private var _userId = 1
    private var _failCreate = false
    let createDelay: Duration
    static let createdKey = "sk-test-created-key"
    static let exportedKey = "sk-test-exported-key"

    init(createDelay: Duration = .milliseconds(50)) {
        self.createDelay = createDelay
    }

    var userId: Int {
        get { lock.lock(); defer { lock.unlock() }; return _userId }
        set { lock.lock(); _userId = newValue; lock.unlock() }
    }

    var failCreate: Bool {
        get { lock.lock(); defer { lock.unlock() }; return _failCreate }
        set { lock.lock(); _failCreate = newValue; lock.unlock() }
    }

    var requests: [Recorded] {
        lock.lock(); defer { lock.unlock() }
        return recorded
    }

    var creates: [Recorded] { requests.filter { $0.method == "POST" && $0.path == "/api/projects/create-with-integrations" } }

    func add(_ project: Project) {
        lock.lock(); projects.append(project); lock.unlock()
    }

    func remove(id: String) {
        lock.lock(); projects.removeAll { $0.id == id }; lock.unlock()
    }

    private var _offline = false
    var offline: Bool {
        get { lock.lock(); defer { lock.unlock() }; return _offline }
        set { lock.lock(); _offline = newValue; lock.unlock() }
    }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        if offline { throw URLError(.notConnectedToInternet) }
        let url = request.url!
        let method = request.httpMethod ?? "GET"
        let body = request.httpBody.map { String(decoding: $0, as: UTF8.self) } ?? ""
        lock.lock()
        recorded.append(Recorded(method: method, path: url.path, body: body))
        lock.unlock()
        let segments = url.path.split(separator: "/").map(String.init)

        if method == "POST", url.path == "/api/projects/create-with-integrations" {
            try await Task.sleep(for: createDelay)
            if failCreate { return Self.reply(url, status: 500, #"{"code":500,"msg":"boom","data":null}"#) }
            let json = (try? JSONSerialization.jsonObject(with: request.httpBody ?? Data())) as? [String: Any] ?? [:]
            lock.lock()
            counter += 1
            let project = Project(id: "env-\(counter)", name: json["project_name"] as? String ?? "", userId: _userId,
                                  kind: json["project_kind"] as? String, deviceTag: json["device_tag"] as? String)
            projects.append(project)
            lock.unlock()
            let variables = #"[{"key":"D1V_PROJECT_ID","value":"\#(project.id)"},{"key":"D1V_PAI_API_KEY","value":"\#(Self.createdKey)"},{"key":"D1V_PAI_BASE_URL","value":"https://pai.example.test/v1"}]"#
            return Self.reply(url, data: #"{"project":\#(Self.encode(project)),"environment_variables":\#(variables)}"#)
        }
        if method == "GET", url.path == "/api/projects" {
            lock.lock()
            let mine = projects.filter { $0.userId == _userId }
            lock.unlock()
            return Self.reply(url, data: "[" + mine.map(Self.encode).joined(separator: ",") + "]")
        }
        if method == "GET", segments.count == 5, segments[3] == "env-vars", segments[4] == "export" {
            return Self.reply(url, data: #"{"content":"\n# dev\nD1V_PAI_API_KEY=\#(Self.exportedKey)\nD1V_PAI_BASE_URL=https://pai.example.test/v1\n","filename":"x.env"}"#)
        }
        if method == "GET", segments.count == 3, segments[1] == "projects" {
            lock.lock()
            let project = projects.first { $0.id == segments[2] && $0.userId == _userId }
            lock.unlock()
            guard let project else { return Self.reply(url, status: 404, #"{"detail":"Not found"}"#) }
            return Self.reply(url, data: Self.encode(project))
        }
        return Self.reply(url, status: 404, #"{"detail":"no route"}"#)
    }

    private static func encode(_ project: Project) -> String {
        String(decoding: try! JSONEncoder().encode(project), as: UTF8.self)
    }

    private static func reply(_ url: URL, data: String) -> (Data, HTTPURLResponse) {
        reply(url, status: 200, #"{"code":0,"msg":"ok","data":\#(data)}"#)
    }

    private static func reply(_ url: URL, status: Int, _ body: String) -> (Data, HTTPURLResponse) {
        (Data(body.utf8), HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!)
    }
}

/// A daemon that knows (or does not know) `account.*`, keeps the default environment and
/// records every line it got.
private final class FakeAccountDaemon: @unchecked Sendable {
    private let lock = NSLock()
    private var _defaultEnv: LocalDefaultEnv?
    private var _lines: [String] = []
    let supportsAccount: Bool

    init(supportsAccount: Bool = true, defaultEnv: LocalDefaultEnv? = nil) {
        self.supportsAccount = supportsAccount
        _defaultEnv = defaultEnv
    }

    var defaultEnv: LocalDefaultEnv? {
        lock.lock(); defer { lock.unlock() }
        return _defaultEnv
    }

    var lines: [String] {
        lock.lock(); defer { lock.unlock() }
        return _lines
    }

    func calls(_ method: String) -> [[String: Any]] {
        lines.compactMap { line -> [String: Any]? in
            guard let object = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
                  object["method"] as? String == method else { return nil }
            return object["params"] as? [String: Any] ?? [:]
        }
    }

    func connect() -> ScriptedLocalTransport {
        ScriptedLocalTransport { [self] line, _ in self.handle(line) }
    }

    private func handle(_ line: String) -> [String] {
        lock.lock(); _lines.append(line); lock.unlock()
        let data = Data(line.utf8)
        guard case let .request(id, method)? = try? LocalFrame.classify(data) else { return [] }
        func reply<R: Encodable>(_ result: R) -> [String] { [try! LocalFrameEncoder.response(id: id, result: result)] }
        switch method {
        case LocalMethod.hello:
            return reply(LocalHelloResult(protocol: LocalProtocol.version, daemonVersion: "0.9.0", pid: 7))
        case LocalMethod.accountStatus where supportsAccount:
            return reply(LocalAccountStatus(defaultEnv: defaultEnv))
        case LocalMethod.accountSetDefaultEnv where supportsAccount:
            let params = try! LocalParams<LocalSetDefaultEnvParams>.decode(data)
            lock.lock(); _defaultEnv = LocalDefaultEnv(projectId: params.projectId, baseURL: params.baseURL); lock.unlock()
            return reply(LocalAccountEmptyParams())
        case LocalMethod.accountClearDefaultEnv where supportsAccount:
            lock.lock(); _defaultEnv = nil; lock.unlock()
            return reply(LocalAccountEmptyParams())
        default:
            return [try! LocalFrameEncoder.errorResponse(id: id, error: LocalRPCError(code: .methodNotFound, message: method))]
        }
    }
}

@MainActor
final class DefaultEnvironmentBootstrapTests: XCTestCase {
    private var defaults: UserDefaults!
    private var suiteName = ""
    private var backend: FakeProjectsBackend!
    private var daemon: FakeAccountDaemon!
    private var client: LocalClient!
    private var userId: Int? = 1
    private let device = FakeDevice(tag: "abcd1234", displayName: "Test Mac")

    override func setUp() async throws {
        suiteName = "DefaultEnvironmentBootstrapTests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
        backend = FakeProjectsBackend()
        userId = 1
    }

    override func tearDown() async throws {
        await client?.stop()
        client = nil
        defaults.removePersistentDomain(forName: suiteName)
    }

    private func connect(_ daemon: FakeAccountDaemon = FakeAccountDaemon()) async throws {
        self.daemon = daemon
        let client = LocalClient(connector: { daemon.connect() })
        self.client = client
        await client.start()
        for _ in 0..<200 {
            if await client.state.isConnected { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("the client did not connect")
    }

    private func makeBootstrap(device: (any DeviceIdentityProviding)? = nil, isOnline: @escaping @MainActor () -> Bool = { true }) -> DefaultEnvironmentBootstrap {
        let api = APIClient(baseURL: URL(string: "https://api.example.test")!, transport: backend, tokenBox: TokenBox("test-token"))
        return DefaultEnvironmentBootstrap(api: api, device: device ?? self.device, defaults: defaults, isOnline: isOnline) { [weak self] in
            guard let self, let userId = self.userId, let client = self.client else { return nil }
            return DefaultEnvironmentBootstrap.Context(userId: userId, client: client, daemonVersion: "0.9.0")
        }
    }

    private func remembered(_ user: Int, tag: String = "abcd1234") -> String? {
        defaults.string(forKey: DefaultEnvironmentBootstrap.rememberedKey(userId: user, tag: tag))
    }

    // MARK: Lookup

    func testCreatesTheDeviceProjectWhenNoneExists() async throws {
        try await connect()
        let bootstrap = makeBootstrap()

        let outcome = await bootstrap.run()

        XCTAssertEqual(outcome, .applied(projectId: "env-1"))
        XCTAssertEqual(backend.creates.count, 1)
        let body = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(backend.creates[0].body.utf8)) as? [String: Any])
        XCTAssertEqual(body["project_name"] as? String, "Local Workbench · Test Mac · abcd1234")
        XCTAssertEqual(body["project_kind"] as? String, "dev_environment")
        XCTAssertEqual(body["enable_newapi"] as? Bool, true)
        XCTAssertEqual(body["enable_database"] as? Bool, false)
        XCTAssertEqual(body["enable_storage"] as? Bool, false)
        XCTAssertEqual(body["device_tag"] as? String, "abcd1234", "marks the project as this device's, off the project quota")
        XCTAssertNil(body["organization_id"], "a device project is personal")
        XCTAssertEqual(daemon.defaultEnv, LocalDefaultEnv(projectId: "env-1", baseURL: "https://pai.example.test/v1"))
        let set = try XCTUnwrap(daemon.calls(LocalMethod.accountSetDefaultEnv).first)
        XCTAssertEqual(set["pai_api_key"] as? String, FakeProjectsBackend.createdKey, "the key from the creation result")
        XCTAssertFalse(backend.requests.contains { $0.path.hasSuffix("/env-vars/export") }, "no export needed")
        XCTAssertEqual(remembered(1), "env-1")
    }

    func testReusesTheProjectWithThisDevicesTagOnAFreshInstall() async throws {
        backend.add(Project(id: "p-old", name: "Local Workbench · Old Name · abcd1234", userId: 1, kind: "dev_environment"))
        backend.add(Project(id: "p-app", name: "Shop", userId: 1, kind: "app"))
        try await connect()

        let outcome = await makeBootstrap().run()

        XCTAssertEqual(outcome, .applied(projectId: "p-old"))
        XCTAssertTrue(backend.creates.isEmpty)
        XCTAssertEqual(daemon.calls(LocalMethod.accountSetDefaultEnv).first?["pai_api_key"] as? String, FakeProjectsBackend.exportedKey,
                       "the key from the project's .env export")
        XCTAssertEqual(remembered(1), "p-old")
    }

    func testAProjectOfAnotherDeviceIsNotReused() async throws {
        backend.add(Project(id: "p-other", name: "Local Workbench · Other Mac · ffff0000", userId: 1, kind: "dev_environment"))
        backend.add(Project(id: "p-app", name: "Local Workbench · Test Mac · abcd1234", userId: 1, kind: "app"))
        try await connect()

        let outcome = await makeBootstrap().run()

        XCTAssertEqual(outcome, .applied(projectId: "env-1"))
        XCTAssertEqual(backend.creates.count, 1)
    }

    func testTheRememberedProjectWinsEvenWhenRenamed() async throws {
        backend.add(Project(id: "p-renamed", name: "My agent keys", userId: 1, kind: "dev_environment"))
        backend.add(Project(id: "p-tagged", name: "Local Workbench · Test Mac · abcd1234", userId: 1, kind: "dev_environment"))
        defaults.set("p-renamed", forKey: DefaultEnvironmentBootstrap.rememberedKey(userId: 1, tag: "abcd1234"))
        try await connect()

        let outcome = await makeBootstrap().run()

        XCTAssertEqual(outcome, .applied(projectId: "p-renamed"))
        XCTAssertTrue(backend.creates.isEmpty)
        XCTAssertFalse(backend.requests.contains { $0.method == "GET" && $0.path == "/api/projects" }, "no list needed")
    }

    func testAGoneRememberedProjectFallsBackToCreating() async throws {
        defaults.set("p-deleted", forKey: DefaultEnvironmentBootstrap.rememberedKey(userId: 1, tag: "abcd1234"))
        try await connect()

        let outcome = await makeBootstrap().run()

        XCTAssertEqual(outcome, .applied(projectId: "env-1"))
        XCTAssertEqual(remembered(1), "env-1")
    }

    func testSkipsWhenTheDaemonAlreadyHasTheRememberedProject() async throws {
        defaults.set("p-1", forKey: DefaultEnvironmentBootstrap.rememberedKey(userId: 1, tag: "abcd1234"))
        backend.add(Project(id: "p-1", name: "Local Workbench · Test Mac · abcd1234", userId: 1, kind: "dev_environment"))
        try await connect(FakeAccountDaemon(defaultEnv: LocalDefaultEnv(projectId: "p-1")))

        let outcome = await makeBootstrap().run()

        XCTAssertEqual(outcome, .alreadySet(projectId: "p-1"))
        XCTAssertEqual(backend.requests.map(\.path), ["/api/projects/p-1"], "only checks that the project still exists")
        XCTAssertTrue(daemon.calls(LocalMethod.accountSetDefaultEnv).isEmpty)
    }

    /// Deleted elsewhere (web, another device) while the daemon still holds its key: the next
    /// launch makes a new default project for this device.
    func testADeletedProjectTheDaemonStillUsesIsReplaced() async throws {
        defaults.set("p-1", forKey: DefaultEnvironmentBootstrap.rememberedKey(userId: 1, tag: "abcd1234"))
        try await connect(FakeAccountDaemon(defaultEnv: LocalDefaultEnv(projectId: "p-1")))

        let outcome = await makeBootstrap().run()

        XCTAssertEqual(outcome, .applied(projectId: "env-1"))
        XCTAssertEqual(backend.creates.count, 1)
        XCTAssertEqual(daemon.defaultEnv?.projectId, "env-1")
        XCTAssertEqual(remembered(1), "env-1")
    }

    /// Offline at launch: keep the key the daemon has rather than dropping it.
    func testAnUnreachableServerKeepsTheDaemonsProject() async throws {
        defaults.set("p-1", forKey: DefaultEnvironmentBootstrap.rememberedKey(userId: 1, tag: "abcd1234"))
        backend.offline = true
        try await connect(FakeAccountDaemon(defaultEnv: LocalDefaultEnv(projectId: "p-1")))

        let outcome = await makeBootstrap().run()

        XCTAssertEqual(outcome, .alreadySet(projectId: "p-1"))
        XCTAssertEqual(remembered(1), "p-1")
        XCTAssertTrue(backend.creates.isEmpty)
    }

    /// Known to be offline (connectivity monitor): not a single request, no project created, and
    /// the daemon keeps the default key it has, even one this device does not remember.
    func testOfflineByConnectivitySendsNothingAndKeepsTheDaemonsKey() async throws {
        let daemon = FakeAccountDaemon(defaultEnv: LocalDefaultEnv(projectId: "p-other"))
        try await connect(daemon)

        let outcome = await makeBootstrap(isOnline: { false }).run()

        XCTAssertEqual(outcome, .offline)
        XCTAssertTrue(backend.requests.isEmpty)
        XCTAssertEqual(daemon.defaultEnv?.projectId, "p-other")
        XCTAssertNil(remembered(1))
    }

    func testSkipsSilentlyOnAnOlderDaemon() async throws {
        try await connect(FakeAccountDaemon(supportsAccount: false))
        let bootstrap = makeBootstrap()

        let first = await bootstrap.run()
        let second = await bootstrap.run()

        XCTAssertEqual(first, .unsupported)
        XCTAssertEqual(second, .unsupported)
        XCTAssertEqual(daemon.calls(LocalMethod.accountStatus).count, 1, "not asked again for the same daemon version")
        XCTAssertTrue(backend.requests.isEmpty)
    }

    func testSkipsWhenNotSignedIn() async throws {
        try await connect()
        userId = nil

        let outcome = await makeBootstrap().run()

        XCTAssertEqual(outcome, .skipped)
        XCTAssertTrue(daemon.lines.allSatisfy { !$0.contains("account.") })
    }

    // MARK: Sign-out and accounts

    func testSignOutClearsTheDaemonButKeepsTheProject() async throws {
        try await connect()
        let bootstrap = makeBootstrap()
        _ = await bootstrap.run()
        XCTAssertNotNil(daemon.defaultEnv)

        await bootstrap.signOut(client: client).value

        XCTAssertNil(daemon.defaultEnv)
        XCTAssertEqual(daemon.calls(LocalMethod.accountClearDefaultEnv).count, 1)
        XCTAssertFalse(backend.requests.contains { $0.method == "DELETE" }, "the project is never deleted")
        XCTAssertEqual(remembered(1), "env-1", "the project stays remembered for this device")
    }

    func testTheSameUserSigningInAgainReusesTheProject() async throws {
        try await connect()
        let bootstrap = makeBootstrap()
        let outcome1 = await bootstrap.run()
        XCTAssertEqual(outcome1, .applied(projectId: "env-1"))
        await bootstrap.signOut(client: client).value

        let outcome2 = await bootstrap.run()
        XCTAssertEqual(outcome2, .applied(projectId: "env-1"))

        XCTAssertEqual(backend.creates.count, 1, "no second project")
        XCTAssertEqual(daemon.defaultEnv?.projectId, "env-1")
    }

    func testTwoUsersOnOneDeviceGetSeparateProjects() async throws {
        try await connect()
        let bootstrap = makeBootstrap()
        let outcome3 = await bootstrap.run()
        XCTAssertEqual(outcome3, .applied(projectId: "env-1"))
        await bootstrap.signOut(client: client).value

        userId = 2
        backend.userId = 2
        let outcome4 = await bootstrap.run()
        XCTAssertEqual(outcome4, .applied(projectId: "env-2"))
        await bootstrap.signOut(client: client).value

        userId = 1
        backend.userId = 1
        let outcome5 = await bootstrap.run()
        XCTAssertEqual(outcome5, .applied(projectId: "env-1"), "user 1 gets their own project back")

        XCTAssertEqual(backend.creates.count, 2)
        XCTAssertEqual(remembered(1), "env-1")
        XCTAssertEqual(remembered(2), "env-2")
    }

    func testSignOutDuringARunWinsOverIt() async throws {
        try await connect()
        let bootstrap = makeBootstrap()
        let run = Task { await bootstrap.run() }
        try await Task.sleep(for: .milliseconds(20))

        await bootstrap.signOut(client: client).value
        let outcome = await run.value

        XCTAssertEqual(outcome, .cancelled)
        XCTAssertNil(daemon.defaultEnv, "the key is not handed over after sign-out")
    }

    // MARK: Runs

    func testConcurrentTriggersShareOneRun() async throws {
        try await connect()
        let bootstrap = makeBootstrap()

        async let a = bootstrap.run()
        async let b = bootstrap.run()
        async let c = bootstrap.run()
        let outcomes = await [a, b, c]

        XCTAssertEqual(outcomes, Array(repeating: .applied(projectId: "env-1"), count: 3))
        XCTAssertEqual(backend.creates.count, 1)
        XCTAssertEqual(daemon.calls(LocalMethod.accountStatus).count, 1)
        XCTAssertEqual(daemon.calls(LocalMethod.accountSetDefaultEnv).count, 1)
    }

    func testAFailureBacksOffSilently() async throws {
        backend.failCreate = true
        try await connect()
        let bootstrap = makeBootstrap()

        let outcome6 = await bootstrap.run()
        XCTAssertEqual(outcome6, .failed)
        let outcome7 = await bootstrap.run()
        XCTAssertEqual(outcome7, .deferred, "the next trigger waits for the backoff")
        XCTAssertEqual(backend.creates.count, 1)
        XCTAssertNil(daemon.defaultEnv)
    }

    // MARK: Secrets

    func testTheKeyIsNeverStoredInUserDefaults() async throws {
        try await connect()
        let bootstrap = makeBootstrap()
        _ = await bootstrap.run()
        backend.add(Project(id: "p-x", name: "Local Workbench · X · abcd1234", userId: 3, kind: "dev_environment"))
        userId = 3
        backend.userId = 3
        await bootstrap.signOut(client: client).value
        _ = await bootstrap.run()

        for store in [defaults!, UserDefaults.standard] {
            let dump = String(describing: store.dictionaryRepresentation())
            XCTAssertFalse(dump.contains(FakeProjectsBackend.createdKey))
            XCTAssertFalse(dump.contains(FakeProjectsBackend.exportedKey))
        }
    }

    func testTheHardwareUUIDNeverLeavesTheDevice() async throws {
        let raw = try XCTUnwrap(MacDeviceIdentity.platformUUID(), "this Mac has a platform UUID")
        let identity = MacDeviceIdentity()
        XCTAssertEqual(identity.tag.count, 8)
        XCTAssertTrue(identity.tag.allSatisfy { $0.isHexDigit && !$0.isUppercase })
        XCTAssertEqual(identity.tag, MacDeviceIdentity.tag(fromSeed: raw), "stable: derived from the hardware id")
        XCTAssertFalse(raw.lowercased().contains(identity.tag), "the tag is a salted hash, not a piece of the id")

        try await connect()
        _ = await makeBootstrap(device: identity).run()

        let needles = [raw, raw.lowercased(), raw.replacingOccurrences(of: "-", with: "")]
        for request in backend.requests {
            for needle in needles {
                XCTAssertFalse(request.path.contains(needle))
                XCTAssertFalse(request.body.contains(needle))
            }
        }
        for line in daemon.lines {
            for needle in needles { XCTAssertFalse(line.contains(needle)) }
        }
        for store in [defaults!, UserDefaults.standard] {
            let dump = String(describing: store.dictionaryRepresentation())
            for needle in needles { XCTAssertFalse(dump.contains(needle)) }
        }
        XCTAssertTrue(backend.creates.first?.body.contains(identity.tag) == true, "the project name carries the tag")
    }

    func testDeviceNamesAreSanitized() {
        XCTAssertEqual(MacDeviceIdentity.sanitizedName(nil), "Mac")
        XCTAssertEqual(MacDeviceIdentity.sanitizedName("  "), "Mac")
        XCTAssertEqual(MacDeviceIdentity.sanitizedName("Avery’s MacBook · Pro"), "Avery’s MacBook - Pro")
        XCTAssertEqual(MacDeviceIdentity.sanitizedName(String(repeating: "a", count: 100)).count, MacDeviceIdentity.maximumNameLength)
    }

    func testMatchingUsesTheTagAtTheEndOfTheName() {
        func project(_ name: String, kind: String? = "dev_environment") -> Project { Project(id: "x", name: name, kind: kind) }
        XCTAssertTrue(DefaultEnvironmentBootstrap.matches(project("Local Workbench · Anything · abcd1234"), tag: "abcd1234"))
        XCTAssertTrue(DefaultEnvironmentBootstrap.matches(project("Renamed · abcd1234", kind: nil), tag: "abcd1234"))
        XCTAssertFalse(DefaultEnvironmentBootstrap.matches(project("Local Workbench · Mac · abcd12345"), tag: "abcd1234"))
        XCTAssertFalse(DefaultEnvironmentBootstrap.matches(project("Local Workbench · Mac · abcd1234", kind: "app"), tag: "abcd1234"))
    }

    func testTheServersDeviceTagWinsOverTheName() {
        func project(_ name: String, tag: String?) -> Project {
            Project(id: "x", name: name, kind: "dev_environment", deviceTag: tag)
        }
        // Renamed by the user: still this device's project.
        XCTAssertTrue(DefaultEnvironmentBootstrap.matches(project("My keys", tag: "abcd1234"), tag: "abcd1234"))
        // Another device's project whose name happens to end with this tag.
        XCTAssertFalse(DefaultEnvironmentBootstrap.matches(project("Local Workbench · Mac · abcd1234", tag: "ffff0000"), tag: "abcd1234"))
        // Older servers report no tag: the name decides.
        XCTAssertTrue(DefaultEnvironmentBootstrap.matches(project("Local Workbench · Mac · abcd1234", tag: nil), tag: "abcd1234"))
    }

    // MARK: Demo mode

    /// Demo mode goes through the demo server and the scripted daemon, never the network.
    func testDemoModeRunsThroughTheDemoServerAndDaemon() async throws {
        let server = DemoServer()
        server.latency = .zero
        DemoData.install(on: server)
        let demoDaemon = DemoLocalDaemon(stepDelay: 0.01, tickInterval: nil)
        let client = LocalClient(connector: { demoDaemon.connect() })
        self.client = client
        await client.start()
        for _ in 0..<200 where !(await client.state.isConnected) { try await Task.sleep(for: .milliseconds(10)) }
        let api = APIClient(baseURL: APIClient.defaultBaseURL, transport: server)
        let bootstrap = DefaultEnvironmentBootstrap(api: api, device: device, defaults: defaults) {
            DefaultEnvironmentBootstrap.Context(userId: DemoData.user.id, client: client, daemonVersion: "0.1.0-demo")
        }

        guard case .applied(let projectId) = await bootstrap.run() else { return XCTFail("expected the default to be applied") }

        let status = try await client.accountStatus()
        XCTAssertEqual(status.defaultEnv?.projectId, projectId)
        let catalog = try await client.listModels(cwd: "/tmp/no-env-folder")
        XCTAssertEqual(catalog.provider(nil)?.usesAccountDefault, true, "PAI works through the account default")
        let projects: [Project] = try await api.get("/api/projects")
        let created = try XCTUnwrap(projects.first { $0.id == projectId })
        XCTAssertTrue(created.isDevEnvironment)
        XCTAssertTrue(created.name.hasSuffix(" · abcd1234"))

        await bootstrap.signOut(client: client).value
        let cleared = try await client.accountStatus()
        XCTAssertNil(cleared.defaultEnv)
    }

    // MARK: Wire shapes

    func testAccountWireShapes() throws {
        let decoder = JSONDecoder()
        XCTAssertNil(try decoder.decode(LocalAccountStatus.self, from: Data(#"{"default_env":null}"#.utf8)).defaultEnv)
        XCTAssertNil(try decoder.decode(LocalAccountStatus.self, from: Data("{}".utf8)).defaultEnv)
        XCTAssertEqual(try decoder.decode(LocalAccountStatus.self, from: Data(#"{"default_env":{"project_id":"p","base_url":"u"}}"#.utf8)).defaultEnv,
                       LocalDefaultEnv(projectId: "p", baseURL: "u"))
        let params = LocalSetDefaultEnvParams(projectId: "p", paiApiKey: "sk-secret")
        XCTAssertFalse(String(describing: params).contains("sk-secret"))
        XCTAssertFalse(String(reflecting: params).contains("sk-secret"))
        let json = try JSONSerialization.jsonObject(with: LocalFrameEncoder.makeEncoder().encode(params)) as? [String: Any]
        XCTAssertEqual(json?["pai_api_key"] as? String, "sk-secret")
        XCTAssertEqual(json?["project_id"] as? String, "p")
        let empty = try LocalFrameEncoder.request(id: 1, method: LocalMethod.accountStatus, params: LocalAccountEmptyParams())
        XCTAssertTrue(empty.contains(#""params":{}"#))
    }

    func testAccountDefaultIsDecodedTolerantly() throws {
        let decoder = JSONDecoder()
        let old = try decoder.decode(LocalModelProvider.self, from: Data(#"{"name":"D1V PAI","kind":"pai","available":true}"#.utf8))
        XCTAssertFalse(old.accountDefault)
        XCTAssertFalse(old.usesAccountDefault)
        let new = try decoder.decode(LocalModelProvider.self, from: Data(#"{"name":"D1V PAI","kind":"pai","available":true,"account_default":true}"#.utf8))
        XCTAssertTrue(new.accountDefault)
        XCTAssertTrue(new.usesAccountDefault)
    }

    func testTheAccountDefaultDoesNotBlockStartingASession() {
        let noKey = LocalEnvStatus(envFile: false)
        var pai = LocalModelProvider(id: nil, name: "D1V PAI", kind: .pai, available: true, models: [LocalModelInfo(id: "m")])
        let blocked = NewSessionDraftState(isConnected: true, folder: "/tmp/x", text: "go", env: noKey, provider: pai)
        XCTAssertEqual(blocked.blocker, .noEnvironment)
        pai.accountDefault = true
        let allowed = NewSessionDraftState(isConnected: true, folder: "/tmp/x", text: "go", env: noKey, provider: pai)
        XCTAssertNil(allowed.blocker)
    }

    func testProjectKindDecodes() throws {
        let project = try JSONDecoder().decode(Project.self, from: Data(#"{"id":"1","project_name":"E","project_kind":"dev_environment"}"#.utf8))
        XCTAssertTrue(project.isDevEnvironment)
        let old = try JSONDecoder().decode(Project.self, from: Data(#"{"id":"1","project_name":"E"}"#.utf8))
        XCTAssertNil(old.kind)
    }
}
#endif
