import Foundation

/// How often a subscription renews.
public enum BillingPeriod: String, Codable, CaseIterable, Identifiable, Sendable {
    case monthly, yearly

    public var id: String { rawValue }

    /// Months covered by one renewal.
    public var months: Int { self == .yearly ? 12 : 1 }
}

/// What each plan includes. Mirrors `docs/architecture/plans-and-entitlements.md`; the live limits
/// for the signed-in user always come from `GET /api/user/membership`.
public struct PlanFeatures: Equatable, Sendable {
    public let plan: Plan
    public let maxProjects: Int
    /// `nil` means unlimited.
    public let workspaceHoursPerMonth: Int?
    /// True while the hour allowance is a limited-time offer that may change.
    public let hoursAreLimitedTime: Bool
    public let workspaceProfile: String
    public let storageGib: Int
    public let customDomains: Bool
    public let prioritySupport: Bool

    public static func features(for plan: Plan) -> PlanFeatures {
        switch plan {
        case .free:
            return PlanFeatures(plan: .free, maxProjects: 10, workspaceHoursPerMonth: 3, hoursAreLimitedTime: true,
                                workspaceProfile: "basic", storageGib: 5, customDomains: false, prioritySupport: false)
        case .build:
            return PlanFeatures(plan: .build, maxProjects: 200, workspaceHoursPerMonth: 50, hoursAreLimitedTime: true,
                                workspaceProfile: "standard", storageGib: 15, customDomains: true, prioritySupport: false)
        case .launch:
            return PlanFeatures(plan: .launch, maxProjects: 2000, workspaceHoursPerMonth: nil, hoursAreLimitedTime: false,
                                workspaceProfile: "performance", storageGib: 50, customDomains: true, prioritySupport: true)
        }
    }
}

extension Plan {
    /// Order within the subscription group: a higher rank is an upgrade.
    public var rank: Int {
        switch self {
        case .free: return 0
        case .build: return 1
        case .launch: return 2
        }
    }

    public var features: PlanFeatures { PlanFeatures.features(for: self) }
}

/// A subscription package, from `GET /api/package_info/package_info?public_only=true`.
public struct PlanPackage: Codable, Equatable, Identifiable, Sendable {
    public var id: Int
    /// `build-monthly`, `launch-yearly`, …
    public var name: String
    /// Web price in cents (USD). App Store builds show the StoreKit price instead.
    public var price: Int
    public var creditCents: Int
    public var interval: String?
    public var intervalCount: Int?
    public var catalogGroup: String
    public var marketingTag: String
    public var iosProductId: String
    public var isContactOnly: Bool

    private enum CodingKeys: String, CodingKey {
        case id, name, price, interval
        case creditCents = "credit_cents"
        case intervalCount = "interval_count"
        case catalogGroup = "catalog_group"
        case marketingTag = "marketing_tag"
        case iosProductId = "ios_product_id"
        case isContactOnly = "is_contact_only"
    }

    public init(id: Int, name: String, price: Int, creditCents: Int, interval: String?, intervalCount: Int? = 1,
                catalogGroup: String = "", marketingTag: String = "", iosProductId: String = "", isContactOnly: Bool = false) {
        self.id = id
        self.name = name
        self.price = price
        self.creditCents = creditCents
        self.interval = interval
        self.intervalCount = intervalCount
        self.catalogGroup = catalogGroup
        self.marketingTag = marketingTag
        self.iosProductId = iosProductId
        self.isContactOnly = isContactOnly
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = c.lenientInt(.id) ?? 0
        name = c.lenientString(.name) ?? ""
        price = c.lenientInt(.price) ?? 0
        creditCents = c.lenientInt(.creditCents) ?? 0
        interval = c.lenientString(.interval)
        intervalCount = c.lenientInt(.intervalCount)
        catalogGroup = c.lenientString(.catalogGroup) ?? ""
        marketingTag = c.lenientString(.marketingTag) ?? ""
        iosProductId = c.lenientString(.iosProductId) ?? ""
        isContactOnly = c.lenientBool(.isContactOnly) ?? false
    }

