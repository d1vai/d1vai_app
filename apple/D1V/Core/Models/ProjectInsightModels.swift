import Foundation

// MARK: - Analytics

/// A `{x, y}` pair from the analytics data endpoints: a label or timestamp, and a count.
public struct AnalyticsPoint: Decodable, Hashable, Sendable {
    public var x: String
    public var y: Double

    private enum CodingKeys: String, CodingKey { case x, y, t }

    public init(x: String, y: Double) {
        self.x = x
        self.y = y
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        x = c.lenientString(.x) ?? c.lenientString(.t) ?? ""
        y = c.lenientDouble(.y) ?? 0
    }

    private static let localFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return f
    }()

    /// The timestamp of a time-series point. Zone-less values are in the time zone that was requested.
    public func date(in timeZone: TimeZone = .current) -> Date? {
        if x.contains("T"), let date = DateParsing.parse(x), x.hasSuffix("Z") || x.contains("+") { return date }
        let formatter = AnalyticsPoint.localFormatter
        formatter.timeZone = timeZone
        let text = x.replacingOccurrences(of: "T", with: " ")
        return formatter.date(from: String(text.prefix(19))) ?? formatter.date(from: String(text.prefix(10)) + " 00:00:00")
    }
}

/// `GET /api/analytics/data/{projectId}/pageviews`.
public struct AnalyticsSeries: Decodable, Sendable {
    public var pageviews: [AnalyticsPoint]
    public var sessions: [AnalyticsPoint]

    private enum CodingKeys: String, CodingKey { case pageviews, sessions }

    public init(pageviews: [AnalyticsPoint] = [], sessions: [AnalyticsPoint] = []) {
        self.pageviews = pageviews
        self.sessions = sessions
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        pageviews = (try? c.decodeIfPresent([AnalyticsPoint].self, forKey: .pageviews)) ?? []
        sessions = (try? c.decodeIfPresent([AnalyticsPoint].self, forKey: .sessions)) ?? []
    }

    public var totalPageviews: Int { Int(pageviews.reduce(0) { $0 + $1.y }) }
    public var totalSessions: Int { Int(sessions.reduce(0) { $0 + $1.y }) }

    public var viewsPerVisit: Double? {
        totalSessions > 0 ? Double(totalPageviews) / Double(totalSessions) : nil
    }
}

public struct ActiveVisitors: Decodable, Sendable {
    public var visitors: Int

    private enum CodingKeys: String, CodingKey { case visitors, x }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        visitors = c.lenientInt(.visitors) ?? c.lenientInt(.x) ?? 0
    }
}

/// Time window for the analytics screen.
public enum AnalyticsRange: String, CaseIterable, Identifiable, Sendable {
    case day, week, month, quarter

    public var id: String { rawValue }

    public var duration: TimeInterval {
        switch self {
        case .day: return 24 * 3600
        case .week: return 7 * 24 * 3600
        case .month: return 30 * 24 * 3600
        case .quarter: return 90 * 24 * 3600
        }
    }

    /// Bucket size requested from the server.
    public var unit: String { self == .day ? "hour" : "day" }

    /// Start and end in milliseconds since 1970, as the data endpoints expect.
    public func bounds(now: Date = Date()) -> (startAt: Int64, endAt: Int64) {
        let end = Int64(now.timeIntervalSince1970 * 1000)
        return (end - Int64(duration * 1000), end)
    }
}

/// Everything the analytics screen shows for one time range.
public struct AnalyticsSnapshot: Sendable {
    public var series: AnalyticsSeries
    public var pages: [AnalyticsPoint]
    public var referrers: [AnalyticsPoint]
    public var countries: [AnalyticsPoint]
}

// MARK: - Payments

public struct PayPrice: Decodable, Hashable, Sendable {
    public var amount: Double
    public var currency: String
    public var interval: String?
    public var active: Bool

