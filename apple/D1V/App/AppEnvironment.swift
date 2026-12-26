import Observation
import SwiftUI

/// Root dependency container, injected with `.environment(_:)`.
///
/// Views read it with `@Environment(AppEnvironment.self)`. The stores it owns are also injected
/// individually, so `@Environment(AuthStore.self)`, `@Environment(MembershipStore.self)`,
/// `@Environment(AppRouter.self)` and `@Environment(ProjectListStore.self)` work too.
@MainActor
@Observable
public final class AppEnvironment {
    /// True when launched with `-demoMode 1` in a DEBUG build: fixtures instead of the network.
    public let isDemo: Bool
    public let api: APIClient
    public let auth: AuthStore
    public let membership: MembershipStore
    public let projectList: ProjectListStore
    public let router: AppRouter
    /// Plans on sale, purchases and restore (StoreKit, or web checkout in the direct Mac build).
    public let purchases: PurchaseStore
    /// Whether the D1V server can be reached; views read `@Environment(\.isOnline)`.
    public let connectivity: ConnectivityMonitor
    /// The local workbench used without an account (chosen on the sign-in screen): sessions run
    /// on local or LAN models only. Remembered across launches by `RootView` until sign-in.
    public var isLocalOnly = false

    /// True when the local workbench may be used: signed in, or local-only without an account.
    public var canUseLocalWorkbench: Bool { auth.isSignedIn || isLocalOnly }

    public var users: UserService { UserService(api: api) }
    public var projects: ProjectService { ProjectService(api: api) }
    public var billing: BillingService { BillingService(api: api) }
    public var community: CommunityService { CommunityService(api: api) }
    public var shellSessions: ShellSessionService { ShellSessionService(api: api) }
    public var localImport: LocalImportService { LocalImportService(api: api) }

    /// Open terminal sessions; kept here so they survive switching tabs.
    let terminal: TerminalStore
    /// Community lists shared by the grid and its detail screens.
    let communityStore: CommunityStore
    @ObservationIgnored private var lastForegroundRefresh = Date()
    #if os(iOS)
    @ObservationIgnored private var remoteComputersStore: RemoteComputers?

    /// The account's computers, controlled from this phone or tablet. Created on first use.
    public var remoteComputers: RemoteComputers {
        if let remoteComputersStore { return remoteComputersStore }
        let store: RemoteComputers
        #if DEBUG
        store = isDemo ? .demo() : liveRemoteComputers()
        #else
        store = liveRemoteComputers()
        #endif
        remoteComputersStore = store
        return store
    }

    private func liveRemoteComputers() -> RemoteComputers {
        RemoteComputers(relay: RemoteRelayClient(tokenBox: api.tokenBox)) { [weak auth] in
            auth?.user.map { String($0.id) }
        }
    }

    /// The app moved between foreground and background.
    public func remoteScenePhase(isActive: Bool) {
        if isActive { remoteComputersStore?.enterForeground() } else { remoteComputersStore?.enterBackground() }
    }
    #endif
    #if os(macOS)
    @ObservationIgnored private var localAgentStore: LocalAgentStore?
    /// True when `localAgentStore` talks to a daemon the default environment may be handed to:
    /// the real one outside demo mode, or the scripted demo daemon in demo mode (whose API is
    /// the demo server). False for demo mode against a real daemon.
    @ObservationIgnored private var localAgentAcceptsDefaultEnvironment = false
    @ObservationIgnored private var defaultEnvironmentBootstrap: DefaultEnvironmentBootstrap?

    /// Sessions and background tasks of the local daemon. Created on first use, and only used
    /// where `LocalWorkbench.isAvailable`. Demo mode plays a scripted daemon instead.
    public var localAgent: LocalAgentStore {
        if let localAgentStore { return localAgentStore }
        let store: LocalAgentStore
        if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil {
            // Unit tests drive daemons of their own. The test host must neither start nor reach
            // the real one: it would share global state (the New Session draft) with them.
            store = .scripted { try await Task.sleep(for: .seconds(86_400)); throw CancellationError() }
            localAgentAcceptsDefaultEnvironment = false
            localAgentStore = store
            return store
        }
        #if DEBUG
        if isDemo, UserDefaults.standard.string(forKey: "demoLocalDaemon") == "live" {
            // `-demoLocalDaemon live`: demo account, real daemon (at `$D1V_LOCAL_HOME`), for
            // walking the workbench through a real `d1vd` without signing in.
            store = .live()
            localAgentAcceptsDefaultEnvironment = false
        } else if isDemo {
            store = .scripted { DemoLocalDaemon.shared.connect() }
            localAgentAcceptsDefaultEnvironment = true
        } else {
            store = .live()
            localAgentAcceptsDefaultEnvironment = true
        }
        #else
        store = .live()
        localAgentAcceptsDefaultEnvironment = true
        #endif
        #if os(macOS)
        store.initialSessionFilter = { !LocalSessionActions.tabs.ids.contains($0.id) }
        #endif
        store.onConnected = { [weak self] in self?.ensureDefaultEnvironment() }
        connectCloudComputer(store.remote)
        localAgentStore = store
        return store
    }

