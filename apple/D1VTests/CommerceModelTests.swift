import XCTest
@testable import D1V

final class CommerceModelTests: XCTestCase {
    private func decode<T: Decodable>(_ type: T.Type, _ json: String) throws -> T {
        try Envelope.decode(T.self, from: Data(json.utf8))
    }

    private let catalogJSON = """
    {"code":0,"msg":"ok","data":[
      {"id":20,"name":"build-monthly","price":1900,"credit_cents":2000,"interval":"month","interval_count":1,"catalog_group":"build","marketing_tag":"","ios_product_id":""},
      {"id":21,"name":"build-yearly","price":19000,"credit_cents":24000,"interval":"year","interval_count":1,"catalog_group":"build","marketing_tag":"save","ios_product_id":""},
      {"id":22,"name":"launch-monthly","price":4900,"credit_cents":6000,"interval":"month","interval_count":1,"catalog_group":"launch","marketing_tag":"popular","ios_product_id":"custom.launch.monthly"},
      {"id":23,"name":"launch-yearly","price":49000,"credit_cents":72000,"interval":"year","interval_count":1,"catalog_group":"launch","marketing_tag":"save","ios_product_id":""},
      {"id":9,"name":"legacy-pack","price":500,"credit_cents":500,"interval":null,"catalog_group":"","marketing_tag":"","ios_product_id":""}
    ]}
    """

    func testPackagesMapToStoreProducts() throws {
        let packages = try decode([PlanPackage].self, catalogJSON)
        XCTAssertEqual(packages.count, 5)
        XCTAssertEqual(packages[0].plan, .build)
        XCTAssertEqual(packages[0].period, .monthly)
        // No ios_product_id on the server yet: fall back to the fixed id.
        XCTAssertEqual(packages[0].storeProductID, "ai.d1v.d1vaiapp.build.monthly")
        XCTAssertEqual(packages[1].storeProductID, "ai.d1v.d1vaiapp.build.yearly")
        // The server's id wins when present.
        XCTAssertEqual(packages[2].storeProductID, "custom.launch.monthly")
        XCTAssertEqual(packages[3].storeProductID, "ai.d1v.d1vaiapp.launch.yearly")
        XCTAssertNil(packages[4].plan)
        XCTAssertNil(packages[4].storeProductID)
        XCTAssertEqual(packages[1].creditUSD, 240)
    }

    func testProductIDParsing() {
        XCTAssertEqual(StoreProductID.all.count, 4)
        let parsed = StoreProductID.parse("ai.d1v.d1vaiapp.launch.yearly")
        XCTAssertEqual(parsed?.plan, .launch)
        XCTAssertEqual(parsed?.period, .yearly)
        XCTAssertNil(StoreProductID.parse("ai.d1v.d1vaiapp.free.monthly"))
        XCTAssertNil(StoreProductID.parse("com.other.build.monthly"))
        XCTAssertNil(StoreProductID.subscription(plan: .free, period: .monthly))
    }

    func testOffersSavingsAndMonthlyCredit() throws {
        let packages = try decode([PlanPackage].self, catalogJSON)
        let offers = packages.compactMap(PurchaseStore.webOffer)
        XCTAssertEqual(offers.count, 4)
        // $190 a year against 12 × $19 = $228 is 17% off; $490 against $588 is 17% too.
        XCTAssertEqual(offers.yearlySavingsPercent(for: .build), 17)
        XCTAssertEqual(offers.yearlySavingsPercent(for: .launch), 17)
        XCTAssertEqual(offers.bestYearlySavingsPercent, 17)
        XCTAssertEqual(offers.offer(.build, .monthly)?.creditPerMonthUSD, 20)
        XCTAssertEqual(offers.offer(.build, .yearly)?.creditPerMonthUSD, 20)
        XCTAssertEqual(offers.offer(.launch, .yearly)?.creditPerMonthUSD, 60)
        XCTAssertEqual(offers.offer(.launch, .monthly)?.price, 49)
    }

    func testNoSavingsWhenYearlyIsNotCheaper() {
        let format = Decimal.FormatStyle.Currency(code: "USD")
        let offers = [
            PlanOffer(plan: .build, period: .monthly, package: nil, productID: "m", displayPrice: "$10", price: 10, priceFormat: format),
            PlanOffer(plan: .build, period: .yearly, package: nil, productID: "y", displayPrice: "$120", price: 120, priceFormat: format),
        ]
        XCTAssertNil(offers.yearlySavingsPercent(for: .build))
        XCTAssertNil(offers.yearlySavingsPercent(for: .launch))
        XCTAssertNil(offers[0].creditPerMonthUSD)
    }

