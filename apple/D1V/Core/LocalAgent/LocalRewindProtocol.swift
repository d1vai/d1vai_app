#if os(macOS)
import Foundation

// Mirrors `d1v-proto/src/rewind.rs`: `sessions.rewind` with files and `sessions.rewind_preview`.
// A daemon that predates them does not know the preview method and ignores `restore`, so `restore`
// is only sent after a preview answered.

extension LocalMethod {
    /// Params: `LocalSessionsRewindParams`; result: the appended `rewound` `LocalEvent`, or a
    /// `LocalSessionsRewindResult` when `restore` includes files.
    /// `conflict` while a turn runs or waits, `invalid_params` for a point it cannot reach.
    public static let sessionsRewind = "sessions.rewind"
    /// What a rewind would do to files, without doing it.
    /// Params: `LocalSessionsRewindPreviewParams`; result: `LocalSessionsRewindPreview`.
    public static let sessionsRewindPreview = "sessions.rewind_preview"
}

/// What a rewind takes back (`RewindScope`).
public enum LocalRewindScope: String, Codable, CaseIterable, Sendable {
    case conversation
    /// The files only; the conversation stays.
    case files
    case both

    public var includesConversation: Bool { self != .files }
    public var includesFiles: Bool { self != .conversation }
}

/// `sessions.rewind`: back to the state right after event `throughSeq`.
public struct LocalSessionsRewindParams: Codable, Equatable, Sendable {
    public var sessionId: LocalSessionID
    public var throughSeq: UInt64
    /// Absent: the conversation only.
    public var restore: LocalRewindScope?

    public init(sessionId: LocalSessionID, throughSeq: UInt64, restore: LocalRewindScope? = nil) {
        self.sessionId = sessionId
        self.throughSeq = throughSeq
        self.restore = restore
    }

    enum CodingKeys: String, CodingKey {
        case sessionId = "session_id"
        case throughSeq = "through_seq"
        case restore
    }
}

public struct LocalSessionsRewindPreviewParams: Codable, Equatable, Sendable {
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

/// `FileRestoreAction`.
public enum LocalFileRestoreAction: String, LocalWireEnum, CaseIterable {
    case restore
    /// The session created the file after the point; it goes to the Trash.
    case delete
    /// The session deleted the file after the point; it is written again.
    case recreate
    case unknown
}

public struct LocalFileRestore: Codable, Equatable, Sendable {
    public var path: String
    public var action: LocalFileRestoreAction

    public init(path: String, action: LocalFileRestoreAction) {
        self.path = path
        self.action = action
    }
}

/// Why a file is left as it is (`FileSkipReason`).
public enum LocalFileSkipReason: String, LocalWireEnum, CaseIterable {
    case changedSince = "changed_since"
    case changedBetween = "changed_between"
    case splitTurn = "split_turn"
    case contentMissing = "content_missing"
    case outsideRoot = "outside_root"
    case symlink
    case notAFile = "not_a_file"
    case inUse = "in_use"
    case failed
    case unknown
}

public struct LocalFileSkip: Codable, Equatable, Sendable {
    public var path: String
    public var reason: LocalFileSkipReason
    /// The system's error text, for `failed`.
    public var message: String?

    public init(path: String, reason: LocalFileSkipReason, message: String? = nil) {
        self.path = path
        self.reason = reason
        self.message = message
    }
}

/// What restoring files would do or did (`FileRestoreReport`). The counts are of what ran after
/// the point and can have changed files without a record; those changes are never taken back.
public struct LocalFileRestoreReport: Codable, Equatable, Sendable {
    public var files: [LocalFileRestore]
    public var skipped: [LocalFileSkip]
    public var shellCommands: Int
    public var backgroundTasks: Int
    public var otherTools: Int

    public init(files: [LocalFileRestore] = [], skipped: [LocalFileSkip] = [], shellCommands: Int = 0, backgroundTasks: Int = 0,
                otherTools: Int = 0) {
        self.files = files
        self.skipped = skipped
        self.shellCommands = shellCommands
        self.backgroundTasks = backgroundTasks
        self.otherTools = otherTools
    }

