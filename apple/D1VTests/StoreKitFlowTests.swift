#if !DIRECT_DISTRIBUTION
import StoreKit
import StoreKitTest
import XCTest
@testable import D1V

/// Stands in for the server: records what it was asked to verify and answers as configured.
private final class MockVerifier: PurchaseVerifying, @unchecked Sendable {
    struct Call: Equatable {
        let productID: String
        let transactionID: String
        let appAccountToken: String?
        let packageID: Int?
    }

    private let lock = NSLock()
    private var _calls: [Call] = []
    private var _failure: APIError?
    let token = UUID()

    var calls: [Call] {
        lock.lock(); defer { lock.unlock() }
        return _calls
    }

    /// When set, every verification fails with this error.
    var failure: APIError? {
        get { lock.lock(); defer { lock.unlock() }; return _failure }
        set { lock.lock(); _failure = newValue; lock.unlock() }
    }

    private func record(_ call: Call) -> (duplicate: Bool, failure: APIError?) {
        lock.lock(); defer { lock.unlock() }
        let duplicate = _calls.contains { $0.transactionID == call.transactionID }
        _calls.append(call)
        return (duplicate, _failure)
    }

    func accountToken() async throws -> UUID { token }

    func verify(signedTransaction: String, packageID: Int?) async throws -> AppleIAPVerifyResult {
        let payload = try MockVerifier.payload(of: signedTransaction)
        let productID = payload["productId"] as? String ?? ""
        let transactionID = payload["transactionId"] as? String ?? ""
        let call = Call(productID: productID, transactionID: transactionID,
                        appAccountToken: (payload["appAccountToken"] as? String)?.lowercased(), packageID: packageID)
        let (duplicate, failure) = record(call)
        if let failure { throw failure }
        return AppleIAPVerifyResult(
            credited: !duplicate, duplicate: duplicate, plan: StoreProductID.parse(productID)?.plan ?? .free,
            productId: productID, transactionId: transactionID, environment: payload["environment"] as? String ?? ""
        )
    }

    /// The claims of a JWS, without checking the signature (the real server does that).
    static func payload(of jws: String) throws -> [String: Any] {
        let parts = jws.split(separator: ".")
        guard parts.count == 3 else { throw APIError.decoding(message: "not a JWS") }
        var base64 = parts[1].replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while base64.count % 4 != 0 { base64.append("=") }
        guard let data = Data(base64Encoded: base64),
              let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw APIError.decoding(message: "bad payload")
        }
        return json
    }
}

/// Runs real StoreKit 2 purchases against `D1V.storekit` with a mock server.
@MainActor
final class StoreKitFlowTests: XCTestCase {
    private var session: SKTestSession!
    private var verifier: MockVerifier!
    private var coordinator: StoreKitCoordinator!

    private let buildMonthly = "ai.d1v.d1vaiapp.build.monthly"
    private let launchMonthly = "ai.d1v.d1vaiapp.launch.monthly"

    override func setUp() async throws {
        session = try SKTestSession(configurationFileNamed: "D1V")
        session.resetToDefaultState()
        session.disableDialogs = true
        session.clearTransactions()
        // Clearing is not instant on every platform; don't let a previous test's purchase leak in.
        for _ in 0..<40 {
            var leftovers = 0
            for await verification in Transaction.unfinished {
                leftovers += 1
                await verification.unsafePayloadValue.finish()
            }
            for await _ in Transaction.currentEntitlements { leftovers += 1 }
            if leftovers == 0 { break }
            session.clearTransactions()
            try await Task.sleep(for: .milliseconds(250))
        }
        verifier = MockVerifier()
        coordinator = StoreKitCoordinator(verifier: verifier)
    }

    override func tearDown() async throws {
        session.clearTransactions()
        session = nil
        coordinator = nil
        verifier = nil
    }

    private func product(_ id: String) async throws -> Product {
        let products = try await coordinator.products(for: [id])
        return try XCTUnwrap(products.first, "Product \(id) is missing from D1V.storekit")
    }

    /// Checks StoreKit's own list of unfinished transactions, polling because `finish()` takes a
    /// moment to show. On macOS the test session's list lags unpredictably in both directions, so
    /// there the check relies on what the coordinator finished.
    private func assertUnfinished(_ expected: Int, _ message: String = "", line: UInt = #line) async {
        #if os(iOS)
        var count = -1
        for _ in 0..<40 {
            count = 0
            for await _ in Transaction.unfinished { count += 1 }
            if count == expected { break }
            try? await Task.sleep(for: .milliseconds(250))
        }
        XCTAssertEqual(count, expected, message, line: line)
        #endif
    }