    private enum CodingKeys: String, CodingKey { case amount, currency, interval, active }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        amount = c.lenientDouble(.amount) ?? 0
        currency = (c.lenientString(.currency) ?? "USD").uppercased()
        interval = c.lenientString(.interval)
        active = c.lenientBool(.active) ?? true
    }
}

public struct PayProduct: Decodable, Hashable, Identifiable, Sendable {
    public var id: String
    public var name: String
    public var summary: String?
    public var active: Bool
    public var prices: [PayPrice]

    private enum CodingKeys: String, CodingKey {
        case id, name, active, prices, price, currency
        case summary = "description"
        case isActive = "is_active"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = c.lenientString(.id) ?? ""
        name = c.lenientString(.name) ?? ""
        summary = c.lenientString(.summary)
        active = c.lenientBool(.active) ?? c.lenientBool(.isActive) ?? true
        prices = (try? c.decodeIfPresent([PayPrice].self, forKey: .prices)) ?? []
    }

    public var primaryPrice: PayPrice? { prices.first(where: \.active) ?? prices.first }
}

public struct PayTransaction: Decodable, Hashable, Identifiable, Sendable {
    public var id: String
    public var amount: Double
    public var currency: String
    public var status: String
    public var customerEmail: String?
    public var productName: String?
    public var createdAt: String?

    private enum CodingKeys: String, CodingKey {
        case id, amount, currency, status, customerEmail, createdAt, product
        case customerEmailSnake = "customer_email"
        case createdAtSnake = "created_at"
        case productName = "product_name"
    }

    private enum ProductKeys: String, CodingKey { case name }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = c.lenientString(.id) ?? ""
        amount = c.lenientDouble(.amount) ?? 0
        currency = (c.lenientString(.currency) ?? "USD").uppercased()
        status = c.lenientString(.status) ?? "pending"
        customerEmail = c.lenientString(.customerEmail) ?? c.lenientString(.customerEmailSnake)
        createdAt = c.lenientString(.createdAt) ?? c.lenientString(.createdAtSnake)
        let nested = try? c.nestedContainer(keyedBy: ProductKeys.self, forKey: .product)
        productName = nested?.lenientString(.name) ?? c.lenientString(.productName)
    }

    public var date: Date? { DateParsing.parse(createdAt) }
    public var isSucceeded: Bool { ["succeeded", "success", "paid"].contains(status.lowercased()) }
}

public struct PayMetrics: Decodable, Sendable {
    public var totalRevenue: Double
    public var activeUsers: Int
    public var totalProducts: Int
    public var pendingWithdrawals: Double

    private enum CodingKeys: String, CodingKey { case totalRevenue, activeUsers, totalProducts, pendingWithdrawals }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        totalRevenue = c.lenientDouble(.totalRevenue) ?? 0
        activeUsers = c.lenientInt(.activeUsers) ?? 0
        totalProducts = c.lenientInt(.totalProducts) ?? 0
        pendingWithdrawals = c.lenientDouble(.pendingWithdrawals) ?? 0
    }
}

public struct PayRevenuePoint: Decodable, Hashable, Sendable {
    public var date: String
    public var revenue: Double

    private enum CodingKeys: String, CodingKey { case date, revenue }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        date = c.lenientString(.date) ?? ""
        revenue = c.lenientDouble(.revenue) ?? 0
    }

    public var day: Date? { DateParsing.parse(date + "T00:00:00Z") }
}

public struct PayOverview: Sendable {
    public var metrics: PayMetrics?
    public var products: [PayProduct]
    public var transactions: [PayTransaction]
    public var revenue: [PayRevenuePoint]
}

// MARK: - Repository

public struct RepoBranch: Decodable, Hashable, Identifiable, Sendable {
    public var name: String
    public var isProtected: Bool
    public var sha: String?

    public var id: String { name }

    private enum CodingKeys: String, CodingKey { case name, protected, commit }
    private enum CommitKeys: String, CodingKey { case sha }

