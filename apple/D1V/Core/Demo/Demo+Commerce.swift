#if DEBUG
import Foundation

/// Demo fixtures for plans, wallet history, orders, usage and the account screens.
///
/// Extra launch arguments: `-demoPlanSource grant|subscription` changes how the plan was obtained,
/// `-demoPlanNoEnd 1` removes the end date of a granted plan.
public enum DemoCommerce {
    private final class State: @unchecked Sendable {
        let lock = NSLock()
        var planOverride: Plan?
        var apiKeys: [JSONValue] = DemoCommerce.initialAPIKeys
        var keyCounter = 100
        var gitHubConnected = true
        var profile: [String: JSONValue] = [
            "company_name": "Bloom Studio", "company_website": "https://bloom.example.com", "industry": "Retail", "picture": "",
        ]
    }

    private static let state = State()

    /// Demo purchase: the next membership request reports this plan.
    public static func setPlan(_ plan: Plan) {
        state.lock.lock(); state.planOverride = plan; state.lock.unlock()
        installMembershipOverride()
    }

    private static var source: String? {
        UserDefaults.standard.string(forKey: "demoPlanSource")?.lowercased()
    }

    private static func json<T: Encodable>(_ value: T) -> JSONValue {
        guard let data = try? JSONEncoder().encode(value),
              let json = try? JSONDecoder().decode(JSONValue.self, from: data) else { return .null }
        return json
    }

    private static func iso(daysAgo days: Double) -> String {
        ISO8601DateFormatter().string(from: Date().addingTimeInterval(-days * 86_400))
    }

    private static func installMembershipOverride(on server: DemoServer = .shared) {
        server.register(.get, "/api/user/membership") { _ in
            state.lock.lock(); let override = state.planOverride; state.lock.unlock()
            var membership = DemoData.membership(plan: override ?? DemoMode.plan, projects: DemoData.projects.count)
            if override == nil, let source, membership.plan != .free {
                membership.source = source
                if UserDefaults.standard.bool(forKey: "demoPlanNoEnd") { membership.expiresAt = nil }
            }
            return json(membership)
        }
    }

    public static func install(on server: DemoServer = .shared) {
        if source != nil { installMembershipOverride(on: server) }

        server.register(.get, "/api/package_info/package_info", json: """
        [
          {"id": 20, "name": "build-monthly", "price": 1900, "credit_cents": 1900, "interval": "month", "interval_count": 1, "catalog_group": "build", "marketing_tag": "", "ios_product_id": ""},
          {"id": 21, "name": "build-yearly", "price": 19000, "credit_cents": 22800, "interval": "year", "interval_count": 1, "catalog_group": "build", "marketing_tag": "save", "ios_product_id": ""},
          {"id": 22, "name": "launch-monthly", "price": 4900, "credit_cents": 4900, "interval": "month", "interval_count": 1, "catalog_group": "launch", "marketing_tag": "popular", "ios_product_id": ""},
          {"id": 23, "name": "launch-yearly", "price": 49000, "credit_cents": 58800, "interval": "year", "interval_count": 1, "catalog_group": "launch", "marketing_tag": "save", "ios_product_id": ""}
        ]
        """)

        server.register(.get, "/api/wallet/credit-issuances") { _ in
            [
                ["id": 5, "amount_usd": 19, "direction": "credit", "bucket": "expiring", "source": "subscription", "issued_at": .string(iso(daysAgo: 8)), "expires_at": "2027-01-01T00:00:00Z"],
                ["id": 4, "amount_usd": 5, "direction": "credit", "bucket": "nonexpiring", "source": "admin_grant", "issued_at": .string(iso(daysAgo: 21)), "expires_at": nil],
                ["id": 3, "amount_usd": 19, "direction": "credit", "bucket": "expiring", "source": "subscription", "issued_at": .string(iso(daysAgo: 38)), "expires_at": .string(iso(daysAgo: 8))],
                ["id": 2, "amount_usd": 25, "direction": "credit", "bucket": "nonexpiring", "source": "topup", "issued_at": .string(iso(daysAgo: 60)), "expires_at": nil],
                ["id": 1, "amount_usd": 2, "direction": "credit", "bucket": "nonexpiring", "source": "signup_bonus", "issued_at": .string(iso(daysAgo: 92)), "expires_at": nil],
            ]
        }

        server.register(.get, "/api/package_order/my-orders") { _ in
            state.lock.lock(); let plan = state.planOverride ?? DemoMode.plan; state.lock.unlock()
            var orders: [JSONValue] = []
            if plan != .free {
                let price = plan == .launch ? 4900 : 1900
                orders.append(["id": 31, "package_name": .string("\(plan.rawValue)-monthly"), "package_price": .number(Double(price)), "package_currency": "usd", "package_interval": "month", "order_type": "package", "plan_status": "paid", "created_at": .string(iso(daysAgo: 8))])
                orders.append(["id": 27, "package_name": .string("\(plan.rawValue)-monthly"), "package_price": .number(Double(price)), "package_currency": "usd", "package_interval": "month", "order_type": "package", "plan_status": "paid", "created_at": .string(iso(daysAgo: 38))])
            }
            orders.append(["id": -2, "package_name": "Top-up", "package_price": 2500, "package_currency": "usd", "package_interval": nil, "order_type": "topup", "plan_status": "paid", "created_at": .string(iso(daysAgo: 60))])
            return .array(orders)
        }

        server.register(.get, "/api/billing/usage") { request in
            let months = max(1, min(36, Int(request.query["months"] ?? "") ?? 12))
            let calendar = Calendar(identifier: .gregorian)
            let now = calendar.dateComponents([.year, .month], from: Date())
            let base = (now.year ?? 2026) * 12 + (now.month ?? 12) - 1
            func project(_ id: String, _ name: String, scale: Double, archived: Bool = false) -> JSONValue {
                var monthly: [JSONValue] = []
                var total = 0.0, input = 0, output = 0
                for back in (0..<min(months, 7)).reversed() {
                    let index = base - back
                    let wave = 0.55 + 0.45 * abs(sin(Double(index) * 1.3 + scale))
                    let cost = (scale * wave * 100).rounded() / 100
                    let tokensIn = Int(cost * 310_000), tokensOut = Int(cost * 42_000)
                    total += cost; input += tokensIn; output += tokensOut
                    monthly.append(["year": .number(Double(index / 12)), "month": .number(Double(index % 12 + 1)), "total_cost_usd": .number(cost), "total_input_tokens": .number(Double(tokensIn)), "total_output_tokens": .number(Double(tokensOut))])
                }
                return ["project_id": .string(id), "project_name": .string(name), "archived": .bool(archived), "monthly": .array(monthly),
                        "total_cost_usd": .number((total * 100).rounded() / 100), "total_input_tokens": .number(Double(input)), "total_output_tokens": .number(Double(output))]
            }
            return ["currency": "USD", "projects": [
                project("demo-1", "Bloom Florist", scale: 6.4),
                project("demo-2", "Trailhead", scale: 3.1),
                project("demo-3", "Ledgerly", scale: 1.7),
                project("demo-6", "Launch Countdown", scale: 0.4, archived: true),
            ]]
        }

        installAccount(on: server)
    }

