import Foundation

/// Sends a prepared request. `URLSession` in production, fixtures in demo mode and tests.
public protocol HTTPTransport: Sendable {
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse)
}

public struct URLSessionTransport: HTTPTransport {
    private let session: URLSession

    public init(session: URLSession = .shared) {
        self.session = session
    }

    public func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw APIError.transport(message: "")
        }
        return (data, http)
    }
}

/// Thread-safe holder for the bearer token, shared between `AuthStore` and `APIClient`.
public final class TokenBox: @unchecked Sendable {
    private let lock = NSLock()
    private var value: String?

    public init(_ value: String? = nil) {
        self.value = value
    }

    public var token: String? {
        get { lock.lock(); defer { lock.unlock() }; return value }
        set { lock.lock(); value = newValue; lock.unlock() }
    }
}

/// JSON client for the d1v.ai backend.
///
/// ```swift
/// let projects: [Project] = try await api.get("/api/projects")
/// let token: String = try await api.post("/api/user/login", body: LoginBody(...))
/// try await api.send(.delete, "/api/projects/\(id)")
/// ```
/// All methods throw `APIError`.
public final class APIClient: @unchecked Sendable {
    public enum Method: String, Sendable {
        case get = "GET", post = "POST", put = "PUT", patch = "PATCH", delete = "DELETE"
    }

    public static let defaultBaseURL = URL(string: "https://api.d1v.ai")!
    public static let baseURLOverrideKey = "api_base_url_override"
    public static let clientName = "d1vai_app"

    public let baseURL: URL
    public let tokenBox: TokenBox
    private let transport: HTTPTransport
    private let encoder = JSONEncoder()
    private let lock = NSLock()
    private var unauthorizedHandler: (@Sendable () -> Void)?
    private var reachabilityObserver: (@Sendable (ConnectivityMonitor.RequestOutcome) -> Void)?

    public init(baseURL: URL = APIClient.resolvedBaseURL(), transport: HTTPTransport = URLSessionTransport(), tokenBox: TokenBox = TokenBox()) {
        self.baseURL = baseURL
        self.transport = transport
        self.tokenBox = tokenBox
    }

    /// Called (on an arbitrary thread) when an authenticated request is rejected with 401.
    public func setUnauthorizedHandler(_ handler: (@Sendable () -> Void)?) {
        lock.lock(); unauthorizedHandler = handler; lock.unlock()
    }

    /// Called (on an arbitrary thread) after every request: the server answered, the request
    /// failed with a network error, or something else went wrong. Feeds `ConnectivityMonitor`.
    public func setReachabilityObserver(_ observer: (@Sendable (ConnectivityMonitor.RequestOutcome) -> Void)?) {
        lock.lock(); reachabilityObserver = observer; lock.unlock()
    }

    /// Asks the server for its root page with a short timeout. True when any HTTP answer came
    /// back (even an error status): the server is reachable. Reported to the observer too.
    public func probe(timeout: TimeInterval = 8) async -> Bool {
        var request = URLRequest(url: baseURL)
        request.httpMethod = "GET"
        request.timeoutInterval = timeout
        request.setValue(APIClient.clientName, forHTTPHeaderField: "User-Agent")
        return (try? await transportSend(request)) != nil
    }