    func testPlanChange() {
        XCTAssertEqual(PlanChange.evaluate(target: .build, targetPeriod: .monthly, current: .free, currentPeriod: nil), .subscribe)
        XCTAssertEqual(PlanChange.evaluate(target: .launch, targetPeriod: .monthly, current: .build, currentPeriod: .monthly), .upgrade)
        XCTAssertEqual(PlanChange.evaluate(target: .launch, targetPeriod: .yearly, current: .build, currentPeriod: .yearly), .upgrade)
        XCTAssertEqual(PlanChange.evaluate(target: .build, targetPeriod: .yearly, current: .launch, currentPeriod: .monthly), .downgrade)
        XCTAssertEqual(PlanChange.evaluate(target: .build, targetPeriod: .yearly, current: .build, currentPeriod: .monthly), .switchPeriod)
        XCTAssertEqual(PlanChange.evaluate(target: .build, targetPeriod: .monthly, current: .build, currentPeriod: .monthly), .current)
        // A granted plan has no known period: the same tier is not offered again.
        XCTAssertEqual(PlanChange.evaluate(target: .launch, targetPeriod: .yearly, current: .launch, currentPeriod: nil), .current)
    }

    func testPlanFeaturesMatchThePlanTable() {
        XCTAssertEqual(Plan.free.features.maxProjects, 10)
        XCTAssertEqual(Plan.build.features.maxProjects, 200)
        XCTAssertEqual(Plan.launch.features.maxProjects, 2000)
        XCTAssertEqual(Plan.allCases.map(\.features.maxCloudComputers), [1, 3, 10])
        XCTAssertEqual(Plan.free.features.workspaceHoursPerMonth, 3)
        XCTAssertEqual(Plan.build.features.workspaceHoursPerMonth, 50)
        XCTAssertNil(Plan.launch.features.workspaceHoursPerMonth)
        XCTAssertTrue(Plan.free.features.hoursAreLimitedTime)
        XCTAssertTrue(Plan.build.features.hoursAreLimitedTime)
        XCTAssertFalse(Plan.launch.features.hoursAreLimitedTime)
        XCTAssertEqual([Plan.free, .build, .launch].map(\.features.storageGib), [5, 15, 50])
        XCTAssertEqual([Plan.free, .build, .launch].map(\.features.workspaceProfile), ["basic", "standard", "performance"])
    }

    func testVerifyResultAndRejectionReason() throws {
        let result = try decode(AppleIAPVerifyResult.self, """
        {"code":0,"msg":"ok","data":{"ok":true,"credited":true,"duplicate":false,"order_id":88,"plan":"launch",
        "expires_at":"2027-01-09T10:00:00","product_id":"ai.d1v.d1vaiapp.launch.monthly","transaction_id":"2000001",
        "environment":"Sandbox","state":"active","credit_usd":60.0}}
        """)
        XCTAssertEqual(result.plan, .launch)
        XCTAssertTrue(result.credited)
        XCTAssertEqual(result.orderId, 88)
        XCTAssertEqual(result.state, "active")

        XCTAssertThrowsError(try decode(AppleIAPVerifyResult.self, """
        {"code":40010,"msg":"apple_iap.transaction_claimed: This purchase is already linked to another account","data":null}
        """)) { error in
            let apiError = error.asAPIError
            XCTAssertEqual(apiError.businessCode, 40010)
            XCTAssertEqual(apiError.appleIAPReason, "transaction_claimed")
        }
        XCTAssertNil(APIError.business(code: 40010, message: "something else").appleIAPReason)
        XCTAssertNil(APIError.business(code: 400, message: "apple_iap.unknown_product: x").appleIAPReason)
        XCTAssertNil(APIError.transport(message: "offline").appleIAPReason)
    }

