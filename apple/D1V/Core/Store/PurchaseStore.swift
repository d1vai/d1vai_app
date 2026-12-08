import Foundation
import Observation
#if !DIRECT_DISTRIBUTION
import StoreKit
#endif

/// Everything the paywall and the Plan screen need to sell, restore and manage a plan.
///
/// App Store builds buy through StoreKit and report each transaction to the server. The direct
/// (Developer ID) Mac build has no StoreKit and sends the user to web checkout instead. Demo mode
/// shows fixed sample offers and never talks to StoreKit.
@MainActor
@Observable
public final class PurchaseStore {
    public enum Mode: Sendable {
        case storeKit, web, demo
    }

    public enum Outcome: Equatable, Sendable {
        case purchased(Plan)
        case cancelled
        /// Waiting for approval, for example Ask to Buy.
        case pending
        /// Direct builds: checkout continues in the browser at this address.
        case checkout(URL)
        case failed(String)
    }

    public enum RestoreOutcome: Equatable, Sendable {
        case restored(Plan)
        case nothingToRestore
        case failed(String)
    }

    /// Result of returning from web checkout through `d1vai://plan?checkout=…`.
    public enum CheckoutReturn: String, Sendable {
        case success, cancel
    }

    public let mode: Mode
    public private(set) var offers: LoadingState<[PlanOffer]> = .idle
    /// Product being bought right now; drives the paywall's progress state.
    public private(set) var purchasingProductID: String?
    public private(set) var isRestoring = false
    /// The subscription product that is active now, when it is known.
    public private(set) var activeProductID: String?
    /// True once `activeProductID` reflects the App Store (or the order history in web mode).
    public private(set) var hasLoadedEntitlements = false
    /// Set when the user comes back from web checkout; the Plan screen shows it once.
    public var checkoutReturn: CheckoutReturn?

    @ObservationIgnored private let commerce: CommerceService
    @ObservationIgnored private let membership: MembershipStore
    @ObservationIgnored private let isSignedIn: @MainActor () -> Bool
    @ObservationIgnored private var isSyncing = false
    #if !DIRECT_DISTRIBUTION
    @ObservationIgnored private let coordinator: StoreKitCoordinator
    @ObservationIgnored private var products: [String: Product] = [:]
    #endif

    public init(api: APIClient, membership: MembershipStore, mode: Mode? = nil, isSignedIn: @escaping @MainActor () -> Bool) {
        self.mode = mode ?? (AppDistribution.isDirect ? .web : .storeKit)
        self.commerce = CommerceService(api: api)
        self.membership = membership
        self.isSignedIn = isSignedIn
        #if !DIRECT_DISTRIBUTION
        self.coordinator = StoreKitCoordinator(verifier: CommerceService(api: api))
        coordinator.isAuthorized = isSignedIn
        coordinator.onUpdate = { [weak self] _ in
            Task { await self?.entitlementsChanged() }
        }
        #endif
    }

    public var isPurchasing: Bool { purchasingProductID != nil }

    /// Plan and period of the active subscription product.
    public var activeSubscription: (plan: Plan, period: BillingPeriod)? {
        guard let activeProductID else { return nil }
        if let parsed = StoreProductID.parse(activeProductID) { return parsed }
        if let offer = offers.value?.first(where: { $0.productID == activeProductID }) { return (offer.plan, offer.period) }
        return nil
    }

    /// True in an App Store build when the paid plan was not bought through this Apple Account
    /// (web subscription, or a different Apple Account). Such a plan can't be changed in the app.
    public var planIsManagedElsewhere: Bool {
        guard mode == .storeKit, hasLoadedEntitlements, let current = membership.membership else { return false }
        return current.plan != .free && current.source == "subscription" && activeProductID == nil
    }

    // MARK: - Lifecycle

    /// Starts listening for App Store transaction updates. Call once at launch.
    public func start() {
        #if !DIRECT_DISTRIBUTION
        // Unit tests drive their own coordinator; the host app must not take its updates.
        let isTestHost = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
        if mode == .storeKit, !isTestHost { coordinator.startListening() }
        #endif
    }

    /// Reports the App Store's current entitlements to the server and refreshes the membership.
    /// Call after sign-in and every time the app becomes active.
    public func syncEntitlements() async {
        guard isSignedIn(), !isSyncing else { return }
        isSyncing = true
        defer { isSyncing = false }
        switch mode {
        case .storeKit:
            #if !DIRECT_DISTRIBUTION
            let summary = await coordinator.syncEntitlements()
            activeProductID = await coordinator.activeSubscriptionProductID()
            hasLoadedEntitlements = true
            if summary.reported > 0, summary.plan != membership.plan {
                await membership.refresh()
            }
            #endif
        case .web:
            await loadActiveProductFromOrders()
        case .demo:
            activeProductID = StoreProductID.subscription(plan: membership.plan, period: .monthly)
            hasLoadedEntitlements = true
        }
    }

