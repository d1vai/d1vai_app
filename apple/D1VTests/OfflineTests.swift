import XCTest
@testable import D1V

/// Offline use: the connectivity state machine, the offline gating rules, and launching and
/// staying usable without the network. Offline is simulated by injected path sources and
/// transports; the machine's network is never touched.
@MainActor
final class ConnectivityMonitorTests: XCTestCase {
    /// A path the test flips by hand.
    private final class ManualPath: NetworkPathSource, @unchecked Sendable {
        var onChange: (@Sendable (Bool) -> Void)?
        func start(_ onChange: @escaping @Sendable (Bool) -> Void) { self.onChange = onChange }
        func stop() {}
    }

    private func waitUntil(_ condition: @MainActor () -> Bool, timeout: TimeInterval = 2) async {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition(), Date() < deadline { try? await Task.sleep(for: .milliseconds(10)) }
    }

    func testStartsOnlineUntilToldOtherwise() {
        let monitor = ConnectivityMonitor(source: ManualPath())
        XCTAssertTrue(monitor.isOnline)
        XCTAssertNil(monitor.serverReachable)
    }

    func testNoPathIsOffline() {
        let monitor = ConnectivityMonitor(source: ManualPath())
        monitor.pathChanged(false)
        XCTAssertFalse(monitor.isOnline)
        monitor.pathChanged(true)
        XCTAssertTrue(monitor.isOnline)
    }

    func testANetworkErrorFlipsOfflineAndAnAnswerFlipsBack() {
        let monitor = ConnectivityMonitor(source: ManualPath())
        var changes: [Bool] = []
        monitor.onChange = { changes.append($0) }
        monitor.record(.networkError)
        XCTAssertFalse(monitor.isOnline)
        XCTAssertTrue(monitor.pathAvailable, "Wi-Fi without internet: the path looks fine")
        monitor.record(.other)
        XCTAssertFalse(monitor.isOnline, "other failures say nothing about reachability")
        monitor.record(.answered)
        XCTAssertTrue(monitor.isOnline)
        XCTAssertEqual(changes, [false, true])
    }

    func testThePathComingBackForgetsTheOldFailureAndProbes() async {
        let monitor = ConnectivityMonitor(source: ManualPath())
        let probes = Counter()
        monitor.probe = { await probes.increment(); return true }
        monitor.probeDelays = [.seconds(60)]
        monitor.record(.networkError)
        monitor.pathChanged(false)
        XCTAssertFalse(monitor.isOnline)
        monitor.pathChanged(true)
        XCTAssertTrue(monitor.isOnline, "a new path is assumed good until a request says otherwise")
        await waitUntil { monitor.serverReachable == true }
        XCTAssertEqual(monitor.serverReachable, true)
        let count = await probes.value
        XCTAssertEqual(count, 1)
    }

    func testWhileUnreachableItProbesUntilTheServerAnswers() async {
        let monitor = ConnectivityMonitor(source: ManualPath())
        let probes = Counter()
        monitor.probe = { await probes.increment() >= 3 }
        monitor.probeDelays = [.milliseconds(10)]
        monitor.record(.networkError)
        await waitUntil { monitor.isOnline }
        XCTAssertTrue(monitor.isOnline)
        let count = await probes.value
        XCTAssertEqual(count, 3)
    }

    func testTheSystemPathSourceIsFedThrough() async {
        let path = ManualPath()
        let monitor = ConnectivityMonitor(source: path)
        monitor.start()
        path.onChange?(false)
        await waitUntil { !monitor.isOnline }
        XCTAssertFalse(monitor.isOnline)
        path.onChange?(true)
        await waitUntil { monitor.isOnline }
        XCTAssertTrue(monitor.isOnline)
    }

    func testNetworkErrorClassification() {
        for code in [URLError.Code.notConnectedToInternet, .networkConnectionLost, .cannotFindHost,
                     .cannotConnectToHost, .dnsLookupFailed, .timedOut] {
            XCTAssertTrue(ConnectivityMonitor.isNetworkError(URLError(code)), "\(code)")
        }
        XCTAssertFalse(ConnectivityMonitor.isNetworkError(URLError(.badServerResponse)))
        XCTAssertFalse(ConnectivityMonitor.isNetworkError(URLError(.cancelled)))
        XCTAssertFalse(ConnectivityMonitor.isNetworkError(APIError.http(status: 500, message: "")))
    }

