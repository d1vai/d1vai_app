import Foundation

/// Editable profile fields that `User` does not carry, from `GET /api/user/info`.
public struct UserProfile: Codable, Equatable, Sendable {
    public var picture: String
    public var companyName: String
    public var companyWebsite: String
    public var industry: String

    private enum CodingKeys: String, CodingKey {
        case picture
        case companyName = "company_name"
        case companyWebsite = "company_website"
        case industry
    }

    public init(picture: String = "", companyName: String = "", companyWebsite: String = "", industry: String = "") {
        self.picture = picture
        self.companyName = companyName
        self.companyWebsite = companyWebsite
        self.industry = industry
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        picture = c.lenientString(.picture) ?? ""
        companyName = c.lenientString(.companyName) ?? ""
        companyWebsite = c.lenientString(.companyWebsite) ?? ""
        industry = c.lenientString(.industry) ?? ""
    }

    /// Only the fields that differ from `original`, as the body of `PUT /api/user/info`.
    /// The server overwrites every field it receives, so unchanged ones must be left out.
    public func changes(from original: UserProfile) -> [String: String] {
        var body: [String: String] = [:]
        if picture != original.picture { body["picture"] = picture }
        if companyName != original.companyName { body["company_name"] = companyName }
        if companyWebsite != original.companyWebsite { body["company_website"] = companyWebsite }
        if industry != original.industry { body["industry"] = industry }
        return body
    }
}

/// A personal API key, from `GET /api/user/api-keys`. The secret itself is shown only once, on creation.
public struct APIKey: Codable, Equatable, Identifiable, Sendable {
    public var id: Int
    public var name: String
    public var keyPrefix: String
    public var createdAt: String?
    public var lastUsedAt: String?
    public var revokedAt: String?
    public var summary: String?
    /// `user`, or `oauth` for keys created by a connected app.
    public var origin: String
    public var originAppName: String?

    private enum CodingKeys: String, CodingKey {
        case id, name, origin
        case keyPrefix = "key_prefix"
        case createdAt = "created_at"
        case lastUsedAt = "last_used_at"
        case revokedAt = "revoked_at"
        case summary = "description"
        case originAppName = "origin_app_name"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = c.lenientInt(.id) ?? 0
        name = c.lenientString(.name) ?? ""
        keyPrefix = c.lenientString(.keyPrefix) ?? ""
        createdAt = c.lenientString(.createdAt)
        lastUsedAt = c.lenientString(.lastUsedAt)
        revokedAt = c.lenientString(.revokedAt)
        summary = c.lenientString(.summary)
        origin = c.lenientString(.origin) ?? "user"
        originAppName = c.lenientString(.originAppName)
    }

    public var isRevoked: Bool { !(revokedAt ?? "").isEmpty }
    public var createdDate: Date? { DateParsing.parse(createdAt) }
    public var lastUsedDate: Date? { DateParsing.parse(lastUsedAt) }
}

/// Response of `POST /api/user/api-keys`: the only time the full key is available.
public struct CreatedAPIKey: Codable, Equatable, Sendable {
    public var apiKey: String
    public var item: APIKey

    private enum CodingKeys: String, CodingKey {
        case apiKey = "api_key"
        case item
    }
}

/// GitHub App connection, from `GET /api/github-app/status`.
public struct GitHubConnection: Codable, Equatable, Sendable {
    /// False when the server has no GitHub App configured at all.
    public var configured: Bool
    public var connected: Bool
    public var tokenValid: Bool
    public var login: String?
    public var name: String?
    public var avatarURL: String?

    private enum CodingKeys: String, CodingKey {
        case configured, connected
        case tokenValid = "token_valid"
        case login = "github_login"
        case name = "github_name"
        case avatarURL = "github_avatar_url"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        configured = c.lenientBool(.configured) ?? false
        connected = c.lenientBool(.connected) ?? false
        tokenValid = c.lenientBool(.tokenValid) ?? false
        login = c.lenientString(.login)
        name = c.lenientString(.name)
        avatarURL = c.lenientString(.avatarURL)
    }

    public enum State: Sendable { case connected, needsReconnect, notConnected }

    public var state: State {
        if connected && tokenValid { return .connected }
        return connected ? .needsReconnect : .notConnected
    }
}

/// Links shown in the app that point at d1v.ai or Apple.
public enum AppLinks {
    public static let privacyPolicy = URL(string: "https://www.d1v.ai/docs/privacy-policy")!
    /// The app is offered under Apple's standard licensed application EULA.
    public static let termsOfUse = URL(string: "https://www.apple.com/legal/internet-services/itunes/dev/stdeula/")!
    public static let docs = URL(string: "https://www.d1v.ai/docs")!
    public static let support = URL(string: "mailto:support@d1v.ai")!
    public static let manageAppStoreSubscriptions = URL(string: "https://apps.apple.com/account/subscriptions")!

    public static func invite(code: String) -> URL {
        var components = URLComponents(string: "https://www.d1v.ai/login")!
        components.queryItems = [URLQueryItem(name: "invite", value: code)]
        return components.url!
    }
}
