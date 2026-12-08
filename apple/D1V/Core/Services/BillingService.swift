import Foundation

/// Read-only billing data. Purchases are added by the Plan feature.
public struct BillingService: Sendable {
    private let api: APIClient

    public init(api: APIClient) {
        self.api = api
    }

    public func walletBalances() async throws -> WalletBalances {
        try await api.get("/api/wallet/balances")
    }

    public func packages() async throws -> [PackageInfo] {
        try await api.get("/api/package_info/package_info")
    }
}