    // MARK: APIClient feeds the monitor

    private final class ScriptedTransport: HTTPTransport, @unchecked Sendable {
        var result: Result<Int, URLError> = .success(200)
        func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
            switch result {
            case .success(let status):
                let body = status == 200 ? #"{"code":0,"msg":"ok","data":{}}"# : #"{"code":\#(status),"msg":"no"}"#
                return (Data(body.utf8), HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!)
            case .failure(let error):
                throw error
            }
        }
    }

    private final class Outcomes: @unchecked Sendable {
        private let lock = NSLock()
        private var values: [ConnectivityMonitor.RequestOutcome] = []
        func add(_ value: ConnectivityMonitor.RequestOutcome) { lock.withLock { values.append(value) } }
        var all: [ConnectivityMonitor.RequestOutcome] { lock.withLock { values } }
    }

    func testTheAPIClientReportsEveryRequestOutcome() async {
        let transport = ScriptedTransport()
        let api = APIClient(baseURL: URL(string: "https://api.example.test")!, transport: transport)
        let outcomes = Outcomes()
        api.setReachabilityObserver { outcomes.add($0) }

        let _: EmptyResponse? = try? await api.get("/api/a")
        transport.result = .success(500)
        let _: EmptyResponse? = try? await api.get("/api/b")
        transport.result = .failure(URLError(.notConnectedToInternet))
        let _: EmptyResponse? = try? await api.get("/api/c")
        transport.result = .failure(URLError(.badURL))
        let _: EmptyResponse? = try? await api.get("/api/d")
        let probed = await api.probe()
        XCTAssertFalse(probed)

        XCTAssertEqual(outcomes.all, [.answered, .answered, .networkError, .other, .other])
    }
}

/// An async-safe counter for probes.
private actor Counter {
    private(set) var value = 0
    @discardableResult
    func increment() -> Int {
        value += 1
        return value
    }
}

/// The rules behind `.requiresOnline()` and the routes and pages it is applied to.
final class OnlineGateTests: XCTestCase {
    func testTheGateFollowsAvailability() {
        XCTAssertEqual(OnlineGate.make(requiresCloud: true, availability: .available), .enabled)
        XCTAssertEqual(OnlineGate.make(requiresCloud: true, availability: .offline), .offline)
        XCTAssertEqual(OnlineGate.make(requiresCloud: true, availability: .signedOut), .needsAccount)
        for availability in [CloudAvailability.available, .offline, .signedOut] {
            XCTAssertEqual(OnlineGate.make(requiresCloud: false, availability: availability), .enabled)
        }
        XCTAssertEqual(OnlineGate.offline.systemImage, "wifi.slash")
        XCTAssertEqual(OnlineGate.offline.messageString, "Needs an internet connection")
        XCTAssertEqual(OnlineGate.offline.menuIcon("person.2"), "wifi.slash")
        XCTAssertEqual(OnlineGate.enabled.menuIcon("person.2"), "person.2")
        XCTAssertNil(OnlineGate.enabled.message)
    }

    func testAvailabilityCombinesConnectionAndAccount() {
        XCTAssertEqual(CloudAvailability.make(isOnline: true, isSignedIn: true), .available)
        XCTAssertEqual(CloudAvailability.make(isOnline: false, isSignedIn: true), .offline)
        XCTAssertEqual(CloudAvailability.make(isOnline: false, isSignedIn: false), .offline)
        XCTAssertEqual(CloudAvailability.make(isOnline: true, isSignedIn: false), .signedOut)
    }

    func testWhichRoutesNeedTheCloud() {
        XCTAssertEqual(Set(AppRoute.allCases.filter(\.requiresCloud)), [.projects, .terminal, .community, .plan, .account, .computers])
        XCTAssertFalse(AppRoute.settings.requiresCloud)
        XCTAssertFalse(AppRoute.workbench.requiresCloud)
        XCTAssertFalse(AppRoute.tasks.requiresCloud)
    }

