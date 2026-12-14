#if os(macOS)
import Foundation

// Wire types of the composer features: attachments and mentions on `sessions.send` and on the
// `message` event, `files.search`, custom slash commands (`commands.list`, `commands.expand`),
// `sessions.fork`, side questions (`sessions.side`), `sessions.compact` and `sessions.rewind`.
//
// Everything is additive. A daemon that predates a method answers `method_not_found`
// (`Error.isMethodNotFound`); the composer then hides the feature.

extension LocalMethod {
    public static let filesSearch = "files.search"
    public static let commandsList = "commands.list"
    public static let commandsExpand = "commands.expand"
    public static let sessionsFork = "sessions.fork"
    public static let sessionsSide = "sessions.side"
    public static let sessionsCompact = "sessions.compact"
}

// MARK: - Attachments and mentions

/// How the daemon hands an attachment to the model.
public enum LocalAttachmentKind: String, LocalWireEnum, CaseIterable {
    /// Copied by the daemon and given to the model as a native image part.
    case image
    /// Copied by the daemon and given to the model as a document part.
    case pdf
    /// Not copied: the model sees the path and size and reads it with its tools.
    case file
    case unknown
}

/// A file sent with a message. Only the path crosses the socket: app and daemon share the Mac.
public struct LocalAttachment: Codable, Equatable, Hashable, Sendable {
    /// Absolute path. In a `message` event, the daemon's stored copy (images, PDFs) or the original.
    public var path: String
    public var name: String
    public var mime: String?
    public var kind: LocalAttachmentKind
    /// Bytes; set by the daemon in `message` events.
    public var size: UInt64?

    /// At most this many attachments per message.
    public static let maxCount = 10
    /// Largest image or PDF the daemon accepts, after its copy.
    public static let maxInlineBytes: UInt64 = 10 * 1024 * 1024
    /// The image types the daemon gives to the model.
    public static let imageMimes: Set<String> = ["image/png", "image/jpeg", "image/gif", "image/webp"]

    public init(path: String, name: String, mime: String? = nil, kind: LocalAttachmentKind, size: UInt64? = nil) {
        self.path = path
        self.name = name
        self.mime = mime
        self.kind = kind
        self.size = size
    }

    enum CodingKeys: String, CodingKey { case path, name, mime, kind, size }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        path = try c.decode(String.self, forKey: .path)
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? (path as NSString).lastPathComponent
        mime = try c.decodeIfPresent(String.self, forKey: .mime)
        kind = try c.decodeIfPresent(LocalAttachmentKind.self, forKey: .kind) ?? .file
        size = try c.decodeIfPresent(UInt64.self, forKey: .size)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(path, forKey: .path)
        try c.encode(name, forKey: .name)
        try c.encodeIfPresent(mime, forKey: .mime)
        try c.encode(kind, forKey: .kind)
        try c.encodeIfPresent(size, forKey: .size)
    }
}

/// A file or session named with `@` in a message. The text keeps `@path` / `@Title`; this tells
/// the daemon what the name refers to. In a `message` event the daemon adds what it resolved:
/// a file's absolute path and whether it exists, a session's state at send time.
public enum LocalMention: Codable, Equatable, Hashable, Sendable {
    /// Relative to the session's folder, or absolute. Folders end with `/`.
    case file(path: String, resolvedPath: String? = nil, exists: Bool? = nil)
    case session(sessionId: LocalSessionID, title: String?, state: LocalSessionState? = nil)
    case unknown(kind: String)

