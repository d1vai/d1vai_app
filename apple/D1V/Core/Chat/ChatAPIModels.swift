import Foundation

// MARK: - Workspace

/// From `GET /api/workspace/status` and `POST /api/workspace/discover`.
public struct WorkspaceState: Decodable, Equatable, Sendable {
    public static let hoursExhaustedCode = "workspace_hours_exhausted"

    public var status: String?
    public var ip: String?
    public var port: Int?
    public var errorCode: String?
    public var errorMessage: String?
    public var workspaceReady: Bool?

    private enum CodingKeys: String, CodingKey {
        case status, ip, port
        case errorCode = "error_code"
        case errorMessage = "error_message"
        case workspaceReady = "workspace_ready"
    }

    public init(status: String? = nil, ip: String? = nil, port: Int? = nil, errorCode: String? = nil,
                errorMessage: String? = nil, workspaceReady: Bool? = nil) {
        self.status = status
        self.ip = ip
        self.port = port
        self.errorCode = errorCode
        self.errorMessage = errorMessage
        self.workspaceReady = workspaceReady
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        status = c.lenientString(.status)
        ip = c.lenientString(.ip)
        port = c.lenientInt(.port)
        errorCode = c.lenientString(.errorCode)
        errorMessage = c.lenientString(.errorMessage)
        workspaceReady = c.lenientBool(.workspaceReady)
    }

    /// The agent can be reached.
    public var isReady: Bool {
        if !(ip ?? "").isEmpty, (port ?? 0) > 0 { return true }
        return workspaceReady == true
    }

    public var phase: WorkspacePhase {
        if errorCode == WorkspaceState.hoursExhaustedCode { return .hoursExhausted }
        if isReady { return .ready }
        let raw = (status ?? "").trimmingCharacters(in: .whitespaces).uppercased()
        if raw.isEmpty { return .unknown }
        if ["ACTIVE", "READY", "RUNNING"].contains(raw) { return .ready }
        if raw == "SYNCING" { return .syncing }
        if raw == "STANDBY" { return .standby }
        if raw == "ARCHIVED" { return .archived }
        if raw.contains("PENDING") || raw.contains("START") || raw.contains("CREAT") || raw.contains("QUEUE") { return .starting }
        if raw.contains("FAIL") || raw.contains("ERROR") { return .error }
        return .unknown
    }
}

public enum WorkspacePhase: Equatable, Sendable {
    case unknown, starting, ready, syncing, standby, archived, error
    /// This month's cloud workspace hours are used up; the workspace stays stopped until the plan
    /// changes or the month rolls over.
    case hoursExhausted
}

// MARK: - Sessions

/// Which agent runs the prompt.
public enum ChatEngine: String, CaseIterable, Identifiable, Sendable {
    /// Quick edits.
    case claude
    /// Slower, reasons more.
    case codex

    public var id: String { rawValue }

    /// Value stored by earlier versions of the app.
    public init(stored: String?) {
        switch (stored ?? "").trimmingCharacters(in: .whitespaces).lowercased() {
        case "fast", "claude": self = .claude
        default: self = .codex
        }
    }

    public var storedValue: String { self == .claude ? "fast" : "think_hard" }
}

/// Body of `POST /api/projects/{id}/sessions/execute`.
public struct ExecuteSessionRequest: Encodable, Equatable, Sendable {
    public var prompt: String
    public var sessionType: String?
    public var sessionId: String?
    public var model: String?
    public var engine: String?
    public var optimisticMessage: String?

    private enum CodingKeys: String, CodingKey {
        case prompt
        case sessionType = "session_type"
        case sessionId = "session_id"
        case model, engine
        case optimisticMessage = "optimistic_message"
    }

    /// `continueSession` is sent only when there is a session to continue; a new session omits both fields.
    public init(prompt: String, continueSession sessionId: String?, model: String?, engine: ChatEngine) {
        self.prompt = prompt
        let session = sessionId?.trimmingCharacters(in: .whitespaces).nonEmptyOrNil
        self.sessionType = session == nil ? nil : "continue"
        self.sessionId = session
        self.model = model?.trimmingCharacters(in: .whitespaces).nonEmptyOrNil
        self.engine = engine.rawValue
        self.optimisticMessage = prompt
    }
}

/// Set when the server started a new session that carries the earlier conversation.
/// Reasons and modes may grow; unknown values are ignored.
public struct ContextHandoff: Decodable, Equatable, Sendable {
    public enum Notice: Equatable, Sendable {
        /// The old session was gone and its conversation came along in full.
        case carried
        /// Older parts of the conversation were trimmed or summarized.
        case condensed
        /// The earlier conversation could not be carried over at all.
        case dropped
    }

