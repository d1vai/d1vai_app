import Foundation

// Codable mirrors of the `d1v-proto` crate (d1v-cli/d1v-proto/src/*.rs), the wire protocol of the
// local daemon `d1vd`. The Rust types are the source of truth: field names are snake_case, enums
// are serialized as snake_case strings, tagged unions use the same tag field as serde, and
// `Event` carries its body flattened next to its own fields with the tag `type`.
//
// Values this client does not know yet (a new enum case, a new event type) decode to `.unknown`
// instead of failing, so an older app keeps working against a newer daemon of the same protocol.

/// Protocol constants shared with the daemon.
public enum LocalProtocol {
    /// `PROTOCOL_VERSION` in `d1v-proto/src/lib.rs`. Exchanged in `hello`.
    public static let version: UInt32 = 1
}

/// Milliseconds since the Unix epoch (`Millis` in Rust).
public typealias LocalMillis = Int64

extension LocalMillis {
    /// The timestamp as a `Date`.
    public var localDate: Date { Date(timeIntervalSince1970: TimeInterval(self) / 1000) }
}

// MARK: - Lossy string enums

/// A string enum that decodes values it does not know to `unknown` instead of throwing.
public protocol LocalWireEnum: RawRepresentable, Codable, Hashable, Sendable where RawValue == String {
    /// The case used for values this client does not know.
    static var unknown: Self { get }
}

extension LocalWireEnum {
    public init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = Self(rawValue: raw) ?? .unknown
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }
}

// MARK: - rpc.rs

/// Stable, machine-readable failure reasons (`ErrorCode`).
public enum LocalErrorCode: String, LocalWireEnum, CaseIterable {
    case parseError = "parse_error"
    case invalidRequest = "invalid_request"
    case methodNotFound = "method_not_found"
    case invalidParams = "invalid_params"
    case `internal` = "internal"
    /// `hello` has not been exchanged, or the protocol versions differ.
    case versionMismatch = "version_mismatch"
    case notFound = "not_found"
    /// The target exists but is in a state that does not allow the call.
    case conflict
    /// A capability provider (app pane, helper, browser) is not connected.
    case unavailable
    case permissionDenied = "permission_denied"
    case unknown
}

/// The `error` member of a JSON-RPC response (`RpcError`).
public struct LocalRPCError: Codable, Equatable, Sendable, Error {
    public var code: LocalErrorCode
    public var message: String
    public var data: JSONValue?

    public init(code: LocalErrorCode, message: String, data: JSONValue? = nil) {
        self.code = code
        self.message = message
        self.data = data
    }

    enum CodingKeys: String, CodingKey { case code, message, data }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        code = try container.decode(LocalErrorCode.self, forKey: .code)
        message = try container.decode(String.self, forKey: .message)
        // `Option<Value>`: serde reads a JSON null as `None`.
        let value = try container.decodeIfPresent(JSONValue.self, forKey: .data)
        data = value == .null ? nil : value
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(code, forKey: .code)
        try container.encode(message, forKey: .message)
        try container.encodeIfPresent(data, forKey: .data)
    }
}

/// One line on the socket, classified the way serde's untagged `Frame` is: a request has an `id`
/// and a `method`, a response an `id` only, a notification a `method` only.
public enum LocalFrame: Equatable, Sendable {
    case request(id: UInt64, method: String)
    /// `error` is set for a failed call; otherwise the call succeeded and `result` may be absent
    /// (a method that returns nothing).
    case response(id: UInt64, error: LocalRPCError?)
    case notification(method: String)

    private struct Header: Decodable {
        let jsonrpc: String
        let id: UInt64?
        let method: String?
        let error: LocalRPCError?
    }

    /// Classifies a line. The caller decodes `params` or `result` with `LocalParams` /
    /// `LocalResult` from the same bytes, so numbers keep their full precision.
    public static func classify(_ line: Data) throws -> LocalFrame {
        let header = try JSONDecoder().decode(Header.self, from: line)
        guard header.jsonrpc == "2.0" else { throw LocalProtocolError.notJSONRPC }
        switch (header.id, header.method) {
        case let (id?, method?): return .request(id: id, method: method)
        case let (id?, nil): return .response(id: id, error: header.error)
        case let (nil, method?): return .notification(method: method)
        case (nil, nil): throw LocalProtocolError.notJSONRPC
        }
    }
}

/// Failures reading the wire format.
public enum LocalProtocolError: Error, Equatable, Sendable {
    /// The line is JSON but not a JSON-RPC 2.0 frame.
    case notJSONRPC
}

/// Reads the `params` member of a request or notification line.
public struct LocalParams<P: Decodable>: Decodable {
    public let params: P

    public static func decode(_ line: Data) throws -> P {
        try JSONDecoder().decode(LocalParams<P>.self, from: line).params
    }
}

/// Reads the `result` member of a response line. A missing or null result decodes as
/// `LocalEmpty` for methods that return nothing.
public struct LocalResult<R: Decodable>: Decodable {
    public let result: R

    enum CodingKeys: String, CodingKey { case result }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        if let empty = LocalEmpty() as? R {
            result = empty
        } else {
            result = try container.decode(R.self, forKey: .result)
        }
    }

    public static func decode(_ line: Data) throws -> R {
        try JSONDecoder().decode(LocalResult<R>.self, from: line).result
    }
}

/// The result of a method that returns nothing useful; decodes from anything.
public struct LocalEmpty: Codable, Equatable, Sendable {
    public init() {}
    public init(from decoder: Decoder) throws {}
    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encodeNil()
    }
}

/// Builds outgoing frames. Output never contains a newline, so one frame is one line.
public enum LocalFrameEncoder {
    private struct RequestFrame<P: Encodable>: Encodable {
        let jsonrpc = "2.0"
        let id: UInt64
        let method: String
        let params: P?

        enum CodingKeys: String, CodingKey { case jsonrpc, id, method, params }

        func encode(to encoder: Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(jsonrpc, forKey: .jsonrpc)
            try container.encode(id, forKey: .id)
            try container.encode(method, forKey: .method)
            // Omitted params read as `Value::Null` on the daemon (`#[serde(default)]`).
            try container.encodeIfPresent(params, forKey: .params)
        }
    }

    private struct ResponseFrame<R: Encodable>: Encodable {
        let jsonrpc = "2.0"
        let id: UInt64
        let result: R?
        let error: LocalRPCError?

        enum CodingKeys: String, CodingKey { case jsonrpc, id, result, error }

        func encode(to encoder: Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(jsonrpc, forKey: .jsonrpc)
            try container.encode(id, forKey: .id)
            try container.encodeIfPresent(result, forKey: .result)
            try container.encodeIfPresent(error, forKey: .error)
        }
    }

    private struct NotificationFrame<P: Encodable>: Encodable {
        let jsonrpc = "2.0"
        let method: String
        let params: P
    }

    static func makeEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return encoder
    }

    private static func line<T: Encodable>(_ value: T) throws -> String {
        String(decoding: try makeEncoder().encode(value), as: UTF8.self)
    }

    public static func request<P: Encodable>(id: UInt64, method: String, params: P?) throws -> String {
        try line(RequestFrame(id: id, method: method, params: params))
    }

    public static func response<R: Encodable>(id: UInt64, result: R) throws -> String {
        try line(ResponseFrame(id: id, result: result, error: nil))
    }

    public static func errorResponse(id: UInt64, error: LocalRPCError) throws -> String {
        try line(ResponseFrame<LocalEmpty>(id: id, result: nil, error: error))
    }

    /// Server-side frames, used by the scripted daemon in demo mode and tests.
    public static func notification<P: Encodable>(method: String, params: P) throws -> String {
        try line(NotificationFrame(method: method, params: params))
    }
}

// MARK: - session.rs