    private func transactionIDs(_ calls: [MockVerifier.Call]) -> Set<UInt64> {
        Set(calls.compactMap { UInt64($0.transactionID) })
    }

    func testConfigurationHasFourPlansAtTheExpectedPrices() async throws {
        let products = try await coordinator.products(for: StoreProductID.all)
        let prices = Dictionary(uniqueKeysWithValues: products.map { ($0.id, $0.price) })
        XCTAssertEqual(prices, [
            "ai.d1v.d1vaiapp.build.monthly": 19, "ai.d1v.d1vaiapp.build.yearly": 190,
            "ai.d1v.d1vaiapp.launch.monthly": 49, "ai.d1v.d1vaiapp.launch.yearly": 490,
        ])
        XCTAssertEqual(Set(products.compactMap { $0.subscription?.subscriptionGroupID }).count, 1)
        XCTAssertTrue(products.allSatisfy { !$0.displayPrice.isEmpty })
    }

    func testPurchaseIsReportedThenFinished() async throws {
        let outcome = try await coordinator.purchase(try await product(buildMonthly), packageID: 20)
        guard case .purchased(let result) = outcome else { return XCTFail("Expected a purchase, got \(outcome)") }
        XCTAssertEqual(result.plan, .build)
        XCTAssertFalse(result.duplicate)

        XCTAssertEqual(verifier.calls.count, 1)
        XCTAssertEqual(verifier.calls.first?.productID, buildMonthly)
        XCTAssertEqual(verifier.calls.first?.packageID, 20)
        // The purchase carries the account token the server handed out.
        XCTAssertEqual(verifier.calls.first?.appAccountToken, verifier.token.uuidString.lowercased())

        XCTAssertEqual(coordinator.finishedTransactionIDs, transactionIDs(verifier.calls))
        await assertUnfinished(0, "The transaction is finished once the server accepted it")
        let active = await coordinator.activeSubscriptionProductID()
        XCTAssertEqual(active, buildMonthly)
    }

    func testServerOutageKeepsTheTransactionAndRetriesLater() async throws {
        verifier.failure = .transport(message: "offline")
        do {
            _ = try await coordinator.purchase(try await product(buildMonthly), packageID: 20)
            XCTFail("Expected the report to fail")
        } catch let error as StoreError {
            XCTAssertEqual(error, .notReported(.transport(message: "offline")))
        }
        XCTAssertTrue(coordinator.finishedTransactionIDs.isEmpty)
        await assertUnfinished(1, "Not finished while the server hasn't confirmed it")

        // A 5xx is no better than being offline.
        verifier.failure = .http(status: 503, message: "")
        var summary = await coordinator.syncEntitlements()
        XCTAssertEqual(summary.reported, 0)
        XCTAssertEqual(summary.deferred, 1)
        XCTAssertTrue(coordinator.finishedTransactionIDs.isEmpty)
        await assertUnfinished(1)

        // Next launch, the server is back.
        verifier.failure = nil
        summary = await coordinator.syncEntitlements()
        XCTAssertEqual(summary.reported, 1)
        XCTAssertEqual(summary.deferred, 0)
        XCTAssertEqual(summary.plan, .build)
        XCTAssertEqual(coordinator.finishedTransactionIDs, transactionIDs(verifier.calls))
        await assertUnfinished(0)
    }

    func testPermanentRejectionFinishesTheTransaction() async throws {
        verifier.failure = .business(code: 40010, message: "apple_iap.transaction_claimed: This purchase is already linked to another account")
        do {
            _ = try await coordinator.purchase(try await product(buildMonthly), packageID: 20)
            XCTFail("Expected a rejection")
        } catch let error as StoreError {
            XCTAssertEqual(error, .rejected(reason: "transaction_claimed"))
            XCTAssertTrue(error.isLinkedToAnotherAccount)
        }
        XCTAssertEqual(coordinator.finishedTransactionIDs, transactionIDs(verifier.calls))
        await assertUnfinished(0, "A transaction the server will never accept must not be retried forever")

        let summary = await coordinator.syncEntitlements()
        XCTAssertEqual(summary.rejected, 1)
        XCTAssertTrue(summary.linkedToAnotherAccount)
    }

    func testEveryLaunchReportsCurrentEntitlementsAgain() async throws {
        _ = try await coordinator.purchase(try await product(buildMonthly), packageID: 20)
        // A fresh coordinator is what a new launch looks like.
        let relaunched = StoreKitCoordinator(verifier: verifier)
        let summary = await relaunched.syncEntitlements()
        XCTAssertEqual(summary.reported, 1)
        XCTAssertEqual(summary.plan, .build)
        XCTAssertEqual(verifier.calls.count, 2)
        XCTAssertNil(verifier.calls.last?.packageID)
    }