    /// Production URL, or in DEBUG builds the `api_base_url_override` environment variable / user default.
    public static func resolvedBaseURL() -> URL {
        #if DEBUG
        let candidates = [
            ProcessInfo.processInfo.environment[baseURLOverrideKey],
            UserDefaults.standard.string(forKey: baseURLOverrideKey),
        ]
        for candidate in candidates {
            var raw = (candidate ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            while raw.hasSuffix("/") { raw.removeLast() }
            if !raw.isEmpty, let url = URL(string: raw), url.scheme != nil, url.host != nil {
                return url
            }
        }
        #endif
        return defaultBaseURL
    }

    // MARK: - Typed requests

    public func get<T: Decodable>(_ path: String, query: [String: String?] = [:], timeout: TimeInterval? = nil) async throws -> T {
        try await request(.get, path, query: query, timeout: timeout)
    }

    public func post<T: Decodable>(_ path: String, query: [String: String?] = [:], body: (any Encodable)? = nil, timeout: TimeInterval? = nil) async throws -> T {
        try await request(.post, path, query: query, body: body, timeout: timeout)
    }

    public func put<T: Decodable>(_ path: String, query: [String: String?] = [:], body: (any Encodable)? = nil, timeout: TimeInterval? = nil) async throws -> T {
        try await request(.put, path, query: query, body: body, timeout: timeout)
    }

    public func patch<T: Decodable>(_ path: String, query: [String: String?] = [:], body: (any Encodable)? = nil, timeout: TimeInterval? = nil) async throws -> T {
        try await request(.patch, path, query: query, body: body, timeout: timeout)
    }

    public func delete<T: Decodable>(_ path: String, query: [String: String?] = [:], timeout: TimeInterval? = nil) async throws -> T {
        try await request(.delete, path, query: query, timeout: timeout)
    }

    /// Performs a request and discards the payload.
    public func send(_ method: Method, _ path: String, query: [String: String?] = [:], body: (any Encodable)? = nil, timeout: TimeInterval? = nil) async throws {
        let _: EmptyResponse = try await request(method, path, query: query, body: body, timeout: timeout)
    }

    public func request<T: Decodable>(
        _ method: Method,
        _ path: String,
        query: [String: String?] = [:],
        body: (any Encodable)? = nil,
        timeout: TimeInterval? = nil
    ) async throws -> T {
        var request = try makeRequest(method, path, query: query, timeout: timeout)
        if let body {
            do {
                request.httpBody = try encoder.encode(body)
            } catch {
                throw APIError.decoding(message: String(describing: error))
            }
        }
        return try await perform(request, path: path)
    }

    /// Uploads `multipart/form-data` and decodes the response like any other request.
    public func upload<T: Decodable>(_ path: String, form: MultipartForm, timeout: TimeInterval? = nil) async throws -> T {
        var request = try makeRequest(.post, path, query: [:], timeout: timeout)
        request.setValue(form.contentType, forHTTPHeaderField: "Content-Type")
        request.httpBody = form.encoded()
        return try await perform(request, path: path)
    }

    /// Fetches a binary resource with the usual headers (for example an authenticated image).
    public func data(_ path: String, query: [String: String?] = [:], timeout: TimeInterval? = nil) async throws -> Data {
        let request = try makeRequest(.get, path, query: query, timeout: timeout)
        let hadToken = request.value(forHTTPHeaderField: "Authorization") != nil
        let (data, response) = try await transportSend(request)
        guard (200..<300).contains(response.statusCode) else {
            if response.statusCode == 401 {
                noteUnauthorized(path: path, hadToken: hadToken)
                throw APIError.unauthorized(message: nil)
            }
            throw APIError.http(status: response.statusCode, message: "")
        }
        return data
    }

    // MARK: - Request building

    /// Builds the URL for `path`, avoiding a doubled `/api` when the base URL already ends with it.
    public func url(for path: String, query: [String: String?] = [:]) throws -> URL {
        guard var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false) else {
            throw APIError.invalidURL
        }
        var basePath = components.path
        while basePath.hasSuffix("/") { basePath.removeLast() }

        var endpoint = path
        var inlineQuery: [URLQueryItem] = []
        if let mark = endpoint.firstIndex(of: "?") {
            let raw = String(endpoint[endpoint.index(after: mark)...])
            endpoint = String(endpoint[..<mark])
            inlineQuery = URLComponents(string: "?\(raw)")?.queryItems ?? []
        }
        if !endpoint.hasPrefix("/") { endpoint = "/" + endpoint }
        if basePath.hasSuffix("/api"), endpoint.hasPrefix("/api/") {
            endpoint.removeFirst("/api".count)
        }
        components.path = basePath + endpoint

        var items = (components.queryItems ?? []) + inlineQuery
        for (name, value) in query.sorted(by: { $0.key < $1.key }) {
            if let value { items.append(URLQueryItem(name: name, value: value)) }
        }
        components.queryItems = items.isEmpty ? nil : items
        // URLComponents leaves "+" alone, which servers read as a space (matters for email addresses).
        components.percentEncodedQuery = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        guard let url = components.url else { throw APIError.invalidURL }
        return url
    }

    /// Headers sent with every request; mirrors the web client so gateways treat both alike.
    public func defaultHeaders() -> [String: String] {
        var headers = [
            "Accept": "application/json",
            "Content-Type": "application/json",
            "User-Agent": APIClient.clientName,
            "X-D1V-Client": APIClient.clientName,
        ]
        if let token = APIClient.normalizedToken(tokenBox.token) {
            headers["Authorization"] = "Bearer \(token)"
        }
        if (baseURL.host ?? "").hasSuffix("d1v.ai") {
            headers["Origin"] = "https://www.d1v.ai"
            headers["Referer"] = "https://www.d1v.ai/"
        }
        let locale = AppLocale.languageTag
        if !locale.isEmpty {
            headers["X-D1V-Locale"] = locale
            headers["Accept-Language"] = locale
        }
        return headers
    }

    static func normalizedToken(_ raw: String?) -> String? {
        var token = (raw ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if token.lowercased().hasPrefix("bearer ") {
            token = String(token.dropFirst("bearer ".count)).trimmingCharacters(in: .whitespaces)
        }
        return token.isEmpty ? nil : token
    }

    /// Endpoints where a 401 means "wrong credentials", not "session expired".
    static func isPublicEndpoint(_ path: String) -> Bool {
        let path = path.split(separator: "?").first.map(String.init) ?? path
        return path.hasPrefix("/api/user/login")
            || path == "/api/user/verify-code"
            || path.hasPrefix("/api/user/password/")
            || path.hasPrefix("/api/user/public/")
            || path.hasPrefix("/api/oauth/")
    }

    private func makeRequest(_ method: Method, _ path: String, query: [String: String?], timeout: TimeInterval?) throws -> URLRequest {
        var request = URLRequest(url: try url(for: path, query: query))
        request.httpMethod = method.rawValue
        request.timeoutInterval = timeout ?? 30
        for (name, value) in defaultHeaders() {
            request.setValue(value, forHTTPHeaderField: name)
        }
        return request
    }

    private func transportSend(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        do {
            let result = try await transport.send(request)
            report(.answered)
            return result
        } catch {
            report(ConnectivityMonitor.isNetworkError(error) ? .networkError : .other)
            throw error.asAPIError
        }
    }

    private func report(_ outcome: ConnectivityMonitor.RequestOutcome) {
        lock.lock(); let observer = reachabilityObserver; lock.unlock()
        observer?(outcome)
    }

    private func perform<T: Decodable>(_ request: URLRequest, path: String) async throws -> T {
        let hadToken = request.value(forHTTPHeaderField: "Authorization") != nil
        let (data, response) = try await transportSend(request)
        do {
            return try Envelope.decode(T.self, from: data, status: response.statusCode)
        } catch let error as APIError {
            if error.isUnauthorized { noteUnauthorized(path: path, hadToken: hadToken) }
            throw error
        }
    }

    private func noteUnauthorized(path: String, hadToken: Bool) {
        guard hadToken, !APIClient.isPublicEndpoint(path) else { return }
        lock.lock(); let handler = unauthorizedHandler; lock.unlock()
        handler?()
    }
}
