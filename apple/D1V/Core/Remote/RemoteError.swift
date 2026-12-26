import Foundation

/// Why something with a remote computer failed.
public enum RemoteError: Error, Equatable, Sendable {
    // The relay: HTTP refusals and close codes.
    case unauthorized
    case badRequest
    case unknownHost
    case hostOffline
    case tooMany
    case backendUnavailable
    /// 4403: the computer closed this device.
    case removed
    /// 4409
    case replaced
    /// 4410: the computer went away.
    case computerOffline
    /// 402 `host_paused` and 4402: the account's plan does not cover the computer.
    case paused
    case messageTooLarge
    case closed
    case network(String)
    // The computer's `error` frames.
    case notPaired
    case badHandshake
    case busy
    case version
    // Found on this side.
    case protocolViolation
    case decryptionFailed
    case hostKeyMismatch
    case declined
    case expired
    case timedOut

    static func closeCode(_ code: Int) -> RemoteError? {
        switch code {
        case 4402: .paused
        case 4403: .removed
        case 4409: .replaced
        case 4410: .computerOffline
        case 1009: .messageTooLarge
        default: nil
        }
    }

    static func httpStatus(_ status: Int) -> RemoteError? {
        switch status {
        case 400: .badRequest
        case 401, 403: .unauthorized
        case 402: .paused
        case 404: .unknownHost
        case 429: .tooMany
        case 502: .backendUnavailable
        case 503: .hostOffline
        default: nil
        }
    }

    static func computerCode(_ code: String?) -> RemoteError {
        switch code {
        case "not_paired": .notPaired
        case "bad_handshake": .badHandshake
        case "busy": .busy
        case "version": .version
        default: .protocolViolation
        }
    }

    /// A sentence for the screen.
    public var message: String {
        switch self {
        case .unauthorized: String(localized: "Your sign-in has expired. Sign in again.")
        case .unknownHost: String(localized: "Cloud Computer is turned off on that computer.")
        case .hostOffline, .computerOffline: String(localized: "The computer is offline.")
        case .paused: String(localized: "Your plan has paused this computer.")
        case .tooMany: String(localized: "Too many connections. Try again later.")
        case .backendUnavailable: String(localized: "The relay service is unavailable. Try again later.")
        case .removed, .notPaired: String(localized: "The computer removed access for this device.")
        case .busy: String(localized: "The computer is busy. Try again in a moment.")
        case .version: String(localized: "Update D1V on this device and on the computer.")
        case .declined: String(localized: "The computer did not allow this device.")
        case .expired: String(localized: "The request expired. Try again.")
        case .hostKeyMismatch: String(localized: "This computer’s identity could not be verified.")
        case .timedOut: String(localized: "The computer did not answer in time.")
        case .network(let detail) where !detail.isEmpty: detail
        default: String(localized: "The connection to the computer failed.")
        }
    }
}
