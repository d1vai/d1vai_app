import Foundation

/// Wire format of the `d1v-terminal.v1` WebSocket protocol.
///
/// Binary frames carry terminal bytes behind a one-byte channel prefix (client input `0x00`,
/// server output `0x01`). Text frames carry JSON control messages.
public enum TerminalProtocol {
    public static let version = 1
    public static let subprotocol = "d1v-terminal.v1"
    public static let inputChannel: UInt8 = 0x00
    public static let outputChannel: UInt8 = 0x01
    public static let maxBinaryPayloadBytes = 64 * 1024
    public static let maxControlFrameBytes = 8 * 1024
    public static let maxColumns = 1000
    public static let maxRows = 500
    public static let terminalType = "xterm-256color"

    public enum Signal: String, Sendable, CaseIterable {
        case interrupt = "SIGINT", terminate = "SIGTERM", hangup = "SIGHUP"
    }

    // MARK: - Binary frames

    /// One input frame. Throws when the payload is larger than a frame may carry.
    public static func encodeInput(_ payload: Data) throws -> Data {
        guard payload.count <= maxBinaryPayloadBytes else {
            throw TerminalProtocolError.binaryFrameTooLarge
        }
        var frame = Data(capacity: payload.count + 1)
        frame.append(inputChannel)
        frame.append(payload)
        return frame
    }

    /// Splits input of any size (for example a large paste) into frames of at most 64 KB.
    public static func encodeInputFrames(_ payload: Data) -> [Data] {
        guard !payload.isEmpty else { return [] }
        var frames: [Data] = []
        var offset = payload.startIndex
        while offset < payload.endIndex {
            let end = payload.index(offset, offsetBy: maxBinaryPayloadBytes, limitedBy: payload.endIndex) ?? payload.endIndex
            var frame = Data(capacity: end - offset + 1)
            frame.append(inputChannel)
            frame.append(payload[offset..<end])
            frames.append(frame)
            offset = end
        }
        return frames
    }

    /// The terminal bytes of a server frame.
    public static func decodeOutput(_ frame: Data) throws -> Data {
        guard let channel = frame.first else { throw TerminalProtocolError.emptyBinaryFrame }
        guard channel == outputChannel else { throw TerminalProtocolError.binaryChannelNotAllowed }
        guard frame.count - 1 <= maxBinaryPayloadBytes else { throw TerminalProtocolError.binaryFrameTooLarge }
        return frame.dropFirst().withUnsafeBytes { Data($0) }
    }

    // MARK: - Client control frames

    public static func encodeOpen(columns: Int, rows: Int) throws -> String {
        try validateSize(columns: columns, rows: rows)
        return encodeControl([
            ("type", .string("open")), ("version", .int(version)), ("cols", .int(columns)),
            ("rows", .int(rows)), ("term", .string(terminalType)),
        ])
    }

    public static func encodeResize(columns: Int, rows: Int) throws -> String {
        try validateSize(columns: columns, rows: rows)
        return encodeControl([("type", .string("resize")), ("cols", .int(columns)), ("rows", .int(rows))])
    }

    public static func encodePing(timestamp: Int) -> String {
        encodeControl([("type", .string("ping")), ("timestamp", .int(timestamp))])
    }

    public static func encodeSignal(_ signal: Signal) -> String {
        encodeControl([("type", .string("signal")), ("signal", .string(signal.rawValue))])
    }

    public static func encodeDetach() -> String {
        encodeControl([("type", .string("detach"))])
    }

    // MARK: - Server control frames