    func testOrdersAndIssuances() throws {
        let orders = try decode([OrderItem].self, """
        {"code":0,"msg":"ok","data":[
          {"id":31,"user_id":1,"package_info_id":21,"package_name":"build-yearly","package_price":19000,"package_currency":"usd",
           "package_interval":"year","order_type":"package","plan_status":"paid","created_at":"2026-12-01T08:00:00","subscription_canceled_at":null},
          {"id":-4,"package_name":"Top-up","package_price":2500,"package_currency":"usd","package_interval":null,"order_type":"topup","plan_status":"paid","created_at":"2026-11-02T08:00:00"}
        ]}
        """)
        XCTAssertEqual(orders[0].plan, .build)
        XCTAssertEqual(orders[0].period, .yearly)
        XCTAssertEqual(orders[0].amount, 190)
        XCTAssertEqual(orders[0].currency, "USD")
        XCTAssertTrue(orders[1].isTopUp)
        XCTAssertEqual(orders[1].amount, 25)
        XCTAssertNotNil(orders[0].createdDate)

        let issuances = try decode([CreditIssuance].self, """
        {"code":0,"msg":"ok","data":[
          {"id":5,"amount_usd":20.0,"direction":"credit","bucket":"expiring","source":"subscription","issued_at":"2026-12-01T00:00:00","expires_at":"2027-01-01T00:00:00","package_info_id":20},
          {"id":4,"amount_usd":25.0,"direction":"credit","bucket":"nonexpiring","source":"topup_checkout","issued_at":"2026-11-01T00:00:00","expires_at":null},
          {"id":3,"amount_usd":5.0,"direction":"credit","bucket":"nonexpiring","source":"admin_grant","issued_at":"2026-10-01T00:00:00"}
        ]}
        """)
        XCTAssertEqual(issuances.map(\.kind), [.subscription, .topUp, .gift])
        XCTAssertTrue(issuances[0].isExpiring)
        XCTAssertNotNil(issuances[0].expirationDate)
        XCTAssertNil(issuances[1].expirationDate)
    }

    func testUsageWithoutEnvelopeAndMonthlyTotals() throws {
        let usage = try decode(LLMUsage.self, """
        {"currency":"USD","projects":[
          {"project_id":"a","project_name":"A","archived":false,"total_cost_usd":3.5,"total_input_tokens":1000,"total_output_tokens":200,
           "monthly":[{"year":2026,"month":11,"total_cost_usd":1.5,"total_input_tokens":400,"total_output_tokens":80},
                      {"year":2026,"month":12,"total_cost_usd":2.0,"total_input_tokens":600,"total_output_tokens":120}]},
          {"project_id":"b","project_name":"B","archived":true,"total_cost_usd":1.0,"total_input_tokens":10,"total_output_tokens":5,
           "monthly":[{"year":2026,"month":12,"total_cost_usd":1.0,"total_input_tokens":10,"total_output_tokens":5}]},
          {"project_id":"c","project_name":"C","archived":false,"total_cost_usd":0,"total_input_tokens":0,"total_output_tokens":0,"monthly":[]}
        ]}
        """)
        XCTAssertEqual(usage.totalCostUSD, 4.5, accuracy: 0.0001)
        XCTAssertEqual(usage.rankedProjects.map(\.projectId), ["a", "b"])

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let now = calendar.date(from: DateComponents(year: 2027, month: 1, day: 15))!
        let totals = usage.monthlyTotals(months: 3, now: now)
        XCTAssertEqual(totals.map(\.id), [202611, 202612, 202701])
        XCTAssertEqual(totals.map(\.costUSD), [1.5, 3.0, 0])
    }

    func testProfileChangesOnlyIncludeEditedFields() {
        let original = UserProfile(picture: "p", companyName: "Acme", companyWebsite: "", industry: "Retail")
        var draft = original
        XCTAssertTrue(draft.changes(from: original).isEmpty)
        draft.companyWebsite = "https://acme.example.com"
        draft.industry = ""
        XCTAssertEqual(draft.changes(from: original), ["company_website": "https://acme.example.com", "industry": ""])
    }

    func testAPIKeyAndGitHubDecoding() throws {
        let created = try decode(CreatedAPIKey.self, """
        {"code":0,"msg":"ok","data":{"api_key":"d1v_sk_secret","item":{"id":7,"name":"CLI","key_prefix":"d1v_sk_ab","created_at":"2026-12-01T00:00:00",
        "last_used_at":null,"revoked_at":null,"origin":"oauth","origin_app_name":"Claude Code"}}}
        """)
        XCTAssertEqual(created.apiKey, "d1v_sk_secret")
        XCTAssertFalse(created.item.isRevoked)
        XCTAssertEqual(created.item.originAppName, "Claude Code")

        let connection = try decode(GitHubConnection.self, """
        {"code":0,"msg":"ok","data":{"configured":true,"connected":true,"token_valid":false,"github_login":"octo"}}
        """)
        XCTAssertEqual(connection.state, .needsReconnect)
    }

