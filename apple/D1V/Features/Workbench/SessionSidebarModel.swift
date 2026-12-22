#if os(macOS)
import Foundation

/// One project folder in the main sidebar, with its sessions.
struct SessionSidebarGroup: Identifiable, Equatable {
    /// Full path of the folder (`projectRoot ?? cwd`); also the identity and the tooltip.
    let folder: String
    /// The folder's last path component.
    let title: String
    /// Top-level sessions, most recently updated first; each carries its child sessions.
    let nodes: [SessionSidebarNode]
    /// Latest `updatedAt` of any session in the group, nested ones included.
    let lastActivity: LocalMillis

    var id: String { folder }
}

/// A session row and the sessions it started (`parentId`), nested below it.
struct SessionSidebarNode: Identifiable, Equatable {
    let session: LocalSessionInfo
    let children: [SessionSidebarNode]

    var id: LocalSessionID { session.id }
}

/// Grouping, ordering, nesting and search of the sessions in the main sidebar. Pure, so it is
/// tested without views.
enum SessionSidebarModel {
    /// Emoji shown when a session has none yet.
    static let fallbackEmoji = "💬"

    static func emoji(_ session: LocalSessionInfo) -> String {
        guard let emoji = session.emoji?.trimmingCharacters(in: .whitespacesAndNewlines), !emoji.isEmpty else { return fallbackEmoji }
        return emoji
    }

    /// True for a character that shows as an emoji (not a digit or `#`, which are emoji
    /// components but plain text on their own).
    static func isEmoji(_ character: Character) -> Bool {
        let scalars = character.unicodeScalars
        guard let first = scalars.first else { return false }
        if first.properties.isEmojiPresentation { return true }
        // Text-default emoji count when they ask for emoji presentation or are combined (keycaps, ZWJ).
        return first.properties.isEmoji && scalars.count > 1
    }

    /// The group key of a path: without a trailing slash, so `/a/b/` and `/a/b` are one folder.
    static func normalizedFolder(_ path: String) -> String {
        var path = path
        while path.count > 1, path.hasSuffix("/") { path.removeLast() }
        return path.isEmpty ? "/" : path
    }

    /// The title of a folder group: its last path component.
    static func folderTitle(_ folder: String) -> String {
        let name = (folder as NSString).lastPathComponent
        return name.isEmpty ? folder : name
    }