    public static func decodeControl(_ frame: String) throws -> TerminalServerControl {
        let data = Data(frame.utf8)
        guard data.count <= maxControlFrameBytes else { throw TerminalProtocolError.controlFrameTooLarge }
        guard let raw = try? JSONSerialization.jsonObject(with: data) else {
            throw TerminalProtocolError.invalidControlJSON
        }
        guard let object = raw as? [String: Any] else { throw TerminalProtocolError.invalidControlShape }
        switch object["type"] as? String {
        case "ready":
            return .ready(sessionId: try requiredString(object, "session_id"), cwd: try requiredString(object, "cwd"))
        case "pong":
            return .pong(timestamp: try requiredInt(object, "timestamp"))
        case "cwd":
            return .cwd(path: try requiredString(object, "path"))
        case "exit":
            return .exit(code: try optionalInt(object, "code"), signal: try optionalString(object, "signal"))
        case "error":
            guard let retryable = strictBool(object["retryable"]) else { throw TerminalProtocolError.invalidControlShape }
            return .error(code: try requiredString(object, "code"), retryable: retryable)
        default:
            throw TerminalProtocolError.unsupportedControlType
        }
    }

    // MARK: - WebSocket URL

    /// The URL to connect to: the server's URL plus `ticket`. Only `wss` is accepted
    /// (`ws` to localhost when `allowInsecureLocalhost` is set, for development).
    public static func webSocketURL(base: URL, ticket: String, allowInsecureLocalhost: Bool = false) throws -> URL {
        guard var components = URLComponents(url: base, resolvingAgainstBaseURL: false) else {
            throw TerminalProtocolError.webSocketURLNotAllowed
        }
        let scheme = (components.scheme ?? "").lowercased()
        let host = (components.host ?? "").lowercased()
        let isLocal = ["localhost", "127.0.0.1", "::1", "[::1]"].contains(host)
        let allowed = scheme == "wss" || (allowInsecureLocalhost && scheme == "ws" && isLocal)
        guard allowed, !host.isEmpty, components.user == nil, components.password == nil, components.fragment == nil else {
            throw TerminalProtocolError.webSocketURLNotAllowed
        }
        var items = (components.queryItems ?? []).filter { $0.name != "ticket" }
        items.append(URLQueryItem(name: "ticket", value: ticket))
        components.queryItems = items
        guard let url = components.url else { throw TerminalProtocolError.webSocketURLNotAllowed }
        return url
    }

    /// Hides the ticket in text that may end up in a log or an error message.
    public static func redactTicket(_ text: String) -> String {
        text.replacingOccurrences(of: #"([?&]ticket=)[^&\s]+"#, with: "$1[redacted]", options: [.regularExpression, .caseInsensitive])
    }

    // MARK: - Helpers

    private enum Scalar {
        case string(String), int(Int)
    }

    /// Serializes in the given key order so frames are stable (and easy to assert on).
    private static func encodeControl(_ fields: [(String, Scalar)]) -> String {
        let body = fields.map { key, value -> String in
            switch value {
            case .int(let number): return "\"\(key)\":\(number)"
            case .string(let text): return "\"\(key)\":\(quoted(text))"
            }
        }
        return "{" + body.joined(separator: ",") + "}"
    }

    private static func quoted(_ text: String) -> String {
        let data = (try? JSONSerialization.data(withJSONObject: [text], options: [.withoutEscapingSlashes])) ?? Data("[\"\"]".utf8)
        return String(String(decoding: data, as: UTF8.self).dropFirst().dropLast())
    }

    private static func validateSize(columns: Int, rows: Int) throws {
        guard (1...maxColumns).contains(columns), (1...maxRows).contains(rows) else {
            throw TerminalProtocolError.invalidTerminalSize
        }
    }

    private static func requiredString(_ object: [String: Any], _ key: String) throws -> String {
        guard let value = object[key] as? String, !value.isEmpty else { throw TerminalProtocolError.invalidControlShape }
        return value
    }

    private static func optionalString(_ object: [String: Any], _ key: String) throws -> String? {
        guard let raw = object[key], !(raw is NSNull) else { return nil }
        guard let value = raw as? String else { throw TerminalProtocolError.invalidControlShape }
        return value
    }

    private static func requiredInt(_ object: [String: Any], _ key: String) throws -> Int {
        guard let number = object[key] as? NSNumber, strictBool(number) == nil,
              let value = Int(exactly: number.doubleValue) else {
            throw TerminalProtocolError.invalidControlShape
        }
        return value
    }

    private static func optionalInt(_ object: [String: Any], _ key: String) throws -> Int? {
        guard let raw = object[key], !(raw is NSNull) else { return nil }
        return try requiredInt(object, key)
    }

    /// `JSONSerialization` bridges booleans to `NSNumber`; this tells real booleans from 0/1.
    private static func strictBool(_ value: Any?) -> Bool? {
        guard let number = value as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() else { return nil }
        return number.boolValue
    }
}

public enum TerminalProtocolError: String, Error, Equatable, Sendable {
    case binaryFrameTooLarge = "binary_frame_too_large"
    case emptyBinaryFrame = "empty_binary_frame"
    case binaryChannelNotAllowed = "binary_channel_not_allowed"
    case controlFrameTooLarge = "control_frame_too_large"
    case invalidControlJSON = "invalid_control_json"
    case invalidControlShape = "invalid_control_shape"
    case unsupportedControlType = "unsupported_control_type"
    case invalidTerminalSize = "invalid_terminal_size"
    case webSocketURLNotAllowed = "websocket_url_not_allowed"
}

/// A JSON control message from the server.
public enum TerminalServerControl: Equatable, Sendable {
    case ready(sessionId: String, cwd: String)
    case pong(timestamp: Int)
    case cwd(path: String)
    case exit(code: Int?, signal: String?)
    case error(code: String, retryable: Bool)
}

/// Why a connection ended without the shell exiting.
public struct TerminalFailure: Error, Equatable, Sendable {
    public let code: String
    public let retryable: Bool