    // MARK: - Account

    private static let initialAPIKeys: [JSONValue] = [
        ["id": 12, "name": "MacBook CLI", "key_prefix": "d1v_sk_9f2c", "created_at": .string(iso(daysAgo: 40)), "last_used_at": .string(iso(daysAgo: 0.1)), "revoked_at": nil, "origin": "user"],
        ["id": 9, "name": "CI deploy", "key_prefix": "d1v_sk_41ab", "created_at": .string(iso(daysAgo: 120)), "last_used_at": .string(iso(daysAgo: 3)), "revoked_at": nil, "origin": "user"],
        ["id": 7, "name": "Claude Code", "key_prefix": "d1v_sk_c07e", "created_at": .string(iso(daysAgo: 200)), "last_used_at": nil, "revoked_at": nil, "origin": "oauth", "origin_app_name": "Claude Code"],
    ]

    private static func installAccount(on server: DemoServer) {
        server.register(.get, "/api/user/info") { _ in
            state.lock.lock(); defer { state.lock.unlock() }
            guard case .object(var user) = json(DemoData.user) else { return .null }
            for (key, value) in state.profile { user[key] = value }
            return .object(user)
        }
        server.register(.put, "/api/user/info") { request in
            state.lock.lock(); defer { state.lock.unlock() }
            if case .object(let body) = request.body ?? .null {
                for (key, value) in body { state.profile[key] = value }
            }
            return nil
        }
        server.register(.post, "/api/upload/pic") { _ in "https://example.com/demo-avatar.png" }
        for path in ["/api/user/email/change/send", "/api/user/email/change/confirm", "/api/user/bind-email/send",
                     "/api/user/bind-email/confirm", "/api/user/password/set", "/api/user/account/delete/send"] {
            server.register(.post, path) { _ in nil }
        }
        server.register(.delete, "/api/user/account") { request in
            guard request.body?["code"]?.stringValue == "123456" else {
                throw APIError.business(code: 400, message: "invalid or expired code")
            }
            return ["deleted": true]
        }

        server.register(.get, "/api/user/api-keys") { _ in
            state.lock.lock(); defer { state.lock.unlock() }
            return .array(state.apiKeys)
        }
        server.register(.post, "/api/user/api-keys") { request in
            state.lock.lock(); defer { state.lock.unlock() }
            state.keyCounter += 1
            let prefix = "d1v_sk_\(String(state.keyCounter, radix: 16))d"
            let item: JSONValue = ["id": .number(Double(state.keyCounter)), "name": .string(request.body?["name"]?.stringValue ?? "Key"),
                                   "key_prefix": .string(prefix), "created_at": .string(iso(daysAgo: 0)), "last_used_at": nil, "revoked_at": nil, "origin": "user"]
            state.apiKeys.insert(item, at: 0)
            return ["api_key": .string("\(prefix)_demo0000000000000000000000000000"), "item": item]
        }
        server.register(.delete, "/api/user/api-keys/{id}") { _ in nil }
        server.register(.delete, "/api/user/api-keys/{id}/permanent") { request in
            state.lock.lock(); defer { state.lock.unlock() }
            state.apiKeys.removeAll { $0["id"]?.stringValue == request.params["id"] }
            return ["deleted": true]
        }

        server.register(.get, "/api/github-app/status") { _ in
            state.lock.lock(); defer { state.lock.unlock() }
            return ["configured": true, "connected": .bool(state.gitHubConnected), "token_valid": .bool(state.gitHubConnected),
                    "github_login": state.gitHubConnected ? "avery-dev" : nil, "github_name": state.gitHubConnected ? "Avery Chen" : nil]
        }
        server.register(.delete, "/api/github-app/disconnect") { _ in
            state.lock.lock(); state.gitHubConnected = false; state.lock.unlock()
            return ["deleted": true]
        }

        server.register(.get, "/api/user/invitations") { _ in
            json([
                User(id: 2101, slug: "mina", email: "mina@example.com"),
                User(id: 2102, slug: "jonas-k", email: "jonas@example.com"),
                User(id: 2103, email: "priya@example.com"),
            ])
        }
    }
}
#endif