public typealias LocalSessionID = String
public typealias LocalTurnID = String
public typealias LocalTaskID = String

/// `SessionInfo`.
public struct LocalSessionInfo: Codable, Equatable, Identifiable, Sendable {
    public var id: LocalSessionID
    public var title: String
    /// Directory the session works in (a worktree path when isolated).
    public var cwd: String
    /// Session that started this one, if any.
    public var parentId: LocalSessionID?
    public var state: LocalSessionState
    public var preset: LocalPermissionPreset
    public var engine: LocalEngine
    /// Provider profile id; nil means the project's PAI key.
    public var provider: String?
    public var model: String
    /// Stable index into the session tag palette, so a session keeps its colour.
    public var color: UInt8
    /// Last event sequence number in this session.
    public var lastSeq: UInt64
    public var createdAt: LocalMillis
    public var updatedAt: LocalMillis
    /// One emoji shown before the title; nil until the daemon or the user picks one.
    public var emoji: String?
    /// Who wrote `title`. The daemon only regenerates titles that are not `user`.
    public var titleSource: LocalTitleSource
    /// Root of the project the session belongs to (the repository root when `cwd` is a worktree).
    public var projectRoot: String?
    /// Git branch checked out in `cwd`, when it is a repository.
    public var branch: String?
    /// Reasoning effort of the model, when it supports one.
    public var effort: LocalEffort?
    /// True when the session works in a git worktree of its own.
    public var worktree: Bool
    /// The session this one was forked from (`sessions.fork`).
    public var forkedFrom: LocalSessionID?
    /// The session this side question (`sessions.side`, `/btw`) belongs to. Side sessions are
    /// never listed as sessions of their own.
    public var sideOf: LocalSessionID?
    /// The session this subtask reports to (`sessions.create` with `report_to`).
    public var reportTo: LocalSessionID?
    /// Fork and side sessions: events with `seq` up to this one are the copy of the source's
    /// history; the system note for the model follows at `seededThrough + 1`.
    public var seededThrough: UInt64?

    /// Planning: until this is turned off the agent only reads, whatever `preset` says.
    public var plan: Bool

    public init(id: LocalSessionID, title: String, cwd: String, parentId: LocalSessionID? = nil, state: LocalSessionState,
                preset: LocalPermissionPreset = .ask, engine: LocalEngine = .native, provider: String? = nil, model: String,
                color: UInt8, lastSeq: UInt64, createdAt: LocalMillis, updatedAt: LocalMillis, emoji: String? = nil,
                titleSource: LocalTitleSource = .placeholder, projectRoot: String? = nil, branch: String? = nil,
                effort: LocalEffort? = nil, worktree: Bool = false, forkedFrom: LocalSessionID? = nil,
                sideOf: LocalSessionID? = nil, reportTo: LocalSessionID? = nil, seededThrough: UInt64? = nil,
                plan: Bool = false) {
        self.id = id
        self.title = title
        self.cwd = cwd
        self.parentId = parentId
        self.state = state
        self.preset = preset
        self.engine = engine
        self.provider = provider
        self.model = model
        self.color = color
        self.lastSeq = lastSeq
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.emoji = emoji
        self.titleSource = titleSource
        self.projectRoot = projectRoot
        self.branch = branch
        self.effort = effort
        self.worktree = worktree
        self.forkedFrom = forkedFrom
        self.sideOf = sideOf
        self.reportTo = reportTo
        self.seededThrough = seededThrough
        self.plan = plan
    }

    enum CodingKeys: String, CodingKey {
        case id, title, cwd, state, preset, engine, provider, model, color, emoji, branch, effort, worktree, plan
        case parentId = "parent_id"
        case lastSeq = "last_seq"
        case createdAt = "created_at"
        case updatedAt = "updated_at"
        case titleSource = "title_source"
        case projectRoot = "project_root"
        case forkedFrom = "forked_from"
        case sideOf = "side_of"
        case reportTo = "report_to"
        case seededThrough = "seeded_through"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        title = try c.decode(String.self, forKey: .title)
        cwd = try c.decode(String.self, forKey: .cwd)
        parentId = try c.decodeIfPresent(String.self, forKey: .parentId)
        state = try c.decode(LocalSessionState.self, forKey: .state)
        preset = try c.decode(LocalPermissionPreset.self, forKey: .preset)
        engine = try c.decode(LocalEngine.self, forKey: .engine)
        provider = try c.decodeIfPresent(String.self, forKey: .provider)
        model = try c.decode(String.self, forKey: .model)
        color = try c.decode(UInt8.self, forKey: .color)
        lastSeq = try c.decode(UInt64.self, forKey: .lastSeq)
        createdAt = try c.decode(LocalMillis.self, forKey: .createdAt)
        updatedAt = try c.decode(LocalMillis.self, forKey: .updatedAt)
        // Added later, all `#[serde(default)]`: an older daemon leaves them out.
        emoji = try c.decodeIfPresent(String.self, forKey: .emoji)
        titleSource = try c.decodeIfPresent(LocalTitleSource.self, forKey: .titleSource) ?? .placeholder
        projectRoot = try c.decodeIfPresent(String.self, forKey: .projectRoot)
        branch = try c.decodeIfPresent(String.self, forKey: .branch)
        effort = try c.decodeIfPresent(LocalEffort.self, forKey: .effort)
        worktree = try c.decodeIfPresent(Bool.self, forKey: .worktree) ?? false
        forkedFrom = try c.decodeIfPresent(String.self, forKey: .forkedFrom)
        sideOf = try c.decodeIfPresent(String.self, forKey: .sideOf)
        reportTo = try c.decodeIfPresent(String.self, forKey: .reportTo)
        seededThrough = try c.decodeIfPresent(UInt64.self, forKey: .seededThrough)
        plan = try c.decodeIfPresent(Bool.self, forKey: .plan) ?? false
    }

    /// The system note a fork, side session or linked subtask starts with (for the model): its
    /// seq, or nil for other sessions.
    public var originNoteSeq: UInt64? {
        if let seededThrough { return seededThrough + 1 }
        return reportTo != nil ? 1 : nil
    }

    /// True for a side question's session (`/btw`), which only shows in its parent's side panel.
    public var isSide: Bool { sideOf != nil }

    /// The folder the session is grouped under in the sidebar: the project root, else `cwd`.
    public var folder: String { projectRoot ?? cwd }
}

/// Who wrote a session's title (`TitleSource`).
public enum LocalTitleSource: String, LocalWireEnum, CaseIterable {
    /// Set when the session was created, before anything was said.
    case placeholder
    /// Generated by the daemon from the conversation; may change again.
    case auto
    /// Written by the user; the daemon leaves it alone.
    case user
    case unknown
}

/// `SessionState`.
public enum LocalSessionState: String, LocalWireEnum, CaseIterable {
    case idle
    case running
    /// A turn is paused on an approval or a question to the user.
    case waiting
    /// The daemon stopped while a turn was running; resumes only when the user asks.
    case interrupted
    case archived
    case unknown
}

/// Sandbox level and approval policy (`PermissionPreset`).
public enum LocalPermissionPreset: String, LocalWireEnum, CaseIterable {
    case readOnly = "read_only"
    case ask
    case acceptEdits = "accept_edits"
    case fullAccess = "full_access"
    case unknown
}

/// Reasoning effort of a model (`Effort`).
public enum LocalEffort: String, LocalWireEnum, CaseIterable {
    case low, medium, high, unknown
}

/// `Engine`.
public enum LocalEngine: String, LocalWireEnum, CaseIterable {
    case native
    case codex
    case claudeCode = "claude_code"
    case unknown
}