    enum CodingKeys: String, CodingKey {
        case kind, path, title, exists, state
        case sessionId = "session_id"
        case resolvedPath = "resolved_path"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let kind = try c.decode(String.self, forKey: .kind)
        switch kind {
        case "file": self = .file(path: try c.decode(String.self, forKey: .path),
                                  resolvedPath: try c.decodeIfPresent(String.self, forKey: .resolvedPath),
                                  exists: try c.decodeIfPresent(Bool.self, forKey: .exists))
        case "session": self = .session(sessionId: try c.decode(String.self, forKey: .sessionId),
                                        title: try c.decodeIfPresent(String.self, forKey: .title),
                                        state: try c.decodeIfPresent(LocalSessionState.self, forKey: .state))
        default: self = .unknown(kind: kind)
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case let .file(path, resolvedPath, exists):
            try c.encode("file", forKey: .kind)
            try c.encode(path, forKey: .path)
            // Only the daemon fills these in; a client sends the path alone.
            try c.encodeIfPresent(resolvedPath, forKey: .resolvedPath)
            try c.encodeIfPresent(exists, forKey: .exists)
        case let .session(sessionId, title, state):
            try c.encode("session", forKey: .kind)
            try c.encode(sessionId, forKey: .sessionId)
            try c.encodeIfPresent(title, forKey: .title)
            try c.encodeIfPresent(state, forKey: .state)
        case .unknown(let kind):
            try c.encode(kind, forKey: .kind)
        }
    }

    /// The text the message holds for this mention, without the `@`.
    public var label: String {
        switch self {
        case .file(let path, _, _): return path
        case let .session(sessionId, title, _): return title ?? sessionId
        case .unknown(let kind): return kind
        }
    }
}

/// The attachments and mentions of a `message` event; both empty for most messages.
public struct LocalMessageExtras: Equatable, Hashable, Sendable {
    public var attachments: [LocalAttachment]
    public var mentions: [LocalMention]

    public init(attachments: [LocalAttachment] = [], mentions: [LocalMention] = []) {
        self.attachments = attachments
        self.mentions = mentions
    }

    public var isEmpty: Bool { attachments.isEmpty && mentions.isEmpty }
}

// MARK: - files.search

/// `FilesSearchParams`. An empty query lists the folder's top level; a query ending in `/`
/// lists inside that folder.
public struct LocalFilesSearchParams: Codable, Equatable, Sendable {
    public var cwd: String
    public var query: String
    public var limit: UInt32?

    public init(cwd: String, query: String, limit: UInt32? = 50) {
        self.cwd = cwd
        self.query = query
        self.limit = limit
    }
}

/// One `files.search` hit: relative to the folder, `/`-separated, folders end with `/`.
public struct LocalFileHit: Codable, Equatable, Hashable, Sendable, Identifiable {
    public enum Kind: String, LocalWireEnum, CaseIterable { case file, dir, unknown }

    public var path: String
    public var kind: Kind
    public var id: String { path }

    public init(path: String, kind: Kind) {
        self.path = path
        self.kind = kind
    }

    public var isDirectory: Bool { kind == .dir || path.hasSuffix("/") }

    /// The last path component, without a folder's trailing `/`.
    public var name: String {
        let trimmed = path.hasSuffix("/") ? String(path.dropLast()) : path
        return (trimmed as NSString).lastPathComponent
    }

    /// The folder the hit is in ("" at the top level), with a trailing `/`.
    public var parent: String {
        let trimmed = path.hasSuffix("/") ? String(path.dropLast()) : path
        let parent = (trimmed as NSString).deletingLastPathComponent
        return parent.isEmpty ? "" : parent + "/"
    }
}

public struct LocalFilesSearchResult: Codable, Equatable, Sendable {
    public var items: [LocalFileHit]
    public var truncated: Bool

    public init(items: [LocalFileHit], truncated: Bool = false) {
        self.items = items
        self.truncated = truncated
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        items = try c.decodeIfPresent([LocalFileHit].self, forKey: .items) ?? []
        truncated = try c.decodeIfPresent(Bool.self, forKey: .truncated) ?? false
    }
}

// MARK: - Custom commands

/// `CommandsListParams` (also the shape of a folder-only request).
public struct LocalCommandsListParams: Codable, Equatable, Sendable {
    public var cwd: String
    public init(cwd: String) { self.cwd = cwd }
}