    public func reset() {
        activeProductID = nil
        hasLoadedEntitlements = false
        purchasingProductID = nil
        isRestoring = false
        checkoutReturn = nil
    }

    // MARK: - Offers

    /// Loads the plan catalog and, in App Store builds, the matching StoreKit products.
    public func loadOffers(force: Bool = false) async {
        if !force, offers.value != nil { return }
        if offers.value == nil { offers = .loading }
        do {
            let packages = try await commerce.packages().filter { $0.plan != nil && $0.period != nil && !$0.isContactOnly }
            let loaded: [PlanOffer]
            switch mode {
            case .storeKit:
                loaded = try await storeOffers(for: packages)
            case .web, .demo:
                loaded = packages.compactMap(PurchaseStore.webOffer)
            }
            guard !loaded.isEmpty else {
                offers = .failed(.transport(message: PurchaseStore.unavailableMessage(mode)))
                return
            }
            offers = .loaded(PurchaseStore.sorted(loaded))
        } catch {
            let apiError = error.asAPIError
            if apiError.isCancelled {
                if offers.value == nil { offers = .idle }
            } else if offers.value == nil {
                offers = .failed(apiError)
            }
        }
    }

    private static func unavailableMessage(_ mode: Mode) -> String {
        mode == .storeKit
            ? String(localized: "Plans can't be loaded from the App Store right now. Check your connection and try again.")
            : String(localized: "Plans aren't available right now. Please try again later.")
    }

    private static func sorted(_ offers: [PlanOffer]) -> [PlanOffer] {
        offers.sorted { ($0.plan.rank, $0.period.months) < ($1.plan.rank, $1.period.months) }
    }

    /// An offer priced from the backend catalog (USD). Used by web checkout and by demo mode.
    nonisolated static func webOffer(_ package: PlanPackage) -> PlanOffer? {
        guard let plan = package.plan, let period = package.period,
              let productID = package.storeProductID ?? StoreProductID.subscription(plan: plan, period: period) else { return nil }
        let format = Decimal.FormatStyle.Currency(code: "USD").precision(.fractionLength(0...2))
        return PlanOffer(plan: plan, period: period, package: package, productID: productID,
                         displayPrice: package.priceUSD.formatted(format), price: package.priceUSD, priceFormat: format)
    }

