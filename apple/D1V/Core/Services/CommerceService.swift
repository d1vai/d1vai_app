import Foundation

/// Plans, wallet history, orders, usage and the purchase endpoints.
public struct CommerceService: Sendable {
    private let api: APIClient

    public init(api: APIClient) {
        self.api = api
    }

    // MARK: - Catalog and history

    public func packages() async throws -> [PlanPackage] {
        try await api.get("/api/package_info/package_info", query: ["public_only": "true"])
    }

    public func walletBalances() async throws -> WalletBalances {
        try await api.get("/api/wallet/balances")
    }

    public func creditIssuances(limit: Int = 50) async throws -> [CreditIssuance] {
        try await api.get("/api/wallet/credit-issuances", query: ["limit": String(limit)])
    }

    public func orders(limit: Int = 50) async throws -> [OrderItem] {
        try await api.get("/api/package_order/my-orders", query: ["include_topups": "true", "limit": String(limit)])
    }

    public func llmUsage(months: Int) async throws -> LLMUsage {
        try await api.get("/api/billing/usage", query: ["months": String(months)])
    }

    // MARK: - App Store purchases

    private struct AccountToken: Decodable {
        let app_account_token: String
    }

    private struct VerifyBody: Encodable {
        let signed_transaction: String
        let package_id: Int?
    }

    /// The UUID that ties App Store transactions to this account (`appAccountToken`).
    public func appleAccountToken() async throws -> UUID {
        let token: AccountToken = try await api.get("/api/package_order/apple-iap/account-token")
        guard let uuid = UUID(uuidString: token.app_account_token) else {
            throw APIError.decoding(message: "Invalid app account token")
        }
        return uuid
    }

    /// Hands a signed StoreKit 2 transaction (JWS) to the server, which verifies and applies it.
    public func verifyApplePurchase(signedTransaction: String, packageID: Int?) async throws -> AppleIAPVerifyResult {
        try await api.post(
            "/api/package_order/apple-iap/verify",
            body: VerifyBody(signed_transaction: signedTransaction, package_id: packageID),
            timeout: 45
        )
    }

    // MARK: - Web checkout (direct distribution only)

    private struct CheckoutURL: Decodable {
        let url: String
    }

    private struct SubscribeBody: Encodable {
        let package_id: Int
        let success_url: String
        let cancel_url: String
        let locale: String
    }

    private struct TopUpBody: Encodable {
        let amount_usd: Double
        let success_url: String
        let cancel_url: String
        let locale: String
    }

    public static let checkoutSuccessURL = "d1vai://plan?checkout=success"
    public static let checkoutCancelURL = "d1vai://plan?checkout=cancel"
    /// Smallest top-up the server accepts, in USD.
    public static let minimumTopUpUSD: Double = 25

    public func webCheckoutURL(packageID: Int) async throws -> URL {
        let result: CheckoutURL = try await api.post(
            "/api/package_order/subscribe-plan-web",
            body: SubscribeBody(package_id: packageID, success_url: CommerceService.checkoutSuccessURL,
                                cancel_url: CommerceService.checkoutCancelURL, locale: AppLocale.languageTag)
        )
        guard let url = URL(string: result.url), url.scheme?.hasPrefix("http") == true else { throw APIError.invalidURL }
        return url
    }

    public func topUpCheckoutURL(amountUSD: Double) async throws -> URL {
        let result: CheckoutURL = try await api.post(
            "/api/wallet/topup/initiate",
            body: TopUpBody(amount_usd: amountUSD, success_url: CommerceService.checkoutSuccessURL,
                            cancel_url: CommerceService.checkoutCancelURL, locale: AppLocale.languageTag)
        )
        guard let url = URL(string: result.url), url.scheme?.hasPrefix("http") == true else { throw APIError.invalidURL }
        return url
    }

    public func cancelPlan() async throws {
        try await api.send(.post, "/api/package_order/cancel-plan")
    }

    public func resumePlan() async throws {
        try await api.send(.post, "/api/package_order/resume-plan")
    }
}