/// Who put a message into a session's inbox (`MessageSource`, tagged by `kind`). Only `user`
/// and `remoteUser` can authorize an action.
public enum LocalMessageSource: Codable, Equatable, Hashable, Sendable {
    case user
    case remoteUser
    /// Another agent session of the same user (its `session_send` tool). `title` is the sender's
    /// title when it sent the message; older daemons leave it out. Never authorizes anything.
    case session(sessionId: LocalSessionID, title: String? = nil)
    case system
    case unknown(kind: String)

    enum CodingKeys: String, CodingKey {
        case kind, title
        case sessionId = "session_id"
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let kind = try container.decode(String.self, forKey: .kind)
        switch kind {
        case "user": self = .user
        case "remote_user": self = .remoteUser
        case "session":
            self = .session(sessionId: try container.decode(String.self, forKey: .sessionId),
                            title: try container.decodeIfPresent(String.self, forKey: .title))
        case "system": self = .system
        default: self = .unknown(kind: kind)
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .user: try container.encode("user", forKey: .kind)
        case .remoteUser: try container.encode("remote_user", forKey: .kind)
        case let .session(sessionId, title):
            try container.encode("session", forKey: .kind)
            try container.encode(sessionId, forKey: .sessionId)
            try container.encodeIfPresent(title, forKey: .title)
        case .system: try container.encode("system", forKey: .kind)
        case .unknown(let kind): try container.encode(kind, forKey: .kind)
        }
    }

    /// True for the sources that may authorize an action.
    public var canAuthorize: Bool { self == .user || self == .remoteUser }
}

/// How a message reaches a session that is in the middle of a turn (`Delivery`).
public enum LocalDelivery: String, LocalWireEnum, CaseIterable {
    /// Injected before the next model request of the running turn.
    case steer
    /// Held until the running turn ends.
    case queue
    case unknown
}

/// `SessionContext`.
public enum LocalSessionContext: String, LocalWireEnum, CaseIterable {
    case fork, fresh, unknown
}

/// `Isolation`.
public enum LocalIsolation: String, LocalWireEnum, CaseIterable {
    case worktree, shared, unknown
}

/// An "always allow"-style grant (`Grant`).
public struct LocalGrant: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    /// nil applies to every session working in `cwd`.
    public var sessionId: LocalSessionID?
    public var cwd: String
    public var tool: String
    /// Wildcard pattern over the tool's subject (a path, or a command line).
    public var pattern: String
    public var createdAt: LocalMillis

    enum CodingKeys: String, CodingKey {
        case id, cwd, tool, pattern
        case sessionId = "session_id"
        case createdAt = "created_at"
    }
}

// MARK: - task.rs

/// Anything that keeps running, as shown on the background-tasks page (`TaskInfo`).
public struct LocalTaskInfo: Codable, Equatable, Identifiable, Sendable {
    public var id: LocalTaskID
    public var kind: LocalTaskKind
    /// One line for people, written by whoever started the task.
    public var title: String
    public var origin: LocalOrigin
    public var command: String?
    public var cwd: String?
    public var state: LocalTaskState
    public var exitCode: Int32?
    public var pid: Int32?
    /// TCP ports the task's process group is listening on.
    public var ports: [UInt16]
    /// Percent of one core, summed over the process group.
    public var cpu: Float
    /// Resident memory in bytes, summed over the process group.
    public var rss: UInt64
    public var wake: LocalWake
    public var lifetime: LocalLifetime
    public var createdAt: LocalMillis
    public var startedAt: LocalMillis?
    public var endedAt: LocalMillis?

    public init(id: LocalTaskID, kind: LocalTaskKind, title: String, origin: LocalOrigin, command: String? = nil, cwd: String? = nil,
                state: LocalTaskState, exitCode: Int32? = nil, pid: Int32? = nil, ports: [UInt16] = [], cpu: Float = 0, rss: UInt64 = 0,
                wake: LocalWake = .origin, lifetime: LocalLifetime = .session, createdAt: LocalMillis, startedAt: LocalMillis? = nil,
                endedAt: LocalMillis? = nil) {
        self.id = id
        self.kind = kind
        self.title = title
        self.origin = origin
        self.command = command
        self.cwd = cwd
        self.state = state
        self.exitCode = exitCode
        self.pid = pid
        self.ports = ports
        self.cpu = cpu
        self.rss = rss
        self.wake = wake
        self.lifetime = lifetime
        self.createdAt = createdAt
        self.startedAt = startedAt
        self.endedAt = endedAt
    }

    enum CodingKeys: String, CodingKey {
        case id, kind, title, origin, command, cwd, state, pid, ports, cpu, rss, wake, lifetime
        case exitCode = "exit_code"
        case createdAt = "created_at"
        case startedAt = "started_at"
        case endedAt = "ended_at"
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        kind = try container.decode(LocalTaskKind.self, forKey: .kind)
        title = try container.decode(String.self, forKey: .title)
        origin = try container.decode(LocalOrigin.self, forKey: .origin)
        command = try container.decodeIfPresent(String.self, forKey: .command)
        cwd = try container.decodeIfPresent(String.self, forKey: .cwd)
        state = try container.decode(LocalTaskState.self, forKey: .state)
        exitCode = try container.decodeIfPresent(Int32.self, forKey: .exitCode)
        pid = try container.decodeIfPresent(Int32.self, forKey: .pid)
        // `#[serde(default)]` fields.
        ports = try container.decodeIfPresent([UInt16].self, forKey: .ports) ?? []
        cpu = try container.decodeIfPresent(Float.self, forKey: .cpu) ?? 0
        rss = try container.decodeIfPresent(UInt64.self, forKey: .rss) ?? 0
        wake = try container.decode(LocalWake.self, forKey: .wake)
        lifetime = try container.decode(LocalLifetime.self, forKey: .lifetime)
        createdAt = try container.decode(LocalMillis.self, forKey: .createdAt)
        startedAt = try container.decodeIfPresent(LocalMillis.self, forKey: .startedAt)
        endedAt = try container.decodeIfPresent(LocalMillis.self, forKey: .endedAt)
    }
}

/// `TaskKind`.
public enum LocalTaskKind: String, LocalWireEnum, CaseIterable {
    case shell
    case devServer = "dev_server"
    case subagent
    case session
    case monitor
    case schedule
    case build
    case simulator
    case mcp
    case cloud
    case unknown
}

/// `TaskState`.
public enum LocalTaskState: String, LocalWireEnum, CaseIterable {
    case queued
    case running
    /// Alive but blocked on something outside it (an approval, a remote job).
    case waiting
    case succeeded
    case failed
    case stopped
    /// Recorded as running, but its process could not be found after a daemon restart.
    case lost
    case unknown

    /// Mirrors `TaskState::is_terminal`.
    public var isTerminal: Bool {
        switch self {
        case .succeeded, .failed, .stopped, .lost: return true
        default: return false
        }
    }

    /// Queued, running or waiting: counted on the sidebar badge.
    public var isActive: Bool {
        switch self {
        case .queued, .running, .waiting: return true
        default: return false
        }
    }
}

/// Where a task came from (`Origin`). Rendered as the session tag and the agent tag.
public struct LocalOrigin: Codable, Equatable, Hashable, Sendable {
    public var sessionId: LocalSessionID
    public var turnId: LocalTurnID?
    /// `["main"]`, or `["main", "explore#2"]` for a task started by a subagent.
    public var agentPath: [String]

    public init(sessionId: LocalSessionID, turnId: LocalTurnID? = nil, agentPath: [String] = ["main"]) {
        self.sessionId = sessionId
        self.turnId = turnId
        self.agentPath = agentPath
    }

    enum CodingKeys: String, CodingKey {
        case sessionId = "session_id"
        case turnId = "turn_id"
        case agentPath = "agent_path"
    }
}

/// Who is told when the task ends (`Wake`, tagged by `kind`).
public enum LocalWake: Codable, Equatable, Hashable, Sendable {
    case origin
    case session(sessionId: LocalSessionID)
    case none
    case unknown(kind: String)