    func testAnOfflineLaunchOpensTheWorkbenchInsteadOfACloudScreen() {
        XCTAssertEqual(AppRoute.launchRoute(.community, gate: .offline, workbenchAvailable: true), .workbench)
        XCTAssertEqual(AppRoute.launchRoute(.projects, gate: .needsAccount, workbenchAvailable: true), .workbench)
        XCTAssertEqual(AppRoute.launchRoute(.projects, gate: .enabled, workbenchAvailable: true), .projects)
        XCTAssertEqual(AppRoute.launchRoute(.settings, gate: .offline, workbenchAvailable: true), .settings)
        // Without a workbench the cloud screen stays, with its saved data and the banner.
        XCTAssertEqual(AppRoute.launchRoute(.projects, gate: .offline, workbenchAvailable: false), .projects)
    }

    #if os(macOS)
    func testLocalAndLANAddresses() {
        for host in ["localhost", "127.0.0.1", "192.168.1.20", "10.0.0.5", "172.16.0.1", "172.31.9.9",
                     "169.254.1.1", "gpu-box.local", "::1", "[::1]", "fd12::1", "fe80::1", "192.168.1.20:8000"] {
            XCTAssertTrue(LocalNetworkAddress.isLocal(host: host), host)
        }
        for host in ["pai.d1v.ai", "api.openai.com", "172.32.0.1", "8.8.8.8", "fcbarcelona.com", "2001:db8::1"] {
            XCTAssertFalse(LocalNetworkAddress.isLocal(host: host), host)
        }
    }

    func testALANAddressWithoutASchemeSpeaksPlainHTTPAndNeedsNoKey() {
        var draft = ProviderDraft()
        draft.address = "192.168.1.20:8000/v1"
        XCTAssertEqual(draft.normalizedAddress, "http://192.168.1.20:8000/v1")
        XCTAssertTrue(draft.isOnLocalNetwork)
        XCTAssertTrue(draft.isThirdParty)
        XCTAssertNil(draft.problem)
        let params = draft.saveParams()
        XCTAssertNil(params?.apiKey, "no key is sent when none is typed")
        XCTAssertEqual(params?.baseURL, "http://192.168.1.20:8000/v1")

        draft.address = "api.example.com/v1"
        XCTAssertEqual(draft.normalizedAddress, "https://api.example.com/v1")
        XCTAssertFalse(draft.isOnLocalNetwork)
    }

    func testOllamaAndLMStudioArePresets() {
        let ids = LocalModelPresets.onThisMac.map(\.baseURL)
        XCTAssertTrue(ids.contains("http://localhost:11434/v1"))
        XCTAssertTrue(ids.contains("http://localhost:1234/v1"))
    }

    func testOnlyD1VModelsAreUnreachableOffline() {
        let pai = LocalModelProvider(id: nil, name: "PAI", kind: .pai)
        let ollama = LocalModelProvider(id: "prov_1", name: "Ollama", kind: .profile)
        XCTAssertTrue(ModelEffortMenu.isUnreachable(pai, isOnline: false))
        XCTAssertFalse(ModelEffortMenu.isUnreachable(pai, isOnline: true))
        XCTAssertFalse(ModelEffortMenu.isUnreachable(ollama, isOnline: false))
    }
    #endif
}

#if os(macOS)
/// The New Session page's environment and place while the cloud is unavailable.
@MainActor
final class NewSessionOfflineTests: XCTestCase {
    private var defaults: UserDefaults!

    override func setUp() {
        super.setUp()
        defaults = UserDefaults(suiteName: "NewSessionOfflineTests")
        defaults.removePersistentDomain(forName: "NewSessionOfflineTests")
    }