/// A custom slash command from a Markdown file (`.d1v/commands`, `.claude/commands`, ...).
public struct LocalCustomCommand: Codable, Equatable, Hashable, Sendable, Identifiable {
    public enum Source: String, LocalWireEnum, CaseIterable { case project, user, unknown }

    /// `review`, or `folder:name` for a file in a subfolder.
    public var name: String
    public var description: String
    public var argumentHint: String?
    public var source: Source
    public var path: String?
    public var id: String { name }

    public init(name: String, description: String = "", argumentHint: String? = nil, source: Source = .project, path: String? = nil) {
        self.name = name
        self.description = description
        self.argumentHint = argumentHint
        self.source = source
        self.path = path
    }

    enum CodingKeys: String, CodingKey {
        case name, description, source, path
        case argumentHint = "argument_hint"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.decode(String.self, forKey: .name)
        description = try c.decodeIfPresent(String.self, forKey: .description) ?? ""
        argumentHint = try c.decodeIfPresent(String.self, forKey: .argumentHint)
        source = try c.decodeIfPresent(Source.self, forKey: .source) ?? .unknown
        path = try c.decodeIfPresent(String.self, forKey: .path)
    }
}

public struct LocalCommandsListResult: Codable, Equatable, Sendable {
    public var commands: [LocalCustomCommand]
    public init(commands: [LocalCustomCommand]) { self.commands = commands }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        commands = try c.decodeIfPresent([LocalCustomCommand].self, forKey: .commands) ?? []
    }
}

public struct LocalCommandsExpandParams: Codable, Equatable, Sendable {
    public var cwd: String
    public var name: String
    public var arguments: String

    public init(cwd: String, name: String, arguments: String) {
        self.cwd = cwd
        self.name = name
        self.arguments = arguments
    }
}

public struct LocalCommandsExpandResult: Codable, Equatable, Sendable {
    public var text: String
    public init(text: String) { self.text = text }
}

// MARK: - Fork, side questions, compaction

/// `sessions.fork`: a new session in the same folder with the source's history so far.
public struct LocalSessionsForkParams: Codable, Equatable, Sendable {
    public var sessionId: LocalSessionID
    public var title: String?
    /// Fork from this point: only events up to this sequence number are copied. Left out, the
    /// whole history; a daemon that does not know it copies the whole history too.
    public var throughSeq: UInt64?

    public init(sessionId: LocalSessionID, title: String? = nil, throughSeq: UInt64? = nil) {
        self.sessionId = sessionId
        self.title = title
        self.throughSeq = throughSeq
    }

    enum CodingKeys: String, CodingKey {
        case title
        case sessionId = "session_id"
        case throughSeq = "through_seq"
    }
}

/// `sessions.side`: a read-only side session seeded with the parent's context, which answers
/// `text` without touching the parent.
public struct LocalSessionsSideParams: Codable, Equatable, Sendable {
    public var sessionId: LocalSessionID
    public var text: String

    public init(sessionId: LocalSessionID, text: String) {
        self.sessionId = sessionId
        self.text = text
    }

    enum CodingKeys: String, CodingKey {
        case text
        case sessionId = "session_id"
    }
}

// MARK: - Pending messages (inbox)

extension LocalMethod {
    /// Params: `LocalSessionRef`; result: `LocalInboxListResult`.
    public static let inboxList = "inbox.list"
    /// Params: `LocalInboxItemRef`; result: the removed `LocalInboxEntry`. `not_found` once a turn took it.
    public static let inboxCancel = "inbox.cancel"
    /// Params: `LocalInboxItemRef`; result: the `LocalInboxEntry`, now `steer`. `not_found` once a turn took it.
    public static let inboxPromote = "inbox.promote"
}