    public var reason: String?
    public var mode: String?

    private enum CodingKeys: String, CodingKey {
        case reason, mode
    }

    public init(reason: String? = nil, mode: String? = nil) {
        self.reason = reason
        self.mode = mode
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        reason = c.lenientString(.reason)
        mode = c.lenientString(.mode)
    }

    /// What to tell the user, or `nil` when the conversation simply went on in full.
    public var notice: Notice? {
        if mode == "dropped" { return .dropped }
        if mode == "trimmed" || mode == "summarized" { return .condensed }
        if reason == "session_expired" || reason == "session_unavailable" { return .carried }
        return nil
    }
}

public struct ExecuteSessionResponse: Decodable, Equatable, Sendable {
    public var sessionId: String
    public var websocketURL: String?
    public var turnId: String?
    public var contextHandoff: ContextHandoff?

    private enum CodingKeys: String, CodingKey {
        case sessionId = "session_id"
        case websocketURL = "websocket_url"
        case turnId = "turn_id"
        case contextHandoff = "context_handoff"
        case session
    }

    public init(sessionId: String, websocketURL: String? = nil, turnId: String? = nil, contextHandoff: ContextHandoff? = nil) {
        self.sessionId = sessionId
        self.websocketURL = websocketURL
        self.turnId = turnId
        self.contextHandoff = contextHandoff
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let nested = try? c.nestedContainer(keyedBy: CodingKeys.self, forKey: .session)
        guard let id = c.lenientString(.sessionId) ?? nested?.lenientString(.sessionId), !id.isEmpty else {
            throw DecodingError.dataCorrupted(.init(codingPath: c.codingPath, debugDescription: "Missing session_id"))
        }
        sessionId = id
        websocketURL = c.lenientString(.websocketURL) ?? nested?.lenientString(.websocketURL)
        turnId = c.lenientString(.turnId)
        contextHandoff = try? c.decodeIfPresent(ContextHandoff.self, forKey: .contextHandoff)
    }
}

/// From `GET /api/projects/{id}/sessions/active`; the server answers `null` when nothing is running.
public struct ActiveSession: Decodable, Equatable, Sendable {
    public var sessionId: String
    public var status: String
    public var websocketURL: String?

    private enum CodingKeys: String, CodingKey {
        case sessionId = "session_id"
        case status
        case websocketURL = "websocket_url"
    }

    public init(sessionId: String, status: String, websocketURL: String? = nil) {
        self.sessionId = sessionId
        self.status = status
        self.websocketURL = websocketURL
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        sessionId = (c.lenientString(.sessionId) ?? "").trimmingCharacters(in: .whitespaces)
        status = (c.lenientString(.status) ?? "").trimmingCharacters(in: .whitespaces)
        websocketURL = c.lenientString(.websocketURL)
    }

    public var isRunning: Bool { !sessionId.isEmpty && status == "running" }
}

// MARK: - Models

public struct ChatModel: Decodable, Equatable, Identifiable, Sendable {
    public var id: String
    public var name: String
    public var summary: String?

    private enum CodingKeys: String, CodingKey {
        case id, name
        case summary = "description"
    }

    public init(id: String, name: String, summary: String? = nil) {
        self.id = id
        self.name = name
        self.summary = summary
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (c.lenientString(.id) ?? "").trimmingCharacters(in: .whitespaces)
        name = c.lenientString(.name) ?? id
        summary = c.lenientString(.summary)
    }

    private var displaySource: String {
        let trimmedName = name.trimmingCharacters(in: .whitespaces)
        if id.contains("/") || id.lowercased().hasSuffix("-free") { return id }
        return trimmedName.isEmpty ? id : trimmedName
    }

    /// True for the no-cost tier of a model (`…-free`).
    public var isFreeTier: Bool {
        let lower = displaySource.lowercased()
        return lower.hasSuffix("-free") || lower.hasSuffix(" free")
    }

    /// The model name without its provider prefix or the free-tier suffix.
    public var displayName: String {
        let leaf = (displaySource.split(separator: "/").last.map(String.init) ?? displaySource).trimmingCharacters(in: .whitespaces)
        let lower = leaf.lowercased()
        let name = lower.hasSuffix("-free") || lower.hasSuffix(" free") ? String(leaf.dropLast(5)) : leaf
        return name.isEmpty ? displaySource : name
    }
}

/// From `GET /api/model-config`.
public struct ModelConfig: Decodable, Equatable, Sendable {
    public var model: String
    public var availableModels: [ChatModel]

    private enum CodingKeys: String, CodingKey {
        case model
        case availableModels = "available_models"
    }

