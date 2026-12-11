#if os(macOS)
import Foundation

/// An approval that is waiting for an answer, with the session that asked.
public struct SystemPendingApproval: Identifiable, Equatable, Sendable {
    public var sessionId: LocalSessionID
    public var approval: LocalApproval

    public var id: String { approval.id }

    public init(sessionId: LocalSessionID, approval: LocalApproval) {
        self.sessionId = sessionId
        self.approval = approval
    }
}

/// Plain values copied out of `LocalAgentStore` for the system integrations (menu bar, Dock,
/// notifications, Spotlight). Everything that decides what those show is a pure function of it.
public struct SystemSnapshot: Equatable, Sendable {
    /// Every known session, archived ones included, most recently updated first.
    public var sessions: [LocalSessionInfo]
    public var tasks: [LocalTaskInfo]
    public var approvals: [SystemPendingApproval]
    /// Recap of each session's last finished turn, when it wrote one.
    public var recaps: [LocalSessionID: String]
    public var isConnected: Bool

    public init(sessions: [LocalSessionInfo] = [], tasks: [LocalTaskInfo] = [], approvals: [SystemPendingApproval] = [],
                recaps: [LocalSessionID: String] = [:], isConnected: Bool = true) {
        self.sessions = sessions
        self.tasks = tasks
        self.approvals = approvals
        self.recaps = recaps
        self.isConnected = isConnected
    }

    /// Sessions that are not archived, in order.
    public var visibleSessions: [LocalSessionInfo] { sessions.filter { $0.state != .archived } }

    public func session(_ id: LocalSessionID) -> LocalSessionInfo? { sessions.first { $0.id == id } }
}

/// How a session is named outside the workbench: its emoji, then its title.
public enum SystemSessionLabel {
    public static func text(_ session: LocalSessionInfo?, id: LocalSessionID) -> String {
        guard let session else { return String(id.prefix(8)) }
        let title = session.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = title.isEmpty ? String(id.prefix(8)) : title
        if let emoji = session.emoji, !emoji.isEmpty { return "\(emoji) \(name)" }
        return name
    }

    public static func text(_ session: LocalSessionInfo) -> String { text(session, id: session.id) }

    /// Last path component of the session's project folder (`project_root`, else `cwd`).
    public static func folderName(_ session: LocalSessionInfo) -> String {
        let path = session.projectRoot ?? session.cwd
        let name = (path as NSString).lastPathComponent
        return name.isEmpty ? path : name
    }
}
#endif
