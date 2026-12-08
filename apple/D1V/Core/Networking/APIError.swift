import Foundation

/// Every failure surfaced by `APIClient`.
public enum APIError: Error, Equatable, Sendable {
    /// HTTP 401 or envelope code 401. The session has been cleared by the time this is thrown.
    case unauthorized(message: String?)
    /// Business code 40301: the plan's project limit is reached. Show an upgrade prompt.
    case projectLimitReached(message: String)
    /// Business code 40302: this month's cloud workspace hours are used up. Show an upgrade prompt.
    case workspaceHoursExhausted(message: String)
    /// Any other non-zero envelope code (often delivered with HTTP 200).
    case business(code: Int, message: String)
    /// Non-2xx response without a recognizable business code.
    case http(status: Int, message: String)
    /// The request never produced a response (offline, timeout, TLS…).
    case transport(message: String)
    /// The response arrived but did not match the expected shape.
    case decoding(message: String)
    case invalidURL
    case cancelled
    /// Demo mode only: no fixture is registered for this request.
    case demoUnavailable(route: String)

    public static let projectLimitCode = 40301
    public static let workspaceHoursCode = 40302

    /// Maps an envelope business code to the matching case.
    public static func fromBusiness(code: Int, message: String) -> APIError {
        switch code {
        case 401: return .unauthorized(message: message.isEmpty ? nil : message)
        case projectLimitCode: return .projectLimitReached(message: message)
        case workspaceHoursCode: return .workspaceHoursExhausted(message: message)
        default: return .business(code: code, message: message)
        }
    }

    /// True for the two plan-limit codes; the UI should offer an upgrade instead of a plain error.
    public var isPlanLimit: Bool {
        switch self {
        case .projectLimitReached, .workspaceHoursExhausted: return true
        default: return false
        }
    }

    public var isUnauthorized: Bool {
        if case .unauthorized = self { return true }
        return false
    }

    public var isCancelled: Bool { self == .cancelled }

    /// The numeric business code when the server sent one.
    public var businessCode: Int? {
        switch self {
        case .unauthorized: return 401
        case .projectLimitReached: return APIError.projectLimitCode
        case .workspaceHoursExhausted: return APIError.workspaceHoursCode
        case .business(let code, _): return code
        default: return nil
        }
    }
}

extension APIError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case .unauthorized(let message):
            return message ?? String(localized: "Your session has expired. Please sign in again.")
        case .projectLimitReached(let message), .workspaceHoursExhausted(let message),
             .business(_, let message):
            return message.isEmpty ? String(localized: "Something went wrong. Please try again.") : message
        case .http(let status, let message):
            return message.isEmpty ? String(localized: "The server returned an error (\(status)).") : message
        case .transport(let message):
            return message.isEmpty ? String(localized: "Can't reach the server. Check your connection and try again.") : message
        case .decoding:
            return String(localized: "The server sent a response this version of the app can't read.")
        case .invalidURL:
            return String(localized: "The request address is invalid.")
        case .cancelled:
            return String(localized: "The request was cancelled.")
        case .demoUnavailable:
            return String(localized: "This action isn't available in demo mode.")
        }
    }
}

extension Error {
    /// A message suitable for showing to the user.
    public var userMessage: String {
        (self as? LocalizedError)?.errorDescription ?? localizedDescription
    }

    /// The error as an `APIError`, mapping cancellation and URL errors.
    public var asAPIError: APIError {
        if let api = self as? APIError { return api }
        if self is CancellationError { return .cancelled }
        if let url = self as? URLError {
            return url.code == .cancelled ? .cancelled : .transport(message: url.localizedDescription)
        }
        return .transport(message: localizedDescription)
    }
}