    private struct Lossy: Decodable {
        let model: ChatModel?
        init(from decoder: Decoder) throws { model = try? ChatModel(from: decoder) }
    }

    public init(model: String, availableModels: [ChatModel]) {
        self.model = model
        self.availableModels = availableModels
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        model = (c.lenientString(.model) ?? "").trimmingCharacters(in: .whitespaces)
        availableModels = ((try? c.decodeIfPresent([Lossy].self, forKey: .availableModels)) ?? [])
            .compactMap(\.model)
            .filter { !$0.id.isEmpty }
    }
}

// MARK: - Project files

/// A node of `GET /api/projects/storage/{id}/structure`.
public struct ProjectFileNode: Decodable, Equatable, Identifiable, Sendable {
    public var name: String
    public var isDirectory: Bool
    public var size: Int?
    /// Path from the project root, without a leading slash. The root's path is empty.
    public var path: String
    /// `nil` for files so `List(children:)` shows no disclosure indicator.
    public var children: [ProjectFileNode]?

    public var id: String { path.isEmpty ? "/" : path }

    private enum CodingKeys: String, CodingKey {
        case name
        case isDirectory = "is_directory"
        case size, children
    }

    public init(name: String, isDirectory: Bool = false, size: Int? = nil, path: String = "", children: [ProjectFileNode]? = nil) {
        self.name = name
        self.isDirectory = isDirectory
        self.size = size
        self.path = path
        self.children = children
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = c.lenientString(.name) ?? ""
        isDirectory = c.lenientBool(.isDirectory) ?? false
        size = c.lenientInt(.size)
        path = ""
        let decoded = (try? c.decodeIfPresent([ProjectFileNode].self, forKey: .children)) ?? nil
        children = isDirectory ? (decoded ?? []) : nil
    }

    /// The tree with paths filled in and entries sorted: folders first, then by name.
    public func normalized(parentPath: String? = nil) -> ProjectFileNode {
        var node = self
        if let parentPath {
            node.path = parentPath.isEmpty ? name : "\(parentPath)/\(name)"
        } else {
            node.path = ""
        }
        node.children = children?
            .map { $0.normalized(parentPath: node.path) }
            .sorted { lhs, rhs in
                if lhs.isDirectory != rhs.isDirectory { return lhs.isDirectory }
                return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
            }
        return node
    }

    /// Keeps files whose name or path contains `query`, and the folders leading to them.
    public func filtered(by query: String) -> ProjectFileNode? {
        let needle = query.trimmingCharacters(in: .whitespaces)
        guard !needle.isEmpty else { return self }
        if !isDirectory {
            return path.localizedCaseInsensitiveContains(needle) ? self : nil
        }
        let kept = (children ?? []).compactMap { $0.filtered(by: needle) }
        guard !kept.isEmpty || path.isEmpty else { return nil }
        var node = self
        node.children = kept
        return node
    }

    public var fileCount: Int {
        isDirectory ? (children ?? []).reduce(0) { $0 + $1.fileCount } : 1
    }

    public var fileExtension: String {
        guard let dot = name.lastIndex(of: "."), dot != name.startIndex else { return "" }
        return String(name[name.index(after: dot)...]).lowercased()
    }

    public var isImage: Bool {
        ["png", "jpg", "jpeg", "gif", "webp", "heic", "bmp", "ico", "tiff"].contains(fileExtension)
    }
}

/// From `GET /api/projects/storage/{id}/files/{path}`.
public struct ProjectFileContent: Decodable, Equatable, Sendable {
    public var path: String
    public var content: String
    public var size: Int
    public var isBinary: Bool
    /// `base64` when the server sends binary content inline.
    public var encoding: String?

    private enum CodingKeys: String, CodingKey {
        case path, content, size, encoding
        case isBinary = "is_binary"
    }

    public init(path: String, content: String, size: Int? = nil, isBinary: Bool = false, encoding: String? = nil) {
        self.path = path
        self.content = content
        self.size = size ?? content.utf8.count
        self.isBinary = isBinary
        self.encoding = encoding
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        path = c.lenientString(.path) ?? ""
        content = c.lenientString(.content) ?? ""
        size = c.lenientInt(.size) ?? content.utf8.count
        isBinary = c.lenientBool(.isBinary) ?? false
        encoding = c.lenientString(.encoding)
    }

    /// Files above this size open read-only.
    public static let editableLimit = 1_000_000

    public var isEditable: Bool { !isBinary && size <= ProjectFileContent.editableLimit }

    /// Raw bytes when the content is base64 (images).
    public var binaryData: Data? {
        guard isBinary || encoding == "base64" else { return nil }
        return Data(base64Encoded: content, options: .ignoreUnknownCharacters)
    }
}
