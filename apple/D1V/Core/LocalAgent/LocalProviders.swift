#if os(macOS)
import Foundation

// Third-party model providers the user adds with their own key (`providers.save`,
// `providers.remove`, `providers.test`). The daemon keeps the key in its 0600 `providers.json`
// and never sends it back; these types never print it.
//
// Older daemons answer `method_not_found`; the settings page then says the local agent needs
// an update (see `Error.isMethodNotFound`).

extension LocalMethod {
    public static let providersSave = "providers.save"
    public static let providersRemove = "providers.remove"
    public static let providersTest = "providers.test"
}

/// The protocol a provider profile asks for.
public enum LocalProfileProtocol: String, LocalWireEnum, CaseIterable {
    /// Chosen per model from the address and model id.
    case auto, chat, responses, anthropic
    case unknown

    /// The cases offered in the editor.
    public static let offered: [LocalProfileProtocol] = [.auto, .chat, .responses, .anthropic]
}

/// `ProvidersSaveParams`. `description` never shows the key.
public struct LocalProvidersSaveParams: Codable, Equatable, Sendable, CustomStringConvertible, CustomDebugStringConvertible {
    public var id: String?
    public var name: String
    public var baseURL: String
    public var `protocol`: LocalProfileProtocol
    /// nil or empty when editing keeps the saved key.
    public var apiKey: String?
    public var models: [String]
    public var makeDefault: Bool?

    public init(id: String? = nil, name: String, baseURL: String, protocol: LocalProfileProtocol = .auto,
                apiKey: String? = nil, models: [String] = [], makeDefault: Bool? = nil) {
        self.id = id
        self.name = name
        self.baseURL = baseURL
        self.protocol = `protocol`
        self.apiKey = apiKey
        self.models = models
        self.makeDefault = makeDefault
    }

    enum CodingKeys: String, CodingKey {
        case id, name, `protocol`, models
        case baseURL = "base_url"
        case apiKey = "api_key"
        case makeDefault = "make_default"
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encodeIfPresent(id, forKey: .id)
        try c.encode(name, forKey: .name)
        try c.encode(baseURL, forKey: .baseURL)
        try c.encode(`protocol`, forKey: .protocol)
        if let apiKey, !apiKey.isEmpty { try c.encode(apiKey, forKey: .apiKey) }
        try c.encode(models, forKey: .models)
        try c.encodeIfPresent(makeDefault, forKey: .makeDefault)
    }

    public var description: String {
        "LocalProvidersSaveParams(id: \(id ?? "new"), base_url: \(baseURL), api_key: \(apiKey?.isEmpty == false ? "<redacted>" : "none"))"
    }
    public var debugDescription: String { description }
}

public struct LocalProvidersSaveResult: Codable, Equatable, Sendable {
    public var id: String
}

public struct LocalProvidersRemoveParams: Codable, Equatable, Sendable {
    public var id: String
}

/// `ProvidersTestParams`. `description` never shows the key.
public struct LocalProvidersTestParams: Codable, Equatable, Sendable, CustomStringConvertible, CustomDebugStringConvertible {
    public var baseURL: String
    public var `protocol`: LocalProfileProtocol
    /// nil or empty: the saved key of `id`, which the daemon sends only to the host it was saved for.
    public var apiKey: String?
    public var id: String?

    public init(baseURL: String, protocol: LocalProfileProtocol = .auto, apiKey: String? = nil, id: String? = nil) {
        self.baseURL = baseURL
        self.protocol = `protocol`
        self.apiKey = apiKey
        self.id = id
    }

    enum CodingKeys: String, CodingKey {
        case id, `protocol`
        case baseURL = "base_url"
        case apiKey = "api_key"
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(baseURL, forKey: .baseURL)
        try c.encode(`protocol`, forKey: .protocol)
        if let apiKey, !apiKey.isEmpty { try c.encode(apiKey, forKey: .apiKey) }
        try c.encodeIfPresent(id, forKey: .id)
    }

    public var description: String {
        "LocalProvidersTestParams(base_url: \(baseURL), api_key: \(apiKey?.isEmpty == false ? "<redacted>" : "none"))"
    }
    public var debugDescription: String { description }
}

/// `ProvidersTestResult`: a failed test is a result, not an error.
public struct LocalProvidersTestResult: Codable, Equatable, Sendable {
    public var ok: Bool
    public var models: [LocalModelInfo]
    public var `protocol`: LocalModelProtocol?
    public var error: String?

    public init(ok: Bool, models: [LocalModelInfo] = [], protocol: LocalModelProtocol? = nil, error: String? = nil) {
        self.ok = ok
        self.models = models
        self.protocol = `protocol`
        self.error = error
    }

    enum CodingKeys: String, CodingKey { case ok, models, `protocol`, error }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        ok = try c.decodeIfPresent(Bool.self, forKey: .ok) ?? false
        models = try c.decodeIfPresent([LocalModelInfo].self, forKey: .models) ?? []
        `protocol` = try c.decodeIfPresent(LocalModelProtocol.self, forKey: .protocol)
        error = try c.decodeIfPresent(String.self, forKey: .error)
    }
}

extension LocalClient {
    @discardableResult
    public func saveProvider(_ params: LocalProvidersSaveParams) async throws -> String {
        try await call(LocalMethod.providersSave, params, as: LocalProvidersSaveResult.self).id
    }

    public func removeProvider(id: String) async throws {
        _ = try await call(LocalMethod.providersRemove, LocalProvidersRemoveParams(id: id), as: LocalEmpty.self)
    }

    /// Asks the endpoint for its models; waits longer than an ordinary call for slow endpoints.
    public func testProvider(_ params: LocalProvidersTestParams) async throws -> LocalProvidersTestResult {
        try await call(LocalMethod.providersTest, params, as: LocalProvidersTestResult.self, timeout: .seconds(30))
    }
}
#endif