    /// Tells Cloud Computer who is signed in. A demo account never reaches a real daemon.
    private func connectCloudComputer(_ remote: LocalRemoteControl) {
        guard localAgentAcceptsDefaultEnvironment else { return }
        remote.account = { [weak auth] in
            guard let auth, auth.isSignedIn, let user = auth.user else { return nil }
            return LocalRemoteAccount(id: String(user.id), label: user.email ?? user.profileName)
        }
        remote.userToken = { [weak api] in api?.tokenBox.token }
        #if DEBUG
        // A demo account never reaches the real relay either.
        remote.relay = isDemo ? DemoHostRelay(daemon: .shared) : RemoteRelayClient(tokenBox: api.tokenBox)
        #else
        remote.relay = RemoteRelayClient(tokenBox: api.tokenBox)
        #endif
        remote.onRequest = { SystemIntegrationCenter.shared.announce($0) }
        remote.onRequestGone = { SystemIntegrationCenter.shared.withdrawRemoteRequest($0) }
    }

    /// The signed-in user became known or changed: a computer turned on by another account is
    /// turned off and forgotten.
    func checkCloudComputerAccount() {
        guard LocalWorkbench.isAvailable, let store = localAgentStore, store.connection.isConnected else { return }
        Task { await store.remote.refresh() }
    }

    /// Makes sure this device's default D1V project is on the daemon (see
    /// `DefaultEnvironmentBootstrap`). Called on sign-in, at launch when already signed in, and
    /// whenever the daemon (re)connects; does nothing until all of them hold.
    public func ensureDefaultEnvironment() {
        // Offline: keep whatever the daemon has; this runs again when the server is back.
        guard connectivity.isOnline, defaultEnvironmentContext() != nil else { return }
        defaultEnvironment.trigger()
    }

    var defaultEnvironment: DefaultEnvironmentBootstrap {
        if let defaultEnvironmentBootstrap { return defaultEnvironmentBootstrap }
        let bootstrap = DefaultEnvironmentBootstrap(api: api, isOnline: { [weak self] in self?.connectivity.isOnline ?? true }) { [weak self] in
            self?.defaultEnvironmentContext()
        }
        bootstrap.onChange = { [weak self] in self?.defaultEnvironmentChanged() }
        defaultEnvironmentBootstrap = bootstrap
        return bootstrap
    }

    private func defaultEnvironmentContext() -> DefaultEnvironmentBootstrap.Context? {
        guard LocalWorkbench.isAvailable, localAgentAcceptsDefaultEnvironment, auth.isSignedIn, let userId = auth.user?.id,
              let store = localAgentStore, case .connected(let version) = store.connection else { return nil }
        return DefaultEnvironmentBootstrap.Context(userId: userId, client: store.client, daemonVersion: version)
    }

    /// The PAI provider's availability may have changed: read the model catalogues again.
    private func defaultEnvironmentChanged() {
        let center = NewSessionCenter.shared
        center.invalidateCatalogs()
        if let store = localAgentStore, center.isPresented {
            Task { await center.draft.reload(store: store) }
        }
    }
    #endif
    public var commerce: CommerceService { CommerceService(api: api) }
    public var account: AccountService { AccountService(api: api) }

    /// - Parameters:
    ///   - networkPath: the device's network path; the system's when nil.
    ///   - cache: where the plan and project list are kept for offline launches; nil keeps
    ///     them in memory only (demo mode, previews, tests).
    public init(api: APIClient, auth: AuthStore, isDemo: Bool = false, networkPath: NetworkPathSource? = nil,
                cache: OfflineCache? = nil) {
        self.api = api
        self.auth = auth
        self.isDemo = isDemo
        self.membership = MembershipStore(api: api, cache: cache)
        self.projectList = ProjectListStore(api: api, cache: cache)
        let connectivity = ConnectivityMonitor(source: networkPath ?? SystemNetworkPath())
        self.connectivity = connectivity
        api.setReachabilityObserver { outcome in
            Task { @MainActor in connectivity.record(outcome) }
        }
        connectivity.probe = { [weak api] in await api?.probe() ?? false }
        self.router = AppRouter()
        self.terminal = TerminalStore(api: api, isDemo: isDemo)
        self.communityStore = CommunityStore(api: api)
        self.purchases = PurchaseStore(api: api, membership: membership, mode: isDemo ? .demo : nil) { [weak auth] in
            auth?.isSignedIn ?? false
        }
        #if DEBUG
        if isDemo { DemoCommerce.install() }
        #endif
        #if os(iOS)
        auth.onSignOut = { [weak self] token in
            guard let computers = self?.remoteComputers else { return }
            Task { await computers.signOut(token: token) }
        }
        #endif
        connectivity.onChange = { [weak self] online in self?.connectivityChanged(online) }
        connectivity.start()
    }