    /// The paid plan this package belongs to; `nil` for anything that is not Build or Launch.
    public var plan: Plan? {
        let group = catalogGroup.lowercased()
        let candidate = Plan(rawValue: group) ?? Plan(rawValue: name.lowercased().split(separator: "-").first.map(String.init) ?? "")
        guard let candidate, candidate != .free else { return nil }
        return candidate
    }

    public var period: BillingPeriod? {
        switch (interval ?? "").lowercased() {
        case "month": return (intervalCount ?? 1) >= 12 ? .yearly : .monthly
        case "year": return .yearly
        default:
            let lowered = name.lowercased()
            if lowered.hasSuffix("yearly") || lowered.hasSuffix("annual") { return .yearly }
            if lowered.hasSuffix("monthly") { return .monthly }
            return nil
        }
    }

    /// Wallet credit included with every renewal, in USD.
    public var creditUSD: Decimal { Decimal(creditCents) / 100 }

    /// Web price in USD.
    public var priceUSD: Decimal { Decimal(price) / 100 }

    /// The App Store product for this package: the server's `ios_product_id`, or the fixed id
    /// derived from the plan and period while the server has none.
    public var storeProductID: String? {
        let explicit = iosProductId.trimmingCharacters(in: .whitespaces)
        if !explicit.isEmpty { return explicit }
        guard let plan, let period else { return nil }
        return StoreProductID.subscription(plan: plan, period: period)
    }
}

/// App Store product identifiers of the "D1V Plans" subscription group.
public enum StoreProductID {
    public static let prefix = "ai.d1v.d1vaiapp"

    public static func subscription(plan: Plan, period: BillingPeriod) -> String? {
        guard plan != .free else { return nil }
        return "\(prefix).\(plan.rawValue).\(period.rawValue)"
    }

    public static let all: [String] = [Plan.build, Plan.launch].flatMap { plan in
        BillingPeriod.allCases.compactMap { subscription(plan: plan, period: $0) }
    }

    /// Plan and period encoded in one of the fixed product ids.
    public static func parse(_ productID: String) -> (plan: Plan, period: BillingPeriod)? {
        guard productID.hasPrefix(prefix + ".") else { return nil }
        let parts = productID.dropFirst(prefix.count + 1).split(separator: ".").map(String.init)
        guard parts.count == 2, let plan = Plan(rawValue: parts[0]), plan != .free,
              let period = BillingPeriod(rawValue: parts[1]) else { return nil }
        return (plan, period)
    }
}

/// One paid plan at one billing period, ready to show on the paywall.
public struct PlanOffer: Identifiable, Equatable, Sendable {
    public let plan: Plan
    public let period: BillingPeriod
    /// Backend package; `nil` only when the catalog could not be matched to the product.
    public let package: PlanPackage?
    /// App Store product id (also set for web offers, where it only serves as an identifier).
    public let productID: String
    /// Localized price from StoreKit, or the web price in direct builds.
    public let displayPrice: String
    public let price: Decimal
    /// Formats other amounts (per-month equivalent) in the same currency as `displayPrice`.
    public let priceFormat: Decimal.FormatStyle.Currency

    public var id: String { productID }

    public init(plan: Plan, period: BillingPeriod, package: PlanPackage?, productID: String, displayPrice: String,
                price: Decimal, priceFormat: Decimal.FormatStyle.Currency) {
        self.plan = plan
        self.period = period
        self.package = package
        self.productID = productID
        self.displayPrice = displayPrice
        self.price = price
        self.priceFormat = priceFormat
    }

    public static func == (lhs: PlanOffer, rhs: PlanOffer) -> Bool {
        lhs.productID == rhs.productID && lhs.displayPrice == rhs.displayPrice && lhs.price == rhs.price && lhs.package == rhs.package
    }

    /// Included wallet credit per month, in USD (`$240` a year is `$20` a month).
    public var creditPerMonthUSD: Decimal? {
        guard let package, package.creditCents > 0 else { return nil }
        return package.creditUSD / Decimal(period.months)
    }

    public var pricePerMonth: Decimal { price / Decimal(period.months) }
}