    func testRestoreReportsPurchasesMadeOutsideTheApp() async throws {
        // Bought on another device or from the App Store: the app never saw this purchase.
        try await session.buyProduct(identifier: launchMonthly)
        XCTAssertTrue(verifier.calls.isEmpty)
        // The outside purchase reaches the app a moment later.
        var visible = await coordinator.activeSubscriptionProductID()
        for _ in 0..<40 where visible == nil {
            try await Task.sleep(for: .milliseconds(250))
            visible = await coordinator.activeSubscriptionProductID()
        }
        XCTAssertEqual(visible, launchMonthly)

        let summary = await coordinator.syncEntitlements()
        XCTAssertEqual(summary.reported, 1)
        XCTAssertEqual(summary.plan, .launch)
        XCTAssertEqual(verifier.calls.first?.productID, launchMonthly)
        XCTAssertEqual(coordinator.finishedTransactionIDs, transactionIDs(verifier.calls))
        await assertUnfinished(0)
    }

    func testNothingIsReportedWhileSignedOut() async throws {
        try await session.buyProduct(identifier: buildMonthly)
        coordinator.isAuthorized = { false }
        let summary = await coordinator.syncEntitlements()
        XCTAssertEqual(summary, StoreKitCoordinator.SyncSummary())
        XCTAssertTrue(verifier.calls.isEmpty)
        XCTAssertTrue(coordinator.finishedTransactionIDs.isEmpty)
        await assertUnfinished(1, "Left for whoever signs in next")
    }

    func testUpgradeWithinTheGroupReplacesTheEntitlement() async throws {
        _ = try await coordinator.purchase(try await product(buildMonthly), packageID: 20)
        let outcome = try await coordinator.purchase(try await product(launchMonthly), packageID: 22)
        guard case .purchased(let result) = outcome else { return XCTFail("Expected a purchase, got \(outcome)") }
        XCTAssertEqual(result.plan, .launch)
        let active = await coordinator.activeSubscriptionProductID()
        XCTAssertEqual(active, launchMonthly, "Launch ranks above Build in the group, so the upgrade is immediate")
    }

    func testExpiredSubscriptionIsNoLongerAnEntitlement() async throws {
        _ = try await coordinator.purchase(try await product(buildMonthly), packageID: 20)
        var active = await coordinator.activeSubscriptionProductID()
        XCTAssertEqual(active, buildMonthly)

        // Without this the test session renews the subscription the moment it expires.
        let transactionID = try XCTUnwrap(verifier.calls.first.flatMap { UInt($0.transactionID) })
        try session.disableAutoRenewForTransaction(identifier: transactionID)
        try session.expireSubscription(productIdentifier: buildMonthly)

        // The test session applies the expiry asynchronously.
        let info = try await product(buildMonthly).subscription
        let subscription = try XCTUnwrap(info)
        var state: Product.SubscriptionInfo.RenewalState?
        for _ in 0..<40 {
            state = try await subscription.status.first?.state
            if state == .expired { break }
            try await Task.sleep(for: .milliseconds(250))
        }
        XCTAssertEqual(state, .expired)
        active = await coordinator.activeSubscriptionProductID()
        XCTAssertNil(active)
    }

    func testRefundRemovesTheEntitlementAndIsReported() async throws {
        _ = try await coordinator.purchase(try await product(buildMonthly), packageID: 20)
        let transactionID = try XCTUnwrap(verifier.calls.first?.transactionID)

        let reported = expectation(description: "The revoked transaction is reported")
        reported.assertForOverFulfill = false
        coordinator.onUpdate = { result in
            if result.transactionId == transactionID { reported.fulfill() }
        }
        coordinator.startListening()
        try session.refundTransaction(identifier: try XCTUnwrap(UInt(transactionID)))

        var active = await coordinator.activeSubscriptionProductID()
        for _ in 0..<40 where active != nil {
            try await Task.sleep(for: .milliseconds(250))
            active = await coordinator.activeSubscriptionProductID()
        }
        XCTAssertNil(active, "A refunded subscription is no longer an entitlement")

        // Whether the test session replays a refund through `Transaction.updates` depends on the
        // OS (iOS 26 does; macOS and the iOS 27 simulator do not). The server learns about refunds
        // from App Store Server Notifications either way, so the replay is checked only when it comes.
        if await XCTWaiter().fulfillment(of: [reported], timeout: 5) == .completed {
            XCTAssertEqual(verifier.calls.last?.transactionID, transactionID)
        }
    }
}
#endif