    /// Back online: catch up on what was skipped (plan, the default environment). Offline needs
    /// nothing: cached data stays on screen and cloud controls disable themselves.
    private func connectivityChanged(_ online: Bool) {
        guard online, auth.isSignedIn else { return }
        #if os(macOS)
        ensureDefaultEnvironment()
        #endif
        Task { await membership.refresh() }
    }

    /// The environment for this launch.
    public static func make() -> AppEnvironment {
        #if DEBUG
        if DemoMode.isEnabled { return demo() }
        // The test host has the installed app's bundle id. With the real sign-in, a 401 while
        // testing removed the user's token and signed the installed app out. The offline cache is
        // shared the same way, and starting signed out clears it.
        if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil {
            let api = APIClient()
            return AppEnvironment(api: api, auth: AuthStore(api: api, keychain: InMemoryKeychain(), persistsUser: false))
        }
        #endif
        let api = APIClient()
        return AppEnvironment(api: api, auth: AuthStore(api: api), cache: .standard)
    }

    #if DEBUG
    /// Signed-in environment backed by `DemoServer`. Also the one to use in previews.
    public static func demo() -> AppEnvironment {
        DemoData.install()
        DemoShellFixtures.install()
        DemoCommunityFixtures.install()
        let api = APIClient(baseURL: APIClient.defaultBaseURL, transport: DemoServer.shared)
        let auth = AuthStore(api: api, signedInAs: DemoData.user, token: DemoData.token)
        // Demo screenshots are always online, unless `-demoOffline 1` asks for the offline look.
        let offline = UserDefaults.standard.bool(forKey: "demoOffline")
        let environment = AppEnvironment(api: api, auth: auth, isDemo: true, networkPath: FixedNetworkPath(available: !offline))
        ProjectDetailDemo.install(router: environment.router)
        return environment
    }
    #endif

    /// Routes an incoming URL: the OAuth login callback first, then plain route links.
    public func handle(url: URL) {
        if OAuthCallback.isLoginCallback(url) {
            Task { try? await auth.handleLoginCallback(url) }
        } else if auth.isSignedIn {
            router.handle(url)
            purchases.handleCheckoutReturn(url)
        }
    }

    /// Clears per-user state after sign-out or session expiry.
    public func resetUserState() {
        membership.reset()
        projectList.reset()
        router.reset()
        terminal.closeAll()
        communityStore.reset()
        #if os(iOS)
        remoteComputersStore?.close()
        remoteComputersStore = nil
        #endif
        #if os(macOS)
        if let store = localAgentStore {
            // Clear the daemon's default environment before closing the connection. The project
            // itself and the device tag stay, so signing in again reuses the project.
            let client = store.client
            let clearing = localAgentAcceptsDefaultEnvironment ? defaultEnvironment.signOut(client: client) : nil
            // Signing out turns Cloud Computer off and forgets its devices.
            let remote = localAgentAcceptsDefaultEnvironment && LocalWorkbench.isAvailable ? store.remote : nil
            Task {
                await clearing?.value
                await remote?.signOut()
                await client.stop()
            }
        }
        localAgentStore = nil
        #endif
    }

    /// After a project was deleted here: when it was a device's default project (possibly this
    /// Mac's), make sure this device still has one, creating a new one if it was this one.
    public func projectDeleted(_ project: Project) {
        #if os(macOS)
        guard project.isDeviceDefault else { return }
        ensureDefaultEnvironment()
        #endif
    }

    /// Reloads plan usage and the project list, and tells the visible screen to reload (File > Refresh).
    public func refreshAll() async {
        guard auth.isSignedIn else { return }
        lastForegroundRefresh = Date()
        router.requestRefresh()
        async let plan: Void = membership.refresh()
        async let list: Void = projectList.load(force: true)
        _ = await (plan, list)
    }

    /// Called when the app returns to the foreground. Refreshes plan usage and projects, at most once a minute.
    public func refreshOnForeground(minimumInterval: TimeInterval = 60) async {
        guard auth.isSignedIn, Date().timeIntervalSince(lastForegroundRefresh) >= minimumInterval else { return }
        lastForegroundRefresh = Date()
        async let plan: Void = membership.refresh()
        // Only a list that is already on screen needs refreshing; otherwise it loads when first shown.
        async let list: Void = projectList.state.value == nil ? () : projectList.load(force: true)
        // Model providers and the account's default environment may have changed elsewhere;
        // read the model catalogues again.
        #if os(macOS)
        defaultEnvironmentChanged()
        #endif
        _ = await (plan, list)
    }

    /// Starts the New Project flow from anywhere, or the upgrade prompt when the plan's limit is reached.
    public func startNewProject() {
        guard auth.isSignedIn else { return }
        router.shellSheet = .newProject
        purchases.reset()
    }
}

extension View {
    /// Injects the environment and each of its stores.
    public func appEnvironment(_ environment: AppEnvironment) -> some View {
        self.environment(environment)
            .modifier(ConnectivityEnvironment(connectivity: environment.connectivity, auth: environment.auth))
            .environment(environment.auth)
            .environment(environment.membership)
            .environment(environment.projectList)
            .environment(environment.router)
            .environment(environment.purchases)
    }
}
