import Foundation

/// Credit balances, from `GET /api/wallet/balances`.
public struct WalletBalances: Codable, Equatable, Sendable {
    public var expiringUSD: Double
    public var expiringExpiresAt: String?
    public var nonExpiringUSD: Double
    public var reportedTotalUSD: Double?

    private enum CodingKeys: String, CodingKey {
        case expiringUSD = "balance_expiring_usd"
        case expiringExpiresAt = "balance_expiring_expires_at"
        case nonExpiringUSD = "balance_nonexpiring_usd"
        case reportedTotalUSD = "total_balance_usd"
    }

    public init(expiringUSD: Double = 0, expiringExpiresAt: String? = nil, nonExpiringUSD: Double = 0, reportedTotalUSD: Double? = nil) {
        self.expiringUSD = expiringUSD
        self.expiringExpiresAt = expiringExpiresAt
        self.nonExpiringUSD = nonExpiringUSD
        self.reportedTotalUSD = reportedTotalUSD
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        expiringUSD = c.lenientDouble(.expiringUSD) ?? 0
        expiringExpiresAt = c.lenientString(.expiringExpiresAt)
        nonExpiringUSD = c.lenientDouble(.nonExpiringUSD) ?? 0
        reportedTotalUSD = c.lenientDouble(.reportedTotalUSD)
    }

    public var totalUSD: Double { reportedTotalUSD ?? (expiringUSD + nonExpiringUSD) }
}

/// A purchasable package, from `GET /api/package_info/package_info`.
public struct PackageInfo: Codable, Equatable, Identifiable, Sendable {
    public var id: Int
    public var name: String
    public var summary: String
    public var quota: Int
    public var duration: Int
    /// Price in the smallest currency unit (cents).
    public var price: Int
    public var interval: String?
    public var intervalCount: Int?
    public var currency: String
    public var creditCents: Int
    public var iosProductId: String?

    private enum CodingKeys: String, CodingKey {
        case id, name
        case summary = "description"
        case quota, duration, price, interval
        case intervalCount = "interval_count"
        case currency = "stripe_currency"
        case creditCents = "credit_cents"
        case iosProductId = "ios_product_id"
    }

    public init(id: Int, name: String, summary: String = "", quota: Int = 0, duration: Int = 0, price: Int = 0,
                interval: String? = nil, intervalCount: Int? = nil, currency: String = "usd", creditCents: Int = 0,
                iosProductId: String? = nil) {
        self.id = id
        self.name = name
        self.summary = summary
        self.quota = quota
        self.duration = duration
        self.price = price
        self.interval = interval
        self.intervalCount = intervalCount
        self.currency = currency
        self.creditCents = creditCents
        self.iosProductId = iosProductId
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = c.lenientInt(.id) ?? 0
        name = c.lenientString(.name) ?? ""
        summary = c.lenientString(.summary) ?? ""
        quota = c.lenientInt(.quota) ?? 0
        duration = c.lenientInt(.duration) ?? 0
        price = c.lenientInt(.price) ?? 0
        interval = c.lenientString(.interval)
        intervalCount = c.lenientInt(.intervalCount)
        currency = c.lenientString(.currency) ?? "usd"
        creditCents = c.lenientInt(.creditCents) ?? 0
        iosProductId = c.lenientString(.iosProductId)
    }

    public var isSubscription: Bool { !(interval ?? "").isEmpty }
}
