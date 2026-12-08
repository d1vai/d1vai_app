import Foundation

/// Source of stream frames for a session. The live implementation is a WebSocket; demo mode and
/// tests supply scripted frames.
public protocol ChatStreamProviding: Sendable {
    /// Frames of one connection. The stream finishes when the server closes it and throws
    /// `ChatStreamError` when it fails.
    func frames(sessionId: String, websocketURL: String?) -> AsyncThrowingStream<JSONValue, Error>
}

public enum ChatStreamError: Error, Equatable, Sendable {
    /// Not signed in, or the URL could not be built.
    case unavailable
    /// The server refused the connection (sign-in or ownership). Reconnecting will not help.
    case rejected
    case disconnected
}

/// Receive-only WebSocket for `/api/projects/ws/session/{session_id}`.
public struct ChatSocket: ChatStreamProviding {
    private let api: APIClient
    private let session: URLSession

    public init(api: APIClient, session: URLSession = .shared) {
        self.api = api
        self.session = session
    }

    /// Builds the socket URL. `override` is what the server returned, which may be a full
    /// `ws(s)`/`http(s)` URL or only a path; the token is added unless already present.
    public static func url(baseURL: URL, sessionId: String, token: String, override: String? = nil) -> URL? {
        guard var base = URLComponents(url: baseURL, resolvingAgainstBaseURL: false) else { return nil }
        base.scheme = base.scheme == "http" ? "ws" : "wss"
        base.query = nil

        var components: URLComponents
        let raw = override?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if raw.isEmpty {
            components = base
            components.path = "/api/projects/ws/session/\(sessionId)"
        } else if let parsed = URLComponents(string: raw) {
            switch parsed.scheme?.lowercased() {
            case nil, "":
                components = base
                components.path = parsed.path.hasPrefix("/") ? parsed.path : "/" + parsed.path
                components.queryItems = parsed.queryItems
            case "http":
                components = parsed
                components.scheme = "ws"
            case "https":
                components = parsed
                components.scheme = "wss"
            default:
                components = parsed
            }
        } else {
            return nil
        }

        var items = components.queryItems ?? []
        if !items.contains(where: { $0.name == "token" }) {
            items.append(URLQueryItem(name: "token", value: token))
        }
        components.queryItems = items
        return components.url
    }

    public func frames(sessionId: String, websocketURL: String?) -> AsyncThrowingStream<JSONValue, Error> {
        AsyncThrowingStream { continuation in
            guard let token = APIClient.normalizedToken(api.tokenBox.token),
                  let url = ChatSocket.url(baseURL: api.baseURL, sessionId: sessionId, token: token, override: websocketURL) else {
                continuation.finish(throwing: ChatStreamError.unavailable)
                return
            }
            var request = URLRequest(url: url)
            for (name, value) in api.defaultHeaders() where name == "Origin" || name == "User-Agent" {
                request.setValue(value, forHTTPHeaderField: name)
            }
            let task = session.webSocketTask(with: request)
            task.maximumMessageSize = 16 * 1024 * 1024
            task.resume()

            let reader = Task {
                do {
                    while !Task.isCancelled {
                        let message = try await task.receive()
                        let text: String?
                        switch message {
                        case .string(let value): text = value
                        case .data(let data): text = String(data: data, encoding: .utf8)
                        @unknown default: text = nil
                        }
                        if let text, let frame = JSONValue.parse(text) {
                            continuation.yield(frame)
                        }
                    }
                    continuation.finish()
                } catch {
                    let code = task.closeCode.rawValue
                    if Task.isCancelled {
                        continuation.finish()
                    } else if code == 4401 || code == 4404 {
                        continuation.finish(throwing: ChatStreamError.rejected)
                    } else if code == 1000 {
                        continuation.finish()
                    } else {
                        continuation.finish(throwing: ChatStreamError.disconnected)
                    }
                }
            }
            continuation.onTermination = { _ in
                reader.cancel()
                task.cancel(with: .normalClosure, reason: nil)
            }
        }
    }
}
