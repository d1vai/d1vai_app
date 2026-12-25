#if os(macOS)
import Foundation

/// Kinds of local notifications the app posts. The raw value is also the category identifier.
public enum SystemNotificationKind: String, CaseIterable, Sendable {
    case approval = "ai.d1v.local.approval"
    case turnFinished = "ai.d1v.local.turn-finished"
    case taskFinished = "ai.d1v.local.task-finished"
    case taskFailed = "ai.d1v.local.task-failed"
    /// A phone or tablet asks to use this Mac (Cloud Computer). `approvalId` is the request.
    case remoteRequest = "ai.d1v.local.remote-request"
}

/// Identifiers of the buttons on an approval notification.
public enum SystemNotificationAction {
    public static let allowOnce = "ai.d1v.local.approval.allow-once"
    public static let reject = "ai.d1v.local.approval.reject"
    /// A text-input button: rejects and tells the agent what to do instead.
    public static let rejectWithNote = "ai.d1v.local.approval.reject-with-note"
    /// `UNNotificationDefaultActionIdentifier`: the notification itself was clicked.
    public static let open = "com.apple.UNNotificationDefaultActionIdentifier"
    /// `UNNotificationDismissActionIdentifier`.
    public static let dismiss = "com.apple.UNNotificationDismissActionIdentifier"
}

/// What a notification carries in `userInfo`, so a click or button knows what it is about.
public struct SystemNotificationPayload: Equatable, Sendable {
    public var kind: SystemNotificationKind
    public var sessionId: LocalSessionID
    public var approvalId: String?
    public var taskId: LocalTaskID?

    public init(kind: SystemNotificationKind, sessionId: LocalSessionID, approvalId: String? = nil, taskId: LocalTaskID? = nil) {
        self.kind = kind
        self.sessionId = sessionId
        self.approvalId = approvalId
        self.taskId = taskId
    }

    enum Key {
        static let kind = "d1v.kind"
        static let session = "d1v.session"
        static let approval = "d1v.approval"
        static let task = "d1v.task"
    }

    public var userInfo: [String: String] {
        var info = [Key.kind: kind.rawValue, Key.session: sessionId]
        if let approvalId { info[Key.approval] = approvalId }
        if let taskId { info[Key.task] = taskId }
        return info
    }

    public init?(userInfo: [AnyHashable: Any]) {
        guard let raw = userInfo[Key.kind] as? String, let kind = SystemNotificationKind(rawValue: raw),
              let sessionId = userInfo[Key.session] as? String, !sessionId.isEmpty else { return nil }
        self.init(kind: kind, sessionId: sessionId, approvalId: userInfo[Key.approval] as? String, taskId: userInfo[Key.task] as? String)
    }
}

/// A notification to post.
public struct SystemNotificationRequest: Equatable, Sendable {
    /// Stable per subject, so a repeat replaces the earlier one.
    public var identifier: String
    public var payload: SystemNotificationPayload
    public var title: String
    public var subtitle: String?
    public var body: String

    public var kind: SystemNotificationKind { payload.kind }
    /// Notifications of one session are grouped together.
    public var threadIdentifier: String { SystemNotificationPolicy.threadIdentifier(payload.sessionId) }
}

/// Where the user is looking when something happens.
public struct SystemNotificationContext: Equatable, Sendable {
    /// D1V is the frontmost app.
    public var appIsActive: Bool
    /// The session shown in the frontmost D1V window, if any.
    public var visibleSessionId: LocalSessionID?
    public var enabled: Bool

    public init(appIsActive: Bool, visibleSessionId: LocalSessionID? = nil, enabled: Bool = true) {
        self.appIsActive = appIsActive
        self.visibleSessionId = visibleSessionId
        self.enabled = enabled
    }
}

/// What to do with a click on a notification or one of its buttons.
public enum SystemNotificationResponse: Equatable, Sendable {
    case openSession(LocalSessionID)
    /// `feedback` goes with a rejection: the agent continues with it instead of ending the turn.
    case respond(sessionId: LocalSessionID, approvalId: String, decision: LocalDecision, feedback: String? = nil)
    /// Show the sheet of a Cloud Computer request.
    case openRemoteRequest(String)
    case none
}

/// Decides which notifications a change of state deserves. Pure: tested without the system.
public enum SystemNotificationPolicy {
    public static func threadIdentifier(_ sessionId: LocalSessionID) -> String { "ai.d1v.session.\(sessionId)" }
    public static func approvalIdentifier(_ approvalId: String) -> String { "approval.\(approvalId)" }

    /// Whether a notification of `kind` about `sessionId` may be shown now. Nothing is shown about
    /// the session the user is looking at; finished work is only announced while D1V is in the background.
    public static func shouldNotify(_ kind: SystemNotificationKind, sessionId: LocalSessionID, context: SystemNotificationContext) -> Bool {
        guard context.enabled else { return false }
        let isVisible = context.appIsActive && context.visibleSessionId == sessionId
        switch kind {
        case .approval, .taskFailed: return !isVisible
        case .turnFinished, .taskFinished, .remoteRequest: return !context.appIsActive
        }
    }