    public init(_ code: String, retryable: Bool = false) {
        self.code = code
        self.retryable = retryable
    }

    public static let connectFailed = TerminalFailure("websocket_connect_failed", retryable: true)
    public static let socketClosed = TerminalFailure("websocket_closed", retryable: true)
    public static let heartbeatTimeout = TerminalFailure("terminal_heartbeat_timeout", retryable: true)
    public static let subprotocolMismatch = TerminalFailure("websocket_subprotocol_mismatch")
    public static let protocolError = TerminalFailure("terminal_protocol_error")
    public static let sessionMismatch = TerminalFailure("terminal_session_mismatch")
}

/// Decides what to do after a connection fails.
public struct TerminalReconnectPolicy: Equatable, Sendable {
    public enum Decision: Equatable, Sendable {
        /// Wait, then connect again. `refreshTicket` is true when a new ticket must be requested first.
        case reconnect(after: TimeInterval, refreshTicket: Bool)
        case giveUp
    }

    public var maxAttempts: Int
    public var baseDelay: TimeInterval
    public var maxDelay: TimeInterval
    /// A ticket this close to expiry is treated as expired.
    public var ticketLeeway: TimeInterval

    public init(maxAttempts: Int = 5, baseDelay: TimeInterval = 1, maxDelay: TimeInterval = 15, ticketLeeway: TimeInterval = 5) {
        self.maxAttempts = maxAttempts
        self.baseDelay = baseDelay
        self.maxDelay = maxDelay
        self.ticketLeeway = ticketLeeway
    }

    /// - Parameters:
    ///   - attempt: reconnects already made since the session was last ready (0 for the first).
    ///   - ticketUsed: tickets are single-use, so one that reached the server has to be replaced.
    public func decide(failure: TerminalFailure, attempt: Int, ticketUsed: Bool, ticketExpiresAt: Date?, now: Date = Date()) -> Decision {
        guard failure.retryable, attempt < maxAttempts else { return .giveUp }
        let delay = min(maxDelay, baseDelay * pow(2, Double(max(0, attempt))))
        return .reconnect(after: delay, refreshTicket: ticketUsed || isTicketExpired(ticketExpiresAt, now: now.addingTimeInterval(delay)))
    }

    public func isTicketExpired(_ expiresAt: Date?, now: Date = Date()) -> Bool {
        guard let expiresAt else { return true }
        return expiresAt.timeIntervalSince(now) <= ticketLeeway
    }
}