    /// True when `query` (trimmed, case- and diacritic-insensitive) is part of the session's
    /// title, folder or branch. An empty query matches everything.
    static func matches(_ session: LocalSessionInfo, query: String) -> Bool {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return true }
        let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive]
        return [session.title, session.folder, session.cwd, session.branch ?? ""].contains {
            $0.range(of: query, options: options) != nil
        }
    }

    /// Groups `sessions` by folder. Groups are ordered by their latest activity; inside a group,
    /// sessions by `updatedAt`, newest first. A session whose parent is in the list is nested under
    /// it (in the parent's group); one whose parent is missing stands on its own. With a query,
    /// only matching sessions are kept, plus the sessions they are nested under.
    static func groups(sessions: [LocalSessionInfo], query: String = "") -> [SessionSidebarGroup] {
        let byId = Dictionary(sessions.map { ($0.id, $0) }, uniquingKeysWith: { _, last in last })
        let kept = keptIds(byId: byId, query: query)
        let all = byId.values.filter { kept.contains($0.id) }.sorted { $0.id < $1.id }

        var children: [LocalSessionID: [LocalSessionInfo]] = [:]
        var roots: [LocalSessionInfo] = []
        for session in all {
            if let parent = session.parentId, parent != session.id, kept.contains(parent) {
                children[parent, default: []].append(session)
            } else {
                roots.append(session)
            }
        }
        // Sessions in a parent cycle are reachable from no root: show them on their own.
        var reached = Set<LocalSessionID>()
        func visit(_ id: LocalSessionID) {
            guard reached.insert(id).inserted else { return }
            children[id]?.forEach { visit($0.id) }
        }
        roots.forEach { visit($0.id) }
        for session in all where !reached.contains(session.id) {
            if let parent = session.parentId { children[parent]?.removeAll { $0.id == session.id } }
            roots.append(session)
            visit(session.id)
        }

        var seen = Set<LocalSessionID>()
        func node(_ session: LocalSessionInfo) -> SessionSidebarNode {
            seen.insert(session.id)
            let kids = newestFirst(children[session.id] ?? []).filter { !seen.contains($0.id) }
            return SessionSidebarNode(session: session, children: kids.map(node))
        }

        let byFolder = Dictionary(grouping: roots) { normalizedFolder($0.folder) }
        let groups = byFolder.map { folder, members -> SessionSidebarGroup in
            let nodes = newestFirst(members).map(node)
            return SessionSidebarGroup(folder: folder, title: folderTitle(folder), nodes: nodes, lastActivity: latest(nodes))
        }
        return groups.sorted {
            $0.lastActivity != $1.lastActivity ? $0.lastActivity > $1.lastActivity : $0.folder < $1.folder
        }
    }

    /// Ids that survive the search: matches and the sessions above them.
    private static func keptIds(byId: [LocalSessionID: LocalSessionInfo], query: String) -> Set<LocalSessionID> {
        var kept = Set<LocalSessionID>()
        for session in byId.values where matches(session, query: query) {
            var current: LocalSessionInfo? = session
            while let item = current, kept.insert(item.id).inserted {
                current = item.parentId.flatMap { byId[$0] }
            }
        }
        return kept
    }

    private static func newestFirst(_ sessions: [LocalSessionInfo]) -> [LocalSessionInfo] {
        sessions.sorted { $0.updatedAt != $1.updatedAt ? $0.updatedAt > $1.updatedAt : $0.id < $1.id }
    }

    private static func latest(_ nodes: [SessionSidebarNode]) -> LocalMillis {
        nodes.reduce(LocalMillis.min) { max($0, $1.session.updatedAt, latest($1.children)) }
    }

    /// Sessions in the order they appear on screen, skipping collapsed groups and the children of
    /// collapsed sessions. `expandAll` (while searching) ignores collapse state.
    static func visibleOrder(_ groups: [SessionSidebarGroup], collapse: SidebarCollapseState, expandAll: Bool = false) -> [LocalSessionID] {
        var order: [LocalSessionID] = []
        func walk(_ nodes: [SessionSidebarNode]) {
            for node in nodes {
                order.append(node.id)
                if !node.children.isEmpty, expandAll || collapse.isExpanded(session: node.id) { walk(node.children) }
            }
        }
        for group in groups where expandAll || collapse.isExpanded(folder: group.folder) {
            walk(group.nodes)
        }
        return order
    }

    /// The session to show after `id` closes: the next one down the list, across projects. A
    /// session on screen is preferred to one in a collapsed project or parent; only when nothing
    /// is left below does it go up. `groups` still contains `id`, `isGone` marks sessions that
    /// are not to be picked.
    static func afterClosing(_ id: LocalSessionID, in groups: [SessionSidebarGroup], collapse: SidebarCollapseState,
                             expandAll: Bool = false, isGone: (LocalSessionID) -> Bool = { _ in false }) -> LocalSessionID? {
        let all = groups.flatMap(allIds)
        let visible = Set(visibleOrder(groups, collapse: collapse, expandAll: expandAll))
        let index = all.firstIndex(of: id)
        let below = all[(index.map { $0 + 1 } ?? 0)...].filter { !isGone($0) }
        let above = all[..<(index ?? 0)].reversed().filter { !isGone($0) }
        return below.first(where: visible.contains) ?? below.first ?? above.first(where: visible.contains) ?? above.first
    }

    /// The session ids of a group and everything nested in it.
    static func allIds(_ group: SessionSidebarGroup) -> [LocalSessionID] {
        func ids(_ nodes: [SessionSidebarNode]) -> [LocalSessionID] { nodes.flatMap { [$0.id] + ids($0.children) } }
        return ids(group.nodes)
    }
}