extension LocalNotificationMethod {
    /// Params: `LocalInboxChanged`. Sent to clients that get the session's events.
    public static let inboxChanged = "inbox.changed"
}

/// A message a session has not taken yet (`InboxEntry`). Once a turn takes it, it leaves the inbox
/// and arrives as a `message` event.
public struct LocalInboxEntry: Codable, Equatable, Hashable, Sendable, Identifiable {
    public var id: String
    public var text: String
    public var delivery: LocalDelivery
    public var source: LocalMessageSource
    public var createdAt: LocalMillis
    /// As the daemon stored them at send time (pictures and PDFs already copied).
    public var attachments: [LocalAttachment]
    public var mentions: [LocalMention]

    public init(id: String, text: String, delivery: LocalDelivery = .queue, source: LocalMessageSource = .user,
                createdAt: LocalMillis = 0, attachments: [LocalAttachment] = [], mentions: [LocalMention] = []) {
        self.id = id
        self.text = text
        self.delivery = delivery
        self.source = source
        self.createdAt = createdAt
        self.attachments = attachments
        self.mentions = mentions
    }

    enum CodingKeys: String, CodingKey {
        case id, text, delivery, source, attachments, mentions
        case createdAt = "created_at"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        text = try c.decodeIfPresent(String.self, forKey: .text) ?? ""
        delivery = try c.decodeIfPresent(LocalDelivery.self, forKey: .delivery) ?? .queue
        source = try c.decodeIfPresent(LocalMessageSource.self, forKey: .source) ?? .user
        createdAt = try c.decodeIfPresent(LocalMillis.self, forKey: .createdAt) ?? 0
        attachments = try c.decodeIfPresent([LocalAttachment].self, forKey: .attachments) ?? []
        mentions = try c.decodeIfPresent([LocalMention].self, forKey: .mentions) ?? []
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(text, forKey: .text)
        try c.encode(delivery, forKey: .delivery)
        try c.encode(source, forKey: .source)
        try c.encode(createdAt, forKey: .createdAt)
        if !attachments.isEmpty { try c.encode(attachments, forKey: .attachments) }
        if !mentions.isEmpty { try c.encode(mentions, forKey: .mentions) }
    }

    public var extras: LocalMessageExtras { LocalMessageExtras(attachments: attachments, mentions: mentions) }
    /// Written by the person at this Mac or on another device, so shown and editable as theirs.
    public var isFromUser: Bool { source == .user || source == .remoteUser }
}

/// `inbox.list` result: the session's pending messages, oldest first.
public struct LocalInboxListResult: Codable, Equatable, Sendable {
    public var items: [LocalInboxEntry]
    public init(items: [LocalInboxEntry] = []) { self.items = items }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        items = try c.decodeIfPresent([LocalInboxEntry].self, forKey: .items) ?? []
    }

    enum CodingKeys: String, CodingKey { case items }
}

/// The params of `inbox.cancel` and `inbox.promote`.
public struct LocalInboxItemRef: Codable, Equatable, Sendable {
    public var sessionId: LocalSessionID
    public var id: String

    public init(sessionId: LocalSessionID, id: String) {
        self.sessionId = sessionId
        self.id = id
    }

    enum CodingKeys: String, CodingKey {
        case id
        case sessionId = "session_id"
    }
}

/// `inbox.changed`: a session's whole pending list after an item was added, taken, cancelled or promoted.
public struct LocalInboxChanged: Codable, Equatable, Sendable {
    public var sessionId: LocalSessionID
    public var items: [LocalInboxEntry]

    public init(sessionId: LocalSessionID, items: [LocalInboxEntry]) {
        self.sessionId = sessionId
        self.items = items
    }

    enum CodingKeys: String, CodingKey {
        case items
        case sessionId = "session_id"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        sessionId = try c.decode(String.self, forKey: .sessionId)
        items = try c.decodeIfPresent([LocalInboxEntry].self, forKey: .items) ?? []
    }
}

