import Foundation

/// A computer as the relay lists it.
public struct RemoteHost: Codable, Equatable, Sendable {
    public var hostId: String
    public var name: String
    public var platform: String
    public var publicKey: String
    public var online: Bool
    /// Unix milliseconds.
    public var lastSeenAt: Int64?
    /// The account's plan does not cover this computer: phones are refused.
    public var paused: Bool

    enum CodingKeys: String, CodingKey {
        case name, platform, online, paused
        case hostId = "host_id"
        case publicKey = "public_key"
        case lastSeenAt = "last_seen_at"
    }

    public init(hostId: String, name: String, platform: String, publicKey: String, online: Bool, lastSeenAt: Int64? = nil,
                paused: Bool = false) {
        self.hostId = hostId
        self.name = name
        self.platform = platform
        self.publicKey = publicKey
        self.online = online
        self.lastSeenAt = lastSeenAt
        self.paused = paused
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        hostId = try c.decode(String.self, forKey: .hostId)
        name = try c.decode(String.self, forKey: .name)
        platform = try c.decode(String.self, forKey: .platform)
        publicKey = try c.decode(String.self, forKey: .publicKey)
        online = try c.decode(Bool.self, forKey: .online)
        lastSeenAt = try c.decodeIfPresent(Int64.self, forKey: .lastSeenAt)
        paused = c.lenientBool(.paused) ?? false
    }
}

/// How many computers the account's plan covers.
public struct RemoteHostLimit: Decodable, Equatable, Sendable {
    public var plan: String?
    public var maxComputers: Int?
    /// When false nothing is paused; the limit is only counted.
    public var enforced: Bool

    enum CodingKeys: String, CodingKey {
        case plan, enforced
        case maxComputers = "max_computers"
    }

    public init(plan: String? = nil, maxComputers: Int? = nil, enforced: Bool = false) {
        self.plan = plan
        self.maxComputers = maxComputers
        self.enforced = enforced
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        plan = c.lenientString(.plan)
        maxComputers = c.lenientInt(.maxComputers)
        enforced = c.lenientBool(.enforced) ?? false
    }
}

/// `GET /v1/hosts`. An older relay sends no limit.
public struct RemoteHostList: Decodable, Equatable, Sendable {
    public var hosts: [RemoteHost]
    public var limit: RemoteHostLimit?

    public init(hosts: [RemoteHost], limit: RemoteHostLimit? = nil) {
        self.hosts = hosts
        self.limit = limit
    }
}

/// One WebSocket to a computer: text frames. Failures are `RemoteError`.
public protocol RemoteSocket: AnyObject, Sendable {
    func send(_ text: String) async throws
    func receive() async throws -> String
    func close()
}

/// The relay as this app uses it; tests use a fake.
public protocol RemoteRelaying: Sendable {
    func hosts() async throws -> RemoteHostList
    /// Makes this computer one of those the plan covers.
    func use(_ hostId: String) async throws
    func removeHost(_ hostId: String) async throws
    func putDevice(_ deviceId: String, info: RemoteDeviceInfo) async throws
    /// `token` overrides the signed-in one: at sign-out it is already gone.
    func deleteDevice(_ deviceId: String, token: String?) async throws
    /// Opens the connection; a refusal shows on the first `send` or `receive`.
    func connect(hostId: String, deviceId: String) async throws -> any RemoteSocket
}

/// `https://relay.d1v.ai`, authorised with the app's login token.
public struct RemoteRelayClient: RemoteRelaying {
    public static let defaultBaseURL = URL(string: "https://relay.d1v.ai")!
    public static let baseURLOverrideKey = "relay_base_url_override"

    public let baseURL: URL
    private let tokenBox: TokenBox
    private let session: URLSession

    public init(tokenBox: TokenBox, baseURL: URL = RemoteRelayClient.resolvedBaseURL(), session: URLSession = .shared) {
        self.tokenBox = tokenBox
        self.baseURL = baseURL
        self.session = session
    }