    enum CodingKeys: String, CodingKey {
        case kind
        case sessionId = "session_id"
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let kind = try container.decode(String.self, forKey: .kind)
        switch kind {
        case "origin": self = .origin
        case "session": self = .session(sessionId: try container.decode(String.self, forKey: .sessionId))
        case "none": self = .none
        default: self = .unknown(kind: kind)
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .origin: try container.encode("origin", forKey: .kind)
        case .session(let sessionId):
            try container.encode("session", forKey: .kind)
            try container.encode(sessionId, forKey: .sessionId)
        case .none: try container.encode("none", forKey: .kind)
        case .unknown(let kind): try container.encode(kind, forKey: .kind)
        }
    }
}

/// `Lifetime`.
public enum LocalLifetime: String, LocalWireEnum, CaseIterable {
    /// Stopped when the turn that started it ends.
    case turn
    /// Stopped when its session is archived or deleted.
    case session
    /// Kept until the user stops it.
    case pinned
    case unknown
}

/// One extra environment variable of a `TaskSpec`; a two-element array on the wire.
public struct LocalEnvironmentVariable: Codable, Equatable, Sendable {
    public var name: String
    public var value: String

    public init(name: String, value: String) {
        self.name = name
        self.value = value
    }

    public init(from decoder: Decoder) throws {
        var container = try decoder.unkeyedContainer()
        name = try container.decode(String.self)
        value = try container.decode(String.self)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.unkeyedContainer()
        try container.encode(name)
        try container.encode(value)
    }
}

/// What the supervisor needs to start a process task (`TaskSpec`).
public struct LocalTaskSpec: Codable, Equatable, Sendable {
    public var kind: LocalTaskKind
    public var title: String
    public var origin: LocalOrigin
    public var command: String
    public var cwd: String
    public var env: [LocalEnvironmentVariable]
    public var wake: LocalWake
    public var lifetime: LocalLifetime

    enum CodingKeys: String, CodingKey { case kind, title, origin, command, cwd, env, wake, lifetime }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        kind = try container.decode(LocalTaskKind.self, forKey: .kind)
        title = try container.decode(String.self, forKey: .title)
        origin = try container.decode(LocalOrigin.self, forKey: .origin)
        command = try container.decode(String.self, forKey: .command)
        cwd = try container.decode(String.self, forKey: .cwd)
        env = try container.decodeIfPresent([LocalEnvironmentVariable].self, forKey: .env) ?? []
        wake = try container.decode(LocalWake.self, forKey: .wake)
        lifetime = try container.decode(LocalLifetime.self, forKey: .lifetime)
    }
}

// MARK: - event.rs

/// A durable, replayable entry in a session's append-only log (`Event`). `seq` starts at 1 and
/// has no gaps within a session.
public struct LocalEvent: Codable, Equatable, Sendable {
    public var sessionId: LocalSessionID
    public var seq: UInt64
    public var at: LocalMillis
    /// Which agent in the session produced it: `["main"]` or `["main", "explore#2"]`.
    public var agentPath: [String]
    /// Flattened next to the fields above, tagged by `type`.
    public var body: LocalEventBody

    public init(sessionId: LocalSessionID, seq: UInt64, at: LocalMillis, agentPath: [String] = ["main"], body: LocalEventBody) {
        self.sessionId = sessionId
        self.seq = seq
        self.at = at
        self.agentPath = agentPath
        self.body = body
    }

    enum CodingKeys: String, CodingKey {
        case seq, at
        case sessionId = "session_id"
        case agentPath = "agent_path"
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        sessionId = try container.decode(String.self, forKey: .sessionId)
        seq = try container.decode(UInt64.self, forKey: .seq)
        at = try container.decode(LocalMillis.self, forKey: .at)
        agentPath = try container.decode([String].self, forKey: .agentPath)
        body = try LocalEventBody(from: decoder)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(sessionId, forKey: .sessionId)
        try container.encode(seq, forKey: .seq)
        try container.encode(at, forKey: .at)
        try container.encode(agentPath, forKey: .agentPath)
        try body.encode(to: encoder)
    }

    /// The agent label shown on chips: the last element of the path.
    public var agentLabel: String { agentPath.last ?? "main" }
    /// True when a subagent, not the session's main agent, produced the event.
    public var isFromSubagent: Bool { agentPath.count > 1 }
}

/// The body of an event (`EventBody`, tagged by `type`).
public enum LocalEventBody: Codable, Equatable, Sendable {
    /// A message taken from the inbox and shown to the model, with the files and mentions sent with it.
    case message(source: LocalMessageSource, text: String, extras: LocalMessageExtras = LocalMessageExtras())
    case turnStarted(turnId: LocalTurnID)
    /// Complete assistant text of one step. Live deltas are not events.
    case assistantText(turnId: LocalTurnID, text: String)
    case reasoning(turnId: LocalTurnID, text: String)
    /// Written before the tool runs.
    case toolCall(turnId: LocalTurnID, callId: String, name: String, arguments: JSONValue)
    /// `output` is what the model sees; `detail` holds structured extras for clients (a diff, a task id).
    case toolResult(turnId: LocalTurnID, callId: String, status: LocalToolStatus, output: String, detail: JSONValue?)
    /// The call passed its approval and is about to run. Written so a restart can tell a
    /// call that never started from one whose outcome is unknown.
    case toolStarted(turnId: LocalTurnID, callId: String)
    case approvalRequested(turnId: LocalTurnID, approval: LocalApproval)
    case approvalResolved(approvalId: String, decision: LocalDecision, by: LocalMessageSource?)
    /// The pinned task list of the running turn; each update replaces the previous one.
    case todo(turnId: LocalTurnID, items: [LocalTodoItem])
    /// History before `throughSeq` was replaced, for the model, by `summary`.
    case compacted(throughSeq: UInt64, summary: String)
    /// `sessions.rewind`: the conversation went back to the state right after event `throughSeq`.
    /// Every event with a seq between `throughSeq` and this event's own is no longer in effect.
    case rewound(throughSeq: UInt64)
    /// `sessions.rewind` with files: files went back; the conversation is not affected by this event.
    case filesRestored(LocalFilesRestored)
    /// A background task started by this session changed state.
    case taskNote(taskId: LocalTaskID, text: String)
    case turnFinished(turnId: LocalTurnID, outcome: LocalTurnOutcome, wrapUp: LocalWrapUp?, usage: LocalUsage)
    case error(message: String)
    /// An event type this client does not know. Kept so `seq` stays contiguous.
    case unknown(type: String)

    enum CodingKeys: String, CodingKey {
        case type, source, text, approval, decision, by, items, summary, outcome, usage, message, status, output, detail, name, arguments
        case attachments, mentions
        case turnId = "turn_id"
        case callId = "call_id"
        case approvalId = "approval_id"
        case throughSeq = "through_seq"
        case taskId = "task_id"
        case wrapUp = "wrap_up"
    }