    /// Notifications for what changed between two snapshots. The first snapshot after connecting
    /// (`old` nil or disconnected) is a baseline: what is already there is not news.
    public static func requests(from old: SystemSnapshot?, to new: SystemSnapshot, context: SystemNotificationContext) -> [SystemNotificationRequest] {
        guard let old, old.isConnected, new.isConnected else { return [] }
        var result: [SystemNotificationRequest] = []

        let knownApprovals = Set(old.approvals.map(\.id))
        for pending in new.approvals where !knownApprovals.contains(pending.id) {
            let session = new.session(pending.sessionId)
            result.append(SystemNotificationRequest(
                identifier: approvalIdentifier(pending.id),
                payload: SystemNotificationPayload(kind: .approval, sessionId: pending.sessionId, approvalId: pending.id),
                title: String(localized: "Approval needed"),
                subtitle: SystemSessionLabel.text(session, id: pending.sessionId),
                body: approvalBody(pending.approval)))
        }

        let oldSessions = Dictionary(old.sessions.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        for session in new.sessions {
            guard let before = oldSessions[session.id], before.state == .running, session.state == .idle else { continue }
            let recap = new.recaps[session.id]?.trimmingCharacters(in: .whitespacesAndNewlines)
            result.append(SystemNotificationRequest(
                identifier: "turn.\(session.id).\(session.lastSeq)",
                payload: SystemNotificationPayload(kind: .turnFinished, sessionId: session.id),
                title: String(localized: "Turn finished"),
                subtitle: SystemSessionLabel.text(session),
                body: (recap?.isEmpty == false ? recap : nil) ?? String(localized: "The agent is waiting for your next message.")))
        }

        let oldTasks = Dictionary(old.tasks.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        for task in new.tasks {
            guard let before = oldTasks[task.id], before.state.isActive, task.state.isTerminal,
                  let kind = taskKind(task.state) else { continue }
            let session = new.session(task.origin.sessionId)
            result.append(SystemNotificationRequest(
                identifier: "task.\(task.id)",
                payload: SystemNotificationPayload(kind: kind, sessionId: task.origin.sessionId, taskId: task.id),
                title: kind == .taskFailed ? String(localized: "Background task failed") : String(localized: "Background task finished"),
                subtitle: SystemSessionLabel.text(session, id: task.origin.sessionId),
                body: taskBody(task)))
        }

        return result.filter { shouldNotify($0.kind, sessionId: $0.payload.sessionId, context: context) }
    }

    /// Delivered approval notifications to take back: their approval was answered or withdrawn.
    public static func resolvedApprovalIdentifiers(from old: SystemSnapshot?, to new: SystemSnapshot) -> [String] {
        guard let old, new.isConnected else { return [] }
        let still = Set(new.approvals.map(\.id))
        return old.approvals.map(\.id).filter { !still.contains($0) }.map(approvalIdentifier)
    }

    /// Maps a click or button to an action. `userText` is what was typed into a text-input button.
    public static func response(actionIdentifier: String, payload: SystemNotificationPayload?,
                                userText: String? = nil) -> SystemNotificationResponse {
        guard let payload else { return .none }
        if payload.kind == .remoteRequest {
            guard let requestId = payload.approvalId, actionIdentifier != SystemNotificationAction.dismiss else { return .none }
            return .openRemoteRequest(requestId)
        }
        switch actionIdentifier {
        case SystemNotificationAction.allowOnce, SystemNotificationAction.reject, SystemNotificationAction.rejectWithNote:
            guard payload.kind == .approval, let approvalId = payload.approvalId else { return .openSession(payload.sessionId) }
            let decision: LocalDecision = actionIdentifier == SystemNotificationAction.allowOnce ? .allowOnce : .reject
            // An empty note is a plain rejection, which ends the turn.
            let feedback = actionIdentifier == SystemNotificationAction.rejectWithNote
                ? LocalApprovalsRespondParams.normalized(userText) : nil
            return .respond(sessionId: payload.sessionId, approvalId: approvalId, decision: decision, feedback: feedback)
        case SystemNotificationAction.dismiss:
            return .none
        default:
            return .openSession(payload.sessionId)
        }
    }

    static func taskKind(_ state: LocalTaskState) -> SystemNotificationKind? {
        switch state {
        case .succeeded: return .taskFinished
        case .failed, .lost: return .taskFailed
        // Stopped by someone on purpose, or a state this client does not know.
        default: return nil
        }
    }

    static func approvalBody(_ approval: LocalApproval) -> String {
        let summary = approval.summary.trimmingCharacters(in: .whitespacesAndNewlines)
        let subject = approval.subject.trimmingCharacters(in: .whitespacesAndNewlines)
        if summary.isEmpty { return subject }
        if subject.isEmpty || summary.contains(subject) { return summary }
        return "\(summary)\n\(subject)"
    }

    static func taskBody(_ task: LocalTaskInfo) -> String {
        guard let code = task.exitCode else { return task.title }
        return String(localized: "\(task.title) (exit \(String(code)))")
    }
}
#endif
