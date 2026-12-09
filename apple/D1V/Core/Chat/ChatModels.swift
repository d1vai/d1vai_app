import Foundation

// MARK: - JSON helpers

extension JSONValue {
    /// The members when this is an object.
    var fields: [String: JSONValue]? {
        if case .object(let dict) = self { return dict }
        return nil
    }

    /// The value when this is a string (no coercion).
    var text: String? {
        if case .string(let value) = self { return value }
        return nil
    }

    var isJSONNull: Bool { self == .null }

    /// Any value as display text: strings as they are, everything else as compact JSON.
    var looseText: String {
        switch self {
        case .null: return ""
        case .string(let value): return value
        case .bool, .number: return stringValue ?? ""
        case .array, .object: return stableJSON
        }
    }

    /// JSON text with object keys sorted, so equal values always produce equal text.
    var stableJSON: String {
        switch self {
        case .null: return "null"
        case .bool(let value): return value ? "true" : "false"
        case .number(let value):
            return value.rounded() == value && abs(value) < 1e15 ? String(Int64(value)) : String(value)
        case .string(let value):
            guard let data = try? JSONEncoder().encode(value), let text = String(data: data, encoding: .utf8) else {
                return "\"\(value)\""
            }
            return text
        case .array(let items):
            return "[" + items.map(\.stableJSON).joined(separator: ",") + "]"
        case .object(let dict):
            let body = dict.keys.sorted().map { key in
                "\(JSONValue.string(key).stableJSON):\(dict[key]?.stableJSON ?? "null")"
            }
            return "{" + body.joined(separator: ",") + "}"
        }
    }

    /// Indented JSON for showing a payload to the user.
    var prettyJSON: String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        guard let data = try? encoder.encode(self), let text = String(data: data, encoding: .utf8) else {
            return stableJSON
        }
        return text
    }

    /// Parses JSON text; `nil` when it is not valid JSON.
    static func parse(_ text: String) -> JSONValue? {
        try? JSONDecoder().decode(JSONValue.self, from: Data(text.utf8))
    }

    /// Some rows store the payload as JSON text. Returns the decoded value when it looks like JSON.
    var coercedPayload: JSONValue {
        guard case .string(let raw) = self else { return self }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("{") || trimmed.hasPrefix("[") else { return self }
        return JSONValue.parse(trimmed) ?? self
    }
}

// MARK: - Messages

/// Who a chat message is from, or what kind of notice it is.
public enum ChatRole: String, Equatable, Sendable {
    case user, assistant, system, warning, error
}

/// Delivery state of a message the user sent from this device.
public enum ChatDeliveryStatus: String, Equatable, Sendable {
    case pending, sent, failed
}

public enum ToolStatus: String, Equatable, Sendable {
    case processing, done, error, warning

    init(raw: String?) {
        self = ToolStatus(rawValue: (raw ?? "").lowercased()) ?? .done
    }
}

/// One tool invocation by the agent, with its output once the result arrives.
public struct ToolCall: Equatable, Sendable {
    public var id: String?
    public var name: String
    public var input: JSONValue?
    public var status: ToolStatus
    public var output: String?
    public var outputIsError: Bool

    public init(id: String? = nil, name: String, input: JSONValue? = nil, status: ToolStatus = .processing,
                output: String? = nil, outputIsError: Bool = false) {
        self.id = id
        self.name = name
        self.input = input
        self.status = status
        self.output = output
        self.outputIsError = outputIsError
    }

    var trimmedID: String? {
        let value = (id ?? "").trimmingCharacters(in: .whitespaces)
        return value.isEmpty ? nil : value
    }
}

/// Progress of a preview deployment reported in the chat stream.
public struct DeploymentStatus: Equatable, Sendable {
    public enum Phase: String, Equatable, Sendable {
        case started, checking, autoFixing, succeeded, failed, gaveUp

        public var isInProgress: Bool {
            switch self {
            case .started, .checking, .autoFixing: return true
            case .succeeded, .failed, .gaveUp: return false
            }
        }
    }

    public var phase: Phase
    public var url: String?
    public var retryCount: Int?
    public var maxRetries: Int?
    /// Build log excerpt or the last error.
    public var detail: String?

    public init(phase: Phase, url: String? = nil, retryCount: Int? = nil, maxRetries: Int? = nil, detail: String? = nil) {
        self.phase = phase
        self.url = url
        self.retryCount = retryCount
        self.maxRetries = maxRetries
        self.detail = detail
    }
}

/// One renderable piece of a chat message.
public enum ChatContent: Equatable, Sendable {
    case text(String)
    case thinking(String)
    /// Tool output that has not been attached to its tool call yet. `subtype` is
    /// `tool_result[:id]` or `tool_result_error[:id]`.
    case code(String, subtype: String?)
    case tool(ToolCall)
    /// The agent's final summary for a run.
    case result(JSONValue)
    case gitCommit(projectId: String?, message: String, files: [String])
    case gitPush(projectId: String?, branch: String, success: Bool, error: String?)
    case deployment(DeploymentStatus)
    case failure(String)
    /// The run was stopped by the user.
    case cancelled
    /// A payload the app does not know how to render.
    case raw(JSONValue)

    var isText: Bool {
        if case .text = self { return true }
        return false
    }

    var isThinking: Bool {
        if case .thinking = self { return true }
        return false
    }