    /// The `type` tag of this body.
    public var type: String {
        switch self {
        case .message: return "message"
        case .turnStarted: return "turn_started"
        case .assistantText: return "assistant_text"
        case .reasoning: return "reasoning"
        case .toolCall: return "tool_call"
        case .toolResult: return "tool_result"
        case .toolStarted: return "tool_started"
        case .approvalRequested: return "approval_requested"
        case .approvalResolved: return "approval_resolved"
        case .todo: return "todo"
        case .compacted: return "compacted"
        case .rewound: return "rewound"
        case .filesRestored: return "files_restored"
        case .taskNote: return "task_note"
        case .turnFinished: return "turn_finished"
        case .error: return "error"
        case .unknown(let type): return type
        }
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let type = try c.decode(String.self, forKey: .type)
        func optionalJSON(_ key: CodingKeys) throws -> JSONValue? {
            let value = try c.decodeIfPresent(JSONValue.self, forKey: key)
            return value == .null ? nil : value
        }
        switch type {
        case "message":
            let extras = LocalMessageExtras(attachments: try c.decodeIfPresent([LocalAttachment].self, forKey: .attachments) ?? [],
                                            mentions: try c.decodeIfPresent([LocalMention].self, forKey: .mentions) ?? [])
            self = .message(source: try c.decode(LocalMessageSource.self, forKey: .source), text: try c.decode(String.self, forKey: .text),
                            extras: extras)
        case "turn_started":
            self = .turnStarted(turnId: try c.decode(String.self, forKey: .turnId))
        case "assistant_text":
            self = .assistantText(turnId: try c.decode(String.self, forKey: .turnId), text: try c.decode(String.self, forKey: .text))
        case "reasoning":
            self = .reasoning(turnId: try c.decode(String.self, forKey: .turnId), text: try c.decode(String.self, forKey: .text))
        case "tool_call":
            self = .toolCall(turnId: try c.decode(String.self, forKey: .turnId), callId: try c.decode(String.self, forKey: .callId),
                             name: try c.decode(String.self, forKey: .name),
                             arguments: try c.decodeIfPresent(JSONValue.self, forKey: .arguments) ?? .null)
        case "tool_result":
            self = .toolResult(turnId: try c.decode(String.self, forKey: .turnId), callId: try c.decode(String.self, forKey: .callId),
                               status: try c.decode(LocalToolStatus.self, forKey: .status), output: try c.decode(String.self, forKey: .output),
                               detail: try optionalJSON(.detail))
        case "tool_started":
            self = .toolStarted(turnId: try c.decode(String.self, forKey: .turnId), callId: try c.decode(String.self, forKey: .callId))
        case "approval_requested":
            self = .approvalRequested(turnId: try c.decode(String.self, forKey: .turnId), approval: try c.decode(LocalApproval.self, forKey: .approval))
        case "approval_resolved":
            self = .approvalResolved(approvalId: try c.decode(String.self, forKey: .approvalId),
                                     decision: try c.decode(LocalDecision.self, forKey: .decision),
                                     by: try c.decodeIfPresent(LocalMessageSource.self, forKey: .by))
        case "todo":
            self = .todo(turnId: try c.decode(String.self, forKey: .turnId), items: try c.decode([LocalTodoItem].self, forKey: .items))
        case "compacted":
            self = .compacted(throughSeq: try c.decode(UInt64.self, forKey: .throughSeq), summary: try c.decode(String.self, forKey: .summary))
        case "rewound":
            self = .rewound(throughSeq: try c.decode(UInt64.self, forKey: .throughSeq))
        case "files_restored":
            self = .filesRestored(try LocalFilesRestored(from: decoder))
        case "task_note":
            self = .taskNote(taskId: try c.decode(String.self, forKey: .taskId), text: try c.decode(String.self, forKey: .text))
        case "turn_finished":
            self = .turnFinished(turnId: try c.decode(String.self, forKey: .turnId), outcome: try c.decode(LocalTurnOutcome.self, forKey: .outcome),
                                 wrapUp: try c.decodeIfPresent(LocalWrapUp.self, forKey: .wrapUp), usage: try c.decode(LocalUsage.self, forKey: .usage))
        case "error":
            self = .error(message: try c.decode(String.self, forKey: .message))
        default:
            self = .unknown(type: type)
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(type, forKey: .type)
        switch self {
        case let .message(source, text, extras):
            try c.encode(source, forKey: .source)
            try c.encode(text, forKey: .text)
            // Both are omitted when empty, as the daemon does.
            if !extras.attachments.isEmpty { try c.encode(extras.attachments, forKey: .attachments) }
            if !extras.mentions.isEmpty { try c.encode(extras.mentions, forKey: .mentions) }
        case let .turnStarted(turnId):
            try c.encode(turnId, forKey: .turnId)
        case let .assistantText(turnId, text), let .reasoning(turnId, text):
            try c.encode(turnId, forKey: .turnId)
            try c.encode(text, forKey: .text)
        case let .toolCall(turnId, callId, name, arguments):
            try c.encode(turnId, forKey: .turnId)
            try c.encode(callId, forKey: .callId)
            try c.encode(name, forKey: .name)
            try c.encode(arguments, forKey: .arguments)
        case let .toolResult(turnId, callId, status, output, detail):
            try c.encode(turnId, forKey: .turnId)
            try c.encode(callId, forKey: .callId)
            try c.encode(status, forKey: .status)
            try c.encode(output, forKey: .output)
            try c.encodeIfPresent(detail, forKey: .detail)
        case let .toolStarted(turnId, callId):
            try c.encode(turnId, forKey: .turnId)
            try c.encode(callId, forKey: .callId)
        case let .approvalRequested(turnId, approval):
            try c.encode(turnId, forKey: .turnId)
            try c.encode(approval, forKey: .approval)
        case let .approvalResolved(approvalId, decision, by):
            try c.encode(approvalId, forKey: .approvalId)
            try c.encode(decision, forKey: .decision)
            // `by` has no `skip_serializing_if`: serde writes `null` for `None`.
            if let by { try c.encode(by, forKey: .by) } else { try c.encodeNil(forKey: .by) }
        case let .todo(turnId, items):
            try c.encode(turnId, forKey: .turnId)
            try c.encode(items, forKey: .items)
        case let .compacted(throughSeq, summary):
            try c.encode(throughSeq, forKey: .throughSeq)
            try c.encode(summary, forKey: .summary)
        case let .rewound(throughSeq):
            try c.encode(throughSeq, forKey: .throughSeq)
        case let .filesRestored(restored):
            try restored.encode(to: encoder)
        case let .taskNote(taskId, text):
            try c.encode(taskId, forKey: .taskId)
            try c.encode(text, forKey: .text)
        case let .turnFinished(turnId, outcome, wrapUp, usage):
            try c.encode(turnId, forKey: .turnId)
            try c.encode(outcome, forKey: .outcome)
            try c.encodeIfPresent(wrapUp, forKey: .wrapUp)
            try c.encode(usage, forKey: .usage)
        case let .error(message):
            try c.encode(message, forKey: .message)
        case .unknown:
            break
        }
    }
}

/// `ToolStatus`.
public enum LocalToolStatus: String, LocalWireEnum, CaseIterable {
    case ok
    case error
    /// The user or policy refused it.
    case denied
    /// The daemon stopped before the tool reported back.
    case interrupted
    case unknown
}

/// A request for the user's permission to run a tool (`Approval`).
public struct LocalApproval: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var callId: String
    public var tool: String
    /// One line: what will happen.
    public var summary: String
    /// The path or command line the decision is about.
    public var subject: String
    /// Unified diff for file edits.
    public var diff: String?
    /// Pattern an "always allow" answer would grant, when one may be offered.
    public var grantPattern: String?
    /// True when a remote user may not answer and it must be confirmed on this Mac.
    public var localOnly: Bool

    /// Allowing a project's MCP server holds until its definition changes, so it is not "once".
    /// (Calls of an MCP tool carry the tool's own name, `mcp__server__tool`.)
    public var isLasting: Bool { tool == "mcp" }

    public init(id: String, callId: String, tool: String, summary: String, subject: String, diff: String? = nil,
                grantPattern: String? = nil, localOnly: Bool = false) {
        self.id = id
        self.callId = callId
        self.tool = tool
        self.summary = summary
        self.subject = subject
        self.diff = diff
        self.grantPattern = grantPattern
        self.localOnly = localOnly
    }