    #if !DIRECT_DISTRIBUTION
    private func storeOffers(for packages: [PlanPackage]) async throws -> [PlanOffer] {
        let ids = Set(packages.compactMap(\.storeProductID))
        guard !ids.isEmpty else { return [] }
        let fetched: [Product]
        do {
            fetched = try await coordinator.products(for: Array(ids))
        } catch {
            throw APIError.transport(message: PurchaseStore.unavailableMessage(.storeKit))
        }
        products = Dictionary(fetched.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return packages.compactMap { package in
            guard let plan = package.plan, let period = package.period, let id = package.storeProductID,
                  let product = products[id] else { return nil }
            return PlanOffer(plan: plan, period: period, package: package, productID: id,
                             displayPrice: product.displayPrice, price: product.price, priceFormat: product.priceFormatStyle)
        }
    }
    #else
    private func storeOffers(for packages: [PlanPackage]) async throws -> [PlanOffer] { [] }
    #endif

    // MARK: - Buying

    #if !DIRECT_DISTRIBUTION
    /// Buys an offer. `action` is SwiftUI's `\.purchase` so the sheet appears over the right window.
    public func purchase(_ offer: PlanOffer, using action: StoreKitCoordinator.PurchaseAction? = nil) async -> Outcome {
        guard beginPurchase(offer) else { return .cancelled }
        defer { purchasingProductID = nil }
        switch mode {
        case .demo: return await demoPurchase(offer)
        case .web: return await webPurchase(offer)
        case .storeKit: break
        }
        guard let product = products[offer.productID] else {
            return .failed(PurchaseStore.unavailableMessage(.storeKit))
        }
        do {
            switch try await coordinator.purchase(product, packageID: offer.package?.id, using: action) {
            case .purchased(let result):
                await entitlementsChanged()
                return .purchased(result.plan == .free ? offer.plan : result.plan)
            case .cancelled:
                return .cancelled
            case .pending:
                return .pending
            }
        } catch let error as StoreError {
            return .failed(PurchaseStore.message(for: error))
        } catch let error as StoreKitError {
            if case .userCancelled = error { return .cancelled }
            return .failed(error.localizedDescription)
        } catch let error as Product.PurchaseError {
            return .failed(error.localizedDescription)
        } catch {
            let apiError = error.asAPIError
            return apiError.isCancelled ? .cancelled : .failed(apiError.userMessage)
        }
    }
    #else
    public func purchase(_ offer: PlanOffer) async -> Outcome {
        guard beginPurchase(offer) else { return .cancelled }
        defer { purchasingProductID = nil }
        return mode == .demo ? await demoPurchase(offer) : await webPurchase(offer)
    }
    #endif

    private func beginPurchase(_ offer: PlanOffer) -> Bool {
        guard purchasingProductID == nil, isSignedIn() else { return false }
        purchasingProductID = offer.productID
        return true
    }

    private func webPurchase(_ offer: PlanOffer) async -> Outcome {
        guard let package = offer.package else { return .failed(PurchaseStore.unavailableMessage(.web)) }
        do {
            return .checkout(try await commerce.webCheckoutURL(packageID: package.id))
        } catch {
            let apiError = error.asAPIError
            return apiError.isCancelled ? .cancelled : .failed(apiError.userMessage)
        }
    }

    private func demoPurchase(_ offer: PlanOffer) async -> Outcome {
        try? await Task.sleep(for: .milliseconds(900))
        #if DEBUG
        DemoCommerce.setPlan(offer.plan)
        #endif
        activeProductID = offer.productID
        await membership.refresh()
        return .purchased(offer.plan)
    }

    // MARK: - Restore

    public func restore() async -> RestoreOutcome {
        guard !isRestoring, isSignedIn() else { return .nothingToRestore }
        isRestoring = true
        defer { isRestoring = false }
        switch mode {
        case .storeKit:
            #if !DIRECT_DISTRIBUTION
            do {
                let summary = try await coordinator.restore()
                await entitlementsChanged()
                if summary.linkedToAnotherAccount {
                    return .failed(PurchaseStore.message(for: .rejected(reason: "transaction_claimed")))
                }
                if summary.reported > 0, membership.plan != .free { return .restored(membership.plan) }
                if summary.deferred > 0 { return .failed(PurchaseStore.message(for: .notReported(.transport(message: "")))) }
                return .nothingToRestore
            } catch let error as StoreKitError {
                if case .userCancelled = error { return .nothingToRestore }
                return .failed(error.localizedDescription)
            } catch {
                return .failed(error.asAPIError.userMessage)
            }
            #else
            return .nothingToRestore
            #endif
        case .web, .demo:
            await membership.refresh()
            await syncEntitlements()
            return membership.plan == .free ? .nothingToRestore : .restored(membership.plan)
        }
    }

    #if !DIRECT_DISTRIBUTION
    static func message(for error: StoreError) -> String {
        switch error {
        case .rejected where error.isLinkedToAnotherAccount:
            return String(localized: "This App Store subscription is already linked to another D1V account.")
        case .rejected, .unverified:
            return String(localized: "The App Store purchase couldn't be confirmed. If you were charged, choose Restore Purchases or contact support.")
        case .notReported:
            return String(localized: "Your purchase went through, but D1V couldn't confirm it yet. It will be applied automatically the next time the app connects.")
        }
    }
    #endif

    private func entitlementsChanged() async {
        #if !DIRECT_DISTRIBUTION
        if mode == .storeKit {
            activeProductID = await coordinator.activeSubscriptionProductID()
            hasLoadedEntitlements = true
        }
        #endif
        await membership.refresh()
    }

    // MARK: - Web checkout (direct builds)

    /// Handles `d1vai://plan?checkout=success|cancel`. Returns false for any other URL.
    @discardableResult
    public func handleCheckoutReturn(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "d1vai", url.host?.lowercased() == "plan",
              let raw = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "checkout" })?.value,
              let result = CheckoutReturn(rawValue: raw.lowercased()) else { return false }
        checkoutReturn = result
        if result == .success {
            Task {
                // The payment webhook can land a moment after the redirect.
                await membership.refresh()
                try? await Task.sleep(for: .seconds(3))
                await membership.refresh()
                await loadActiveProductFromOrders()
            }
        }
        return true
    }

    public func topUpCheckoutURL(amountUSD: Double) async throws -> URL {
        try await commerce.topUpCheckoutURL(amountUSD: amountUSD)
    }

    /// Stops the web subscription from renewing; the plan stays until the paid period ends.
    public func cancelWebPlan() async throws {
        try await commerce.cancelPlan()
        await membership.refresh()
    }

    public func resumeWebPlan() async throws {
        try await commerce.resumePlan()
        await membership.refresh()
    }

    private func loadActiveProductFromOrders() async {
        guard mode == .web else { return }
        guard let orders = try? await commerce.orders(limit: 20) else { return }
        let active = orders.first { !$0.isTopUp && $0.isPaid }
        if let plan = active?.plan, let period = active?.period {
            activeProductID = StoreProductID.subscription(plan: plan, period: period)
        } else {
            activeProductID = nil
        }
        hasLoadedEntitlements = true
    }
}