    func testTheDefaultEnvironmentOffline() {
        let none = LocalEnvStatus(envFile: false)
        let own = LocalEnvStatus(envFile: true, projectId: "p1", hasPaiKey: true)
        XCTAssertEqual(NewSessionEnvironment.defaultChoice(for: none, cloudAvailable: true), .createNew)
        XCTAssertEqual(NewSessionEnvironment.defaultChoice(for: none, cloudAvailable: false), .withoutEnvironment)
        XCTAssertEqual(NewSessionEnvironment.defaultChoice(for: own, cloudAvailable: false), .folder)
    }

    func testGoingOfflineDropsCloudStepsAndComingBackRestoresThem() {
        let model = NewSessionModel(defaults: defaults)
        model.update(env: LocalEnvStatus(envFile: false))
        XCTAssertEqual(model.environmentChoice, .createNew)
        XCTAssertEqual(model.environmentStep, .create)

        model.setCloudAvailable(false)
        XCTAssertEqual(model.environmentChoice, .withoutEnvironment)
        XCTAssertNil(model.environmentStep, "nothing to create or bind while offline")

        model.setCloudAvailable(true)
        XCTAssertEqual(model.environmentChoice, .createNew)
    }

    func testAFolderSeenOfflineGetsANewEnvironmentOnceOnline() {
        let model = NewSessionModel(defaults: defaults)
        model.setCloudAvailable(false)
        model.update(env: LocalEnvStatus(envFile: false))
        XCTAssertEqual(model.environmentChoice, .withoutEnvironment)
        model.setCloudAvailable(true)
        XCTAssertEqual(model.environmentChoice, .createNew)
    }

    func testAChoiceMadeOfflineIsKept() {
        let model = NewSessionModel(defaults: defaults)
        model.update(env: LocalEnvStatus(envFile: false))
        model.setCloudAvailable(false)
        model.choose(.withoutEnvironment)
        model.setCloudAvailable(true)
        XCTAssertEqual(model.environmentChoice, .withoutEnvironment)
    }

    func testTheFolderOwnEnvironmentAndACloudPlaceOffline() {
        let model = NewSessionModel(defaults: defaults)
        model.update(env: LocalEnvStatus(envFile: true, projectId: "p1", hasPaiKey: true))
        model.place = .cloud(Project(id: "p9", name: "Shop", userId: 1))
        model.setCloudAvailable(false)
        XCTAssertEqual(model.environmentChoice, .folder, "the folder's .env works offline")
        XCTAssertEqual(model.place, .thisMac)
    }
}
#endif

