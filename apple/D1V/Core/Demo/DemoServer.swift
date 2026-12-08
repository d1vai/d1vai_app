#if DEBUG
import Foundation

/// Demo mode: launch with `-demoMode 1` (DEBUG builds only).
///
/// The app starts signed in and every `APIClient` request is answered by `DemoServer`
/// from in-memory fixtures. Nothing touches the network or the Keychain.
public enum DemoMode {
    public static var isEnabled: Bool {
        UserDefaults.standard.bool(forKey: "demoMode")
    }

    /// `-demoPlan free|build|launch` picks the plan shown; defaults to Free.
    public static var plan: Plan {
        Plan(rawValue: (UserDefaults.standard.string(forKey: "demoPlan") ?? "").lowercased()) ?? .free
    }
}

/// One request as seen by a fixture.
public struct DemoRequest: Sendable {
    public let method: APIClient.Method
    public let path: String
    /// Values of `{placeholders}` in the route pattern.
    public let params: [String: String]
    public let query: [String: String]
    public let body: JSONValue?
}

/// In-memory stand-in for the backend.
///
/// Features add their own fixtures, typically from a `static func registerDemoFixtures()`
/// called where the feature creates its service:
/// ```swift
/// #if DEBUG
/// DemoServer.shared.register(.get, "/api/projects/{id}/deployments") { request in
///     ["items": [], "project": .string(request.params["id"] ?? "")]
/// }
/// #endif
/// ```
/// A handler returns the `data` payload (the server wraps it in the envelope) or throws
/// `APIError.business(code:message:)` to simulate a business error. Later registrations
/// for the same method and pattern replace earlier ones.
public final class DemoServer: HTTPTransport, @unchecked Sendable {
    public typealias Handler = @Sendable (DemoRequest) throws -> JSONValue

    public static let shared = DemoServer()

    private struct Route {
        let method: APIClient.Method
        let pattern: String
        let segments: [String]
        let handler: Handler
    }

    private let lock = NSLock()
    private var routes: [Route] = []
    /// Simulated latency, so loading states are visible.
    public var latency: Duration = .milliseconds(250)

    public init() {}

    public func register(_ method: APIClient.Method, _ pattern: String, handler: @escaping Handler) {
        let route = Route(method: method, pattern: pattern, segments: DemoServer.split(pattern), handler: handler)
        lock.lock()
        routes.removeAll { $0.method == method && $0.pattern == pattern }
        routes.append(route)
        lock.unlock()
    }

    /// Registers a fixed payload written as JSON text.
    public func register(_ method: APIClient.Method, _ pattern: String, json: String) {
        let value = (try? JSONDecoder().decode(JSONValue.self, from: Data(json.utf8))) ?? .null
        register(method, pattern) { _ in value }
    }

    public func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        try await Task.sleep(for: latency)
        guard let url = request.url, let method = APIClient.Method(rawValue: request.httpMethod ?? "GET") else {
            throw APIError.invalidURL
        }
        let segments = DemoServer.split(url.path)
        let candidates = candidates(method: method, segmentCount: segments.count)

        // Prefer literal matches over placeholder matches ("/projects/templates" vs "/projects/{id}").
        var best: (route: Route, params: [String: String], literals: Int)?
        for route in candidates {
            guard let match = DemoServer.match(route.segments, segments) else { continue }
            if best == nil || match.literals > best!.literals {
                best = (route, match.params, match.literals)
            }
        }
        guard let best else {
            throw APIError.demoUnavailable(route: "\(method.rawValue) \(url.path)")
        }

        var query: [String: String] = [:]
        for item in URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? [] {
            query[item.name] = item.value ?? ""
        }
        let body = request.httpBody.flatMap { try? JSONDecoder().decode(JSONValue.self, from: $0) }
        let demoRequest = DemoRequest(method: method, path: url.path, params: best.params, query: query, body: body)

        let envelope: JSONValue
        do {
            let payload = try best.route.handler(demoRequest)
            envelope = ["code": 0, "msg": "success", "data": payload]
        } catch let error as APIError {
            envelope = ["code": .number(Double(error.businessCode ?? -1)), "msg": .string(error.userMessage), "data": nil]
        }
        let data = try JSONEncoder().encode(envelope)
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/json"])!
        return (data, response)
    }

    private func candidates(method: APIClient.Method, segmentCount: Int) -> [Route] {
        lock.lock(); defer { lock.unlock() }
        return routes.filter { $0.method == method && $0.segments.count == segmentCount }
    }

    private static func split(_ path: String) -> [String] {
        path.split(separator: "/").map(String.init)
    }

    private static func match(_ pattern: [String], _ path: [String]) -> (params: [String: String], literals: Int)? {
        var params: [String: String] = [:]
        var literals = 0
        for (expected, actual) in zip(pattern, path) {
            if expected.hasPrefix("{"), expected.hasSuffix("}") {
                params[String(expected.dropFirst().dropLast())] = actual.removingPercentEncoding ?? actual
            } else if expected == actual {
                literals += 1
            } else {
                return nil
            }
        }
        return (params, literals)
    }
}
#endif