extension Array where Element == PlanOffer {
    public func offer(_ plan: Plan, _ period: BillingPeriod) -> PlanOffer? {
        first { $0.plan == plan && $0.period == period }
    }

    /// Whole-percent saving of yearly over twelve monthly payments, from the prices on screen.
    public func yearlySavingsPercent(for plan: Plan) -> Int? {
        guard let monthly = offer(plan, .monthly), let yearly = offer(plan, .yearly), monthly.price > 0 else { return nil }
        let full = monthly.price * 12
        guard yearly.price < full else { return nil }
        let fraction = NSDecimalNumber(decimal: (full - yearly.price) / full).doubleValue
        let percent = Int((fraction * 100).rounded())
        return percent > 0 ? percent : nil
    }

    /// The largest yearly saving across plans, for the period switch.
    public var bestYearlySavingsPercent: Int? {
        [Plan.build, Plan.launch].compactMap { yearlySavingsPercent(for: $0) }.max()
    }
}

/// What tapping an offer does relative to the plan the user has now.
public enum PlanChange: Equatable, Sendable {
    /// No paid plan yet.
    case subscribe
    /// Higher tier: takes effect immediately.
    case upgrade
    /// Lower tier: takes effect at the end of the current period.
    case downgrade
    /// Same tier, other billing period: takes effect at the next renewal.
    case switchPeriod
    /// This exact product is already active.
    case current

    public static func evaluate(target: Plan, targetPeriod: BillingPeriod, current: Plan, currentPeriod: BillingPeriod?) -> PlanChange {
        if current == .free { return .subscribe }
        if target.rank > current.rank { return .upgrade }
        if target.rank < current.rank { return .downgrade }
        guard let currentPeriod else { return .current }
        return currentPeriod == targetPeriod ? .current : .switchPeriod
    }
}

/// A wallet credit grant or deduction, from `GET /api/wallet/credit-issuances`.
public struct CreditIssuance: Codable, Equatable, Identifiable, Sendable {
    public var id: Int
    public var amountUSD: Double
    /// `credit` or `debit`.
    public var direction: String
    /// `expiring` or `nonexpiring`.
    public var bucket: String
    public var source: String
    public var issuedAt: String?
    public var expiresAt: String?

    private enum CodingKeys: String, CodingKey {
        case id, direction, bucket, source
        case amountUSD = "amount_usd"
        case issuedAt = "issued_at"
        case expiresAt = "expires_at"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = c.lenientInt(.id) ?? 0
        amountUSD = c.lenientDouble(.amountUSD) ?? 0
        direction = c.lenientString(.direction) ?? "credit"
        bucket = c.lenientString(.bucket) ?? ""
        source = c.lenientString(.source) ?? ""
        issuedAt = c.lenientString(.issuedAt)
        expiresAt = c.lenientString(.expiresAt)
    }

    public var issuedDate: Date? { DateParsing.parse(issuedAt) }
    public var expirationDate: Date? { DateParsing.parse(expiresAt) }
    public var isExpiring: Bool { bucket.lowercased() == "expiring" }

    public enum Kind: Sendable { case subscription, topUp, gift, refund, other }

    public var kind: Kind {
        let lowered = source.lowercased()
        if lowered.contains("refund") { return .refund }
        if lowered.hasPrefix("topup") || lowered.contains("top-up") { return .topUp }
        if lowered.contains("subscription") || lowered.contains("package") || lowered.contains("renew") { return .subscription }
        if lowered.contains("grant") || lowered.contains("gift") || lowered.contains("admin") || lowered.contains("promo")
            || lowered.contains("invite") || lowered.contains("signup") || lowered.contains("bonus") { return .gift }
        return .other
    }
}

/// A subscription order or top-up, from `GET /api/package_order/my-orders`.
public struct OrderItem: Codable, Equatable, Identifiable, Sendable {
    public var id: Int
    public var packageName: String
    /// Amount in cents.
    public var priceCents: Int
    public var currency: String
    public var interval: String?
    /// `package` or `topup`.
    public var orderType: String
    public var status: String
    public var createdAt: String?
    public var canceledAt: String?