    enum CodingKeys: String, CodingKey {
        case files, skipped
        case shellCommands = "shell_commands"
        case backgroundTasks = "background_tasks"
        case otherTools = "other_tools"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        files = try c.decodeIfPresent([LocalFileRestore].self, forKey: .files) ?? []
        skipped = try c.decodeIfPresent([LocalFileSkip].self, forKey: .skipped) ?? []
        shellCommands = try c.decodeIfPresent(Int.self, forKey: .shellCommands) ?? 0
        backgroundTasks = try c.decodeIfPresent(Int.self, forKey: .backgroundTasks) ?? 0
        otherTools = try c.decodeIfPresent(Int.self, forKey: .otherTools) ?? 0
    }

    public func count(_ action: LocalFileRestoreAction) -> Int { files.filter { $0.action == action }.count }

    /// Something ran whose changes to files, if any, are not recorded.
    public var hasUnrecorded: Bool { shellCommands > 0 || backgroundTasks > 0 || otherTools > 0 }
}

/// `sessions.rewind_preview` result.
public struct LocalSessionsRewindPreview: Codable, Equatable, Sendable {
    public var throughSeq: UInt64
    /// Whether the conversation has anything to rewind after the point.
    public var conversation: Bool
    public var files: LocalFileRestoreReport

    public init(throughSeq: UInt64, conversation: Bool = true, files: LocalFileRestoreReport = LocalFileRestoreReport()) {
        self.throughSeq = throughSeq
        self.conversation = conversation
        self.files = files
    }

    enum CodingKeys: String, CodingKey {
        case throughSeq = "through_seq"
        case conversation, files
    }
}

/// `sessions.rewind` result: the event, and what happened to files when they were asked for.
public struct LocalSessionsRewindResult: Codable, Equatable, Sendable {
    public var event: LocalEvent
    /// Nil from a rewind of the conversation only, and from a daemon that ignored `restore`.
    public var files: LocalFileRestoreReport?

    public init(event: LocalEvent, files: LocalFileRestoreReport? = nil) {
        self.event = event
        self.files = files
    }

    private enum CodingKeys: String, CodingKey { case files }

    public init(from decoder: Decoder) throws {
        event = try LocalEvent(from: decoder)
        files = try decoder.container(keyedBy: CodingKeys.self).decodeIfPresent(LocalFileRestoreReport.self, forKey: .files)
    }

    public func encode(to encoder: Encoder) throws {
        try event.encode(to: encoder)
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encodeIfPresent(files, forKey: .files)
    }
}

/// The `files_restored` event: files went back to how they were right after `throughSeq`.
public struct LocalFilesRestored: Codable, Equatable, Sendable {
    public var restoreId: String
    public var throughSeq: UInt64
    /// The conversation was rewound in the same step.
    public var conversation: Bool
    public var report: LocalFileRestoreReport

    public init(restoreId: String, throughSeq: UInt64, conversation: Bool, report: LocalFileRestoreReport) {
        self.restoreId = restoreId
        self.throughSeq = throughSeq
        self.conversation = conversation
        self.report = report
    }

    enum CodingKeys: String, CodingKey {
        case restoreId = "restore_id"
        case throughSeq = "through_seq"
        case conversation, report
    }
}

extension LocalClient {
    /// Rewinds the conversation, files or both. Restoring files reads and writes them, so it gets
    /// longer than an ordinary call.
    public func rewindSession(_ params: LocalSessionsRewindParams) async throws -> LocalSessionsRewindResult {
        guard params.restore?.includesFiles == true else { return try await call(LocalMethod.sessionsRewind, params) }
        return try await call(LocalMethod.sessionsRewind, params, as: LocalSessionsRewindResult.self, timeout: .seconds(120))
    }

    public func previewRewind(_ params: LocalSessionsRewindPreviewParams) async throws -> LocalSessionsRewindPreview {
        try await call(LocalMethod.sessionsRewindPreview, params, as: LocalSessionsRewindPreview.self, timeout: .seconds(60))
    }
}
#endif
