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

    public var users: UserService { UserService(api: api) }
    public var projects: ProjectService { ProjectService(api: api) }
    public var billing: BillingService { BillingService(api: api) }
    public var commerce: CommerceService { CommerceService(api: api) }
    public var account: AccountService { AccountService(api: api) }

    public init(api: APIClient, auth: AuthStore, isDemo: Bool = false) {
        self.api = api
        self.auth = auth
        self.isDemo = isDemo
        self.membership = MembershipStore(api: api)
        self.projectList = ProjectListStore(api: api)
        self.router = AppRouter()
        self.purchases = PurchaseStore(api: api, membership: membership, mode: isDemo ? .demo : nil) { [weak auth] in
            auth?.isSignedIn ?? false
        }
        #if DEBUG
        if isDemo { DemoCommerce.install() }
        #endif
    }

    /// The environment for this launch.
    public static func make() -> AppEnvironment {
        #if DEBUG
        if DemoMode.isEnabled { return demo() }
        #endif
        let api = APIClient()
        return AppEnvironment(api: api, auth: AuthStore(api: api))
    }

    #if DEBUG
    /// Signed-in environment backed by `DemoServer`. Also the one to use in previews.
    public static func demo() -> AppEnvironment {
        DemoData.install()
        let api = APIClient(baseURL: APIClient.defaultBaseURL, transport: DemoServer.shared)
        let auth = AuthStore(api: api, signedInAs: DemoData.user, token: DemoData.token)
        return AppEnvironment(api: api, auth: auth, isDemo: true)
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
        purchases.reset()
    }
}

extension View {
    /// Injects the environment and each of its stores.
    public func appEnvironment(_ environment: AppEnvironment) -> some View {
        self.environment(environment)
            .environment(environment.auth)
            .environment(environment.membership)
            .environment(environment.projectList)
            .environment(environment.router)
            .environment(environment.purchases)
    }
}