    private enum CodingKeys: String, CodingKey {
        case id
        case packageName = "package_name"
        case priceCents = "package_price"
        case currency = "package_currency"
        case interval = "package_interval"
        case orderType = "order_type"
        case status = "plan_status"
        case createdAt = "created_at"
        case canceledAt = "subscription_canceled_at"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = c.lenientInt(.id) ?? 0
        packageName = c.lenientString(.packageName) ?? ""
        priceCents = c.lenientInt(.priceCents) ?? 0
        currency = (c.lenientString(.currency) ?? "usd").uppercased()
        interval = c.lenientString(.interval)
        orderType = c.lenientString(.orderType) ?? "package"
        status = (c.lenientString(.status) ?? "").lowercased()
        createdAt = c.lenientString(.createdAt)
        canceledAt = c.lenientString(.canceledAt)
    }

    public var createdDate: Date? { DateParsing.parse(createdAt) }
    public var isTopUp: Bool { orderType.lowercased() == "topup" }
    public var amount: Decimal { Decimal(priceCents) / 100 }
    public var isPaid: Bool { status == "paid" }

    public var plan: Plan? {
        Plan(rawValue: packageName.lowercased().split(separator: "-").first.map(String.init) ?? "")
    }

    public var period: BillingPeriod? {
        switch (interval ?? "").lowercased() {
        case "year": return .yearly
        case "month": return .monthly
        default: return nil
        }
    }
}

/// AI usage by project and month, from `GET /api/billing/usage` (no envelope).
public struct LLMUsage: Codable, Equatable, Sendable {
    public struct Month: Codable, Equatable, Identifiable, Sendable {
        public var year: Int
        public var month: Int
        public var costUSD: Double
        public var inputTokens: Int
        public var outputTokens: Int

        private enum CodingKeys: String, CodingKey {
            case year, month
            case costUSD = "total_cost_usd"
            case inputTokens = "total_input_tokens"
            case outputTokens = "total_output_tokens"
        }

        public init(year: Int, month: Int, costUSD: Double, inputTokens: Int = 0, outputTokens: Int = 0) {
            self.year = year
            self.month = month
            self.costUSD = costUSD
            self.inputTokens = inputTokens
            self.outputTokens = outputTokens
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            year = c.lenientInt(.year) ?? 0
            month = c.lenientInt(.month) ?? 0
            costUSD = c.lenientDouble(.costUSD) ?? 0
            inputTokens = c.lenientInt(.inputTokens) ?? 0
            outputTokens = c.lenientInt(.outputTokens) ?? 0
        }

        public var id: Int { year * 100 + month }

        /// First day of the month, in UTC.
        public var date: Date {
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = TimeZone(identifier: "UTC") ?? .gmt
            return calendar.date(from: DateComponents(year: year, month: month, day: 1)) ?? .distantPast
        }
    }

    public struct ProjectUsage: Codable, Equatable, Identifiable, Sendable {
        public var projectId: String
        public var projectName: String
        public var archived: Bool
        public var monthly: [Month]
        public var totalCostUSD: Double
        public var totalInputTokens: Int
        public var totalOutputTokens: Int

        private enum CodingKeys: String, CodingKey {
            case projectId = "project_id"
            case projectName = "project_name"
            case archived, monthly
            case totalCostUSD = "total_cost_usd"
            case totalInputTokens = "total_input_tokens"
            case totalOutputTokens = "total_output_tokens"
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            projectId = c.lenientString(.projectId) ?? ""
            projectName = c.lenientString(.projectName) ?? ""
            archived = c.lenientBool(.archived) ?? false
            monthly = (try? c.decodeIfPresent([Month].self, forKey: .monthly)) ?? []
            totalCostUSD = c.lenientDouble(.totalCostUSD) ?? 0
            totalInputTokens = c.lenientInt(.totalInputTokens) ?? 0
            totalOutputTokens = c.lenientInt(.totalOutputTokens) ?? 0
        }

        public var id: String { projectId }
    }

    public var projects: [ProjectUsage]

    public init(projects: [ProjectUsage] = []) {
        self.projects = projects
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        projects = (try? c.decodeIfPresent([ProjectUsage].self, forKey: .projects)) ?? []
    }