    func testServiceRequests() async throws {
        let transport = RecordingTransport()
        let api = APIClient(baseURL: URL(string: "https://api.d1v.ai")!, transport: transport, tokenBox: TokenBox("t"))
        let commerce = CommerceService(api: api)

        transport.body = #"{"code":0,"msg":"ok","data":{"app_account_token":"0f1e2d3c-4b5a-4978-8a6b-5c4d3e2f1a0b"}}"#
        let token = try await commerce.appleAccountToken()
        XCTAssertEqual(token.uuidString.lowercased(), "0f1e2d3c-4b5a-4978-8a6b-5c4d3e2f1a0b")
        XCTAssertEqual(transport.last?.url?.path, "/api/package_order/apple-iap/account-token")

        transport.body = #"{"code":0,"msg":"ok","data":{"ok":true,"plan":"build","duplicate":true}}"#
        let verified = try await commerce.verifyApplePurchase(signedTransaction: "a.b.c", packageID: 20)
        XCTAssertTrue(verified.duplicate)
        var sent = try XCTUnwrap(transport.lastJSON)
        XCTAssertEqual(sent["signed_transaction"] as? String, "a.b.c")
        XCTAssertEqual(sent["package_id"] as? Int, 20)
        _ = try await commerce.verifyApplePurchase(signedTransaction: "a.b.c", packageID: nil)
        sent = try XCTUnwrap(transport.lastJSON)
        XCTAssertNil(sent["package_id"])

        transport.body = #"{"code":0,"msg":"ok","data":{"url":"https://checkout.stripe.com/c/pay/x"}}"#
        let url = try await commerce.webCheckoutURL(packageID: 22)
        XCTAssertEqual(url.host, "checkout.stripe.com")
        sent = try XCTUnwrap(transport.lastJSON)
        XCTAssertEqual(sent["package_id"] as? Int, 22)
        XCTAssertEqual(sent["success_url"] as? String, "d1vai://plan?checkout=success")
        XCTAssertEqual(sent["cancel_url"] as? String, "d1vai://plan?checkout=cancel")

        transport.body = #"{"code":0,"msg":"ok","data":null}"#
        let account = AccountService(api: api)
        try await account.deleteAccount(code: "123456")
        XCTAssertEqual(transport.last?.httpMethod, "DELETE")
        XCTAssertEqual(transport.last?.url?.path, "/api/user/account")
        XCTAssertEqual(try XCTUnwrap(transport.lastJSON)["code"] as? String, "123456")

        try await account.sendEmailCode(to: "a@b.co", hasEmail: true)
        XCTAssertEqual(transport.last?.url?.path, "/api/user/email/change/send")
        XCTAssertEqual(try XCTUnwrap(transport.lastJSON)["new_email"] as? String, "a@b.co")
        try await account.sendEmailCode(to: "a@b.co", hasEmail: false)
        XCTAssertEqual(transport.last?.url?.path, "/api/user/bind-email/send")
    }

    @MainActor
    func testCheckoutReturnDeepLink() {
        let api = APIClient(baseURL: URL(string: "https://api.d1v.ai")!, transport: RecordingTransport(), tokenBox: TokenBox("t"))
        let store = PurchaseStore(api: api, membership: MembershipStore(api: api), mode: .web) { true }
        XCTAssertFalse(store.handleCheckoutReturn(URL(string: "d1vai://plan")!))
        XCTAssertFalse(store.handleCheckoutReturn(URL(string: "d1vai://projects?checkout=success")!))
        XCTAssertFalse(store.handleCheckoutReturn(URL(string: "https://plan?checkout=success")!))
        XCTAssertTrue(store.handleCheckoutReturn(URL(string: "d1vai://plan?checkout=cancel")!))
        XCTAssertEqual(store.checkoutReturn, .cancel)
        XCTAssertTrue(store.handleCheckoutReturn(URL(string: "d1vai://plan?checkout=success")!))
        XCTAssertEqual(store.checkoutReturn, .success)
    }
}

/// Answers every request with `body` and remembers what was sent.
final class RecordingTransport: HTTPTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var _body = #"{"code":0,"msg":"ok","data":null}"#
    private var _requests: [URLRequest] = []

    var body: String {
        get { lock.lock(); defer { lock.unlock() }; return _body }
        set { lock.lock(); _body = newValue; lock.unlock() }
    }

    var last: URLRequest? {
        lock.lock(); defer { lock.unlock() }
        return _requests.last
    }

    var lastJSON: [String: Any]? {
        guard let data = last?.httpBody else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    private func record(_ request: URLRequest) -> String {
        lock.lock(); defer { lock.unlock() }
        _requests.append(request)
        return _body
    }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let body = record(request)
        let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
        return (Data(body.utf8), response)
    }
}