    enum CodingKeys: String, CodingKey {
        case id, tool, summary, subject, diff
        case callId = "call_id"
        case grantPattern = "grant_pattern"
        case localOnly = "local_only"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        callId = try c.decode(String.self, forKey: .callId)
        tool = try c.decode(String.self, forKey: .tool)
        summary = try c.decode(String.self, forKey: .summary)
        subject = try c.decode(String.self, forKey: .subject)
        diff = try c.decodeIfPresent(String.self, forKey: .diff)
        grantPattern = try c.decodeIfPresent(String.self, forKey: .grantPattern)
        localOnly = try c.decodeIfPresent(Bool.self, forKey: .localOnly) ?? false
    }
}

/// An answer to an approval (`Decision`). Anything other than `allow*` means the tool does not run.
public enum LocalDecision: String, LocalWireEnum, CaseIterable {
    case allowOnce = "allow_once"
    case allowAlways = "allow_always"
    case reject
    case cancelled
    /// No client could be asked, or the request timed out.
    case unavailable
    case unknown

    /// Mirrors `Decision::allows`.
    public var allows: Bool { self == .allowOnce || self == .allowAlways }
}

/// One step of the pinned task list (`TodoItem`).
public struct LocalTodoItem: Codable, Equatable, Hashable, Sendable {
    public var content: String
    public var status: LocalTodoStatus

    public init(content: String, status: LocalTodoStatus) {
        self.content = content
        self.status = status
    }
}

/// `TodoStatus`.
public enum LocalTodoStatus: String, LocalWireEnum, CaseIterable {
    case pending
    case inProgress = "in_progress"
    case completed
    case unknown
}

/// `TurnOutcome`.
public enum LocalTurnOutcome: String, LocalWireEnum, CaseIterable {
    case completed
    case interrupted
    case failed
    /// Stopped at the step limit.
    case stepLimit = "step_limit"
    case unknown
}

/// Two or three sentences on where things stand, and at most one question (`WrapUp`).
public struct LocalWrapUp: Codable, Equatable, Sendable {
    public var recap: String
    public var ask: String?
    /// Button labels; pressing one sends the label as a message.
    public var actions: [String]

    public init(recap: String, ask: String? = nil, actions: [String] = []) {
        self.recap = recap
        self.ask = ask
        self.actions = actions
    }

    enum CodingKeys: String, CodingKey { case recap, ask, actions }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        recap = try c.decode(String.self, forKey: .recap)
        ask = try c.decodeIfPresent(String.self, forKey: .ask)
        actions = try c.decodeIfPresent([String].self, forKey: .actions) ?? []
    }
}

/// Token usage of a turn (`Usage`).
public struct LocalUsage: Codable, Equatable, Sendable {
    public var inputTokens: UInt64
    public var outputTokens: UInt64
    public var cachedTokens: UInt64

    public init(inputTokens: UInt64 = 0, outputTokens: UInt64 = 0, cachedTokens: UInt64 = 0) {
        self.inputTokens = inputTokens
        self.outputTokens = outputTokens
        self.cachedTokens = cachedTokens
    }

    enum CodingKeys: String, CodingKey {
        case inputTokens = "input_tokens"
        case outputTokens = "output_tokens"
        case cachedTokens = "cached_tokens"
    }
}

/// Live text of the step in progress (`StreamDelta`). Not replayable: after a reconnect the
/// client reads `sessions.get`, which carries the text so far.
public struct LocalStreamDelta: Codable, Equatable, Sendable {
    public var sessionId: LocalSessionID
    public var turnId: LocalTurnID
    public var agentPath: [String]
    public var channel: LocalStreamChannel
    public var text: String

    public init(sessionId: LocalSessionID, turnId: LocalTurnID, agentPath: [String] = ["main"], channel: LocalStreamChannel = .text, text: String) {
        self.sessionId = sessionId
        self.turnId = turnId
        self.agentPath = agentPath
        self.channel = channel
        self.text = text
    }

    enum CodingKeys: String, CodingKey {
        case channel, text
        case sessionId = "session_id"
        case turnId = "turn_id"
        case agentPath = "agent_path"
    }
}

/// `StreamChannel`.
public enum LocalStreamChannel: String, LocalWireEnum, CaseIterable {
    case text, reasoning, unknown
}

// MARK: - method.rs

/// Client → daemon request names (`methods`).
public enum LocalMethod {
    public static let hello = "hello"
    public static let sessionsList = "sessions.list"
    public static let sessionsCreate = "sessions.create"
    public static let sessionsGet = "sessions.get"
    public static let sessionsSend = "sessions.send"
    public static let sessionsInterrupt = "sessions.interrupt"
    public static let sessionsArchive = "sessions.archive"
    public static let sessionsUpdate = "sessions.update"
    public static let eventsSubscribe = "events.subscribe"
    public static let eventsList = "events.list"
    public static let approvalsRespond = "approvals.respond"
    public static let tasksList = "tasks.list"
    public static let tasksGet = "tasks.get"
    public static let tasksStop = "tasks.stop"
    public static let tasksStopSession = "tasks.stop_session"
    public static let tasksRestart = "tasks.restart"
    public static let tasksTail = "tasks.tail"
    public static let tasksPin = "tasks.pin"
    public static let grantsList = "grants.list"
    public static let grantsRevoke = "grants.revoke"
    public static let providersRegister = "providers.register"

    /// Every client → daemon method, in `method.rs` order.
    public static let all = [hello, sessionsList, sessionsCreate, sessionsGet, sessionsSend, sessionsInterrupt, sessionsArchive,
                             sessionsUpdate, eventsSubscribe, eventsList, approvalsRespond, tasksList, tasksGet, tasksStop,
                             tasksStopSession, tasksRestart, tasksTail, tasksPin, grantsList, grantsRevoke, providersRegister]
}

/// Daemon → client notification names (`notifications`).
public enum LocalNotificationMethod {
    /// Params: `LocalEvent`.
    public static let event = "event"
    /// Params: `LocalStreamDelta`.
    public static let streamDelta = "stream.delta"
    /// Params: `LocalSessionInfo`.
    public static let sessionChanged = "session.changed"
    /// Params: `LocalTaskInfo`.
    public static let taskChanged = "task.changed"
}

/// Daemon → client request names (`provider`).
public enum LocalProviderMethod {
    /// Params: `LocalProviderCall`; result: `LocalProviderResult`.
    public static let call = "provider.call"
}

/// `HelloParams`.
public struct LocalHelloParams: Codable, Equatable, Sendable {
    public var `protocol`: UInt32
    /// `app`, `cli`, `helper`, `chrome` ...
    public var client: String
    public var clientVersion: String

    public init(protocol: UInt32 = LocalProtocol.version, client: String = "app", clientVersion: String) {
        self.protocol = `protocol`
        self.client = client
        self.clientVersion = clientVersion
    }

    enum CodingKeys: String, CodingKey {
        case `protocol`, client
        case clientVersion = "client_version"
    }
}

/// `HelloResult`.
public struct LocalHelloResult: Codable, Equatable, Sendable {
    public var `protocol`: UInt32
    public var daemonVersion: String
    public var pid: UInt32

    public init(protocol: UInt32, daemonVersion: String, pid: UInt32) {
        self.protocol = `protocol`
        self.daemonVersion = daemonVersion
        self.pid = pid
    }

    enum CodingKeys: String, CodingKey {
        case `protocol`, pid
        case daemonVersion = "daemon_version"
    }
}

/// `SessionsListParams`.
public struct LocalSessionsListParams: Codable, Equatable, Sendable {
    public var includeArchived: Bool

    public init(includeArchived: Bool = false) { self.includeArchived = includeArchived }

    enum CodingKeys: String, CodingKey { case includeArchived = "include_archived" }
}

/// `SessionsListResult`.
public struct LocalSessionsListResult: Codable, Equatable, Sendable {
    public var sessions: [LocalSessionInfo]
    public init(sessions: [LocalSessionInfo]) { self.sessions = sessions }
}