    public init(from decoder: Decoder) throws {
        if let name = try? decoder.singleValueContainer().decode(String.self) {
            self.name = name
            isProtected = false
            return
        }
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = c.lenientString(.name) ?? ""
        isProtected = c.lenientBool(.protected) ?? false
        sha = (try? c.nestedContainer(keyedBy: CommitKeys.self, forKey: .commit))?.lenientString(.sha)
    }
}

public struct RepoCommit: Decodable, Hashable, Identifiable, Sendable {
    public var sha: String
    public var message: String
    public var authorName: String?
    public var authoredAt: String?
    public var url: String?
    public var additions: Int?
    public var deletions: Int?

    public var id: String { sha }

    private enum CodingKeys: String, CodingKey { case sha, message, author, url, stats }
    private enum AuthorKeys: String, CodingKey { case name, date }
    private enum StatsKeys: String, CodingKey { case additions, deletions }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        sha = c.lenientString(.sha) ?? ""
        message = c.lenientString(.message) ?? ""
        url = c.lenientString(.url)
        if let author = try? c.nestedContainer(keyedBy: AuthorKeys.self, forKey: .author) {
            authorName = author.lenientString(.name)
            authoredAt = author.lenientString(.date)
        }
        if let stats = try? c.nestedContainer(keyedBy: StatsKeys.self, forKey: .stats) {
            additions = stats.lenientInt(.additions)
            deletions = stats.lenientInt(.deletions)
        }
    }

    public var shortSha: String { String(sha.prefix(7)) }
    public var date: Date? { DateParsing.parse(authoredAt) }

    public var title: String {
        message.split(whereSeparator: \.isNewline).first.map(String.init) ?? message
    }

    /// The message after its first line, when there is more.
    public var body: String? {
        let rest = message.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).dropFirst()
            .joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        return rest.isEmpty ? nil : rest
    }
}

public struct CommitFile: Decodable, Hashable, Identifiable, Sendable {
    public var filename: String
    public var status: String
    public var additions: Int
    public var deletions: Int
    public var patch: String?

    public var id: String { filename }

    private enum CodingKeys: String, CodingKey { case filename, status, additions, deletions, patch }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        filename = c.lenientString(.filename) ?? ""
        status = c.lenientString(.status) ?? "modified"
        additions = c.lenientInt(.additions) ?? 0
        deletions = c.lenientInt(.deletions) ?? 0
        patch = c.lenientString(.patch)
    }
}

public struct CommitDiff: Decodable, Sendable {
    public var sha: String
    public var message: String
    public var additions: Int
    public var deletions: Int
    public var files: [CommitFile]

    private enum CodingKeys: String, CodingKey { case sha, message, stats, files }
    private enum StatsKeys: String, CodingKey { case additions, deletions }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        sha = c.lenientString(.sha) ?? ""
        message = c.lenientString(.message) ?? ""
        files = (try? c.decodeIfPresent([CommitFile].self, forKey: .files)) ?? []
        let stats = try? c.nestedContainer(keyedBy: StatsKeys.self, forKey: .stats)
        additions = stats?.lenientInt(.additions) ?? files.reduce(0) { $0 + $1.additions }
        deletions = stats?.lenientInt(.deletions) ?? files.reduce(0) { $0 + $1.deletions }
    }
}

/// A line of a unified diff, classified for coloring.
public struct DiffLine: Hashable, Identifiable, Sendable {
    public enum Kind: Sendable { case hunk, addition, deletion, context }

    public var id: Int
    public var kind: Kind
    public var text: String

    public static func parse(_ patch: String) -> [DiffLine] {
        patch.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).enumerated().map { index, raw in
            let line = String(raw)
            let kind: Kind
            if line.hasPrefix("@@") {
                kind = .hunk
            } else if line.hasPrefix("+") {
                kind = .addition
            } else if line.hasPrefix("-") {
                kind = .deletion
            } else {
                kind = .context
            }
            return DiffLine(id: index, kind: kind, text: line)
        }
    }
}
