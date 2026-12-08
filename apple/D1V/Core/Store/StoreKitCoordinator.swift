#if !DIRECT_DISTRIBUTION
import Foundation
import StoreKit

/// The server side of an App Store purchase. `CommerceService` in the app, a mock in tests.
public protocol PurchaseVerifying: Sendable {
    /// The `appAccountToken` that ties a transaction to the signed-in account.
    func accountToken() async throws -> UUID
    /// Verifies and applies one signed transaction. Throws `APIError`.
    func verify(signedTransaction: String, packageID: Int?) async throws -> AppleIAPVerifyResult
}

extension CommerceService: PurchaseVerifying {
    public func accountToken() async throws -> UUID {
        try await appleAccountToken()
    }

    public func verify(signedTransaction: String, packageID: Int?) async throws -> AppleIAPVerifyResult {
        try await verifyApplePurchase(signedTransaction: signedTransaction, packageID: packageID)
    }
}

public enum StoreError: Error, Equatable, Sendable {
    /// StoreKit could not verify the transaction's signature on this device.
    case unverified
    /// The server refused the transaction for good (`apple_iap.<reason>`). The transaction is finished.
    case rejected(reason: String)
    /// The server could not be reached or failed. The transaction stays unfinished and is retried.
    case notReported(APIError)

    /// True when the purchase belongs to a different D1V account.
    public var isLinkedToAnotherAccount: Bool {
        if case .rejected(let reason) = self { return reason == "transaction_claimed" || reason == "account_mismatch" }
        return false
    }
}

/// Runs StoreKit 2 purchases and keeps the server in step with the App Store.
///
/// A transaction is finished only after the server has dealt with it: applied it, or refused it
/// for a reason that will never change. When the server cannot be reached the transaction stays
/// unfinished, so StoreKit hands it back on the next launch and `syncEntitlements()` retries it.
@MainActor
public final class StoreKitCoordinator {
    public enum PurchaseOutcome: Equatable, Sendable {
        case purchased(AppleIAPVerifyResult)
        case cancelled
        /// Waiting for approval (Ask to Buy) or another action outside the app.
        case pending
    }

    public struct SyncSummary: Equatable, Sendable {
        /// Transactions the server accepted in this pass (duplicates included).
        public var reported = 0
        /// Transactions kept for a later retry.
        public var deferred = 0
        /// Transactions the server refused for good.
        public var rejected = 0
        /// The account's plan according to the last accepted transaction.
        public var plan: Plan?
        public var linkedToAnotherAccount = false
    }

    public typealias PurchaseAction = @MainActor (Product, Set<Product.PurchaseOption>) async throws -> Product.PurchaseResult

    private let verifier: PurchaseVerifying
    private var updatesTask: Task<Void, Never>?
    /// Transactions this coordinator has finished since it was created.
    public private(set) var finishedTransactionIDs = Set<UInt64>()
    /// False while nobody is signed in: transactions are then left alone until someone is.
    public var isAuthorized: @MainActor () -> Bool = { true }
    /// Called after a transaction that arrived outside a purchase or sync was reported.
    public var onUpdate: (@MainActor (AppleIAPVerifyResult) -> Void)?

    public init(verifier: PurchaseVerifying) {
        self.verifier = verifier
    }

    deinit {
        updatesTask?.cancel()
    }

    public func products(for ids: [String]) async throws -> [Product] {
        try await Product.products(for: ids)
    }

    /// Buys `product` for the signed-in account and reports the transaction to the server.
    /// Throws `StoreError`, `APIError` (no account token) or a StoreKit error.
    public func purchase(_ product: Product, packageID: Int?, using action: PurchaseAction? = nil) async throws -> PurchaseOutcome {
        let token = try await verifier.accountToken()
        let options: Set<Product.PurchaseOption> = [.appAccountToken(token)]
        let result: Product.PurchaseResult
        if let action {
            result = try await action(product, options)
        } else {
            result = try await product.purchase(options: options)
        }
        switch result {
        case .success(let verification):
            return .purchased(try await report(verification, packageID: packageID))
        case .userCancelled:
            return .cancelled
        case .pending:
            return .pending
        @unknown default:
            return .cancelled
        }
    }

    /// Sends one transaction to the server and finishes it when the server has dealt with it.
    @discardableResult
    public func report(_ verification: VerificationResult<Transaction>, packageID: Int? = nil) async throws -> AppleIAPVerifyResult {
        guard case .verified(let transaction) = verification else { throw StoreError.unverified }
        do {
            let result = try await verifier.verify(signedTransaction: verification.jwsRepresentation, packageID: packageID)
            await transaction.finish()
            finishedTransactionIDs.insert(transaction.id)
            return result
        } catch {
            let apiError = error.asAPIError
            if let reason = apiError.appleIAPReason {
                // The server will never accept this one; keeping it would only retry forever.
                await transaction.finish()
                finishedTransactionIDs.insert(transaction.id)
                throw StoreError.rejected(reason: reason)
            }
            throw StoreError.notReported(apiError)
        }
    }

    /// Reports every current entitlement and every unfinished transaction. Call at launch, when
    /// the app returns to the foreground and after signing in; the server relies on this to link
    /// App Store notifications to the account, and treats repeats as duplicates.
    public func syncEntitlements() async -> SyncSummary {
        var summary = SyncSummary()
        guard isAuthorized() else { return summary }
        var seen = Set<UInt64>()
        var pending: [VerificationResult<Transaction>] = []
        for await verification in Transaction.currentEntitlements {
            if seen.insert(verification.unsafePayloadValue.id).inserted { pending.append(verification) }
        }
        for await verification in Transaction.unfinished {
            if seen.insert(verification.unsafePayloadValue.id).inserted { pending.append(verification) }
        }
        for verification in pending {
            guard isAuthorized() else { break }
            do {
                let result = try await report(verification)
                summary.reported += 1
                summary.plan = result.plan
            } catch let error as StoreError {
                switch error {
                case .notReported: summary.deferred += 1
                case .rejected:
                    summary.rejected += 1
                    if error.isLinkedToAnotherAccount { summary.linkedToAnotherAccount = true }
                case .unverified: break
                }
            } catch {
                summary.deferred += 1
            }
        }
        return summary
    }

    /// Asks the App Store for the account's purchases, then reports them.
    public func restore() async throws -> SyncSummary {
        try await AppStore.sync()
        return await syncEntitlements()
    }

    /// Starts listening for renewals, revocations, approved Ask to Buy purchases and purchases
    /// made outside the app. Idempotent.
    public func startListening() {
        guard updatesTask == nil else { return }
        updatesTask = Task { [weak self] in
            for await verification in Transaction.updates {
                guard let self else { return }
                guard self.isAuthorized() else { continue }
                if let result = try? await self.report(verification) {
                    self.onUpdate?(result)
                }
            }
        }
    }

    /// The subscription the App Store considers active for this Apple Account, if any.
    public func activeSubscriptionProductID() async -> String? {
        var best: (id: String, rank: Int)?
        for await verification in Transaction.currentEntitlements {
            guard case .verified(let transaction) = verification, transaction.revocationDate == nil,
                  transaction.productType == .autoRenewable else { continue }
            // The entitlement list can lag behind an expiry; the date on the transaction does not.
            if let expires = transaction.expirationDate, expires <= Date() { continue }
            let rank = StoreProductID.parse(transaction.productID)?.plan.rank ?? 0
            if best == nil || rank > best!.rank { best = (transaction.productID, rank) }
        }
        return best?.id
    }
}
#endif