/// Keyboard targets in the sidebar's visible session order.
enum SessionSidebarNavigation {
    /// The session after `current` (⌘⇧] / ↓); the first one when nothing in the list is selected.
    /// Stays on the last session at the end.
    static func next(after current: LocalSessionID?, in order: [LocalSessionID]) -> LocalSessionID? {
        guard let current, let index = order.firstIndex(of: current) else { return order.first }
        return order[min(index + 1, order.count - 1)]
    }

    /// The session before `current` (⌘⇧[ / ↑); the last one when nothing in the list is selected.
    /// Stays on the first session at the start.
    static func previous(before current: LocalSessionID?, in order: [LocalSessionID]) -> LocalSessionID? {
        guard let current, let index = order.firstIndex(of: current) else { return order.last }
        return order[max(index - 1, 0)]
    }

    /// The `number`th visible session, counting from 1 (⌘1…⌘9).
    static func nth(_ number: Int, in order: [LocalSessionID]) -> LocalSessionID? {
        guard number >= 1, number <= order.count else { return nil }
        return order[number - 1]
    }
}

/// Which sidebar groups are collapsed and which parent sessions are expanded, persisted as one
/// string in the user defaults. Folder groups start expanded; child sessions start hidden.
struct SidebarCollapseState: Equatable, Codable {
    static let storageKey = "workbench.sidebar.collapse"

    var collapsedFolders: Set<String> = []
    var expandedSessions: Set<LocalSessionID> = []

    init(collapsedFolders: Set<String> = [], expandedSessions: Set<LocalSessionID> = []) {
        self.collapsedFolders = collapsedFolders
        self.expandedSessions = expandedSessions
    }

    /// Reads the stored string; anything unreadable is the default state.
    init(storage: String) {
        self = (try? JSONDecoder().decode(SidebarCollapseState.self, from: Data(storage.utf8))) ?? SidebarCollapseState()
    }

    /// The string to store: stable (sorted) so an unchanged state writes the same value.
    var storage: String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(Sorted(collapsedFolders: collapsedFolders.sorted(), expandedSessions: expandedSessions.sorted())) else { return "" }
        return String(decoding: data, as: UTF8.self)
    }

    private struct Sorted: Encodable {
        let collapsedFolders: [String]
        let expandedSessions: [String]
    }

    func isExpanded(folder: String) -> Bool { !collapsedFolders.contains(SessionSidebarModel.normalizedFolder(folder)) }
    func isExpanded(session: LocalSessionID) -> Bool { expandedSessions.contains(session) }

    mutating func setExpanded(_ expanded: Bool, folder: String) {
        let key = SessionSidebarModel.normalizedFolder(folder)
        if expanded { collapsedFolders.remove(key) } else { collapsedFolders.insert(key) }
    }

    mutating func setExpanded(_ expanded: Bool, session: LocalSessionID) {
        if expanded { expandedSessions.insert(session) } else { expandedSessions.remove(session) }
    }

    /// Drops entries for sessions and folders that no longer exist, so the stored value does not grow forever.
    func pruned(keepingFolders folders: Set<String>, sessions: Set<LocalSessionID>) -> SidebarCollapseState {
        SidebarCollapseState(collapsedFolders: collapsedFolders.intersection(folders), expandedSessions: expandedSessions.intersection(sessions))
    }

    /// Makes `sessionId` visible: expands its group and every session above it.
    mutating func reveal(_ sessionId: LocalSessionID, in groups: [SessionSidebarGroup]) {
        func path(to id: LocalSessionID, in nodes: [SessionSidebarNode]) -> [LocalSessionID]? {
            for node in nodes {
                if node.id == id { return [] }
                if let below = path(to: id, in: node.children) { return [node.id] + below }
            }
            return nil
        }
        for group in groups {
            if let ancestors = path(to: sessionId, in: group.nodes) {
                setExpanded(true, folder: group.folder)
                ancestors.forEach { setExpanded(true, session: $0) }
                return
            }
        }
    }
}
#endif
