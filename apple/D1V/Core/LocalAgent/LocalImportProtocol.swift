#if os(macOS)
import Foundation

// Wire types of importing conversations from other coding agents on this Mac
// (`sessions.import_scan`, `sessions.import`). A daemon that predates them answers
// `method_not_found`.

extension LocalMethod {
    public static let sessionsImportScan = "sessions.import_scan"
    public static let sessionsImport = "sessions.import"
}

/// Another coding agent whose conversations the daemon can import.
public enum LocalImportSource: String, LocalWireEnum, CaseIterable {
    case claudeCode = "claude_code"
    case codex
    case openCode = "open_code"
    case zCode = "z_code"
    case pi
    case ohMyPi = "oh_my_pi"
    case geminiCli = "gemini_cli"
    case copilotCli = "copilot_cli"
    case unknown

    /// The order the daemon lists them in. A daemon that knows fewer answers an error for the
    /// rest, which the import sheet reads as "not installed".
    public static var allCases: [LocalImportSource] {
        [.claudeCode, .codex, .openCode, .geminiCli, .copilotCli, .pi, .ohMyPi, .zCode]
    }

    public var name: String {
        switch self {
        case .claudeCode: "Claude Code"
        case .codex: "Codex"
        case .openCode: "OpenCode"
        case .zCode: "ZCode"
        case .pi: "Pi"
        case .ohMyPi: "Oh My Pi"
        case .geminiCli: "Gemini CLI"
        case .copilotCli: "Copilot CLI"
        case .unknown: "?"
        }
    }
}

public struct LocalImportScanParams: Codable, Equatable, Sendable {
    public var source: LocalImportSource
}

public struct LocalImportScanResult: Codable, Equatable, Sendable {
    public var candidates: [LocalImportCandidate]
}

/// One conversation of the source.
public struct LocalImportCandidate: Codable, Equatable, Hashable, Sendable, Identifiable {
    public var sourceId: String
    public var title: String
    public var cwd: String
    public var updatedAt: LocalMillis
    /// The session an earlier import went into, while it exists.
    public var sessionId: LocalSessionID?
    /// For an imported conversation: messages written at the source since (0: nothing new).
    public var newMessages: UInt32?

    public var id: String { sourceId }
    public var isImported: Bool { sessionId != nil }
    public var hasNew: Bool { (newMessages ?? 0) > 0 }
    /// Not imported yet, or imported with something new since.
    public var wantsImport: Bool { !isImported || hasNew }

    public init(sourceId: String, title: String, cwd: String, updatedAt: LocalMillis,
                sessionId: LocalSessionID? = nil, newMessages: UInt32? = nil) {
        self.sourceId = sourceId
        self.title = title
        self.cwd = cwd
        self.updatedAt = updatedAt
        self.sessionId = sessionId
        self.newMessages = newMessages
    }

    enum CodingKeys: String, CodingKey {
        case title, cwd
        case sourceId = "source_id"
        case updatedAt = "updated_at"
        case sessionId = "session_id"
        case newMessages = "new_messages"
    }
}

public struct LocalSessionsImportParams: Codable, Equatable, Sendable {
    public var source: LocalImportSource
    public var sourceIds: [String]
    public var provider: String?
    public var model: String?
    public var effort: LocalEffort?

    public init(source: LocalImportSource, sourceIds: [String], provider: String? = nil, model: String? = nil,
                effort: LocalEffort? = nil) {
        self.source = source
        self.sourceIds = sourceIds
        self.provider = provider
        self.model = model
        self.effort = effort
    }

    enum CodingKeys: String, CodingKey {
        case source, provider, model, effort
        case sourceIds = "source_ids"
    }
}

public struct LocalSessionsImportResult: Codable, Equatable, Sendable {
    public var results: [LocalImportOutcome]
}

public enum LocalImportStatus: String, LocalWireEnum, CaseIterable {
    case created, updated, unchanged, failed, unknown
}

public struct LocalImportOutcome: Codable, Equatable, Sendable {
    public var sourceId: String
    public var status: LocalImportStatus
    public var sessionId: LocalSessionID?
    public var messages: UInt32
    public var error: String?

    enum CodingKeys: String, CodingKey {
        case status, messages, error
        case sourceId = "source_id"
        case sessionId = "session_id"
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        sourceId = try container.decode(String.self, forKey: .sourceId)
        status = try container.decode(LocalImportStatus.self, forKey: .status)
        sessionId = try container.decodeIfPresent(LocalSessionID.self, forKey: .sessionId)
        messages = try container.decodeIfPresent(UInt32.self, forKey: .messages) ?? 0
        error = try container.decodeIfPresent(String.self, forKey: .error)
    }
}

extension LocalClient {
    public func scanImports(_ source: LocalImportSource) async throws -> [LocalImportCandidate] {
        // Listing reads hundreds of files: give it longer than an ordinary call.
        try await call(LocalMethod.sessionsImportScan, LocalImportScanParams(source: source),
                       as: LocalImportScanResult.self, timeout: .seconds(120)).candidates
    }

    public func importSessions(_ params: LocalSessionsImportParams) async throws -> [LocalImportOutcome] {
        try await call(LocalMethod.sessionsImport, params, as: LocalSessionsImportResult.self, timeout: .seconds(300)).results
    }
}
#endif