/// `SessionsCreateParams`.
public struct LocalSessionsCreateParams: Codable, Equatable, Sendable {
    public var cwd: String
    public var title: String?
    public var preset: LocalPermissionPreset
    public var engine: LocalEngine
    public var provider: String?
    public var model: String?
    /// Left out when nil, so an older daemon reads the same request as before.
    public var effort: LocalEffort?
    /// A git worktree of its own; only sent when true. The daemon rejects it outside a repository.
    public var worktree: Bool?
    /// A linked subtask: the session that the new one reports its result to. Left out when nil.
    public var reportTo: LocalSessionID?

    public init(cwd: String, title: String? = nil, preset: LocalPermissionPreset = .ask, engine: LocalEngine = .native,
                provider: String? = nil, model: String? = nil, effort: LocalEffort? = nil, worktree: Bool = false,
                reportTo: LocalSessionID? = nil) {
        self.cwd = cwd
        self.title = title
        self.preset = preset
        self.engine = engine
        self.provider = provider
        self.model = model
        self.effort = effort
        self.worktree = worktree ? true : nil
        self.reportTo = reportTo
    }

    enum CodingKeys: String, CodingKey {
        case cwd, title, preset, engine, provider, model, effort, worktree
        case reportTo = "report_to"
    }
}

/// `SessionRef`: the params of calls that name one session.
public struct LocalSessionRef: Codable, Equatable, Sendable {
    public var sessionId: LocalSessionID
    public init(sessionId: LocalSessionID) { self.sessionId = sessionId }
    enum CodingKeys: String, CodingKey { case sessionId = "session_id" }
}

/// `SessionsGetResult`.
public struct LocalSessionsGetResult: Codable, Equatable, Sendable {
    public var session: LocalSessionInfo
    /// Assistant text of the step in progress, if a turn is running.
    public var liveText: String

    public init(session: LocalSessionInfo, liveText: String = "") {
        self.session = session
        self.liveText = liveText
    }

    enum CodingKeys: String, CodingKey {
        case session
        case liveText = "live_text"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        session = try c.decode(LocalSessionInfo.self, forKey: .session)
        liveText = try c.decodeIfPresent(String.self, forKey: .liveText) ?? ""
    }
}

/// `SessionsSendParams`.
public struct LocalSessionsSendParams: Codable, Equatable, Sendable {
    public var target: LocalModelDefault?
    public var sessionId: LocalSessionID
    /// May be empty when there is at least one attachment.
    public var text: String
    public var delivery: LocalDelivery
    /// Files sent with the message, by path (at most `LocalAttachment.maxCount`). Left out when empty.
    public var attachments: [LocalAttachment]
    /// Files and sessions named with `@` in `text`. Left out when empty.
    public var mentions: [LocalMention]

    public init(sessionId: LocalSessionID, text: String, delivery: LocalDelivery = .queue,
                attachments: [LocalAttachment] = [], mentions: [LocalMention] = []) {
        self.sessionId = sessionId
        self.text = text
        self.delivery = delivery
        self.attachments = attachments
        self.mentions = mentions
    }

    enum CodingKeys: String, CodingKey {
        case text, delivery, attachments, mentions, target
        case sessionId = "session_id"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        sessionId = try c.decode(String.self, forKey: .sessionId)
        text = try c.decodeIfPresent(String.self, forKey: .text) ?? ""
        target = try c.decodeIfPresent(LocalModelDefault.self, forKey: .target)
        delivery = try c.decodeIfPresent(LocalDelivery.self, forKey: .delivery) ?? .queue
        attachments = try c.decodeIfPresent([LocalAttachment].self, forKey: .attachments) ?? []
        mentions = try c.decodeIfPresent([LocalMention].self, forKey: .mentions) ?? []
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(sessionId, forKey: .sessionId)
        try c.encode(text, forKey: .text)
        try c.encode(delivery, forKey: .delivery)
        try c.encodeIfPresent(target, forKey: .target)
        // Left out when empty, so an older daemon reads the same request as before.
        if !attachments.isEmpty { try c.encode(attachments, forKey: .attachments) }
        if !mentions.isEmpty { try c.encode(mentions, forKey: .mentions) }
    }
}

/// `SessionsUpdateParams`. Only the fields that are set change. Setting `title` makes it the
/// user's (`title_source: user`): the daemon stops regenerating it.
public struct LocalSessionsUpdateParams: Codable, Equatable, Sendable {
    public var sessionId: LocalSessionID
    public var title: String?
    public var preset: LocalPermissionPreset?
    public var provider: String?
    public var model: String?
    public var emoji: String?
    public var effort: LocalEffort?
    /// Starts or ends planning. An older daemon ignores it: see `LocalClient.setPlanning`.
    public var plan: Bool?

    /// `provider: ""` switches the session back to the folder's PAI key.
    public init(sessionId: LocalSessionID, title: String? = nil, preset: LocalPermissionPreset? = nil, provider: String? = nil, model: String? = nil,
                emoji: String? = nil, effort: LocalEffort? = nil, plan: Bool? = nil) {
        self.sessionId = sessionId
        self.title = title
        self.preset = preset
        self.provider = provider
        self.model = model
        self.emoji = emoji
        self.effort = effort
        self.plan = plan
    }

    enum CodingKeys: String, CodingKey {
        case title, preset, provider, model, emoji, effort, plan
        case sessionId = "session_id"
    }
}

/// `EventsSubscribeParams`. With a session, durable events after `afterSeq` are replayed first;
/// without one, the connection gets every session's events from now on, with no replay.
public struct LocalEventsSubscribeParams: Codable, Equatable, Sendable {
    public var sessionId: LocalSessionID?
    public var afterSeq: UInt64

    public init(sessionId: LocalSessionID? = nil, afterSeq: UInt64 = 0) {
        self.sessionId = sessionId
        self.afterSeq = afterSeq
    }

    enum CodingKeys: String, CodingKey {
        case sessionId = "session_id"
        case afterSeq = "after_seq"
    }
}

/// `EventsListParams`.
public struct LocalEventsListParams: Codable, Equatable, Sendable {
    public var sessionId: LocalSessionID
    public var afterSeq: UInt64
    /// Instead of `afterSeq`: the latest events before this seq, from the start of a turn.
    public var beforeSeq: UInt64?
    /// Capped by the daemon at 500.
    public var limit: UInt32

    public init(sessionId: LocalSessionID, afterSeq: UInt64 = 0, beforeSeq: UInt64? = nil, limit: UInt32 = 500) {
        self.sessionId = sessionId
        self.afterSeq = afterSeq
        self.beforeSeq = beforeSeq
        self.limit = limit
    }

    enum CodingKeys: String, CodingKey {
        case limit
        case beforeSeq = "before_seq"
        case sessionId = "session_id"
        case afterSeq = "after_seq"
    }
}

/// `EventsListResult`.
public struct LocalEventsListResult: Codable, Equatable, Sendable {
    public var events: [LocalEvent]
    public var hasMore: Bool

    public init(events: [LocalEvent], hasMore: Bool) {
        self.events = events
        self.hasMore = hasMore
    }

    enum CodingKeys: String, CodingKey {
        case events
        case hasMore = "has_more"
    }
}

/// `ApprovalsRespondParams`.
///
/// `feedback` goes with a rejection: the agent is told it and the turn continues. A rejection
/// without it ends the turn. Blank feedback is never sent, and a daemon that predates the field
/// ignores it.
public struct LocalApprovalsRespondParams: Codable, Equatable, Sendable {
    public var sessionId: LocalSessionID
    public var approvalId: String
    public var decision: LocalDecision
    public var feedback: String?

    public init(sessionId: LocalSessionID, approvalId: String, decision: LocalDecision, feedback: String? = nil) {
        self.sessionId = sessionId
        self.approvalId = approvalId
        self.decision = decision
        self.feedback = Self.normalized(feedback)
    }