    var toolCall: ToolCall? {
        if case .tool(let call) = self { return call }
        return nil
    }

    var deployment: DeploymentStatus? {
        if case .deployment(let status) = self { return status }
        return nil
    }

    var resultPayload: JSONValue? {
        if case .result(let payload) = self { return payload }
        return nil
    }

    var plainText: String? {
        if case .text(let value) = self { return value }
        return nil
    }
}

public struct ChatMessage: Identifiable, Equatable, Sendable {
    public var id: String
    public var role: ChatRole
    public var createdAt: Date
    public var contents: [ChatContent]
    /// Groups everything produced for one prompt.
    public var turnId: String?
    /// Stream identity used to drop frames that arrive twice.
    public var streamKey: String?
    public var delivery: ChatDeliveryStatus?
    /// Image URLs the user attached to this prompt.
    public var attachments: [String]

    public init(id: String, role: ChatRole, createdAt: Date = Date(), contents: [ChatContent], turnId: String? = nil,
                streamKey: String? = nil, delivery: ChatDeliveryStatus? = nil, attachments: [String] = []) {
        self.id = id
        self.role = role
        self.createdAt = createdAt
        self.contents = contents
        self.turnId = turnId
        self.streamKey = streamKey
        self.delivery = delivery
        self.attachments = attachments
    }

    /// True when every part is text and at least one is not blank.
    var isOnlyText: Bool {
        !contents.isEmpty && contents.allSatisfy(\.isText)
    }

    /// Everything a person would read, for copy and share.
    public var copyText: String {
        contents.compactMap { content -> String? in
            switch content {
            case .text(let value), .thinking(let value), .failure(let value): return value
            case .code(let value, _): return value
            case .tool(let call): return call.output
            case .result(let payload): return ChatPayloadParser.resultText(payload)
            case .gitCommit(_, let message, _): return message
            case .gitPush(_, let branch, _, let error): return error ?? branch
            case .deployment(let status): return status.url ?? status.detail
            case .cancelled: return nil
            case .raw(let payload): return payload.prettyJSON
            }
        }
        .filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        .joined(separator: "\n\n")
    }
}

// MARK: - History

/// One row of `GET /api/projects/{id}/history`.
public struct ChatHistoryEntry: Decodable, Equatable, Sendable {
    public var id: String
    public var projectId: String
    public var direction: String
    public var messageType: String?
    public var messageText: String?
    public var payload: JSONValue
    public var createdAt: Date
    public var createdAtRaw: String

    private enum CodingKeys: String, CodingKey {
        case id
        case projectId = "project_id"
        case direction
        case messageType = "message_type"
        case messageText = "message_text"
        case payload
        case createdAt = "created_at"
    }

    public init(id: String, projectId: String = "", direction: String, messageType: String? = nil,
                messageText: String? = nil, payload: JSONValue = .null, createdAt: Date) {
        self.id = id
        self.projectId = projectId
        self.direction = direction
        self.messageType = messageType
        self.messageText = messageText
        self.payload = payload
        self.createdAt = createdAt
        self.createdAtRaw = DateParsing.serverTimestamp(createdAt)
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = c.lenientString(.id) ?? ""
        projectId = c.lenientString(.projectId) ?? ""
        direction = c.lenientString(.direction) ?? ""
        messageType = c.lenientString(.messageType)
        messageText = c.lenientString(.messageText)
        payload = (try? c.decodeIfPresent(JSONValue.self, forKey: .payload)) ?? .null
        createdAtRaw = c.lenientString(.createdAt) ?? ""
        createdAt = DateParsing.parse(createdAtRaw) ?? .distantPast
    }

    /// The server's row id. Ids are integers, handed out in insertion order.
    public var numericId: Int? { Int(id) }

    /// Chronological order. Timestamps have one-second resolution and a streamed reply writes many
    /// rows per second, so rows of the same second are ordered by their numeric id, like the server does.
    public static func isOrderedBefore(_ lhs: ChatHistoryEntry, _ rhs: ChatHistoryEntry) -> Bool {
        if lhs.createdAt != rhs.createdAt { return lhs.createdAt < rhs.createdAt }
        if let left = lhs.numericId, let right = rhs.numericId { return left < right }
        return lhs.id < rhs.id
    }
}

/// History comes either as a bare list or wrapped in an object; rows that fail to decode are skipped.
struct ChatHistoryPage: Decodable {
    var entries: [ChatHistoryEntry]

    private struct Lossy: Decodable {
        let entry: ChatHistoryEntry?
        init(from decoder: Decoder) throws {
            entry = try? ChatHistoryEntry(from: decoder)
        }
    }

    private struct AnyKey: CodingKey {
        var stringValue: String
        var intValue: Int? { nil }
        init?(stringValue: String) { self.stringValue = stringValue }
        init?(intValue: Int) { return nil }
    }

    init(from decoder: Decoder) throws {
        if let list = try? decoder.singleValueContainer().decode([Lossy].self) {
            entries = list.compactMap(\.entry)
            return
        }
        let container = try decoder.container(keyedBy: AnyKey.self)
        for name in ["data", "items", "history", "messages"] {
            if let key = AnyKey(stringValue: name), let list = try? container.decode([Lossy].self, forKey: key) {
                entries = list.compactMap(\.entry)
                return
            }
        }
        entries = []
    }
}
