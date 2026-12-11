#if os(macOS)
import Foundation

// The account's default environment on the local daemon: the D1V project whose PAI key the
// daemon uses for folders without a key of their own and for lightweight jobs (titles).
//
// Older daemons do not know these methods and answer `method_not_found`; callers then skip the
// default environment silently (see `Error.isMethodNotFound`).

extension LocalMethod {
    public static let accountStatus = "account.status"
    public static let accountSetDefaultEnv = "account.set_default_env"
    public static let accountClearDefaultEnv = "account.clear_default_env"
}

/// Params of `account.status` and `account.clear_default_env`: an empty object.
public struct LocalAccountEmptyParams: Codable, Equatable, Sendable {
    public init() {}
}

/// The default environment the daemon has, as `account.status` reports it. Never the key.
public struct LocalDefaultEnv: Codable, Equatable, Sendable {
    public var projectId: String
    public var baseURL: String?

    public init(projectId: String, baseURL: String? = nil) {
        self.projectId = projectId
        self.baseURL = baseURL
    }

    enum CodingKeys: String, CodingKey {
        case projectId = "project_id"
        case baseURL = "base_url"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        projectId = try c.decodeIfPresent(String.self, forKey: .projectId) ?? ""
        baseURL = try c.decodeIfPresent(String.self, forKey: .baseURL)
    }
}

/// `account.status` result.
public struct LocalAccountStatus: Codable, Equatable, Sendable {
    public var defaultEnv: LocalDefaultEnv?

    public init(defaultEnv: LocalDefaultEnv? = nil) {
        self.defaultEnv = defaultEnv
    }

    enum CodingKeys: String, CodingKey {
        case defaultEnv = "default_env"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let env = try? c.decodeIfPresent(LocalDefaultEnv.self, forKey: .defaultEnv)
        defaultEnv = (env?.projectId.isEmpty ?? true) ? nil : env
    }

    /// Encodes `default_env` as null when there is none, as the daemon does.
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(defaultEnv, forKey: .defaultEnv)
    }
}

/// `account.set_default_env` params. The key is a secret: `description` never shows it.
public struct LocalSetDefaultEnvParams: Codable, Equatable, Sendable, CustomStringConvertible, CustomDebugStringConvertible {
    public var projectId: String
    public var paiApiKey: String
    public var baseURL: String?

    public init(projectId: String, paiApiKey: String, baseURL: String? = nil) {
        self.projectId = projectId
        self.paiApiKey = paiApiKey
        self.baseURL = baseURL
    }

    enum CodingKeys: String, CodingKey {
        case projectId = "project_id"
        case paiApiKey = "pai_api_key"
        case baseURL = "base_url"
    }

    public var description: String { "LocalSetDefaultEnvParams(project_id: \(projectId), pai_api_key: <redacted>)" }
    public var debugDescription: String { description }
}

extension LocalClient {
    public func accountStatus() async throws -> LocalAccountStatus {
        try await call(LocalMethod.accountStatus, LocalAccountEmptyParams(), as: LocalAccountStatus.self)
    }

    /// Hands the default environment's key to the daemon. The key goes straight to the daemon.
    public func setDefaultEnv(_ params: LocalSetDefaultEnvParams) async throws {
        _ = try await call(LocalMethod.accountSetDefaultEnv, params, as: LocalEmpty.self)
    }

    public func clearDefaultEnv() async throws {
        _ = try await call(LocalMethod.accountClearDefaultEnv, LocalAccountEmptyParams(), as: LocalEmpty.self)
    }
}
#endif
