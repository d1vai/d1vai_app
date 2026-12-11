#if os(macOS)
import Foundation

/// One session in the menu bar extra: its running tasks and the approvals it waits on.
public struct MenuBarSessionGroup: Identifiable, Equatable, Sendable {
    public var id: LocalSessionID
    /// Emoji and title.
    public var label: String
    public var color: UInt8?
    /// False when the session is no longer listed (the task outlived it).
    public var isKnown: Bool
    /// Active tasks, running first, then newest first.
    public var tasks: [LocalTaskInfo]
    public var approvals: [SystemPendingApproval]
}

/// What the menu bar extra shows: active background tasks of every session, grouped by session,
/// and the approvals waiting for an answer.
public struct MenuBarModel: Equatable, Sendable {
    public var groups: [MenuBarSessionGroup]
    public var activeTaskCount: Int
    public var approvalCount: Int

    public var isEmpty: Bool { groups.isEmpty }

    /// The number next to the menu bar icon: active tasks, nil when there are none.
    public var badgeText: String? { MenuBarModel.badgeText(activeTaskCount) }

    /// The menu bar icon: a raised hand while something waits for the user.
    public var symbolName: String {
        if approvalCount > 0 { return "hand.raised.circle.fill" }
        return activeTaskCount > 0 ? "bolt.horizontal.circle.fill" : "bolt.horizontal.circle"
    }

    public static func badgeText(_ count: Int) -> String? {
        guard count > 0 else { return nil }
        return count > 99 ? "99+" : String(count)
    }

    public static func make(_ snapshot: SystemSnapshot) -> MenuBarModel {
        let active = snapshot.tasks.filter { $0.state.isActive }
        let tasksBySession = Dictionary(grouping: active, by: { $0.origin.sessionId })
        let approvalsBySession = Dictionary(grouping: snapshot.approvals, by: { $0.sessionId })
        let ids = Set(tasksBySession.keys).union(approvalsBySession.keys)
        let order = Dictionary(snapshot.sessions.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { first, _ in first })

        let groups = ids.map { id -> MenuBarSessionGroup in
            // The first session with this id, as `snapshot.session(id)` returns, without a linear search.
            let session = order[id].map { snapshot.sessions[$0] }
            return MenuBarSessionGroup(id: id, label: SystemSessionLabel.text(session, id: id), color: session?.color,
                                       isKnown: session != nil, tasks: sortedTasks(tasksBySession[id] ?? []),
                                       approvals: approvalsBySession[id] ?? [])
        }
        .sorted { lhs, rhs in
            // Sessions waiting on the user first, then the session list's order, unknown last.
            if lhs.approvals.isEmpty != rhs.approvals.isEmpty { return !lhs.approvals.isEmpty }
            let l = order[lhs.id] ?? Int.max, r = order[rhs.id] ?? Int.max
            return l != r ? l < r : lhs.id < rhs.id
        }
        return MenuBarModel(groups: groups, activeTaskCount: active.count, approvalCount: snapshot.approvals.count)
    }

    static func sortedTasks(_ tasks: [LocalTaskInfo]) -> [LocalTaskInfo] {
        tasks.sorted { lhs, rhs in
            let l = lhs.state == .running, r = rhs.state == .running
            if l != r { return l }
            let lt = lhs.startedAt ?? lhs.createdAt, rt = rhs.startedAt ?? rhs.createdAt
            return lt != rt ? lt > rt : lhs.id < rhs.id
        }
    }

    /// `http://localhost:<port>`.
    public static func url(forPort port: UInt16) -> URL? {
        URL(string: "http://localhost:\(port)")
    }
}

/// The Dock badge and Dock menu.
public enum DockModel {
    /// Sessions waiting for the user: paused on a question or approval, or with an approval pending.
    public static func waitingSessionCount(_ snapshot: SystemSnapshot) -> Int {
        var waiting = Set(snapshot.visibleSessions.filter { $0.state == .waiting }.map(\.id))
        waiting.formUnion(snapshot.approvals.map(\.sessionId))
        return waiting.count
    }

    /// The Dock tile badge, nil to clear it.
    public static func badgeLabel(_ snapshot: SystemSnapshot) -> String? {
        MenuBarModel.badgeText(waitingSessionCount(snapshot))
    }

    /// Sessions listed in the Dock menu: the most recently updated ones that are not archived.
    public static func recentSessions(_ snapshot: SystemSnapshot, limit: Int = 6) -> [LocalSessionInfo] {
        Array(snapshot.visibleSessions.sorted {
            $0.updatedAt != $1.updatedAt ? $0.updatedAt > $1.updatedAt : $0.id < $1.id
        }.prefix(limit))
    }
}
#endif