    private enum CodingKeys: String, CodingKey { case projects }

    public var totalCostUSD: Double { projects.reduce(0) { $0 + $1.totalCostUSD } }
    public var totalInputTokens: Int { projects.reduce(0) { $0 + $1.totalInputTokens } }
    public var totalOutputTokens: Int { projects.reduce(0) { $0 + $1.totalOutputTokens } }

    /// Cost per month across all projects, oldest first, with empty months filled in.
    public func monthlyTotals(months: Int, now: Date = Date()) -> [Month] {
        var sums: [Int: Month] = [:]
        for project in projects {
            for item in project.monthly {
                var entry = sums[item.id] ?? Month(year: item.year, month: item.month, costUSD: 0)
                entry.costUSD += item.costUSD
                entry.inputTokens += item.inputTokens
                entry.outputTokens += item.outputTokens
                sums[item.id] = entry
            }
        }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .gmt
        let current = calendar.dateComponents([.year, .month], from: now)
        guard let year = current.year, let month = current.month, months > 0 else { return [] }
        return (0..<months).reversed().map { back in
            let index = year * 12 + (month - 1) - back
            let (y, m) = (index / 12, index % 12 + 1)
            return sums[y * 100 + m] ?? Month(year: y, month: m, costUSD: 0)
        }
    }

    /// Projects with any spend, most expensive first.
    public var rankedProjects: [ProjectUsage] {
        projects.filter { $0.totalCostUSD > 0 || $0.totalInputTokens > 0 }.sorted { $0.totalCostUSD > $1.totalCostUSD }
    }
}

/// Result of `POST /api/package_order/apple-iap/verify`.
public struct AppleIAPVerifyResult: Codable, Equatable, Sendable {
    public var ok: Bool
    /// True when this call added the included wallet credit.
    public var credited: Bool
    /// True when the server had already processed this transaction.
    public var duplicate: Bool
    public var orderId: Int?
    /// The user's plan after this transaction.
    public var plan: Plan
    public var expiresAt: String?
    public var productId: String
    public var transactionId: String
    public var environment: String
    /// `active`, `expired` or `revoked`.
    public var state: String

    private enum CodingKeys: String, CodingKey {
        case ok, credited, duplicate, plan, environment, state
        case orderId = "order_id"
        case expiresAt = "expires_at"
        case productId = "product_id"
        case transactionId = "transaction_id"
    }

    public init(ok: Bool = true, credited: Bool = false, duplicate: Bool = false, orderId: Int? = nil, plan: Plan = .free,
                expiresAt: String? = nil, productId: String = "", transactionId: String = "", environment: String = "",
                state: String = "active") {
        self.ok = ok
        self.credited = credited
        self.duplicate = duplicate
        self.orderId = orderId
        self.plan = plan
        self.expiresAt = expiresAt
        self.productId = productId
        self.transactionId = transactionId
        self.environment = environment
        self.state = state
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        ok = c.lenientBool(.ok) ?? true
        credited = c.lenientBool(.credited) ?? false
        duplicate = c.lenientBool(.duplicate) ?? false
        orderId = c.lenientInt(.orderId)
        plan = (try? c.decodeIfPresent(Plan.self, forKey: .plan)) ?? .free
        expiresAt = c.lenientString(.expiresAt)
        productId = c.lenientString(.productId) ?? ""
        transactionId = c.lenientString(.transactionId) ?? ""
        environment = c.lenientString(.environment) ?? ""
        state = c.lenientString(.state) ?? "active"
    }
}

extension APIError {
    /// Business code the server uses for every rejected App Store transaction.
    public static let appleIAPCode = 40010

    /// The `apple_iap.<reason>` part of a rejected verification, for example `transaction_claimed`.
    public var appleIAPReason: String? {
        guard case .business(let code, let message) = self, code == APIError.appleIAPCode,
              message.hasPrefix("apple_iap.") else { return nil }
        let rest = message.dropFirst("apple_iap.".count)
        return String(rest.prefix { $0 != ":" })
    }
}