/// `sessions.send` result. Daemons that predate the inbox methods answer `{}`.
public struct LocalSessionsSendResult: Codable, Equatable, Sendable {
    /// The pending item the message became.
    public var inboxId: String?
    public init(inboxId: String? = nil) { self.inboxId = inboxId }
    enum CodingKeys: String, CodingKey { case inboxId = "inbox_id" }

    /// Any reply counts as sent: `{}`, `null` or one with the id.
    public init(from decoder: Decoder) throws {
        inboxId = (try? decoder.container(keyedBy: CodingKeys.self))
            .flatMap { try? $0.decodeIfPresent(String.self, forKey: .inboxId) }
    }
}

// MARK: - Rewind

extension LocalMethod {
    /// Params: `LocalSessionsRewindParams`; result: the appended `rewound` `LocalEvent`.
    /// `conflict` while a turn runs or waits, `invalid_params` for a point it cannot reach.
    public static let sessionsRewind = "sessions.rewind"
}

/// `sessions.rewind`: the conversation goes back to the state right after event `throughSeq`.
public struct LocalSessionsRewindParams: Codable, Equatable, Sendable {
    public var sessionId: LocalSessionID
    public var throughSeq: UInt64

    public init(sessionId: LocalSessionID, throughSeq: UInt64) {
        self.sessionId = sessionId
        self.throughSeq = throughSeq
    }

    enum CodingKeys: String, CodingKey {
        case sessionId = "session_id"
        case throughSeq = "through_seq"
    }
}

// MARK: - Client

extension LocalClient {
    /// Returns the `rewound` event the daemon appended.
    public func rewindSession(_ params: LocalSessionsRewindParams) async throws -> LocalEvent {
        try await call(LocalMethod.sessionsRewind, params)
    }

    public func listInbox(_ sessionId: LocalSessionID) async throws -> [LocalInboxEntry] {
        try await call(LocalMethod.inboxList, LocalSessionRef(sessionId: sessionId), as: LocalInboxListResult.self).items
    }

    public func cancelInbox(_ ref: LocalInboxItemRef) async throws -> LocalInboxEntry {
        try await call(LocalMethod.inboxCancel, ref)
    }

    public func promoteInbox(_ ref: LocalInboxItemRef) async throws -> LocalInboxEntry {
        try await call(LocalMethod.inboxPromote, ref)
    }

    public func searchFiles(_ params: LocalFilesSearchParams) async throws -> LocalFilesSearchResult {
        try await call(LocalMethod.filesSearch, params)
    }

    public func listCommands(cwd: String) async throws -> [LocalCustomCommand] {
        try await call(LocalMethod.commandsList, LocalCommandsListParams(cwd: cwd), as: LocalCommandsListResult.self).commands
    }

    public func expandCommand(_ params: LocalCommandsExpandParams) async throws -> String {
        try await call(LocalMethod.commandsExpand, params, as: LocalCommandsExpandResult.self).text
    }

    public func forkSession(_ params: LocalSessionsForkParams) async throws -> LocalSessionInfo {
        switch try await call(LocalMethod.sessionsFork, params, as: LocalCreatedSession.self) {
        case .session(let info): return info
        case .reference(let id): return try await getSession(id).session
        }
    }

    public func sideSession(_ params: LocalSessionsSideParams) async throws -> LocalSessionInfo {
        switch try await call(LocalMethod.sessionsSide, params, as: LocalCreatedSession.self) {
        case .session(let info): return info
        case .reference(let id): return try await getSession(id).session
        }
    }

    public func compactSession(_ sessionId: LocalSessionID) async throws {
        // Compaction asks the model for a summary: give it longer than an ordinary call.
        _ = try await call(LocalMethod.sessionsCompact, LocalSessionRef(sessionId: sessionId), as: LocalEmpty.self, timeout: .seconds(180))
    }
}
#endif