/// Launching and staying signed in without the network.
@MainActor
final class OfflineLaunchTests: XCTestCase {
    /// Every request fails as if there were no network.
    private final class OfflineTransport: HTTPTransport, @unchecked Sendable {
        private let lock = NSLock()
        private var _count = 0
        var count: Int { lock.withLock { _count } }
        func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
            lock.withLock { _count += 1 }
            throw URLError(.notConnectedToInternet)
        }
    }

    private var directory: URL!
    private var defaults: UserDefaults!

    override func setUp() {
        super.setUp()
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("OfflineLaunchTests-\(UUID().uuidString)")
        defaults = UserDefaults(suiteName: "OfflineLaunchTests")
        defaults.removePersistentDomain(forName: "OfflineLaunchTests")
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: directory)
        defaults.removePersistentDomain(forName: "OfflineLaunchTests")
        super.tearDown()
    }

    private func waitUntil(_ condition: @MainActor () -> Bool) async {
        let deadline = Date().addingTimeInterval(2)
        while !condition(), Date() < deadline { try? await Task.sleep(for: .milliseconds(10)) }
    }

    func testASignedInUserStaysSignedInWithTheCachedUserWhenOffline() async throws {
        let api = APIClient(baseURL: URL(string: "https://api.example.test")!, transport: OfflineTransport())
        defaults.set(try JSONEncoder().encode(DemoData.user), forKey: "auth_user_cache")
        let auth = AuthStore(api: api, keychain: InMemoryKeychain([AuthStore.tokenKey: "t"]), defaults: defaults)

        await auth.restore()

        XCTAssertEqual(auth.phase, .signedIn)
        XCTAssertEqual(auth.user?.id, DemoData.user.id)
        XCTAssertFalse(auth.sessionExpired)
    }

    func testThePlanAndProjectsFromTheLastLaunchAreShownOffline() async {
        let cache = OfflineCache(directory: directory)
        let membership = Membership(isMember: true, plan: .build, source: "grant", enforced: false,
                                    limits: .init(maxProjects: 200, workspaceSecondsPerMonth: nil),
                                    usage: .init(projects: 1, workspaceSeconds: 0),
                                    canCreateProject: true, canUseCloudWorkspace: true)
        cache.save(membership, key: MembershipStore.cacheKey)
        cache.save([Project(id: "p1", name: "Shop", userId: 1)], key: ProjectListStore.cacheKey)

        let api = APIClient(baseURL: URL(string: "https://api.example.test")!, transport: OfflineTransport())
        let plan = MembershipStore(api: api, cache: cache)
        let projects = ProjectListStore(api: api, cache: cache)
        XCTAssertEqual(plan.plan, .build)
        XCTAssertEqual(projects.projects.map(\.id), ["p1"])

        // A refresh that fails keeps what is shown; no error wall.
        await plan.refresh()
        await projects.load()
        XCTAssertEqual(plan.plan, .build)
        XCTAssertEqual(projects.projects.map(\.id), ["p1"])
        XCTAssertNil(projects.state.error)

        // Signing out forgets them.
        plan.reset()
        projects.reset()
        XCTAssertNil(MembershipStore(api: api, cache: cache).membership)
        XCTAssertTrue(ProjectListStore(api: api, cache: cache).projects.isEmpty)
    }

    func testAFreshListReplacesTheCachedOne() async {
        final class ListTransport: HTTPTransport, @unchecked Sendable {
            func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
                let body = #"{"code":0,"msg":"ok","data":[{"id":"p2","project_name":"New","user_id":1}]}"#
                return (Data(body.utf8), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
            }
        }
        let cache = OfflineCache(directory: directory)
        cache.save([Project(id: "p1", name: "Shop", userId: 1)], key: ProjectListStore.cacheKey)
        let api = APIClient(baseURL: URL(string: "https://api.example.test")!, transport: ListTransport())
        let projects = ProjectListStore(api: api, cache: cache)
        await projects.load()
        XCTAssertEqual(projects.projects.map(\.id), ["p2"])
        XCTAssertEqual(ProjectListStore(api: api, cache: cache).projects.map(\.id), ["p2"])
    }

    func testAnOfflineLaunchIsKnownOfflineAndCatchesUpWhenBack() async {
        let transport = OfflineTransport()
        let api = APIClient(baseURL: URL(string: "https://api.example.test")!, transport: transport, tokenBox: TokenBox("t"))
        let auth = AuthStore(api: api, signedInAs: DemoData.user, token: "t")
        let environment = AppEnvironment(api: api, auth: auth, networkPath: FixedNetworkPath(available: false))
        await waitUntil { !environment.connectivity.isOnline }
        XCTAssertFalse(environment.connectivity.isOnline)
        XCTAssertTrue(auth.isSignedIn, "going offline never signs out")

        // A request that fails with a network error on a usable path also counts.
        environment.connectivity.pathChanged(true)
        XCTAssertTrue(environment.connectivity.isOnline)
        await environment.membership.refresh()
        await waitUntil { !environment.connectivity.isOnline }
        XCTAssertFalse(environment.connectivity.isOnline)
        XCTAssertTrue(auth.isSignedIn)
        XCTAssertFalse(environment.membership.lastError?.isUnauthorized ?? false)
    }

    func testLocalOnlyModeOpensTheWorkbenchWithoutAnAccount() {
        let api = APIClient(baseURL: URL(string: "https://api.example.test")!, transport: OfflineTransport())
        let auth = AuthStore(api: api, keychain: InMemoryKeychain(), defaults: defaults, persistsUser: false)
        let environment = AppEnvironment(api: api, auth: auth, networkPath: FixedNetworkPath(available: false))
        XCTAssertFalse(environment.canUseLocalWorkbench)
        environment.isLocalOnly = true
        XCTAssertTrue(environment.canUseLocalWorkbench)
        XCTAssertFalse(auth.isSignedIn)
    }
}