    /// Production, or in DEBUG builds the `relay_base_url_override` environment variable / user default.
    public static func resolvedBaseURL() -> URL {
        #if DEBUG
        for candidate in [ProcessInfo.processInfo.environment[baseURLOverrideKey],
                          UserDefaults.standard.string(forKey: baseURLOverrideKey)] {
            var raw = (candidate ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            while raw.hasSuffix("/") { raw.removeLast() }
            if !raw.isEmpty, let url = URL(string: raw), url.scheme != nil, url.host != nil { return url }
        }
        #endif
        return defaultBaseURL
    }

    public func hosts() async throws -> RemoteHostList {
        let data = try await request("GET", "v1/hosts")
        guard let list = try? JSONDecoder().decode(RemoteHostList.self, from: data) else { throw RemoteError.protocolViolation }
        return list
    }

    public func use(_ hostId: String) async throws {
        _ = try await request("POST", "v1/hosts/\(hostId)/use")
    }

    public func removeHost(_ hostId: String) async throws {
        _ = try await request("DELETE", "v1/hosts/\(hostId)")
    }

    public func putDevice(_ deviceId: String, info: RemoteDeviceInfo) async throws {
        let body = ["name": String(info.name.prefix(80)), "platform": info.platform, "model": String(info.model.prefix(80))]
        _ = try await request("PUT", "v1/devices/\(deviceId)", body: try JSONEncoder().encode(body))
    }

    public func deleteDevice(_ deviceId: String, token: String?) async throws {
        _ = try await request("DELETE", "v1/devices/\(deviceId)", token: token)
    }

    public func connect(hostId: String, deviceId: String) async throws -> any RemoteSocket {
        var parts = URLComponents(url: baseURL.appendingPathComponent("v1/client"), resolvingAgainstBaseURL: false)!
        parts.scheme = parts.scheme == "http" ? "ws" : "wss"
        parts.queryItems = [URLQueryItem(name: "host_id", value: hostId), URLQueryItem(name: "device_id", value: deviceId)]
        return URLSessionRemoteSocket(session: session, request: try authorized(parts.url!, token: nil))
    }

    private func authorized(_ url: URL, token: String?) throws -> URLRequest {
        guard let token = token ?? tokenBox.token, !token.isEmpty else { throw RemoteError.unauthorized }
        var request = URLRequest(url: url)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue(APIClient.clientName, forHTTPHeaderField: "User-Agent")
        return request
    }

    private func request(_ method: String, _ path: String, body: Data? = nil, token: String? = nil) async throws -> Data {
        var request = try authorized(baseURL.appendingPathComponent(path), token: token)
        request.httpMethod = method
        request.httpBody = body
        request.timeoutInterval = 20
        if body != nil { request.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            throw RemoteError.network(error.localizedDescription)
        }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else { throw RemoteError.httpStatus(status) ?? RemoteError.backendUnavailable }
        return data
    }
}

/// `URLSessionWebSocketTask` with the keep-alive: `ping` every 25 s, `pong` swallowed. A connection
/// that stays silent past the next ping is dead (a network change leaves such ones behind).
final class URLSessionRemoteSocket: RemoteSocket, @unchecked Sendable {
    static let pingInterval: Duration = .seconds(25)
    private let task: URLSessionWebSocketTask
    private var pinger: Task<Void, Never>?
    /// Something arrived since the last ping.
    private let heard = RemoteFlag()

    init(session: URLSession, request: URLRequest) {
        task = session.webSocketTask(with: request)
        task.resume()
        pinger = Task { [task, heard] in
            var waiting = false
            while !Task.isCancelled {
                do { try await Task.sleep(for: Self.pingInterval) } catch { return }
                if waiting, !heard.take() { return task.cancel(with: .goingAway, reason: nil) }
                _ = heard.take()
                waiting = true
                task.send(.string("ping")) { _ in }
            }
        }
    }

    deinit {
        pinger?.cancel()
        task.cancel(with: .goingAway, reason: nil)
    }

    func send(_ text: String) async throws {
        do { try await task.send(.string(text)) } catch { throw mapped(error) }
    }

    func receive() async throws -> String {
        while true {
            let message: URLSessionWebSocketTask.Message
            do { message = try await task.receive() } catch { throw mapped(error) }
            heard.set()
            if case .string(let text) = message, text != "pong" { return text }
        }
    }

    func close() {
        pinger?.cancel()
        task.cancel(with: .normalClosure, reason: nil)
    }

    private func mapped(_ error: Error) -> RemoteError {
        if let known = RemoteError.closeCode(task.closeCode.rawValue) { return known }
        if let status = (task.response as? HTTPURLResponse)?.statusCode, status != 101,
           let known = RemoteError.httpStatus(status) { return known }
        if (error as NSError).code == NSURLErrorCancelled { return .closed }
        return .network(error.localizedDescription)
    }
}