    /// The feedback with surrounding whitespace removed, or nil when nothing is left.
    public static func normalized(_ feedback: String?) -> String? {
        guard let trimmed = feedback?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else { return nil }
        return trimmed
    }

    enum CodingKeys: String, CodingKey {
        case decision
        case feedback
        case sessionId = "session_id"
        case approvalId = "approval_id"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        sessionId = try c.decode(LocalSessionID.self, forKey: .sessionId)
        approvalId = try c.decode(String.self, forKey: .approvalId)
        decision = try c.decode(LocalDecision.self, forKey: .decision)
        feedback = Self.normalized(try c.decodeIfPresent(String.self, forKey: .feedback))
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(sessionId, forKey: .sessionId)
        try c.encode(approvalId, forKey: .approvalId)
        try c.encode(decision, forKey: .decision)
        // Set directly, `feedback` can still be blank: leave it out then.
        if let feedback = Self.normalized(feedback) { try c.encode(feedback, forKey: .feedback) }
    }
}

/// `TasksListParams`. Finished tasks are included only when `includeFinished` is set.
public struct LocalTasksListParams: Codable, Equatable, Sendable {
    public var sessionId: LocalSessionID?
    public var kind: LocalTaskKind?
    public var state: LocalTaskState?
    public var includeFinished: Bool

    public init(sessionId: LocalSessionID? = nil, kind: LocalTaskKind? = nil, state: LocalTaskState? = nil, includeFinished: Bool = false) {
        self.sessionId = sessionId
        self.kind = kind
        self.state = state
        self.includeFinished = includeFinished
    }

    enum CodingKeys: String, CodingKey {
        case kind, state
        case sessionId = "session_id"
        case includeFinished = "include_finished"
    }
}

/// `TasksListResult`.
public struct LocalTasksListResult: Codable, Equatable, Sendable {
    public var tasks: [LocalTaskInfo]
    public init(tasks: [LocalTaskInfo]) { self.tasks = tasks }
}

/// `TaskRef`: the params of calls that name one task.
public struct LocalTaskRef: Codable, Equatable, Sendable {
    public var taskId: LocalTaskID
    public init(taskId: LocalTaskID) { self.taskId = taskId }
    enum CodingKeys: String, CodingKey { case taskId = "task_id" }
}

/// `TasksTailParams`. Without `offset` the daemon returns the last `maxBytes`.
public struct LocalTasksTailParams: Codable, Equatable, Sendable {
    public var taskId: LocalTaskID
    public var offset: UInt64?
    public var maxBytes: UInt32

    public init(taskId: LocalTaskID, offset: UInt64? = nil, maxBytes: UInt32 = 64 * 1024) {
        self.taskId = taskId
        self.offset = offset
        self.maxBytes = maxBytes
    }

    enum CodingKeys: String, CodingKey {
        case offset
        case taskId = "task_id"
        case maxBytes = "max_bytes"
    }
}

/// `TasksTailResult`.
public struct LocalTasksTailResult: Codable, Equatable, Sendable {
    public var text: String
    /// Pass back as `offset` to read what was written since.
    public var nextOffset: UInt64

    public init(text: String, nextOffset: UInt64) {
        self.text = text
        self.nextOffset = nextOffset
    }

    enum CodingKeys: String, CodingKey {
        case text
        case nextOffset = "next_offset"
    }
}

/// `TasksPinParams`.
public struct LocalTasksPinParams: Codable, Equatable, Sendable {
    public var taskId: LocalTaskID
    public var pinned: Bool

    public init(taskId: LocalTaskID, pinned: Bool) {
        self.taskId = taskId
        self.pinned = pinned
    }

    enum CodingKeys: String, CodingKey {
        case pinned
        case taskId = "task_id"
    }
}

/// `GrantsListResult`.
public struct LocalGrantsListResult: Codable, Equatable, Sendable {
    public var grants: [LocalGrant]
}

/// `GrantsRevokeParams`.
public struct LocalGrantsRevokeParams: Codable, Equatable, Sendable {
    public var grantId: String
    public init(grantId: String) { self.grantId = grantId }
    enum CodingKeys: String, CodingKey { case grantId = "grant_id" }
}

/// `ProvidersRegisterParams`: a client offering tools the daemon cannot run itself.
public struct LocalProvidersRegisterParams: Codable, Equatable, Sendable {
    /// `chrome`, `simulator`, `desktop`, `terminal`.
    public var provider: String
    public var tools: [LocalToolDescriptor]

    public init(provider: String, tools: [LocalToolDescriptor]) {
        self.provider = provider
        self.tools = tools
    }
}

/// `ToolDescriptor`.
public struct LocalToolDescriptor: Codable, Equatable, Sendable {
    public var name: String
    public var description: String
    /// JSON Schema of the arguments.
    public var parameters: JSONValue
    /// True when the tool only reads and never needs approval.
    public var readOnly: Bool

    public init(name: String, description: String, parameters: JSONValue, readOnly: Bool = false) {
        self.name = name
        self.description = description
        self.parameters = parameters
        self.readOnly = readOnly
    }

    enum CodingKeys: String, CodingKey {
        case name, description, parameters
        case readOnly = "read_only"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.decode(String.self, forKey: .name)
        description = try c.decode(String.self, forKey: .description)
        parameters = try c.decodeIfPresent(JSONValue.self, forKey: .parameters) ?? .null
        readOnly = try c.decodeIfPresent(Bool.self, forKey: .readOnly) ?? false
    }
}

/// Params of the daemon → client `provider.call` request (`ProviderCall`).
public struct LocalProviderCall: Codable, Equatable, Sendable {
    public var sessionId: LocalSessionID
    public var tool: String
    public var arguments: JSONValue

    public init(sessionId: LocalSessionID, tool: String, arguments: JSONValue) {
        self.sessionId = sessionId
        self.tool = tool
        self.arguments = arguments
    }

    enum CodingKeys: String, CodingKey {
        case tool, arguments
        case sessionId = "session_id"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        sessionId = try c.decode(String.self, forKey: .sessionId)
        tool = try c.decode(String.self, forKey: .tool)
        arguments = try c.decodeIfPresent(JSONValue.self, forKey: .arguments) ?? .null
    }
}

/// Result of `provider.call` (`ProviderResult`).
public struct LocalProviderResult: Codable, Equatable, Sendable {
    public var ok: Bool
    public var output: String
    /// Base64 picture, for tools that return one: PNG unless `imageMime` says otherwise.
    public var image: String?
    /// `image/jpeg`, `image/png`, ...; the daemon assumes PNG without it.
    public var imageMime: String?

    public init(ok: Bool, output: String, image: String? = nil, imageMime: String? = nil) {
        self.ok = ok
        self.output = output
        self.image = image
        self.imageMime = imageMime
    }

    enum CodingKeys: String, CodingKey {
        case ok, output, image
        case imageMime = "image_mime"
    }
}

/// What `approvals.respond` did. A daemon that predates the status answers `{}`: `answered`.
public enum LocalApprovalReply: String, LocalWireEnum, CaseIterable {
    case answered
    /// Resolved before: this answer changed nothing.
    case alreadyAnswered = "already_answered"
    /// No longer waiting and never resolved (the daemon restarted, the turn ended).
    case expired
    case unknown
}

public struct LocalApprovalsRespondResult: Codable, Equatable, Sendable {
    public var status: LocalApprovalReply

    public init(from decoder: Decoder) throws {
        let container = try? decoder.container(keyedBy: CodingKeys.self)
        status = (try? container?.decodeIfPresent(LocalApprovalReply.self, forKey: .status)) ?? .answered
    }

    enum CodingKeys: String, CodingKey { case status }
}
