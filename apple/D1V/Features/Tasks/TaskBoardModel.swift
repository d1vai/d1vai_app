#if os(macOS)
import Foundation

/// How the background-tasks page groups its rows.
public enum TaskGrouping: String, CaseIterable, Identifiable, Sendable {
    case session, kind, none
    public var id: String { rawValue }
}

/// Which states the page shows.
public enum TaskStateFilter: Hashable, Sendable {
    case all
    /// Queued, running, waiting.
    case active
    case finished
    case state(LocalTaskState)

    func matches(_ state: LocalTaskState) -> Bool {
        switch self {
        case .all: return true
        case .active: return state.isActive
        case .finished: return state.isTerminal
        case .state(let wanted): return state == wanted
        }
    }
}

/// Filters of the background-tasks page.
public struct TaskFilter: Equatable, Sendable {
    public var sessionId: LocalSessionID?
    public var kind: LocalTaskKind?
    public var state: TaskStateFilter = .all
    /// Only tasks listening on a port.
    public var hasPorts = false
    /// Matches title, command and ports.
    public var search = ""

    public init(sessionId: LocalSessionID? = nil, kind: LocalTaskKind? = nil, state: TaskStateFilter = .all, hasPorts: Bool = false, search: String = "") {
        self.sessionId = sessionId
        self.kind = kind
        self.state = state
        self.hasPorts = hasPorts
        self.search = search
    }

    public var isActive: Bool { self != TaskFilter() }

    public func matches(_ task: LocalTaskInfo) -> Bool {
        if let sessionId, task.origin.sessionId != sessionId { return false }
        if let kind, task.kind != kind { return false }
        if !state.matches(task.state) { return false }
        if hasPorts, task.ports.isEmpty { return false }
        let query = search.trimmingCharacters(in: .whitespaces)
        if !query.isEmpty {
            let haystack = [task.title, task.command ?? "", task.ports.map(String.init).joined(separator: " ")].joined(separator: " ")
            if !haystack.localizedCaseInsensitiveContains(query) { return false }
        }
        return true
    }
}

/// One group of rows: a session, a kind, or everything.
public struct TaskGroup: Identifiable, Equatable, Sendable {
    public enum Key: Hashable, Sendable {
        case session(LocalSessionID)
        case kind(LocalTaskKind)
        case all
    }

    public var key: Key
    public var id: Key { key }
    /// The session's title, for session groups.
    public var title: String
    /// The session's tag colour, for session groups.
    public var color: UInt8?
    /// Queued, running and waiting tasks, shown expanded.
    public var active: [LocalTaskInfo]
    /// Finished tasks, collapsed by default.
    public var finished: [LocalTaskInfo]

    public var sessionId: LocalSessionID? {
        if case .session(let id) = key { return id }
        return nil
    }

    public var count: Int { active.count + finished.count }
}

/// Pure view model of the background-tasks page: filtering, grouping, sorting, formatting.
public enum TaskBoardModel {
    /// Number on the sidebar badge.
    public static func badgeCount(_ tasks: [LocalTaskInfo]) -> Int {
        tasks.filter { $0.state.isActive }.count
    }

    private static func stateRank(_ state: LocalTaskState) -> Int {
        switch state {
        case .running: return 0
        case .waiting: return 1
        case .queued: return 2
        default: return 3
        }
    }

    /// Active tasks first (running, waiting, queued; newest first within a state), then finished
    /// tasks by when they ended, newest first.
    public static func sorted(_ tasks: [LocalTaskInfo]) -> [LocalTaskInfo] {
        tasks.sorted { a, b in
            let ra = stateRank(a.state), rb = stateRank(b.state)
            if ra != rb { return ra < rb }
            if ra < 3 {
                let sa = a.startedAt ?? a.createdAt, sb = b.startedAt ?? b.createdAt
                return sa != sb ? sa > sb : a.id < b.id
            }
            let ea = a.endedAt ?? a.createdAt, eb = b.endedAt ?? b.createdAt
            return ea != eb ? ea > eb : a.id < b.id
        }
    }

    /// Filters, groups and sorts. Session groups with running work come first, then the most
    /// recently updated sessions; kind groups follow the protocol's kind order.
    public static func groups(tasks: [LocalTaskInfo], sessions: [LocalSessionInfo], filter: TaskFilter, grouping: TaskGrouping) -> [TaskGroup] {
        let visible = sorted(tasks.filter(filter.matches))
        let sessionsById = Dictionary(sessions.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })

        func makeGroup(_ key: TaskGroup.Key, _ members: [LocalTaskInfo]) -> TaskGroup {
            var title = ""
            var color: UInt8?
            switch key {
            case .session(let id):
                title = sessionTitle(id, sessionsById[id])
                color = sessionsById[id]?.color
            case .kind(let kind):
                title = kindTitle(kind)
            case .all:
                title = String(localized: "All Tasks")
            }
            return TaskGroup(key: key, title: title, color: color,
                             active: members.filter { !$0.state.isTerminal }, finished: members.filter { $0.state.isTerminal })
        }

        switch grouping {
        case .none:
            return visible.isEmpty ? [] : [makeGroup(.all, visible)]
        case .kind:
            let byKind = Dictionary(grouping: visible, by: \.kind)
            return LocalTaskKind.allCases.compactMap { kind in byKind[kind].map { makeGroup(.kind(kind), $0) } }
        case .session:
            let bySession = Dictionary(grouping: visible, by: \.origin.sessionId)
            return bySession.map { makeGroup(.session($0.key), $0.value) }.sorted { a, b in
                if a.active.isEmpty != b.active.isEmpty { return !a.active.isEmpty }
                let ua = a.sessionId.flatMap { sessionsById[$0]?.updatedAt } ?? 0
                let ub = b.sessionId.flatMap { sessionsById[$0]?.updatedAt } ?? 0
                return ua != ub ? ua > ub : a.title < b.title
            }
        }
    }

    /// A session's title, or a short id when the session is gone.
    public static func sessionTitle(_ id: LocalSessionID, _ session: LocalSessionInfo?) -> String {
        if let title = session?.title, !title.isEmpty { return title }
        return String(id.prefix(8))
    }

    /// The agent chip: `main`, or the subagent that started the task (`explore#2`).
    public static func agentLabel(_ path: [String]) -> String {
        path.last ?? "main"
    }

    /// Seconds a task has run: until it ended, or until `now`. Nil before it started.
    public static func runtime(of task: LocalTaskInfo, now: Date) -> TimeInterval? {
        guard let started = task.startedAt else { return nil }
        let end = task.endedAt?.localDate ?? now
        return max(0, end.timeIntervalSince(started.localDate))
    }

    /// Compact duration: `42s`, `3m 05s`, `1h 02m`, `2d 3h`.
    public static func duration(_ seconds: TimeInterval) -> String {
        let total = Int(seconds.rounded(.down))
        if total < 60 { return "\(total)s" }
        if total < 3600 { return String(format: "%dm %02ds", total / 60, total % 60) }
        if total < 86_400 { return String(format: "%dh %02dm", total / 3600, (total % 3600) / 60) }
        return "\(total / 86_400)d \((total % 86_400) / 3600)h"
    }

    /// Resident memory: `840 KB`, `312 MB`, `1.4 GB` (decimal units, like Activity Monitor).
    public static func memory(_ bytes: UInt64) -> String {
        let value = Double(bytes)
        if value < 1_000_000 { return "\(Int((value / 1000).rounded())) KB" }
        if value < 1_000_000_000 { return "\(Int((value / 1_000_000).rounded())) MB" }
        return String(format: "%.1f GB", value / 1_000_000_000)
    }

    /// Percent of one core: `0%`, `12%`, `140%`, with one decimal below 10.
    public static func cpu(_ percent: Float) -> String {
        percent < 10 && percent > 0 ? String(format: "%.1f%%", percent) : "\(Int(percent.rounded()))%"
    }

    /// The runtime, or for a finished task its outcome with the exit code.
    public static func statusText(_ task: LocalTaskInfo, now: Date) -> String {
        if task.state.isTerminal {
            if let code = task.exitCode { return String(localized: "exit \(String(code))") }
            return stateTitle(task.state)
        }
        if task.state == .queued { return stateTitle(.queued) }
        return runtime(of: task, now: now).map(duration) ?? stateTitle(task.state)
    }

    /// Who is told when the task ends.
    public static func wakeText(_ wake: LocalWake, sessions: [LocalSessionID: LocalSessionInfo]) -> String {
        switch wake {
        case .origin: return String(localized: "Wakes its session")
        case .session(let id): return String(localized: "Wakes \(sessionTitle(id, sessions[id]))")
        case .none: return String(localized: "Wakes no one")
        case .unknown: return ""
        }
    }

    public static func stateTitle(_ state: LocalTaskState) -> String {
        switch state {
        case .queued: return String(localized: "Queued")
        case .running: return String(localized: "Running")
        case .waiting: return String(localized: "Waiting")
        case .succeeded: return String(localized: "Succeeded")
        case .failed: return String(localized: "Failed")
        case .stopped: return String(localized: "Stopped")
        case .lost: return String(localized: "Lost")
        case .unknown: return String(localized: "Unknown")
        }
    }

    public static func kindTitle(_ kind: LocalTaskKind) -> String {
        switch kind {
        case .shell: return String(localized: "Shell")
        case .devServer: return String(localized: "Dev Server")
        case .subagent: return String(localized: "Subagent")
        case .session: return String(localized: "Session")
        case .monitor: return String(localized: "Monitor")
        case .schedule: return String(localized: "Schedule")
        case .build: return String(localized: "Build")
        case .simulator: return String(localized: "Simulator")
        case .mcp: return String(localized: "MCP Server")
        case .cloud: return String(localized: "Cloud")
        case .unknown: return String(localized: "Other")
        }
    }

    public static func kindSymbol(_ kind: LocalTaskKind) -> String {
        switch kind {
        case .shell: return "terminal"
        case .devServer: return "globe"
        case .subagent: return "person.2"
        case .session: return "bubble.left.and.bubble.right"
        case .monitor: return "eye"
        case .schedule: return "clock"
        case .build: return "hammer"
        case .simulator: return "iphone"
        case .mcp: return "puzzlepiece.extension"
        case .cloud: return "cloud"
        case .unknown: return "circle.dashed"
        }
    }
}

// MARK: - Detail

/// One entry of a task's timeline.
public struct TaskTimelineEntry: Identifiable, Equatable, Sendable {
    public enum Kind: Equatable, Sendable { case created, started, note, ended, woke }

    public var id: String
    public var kind: Kind
    public var at: LocalMillis
    public var text: String
}

public enum TaskTimeline {
    /// Created, started, the notes its session received, ended, and whom it woke.
    public static func entries(for task: LocalTaskInfo, sessions: [LocalSessionID: LocalSessionInfo], notes: [LocalTranscriptItem]) -> [TaskTimelineEntry] {
        let origin = TaskBoardModel.sessionTitle(task.origin.sessionId, sessions[task.origin.sessionId])
        let agent = TaskBoardModel.agentLabel(task.origin.agentPath)
        var entries = [TaskTimelineEntry(id: "created", kind: .created, at: task.createdAt,
                                         text: String(localized: "Started by \(origin) · \(agent)"))]
        if let started = task.startedAt {
            entries.append(TaskTimelineEntry(id: "started", kind: .started, at: started,
                                             text: task.pid.map { String(localized: "Running as process \(String($0))") } ?? TaskBoardModel.stateTitle(.running)))
        }
        for note in notes {
            if case .taskNote(_, let text) = note.kind {
                entries.append(TaskTimelineEntry(id: "note-\(note.seq)", kind: .note, at: note.at, text: text))
            }
        }
        if task.state.isTerminal {
            let ended = task.endedAt ?? task.startedAt ?? task.createdAt
            var text = TaskBoardModel.stateTitle(task.state)
            if let code = task.exitCode { text += " · " + String(localized: "exit \(String(code))") }
            entries.append(TaskTimelineEntry(id: "ended", kind: .ended, at: ended, text: text))
            switch task.wake {
            case .origin:
                entries.append(TaskTimelineEntry(id: "woke", kind: .woke, at: ended, text: String(localized: "Woke \(origin)")))
            case .session(let id):
                entries.append(TaskTimelineEntry(id: "woke", kind: .woke, at: ended,
                                                 text: String(localized: "Woke \(TaskBoardModel.sessionTitle(id, sessions[id]))")))
            case .none, .unknown:
                break
            }
        }
        return entries.enumerated().sorted { a, b in
            a.element.at != b.element.at ? a.element.at < b.element.at : a.offset < b.offset
        }.map(\.element)
    }
}

/// The output tail of one task, read in pieces with `tasks.tail`.
public struct TaskOutputBuffer: Equatable, Sendable {
    /// Characters kept; older output is dropped from the front.
    public static let limit = 256 * 1024

    public private(set) var text = ""
    /// Offset to read from next; nil until the first read.
    public private(set) var nextOffset: UInt64?

    public init() {}

    /// Appends a read. A `next_offset` that went backwards means the log was rewritten
    /// (truncated from the front), so the buffer starts over.
    public mutating func append(_ result: LocalTasksTailResult) {
        if let nextOffset, result.nextOffset < nextOffset { text = "" }
        text += result.text
        if text.count > Self.limit {
            text = String(text.suffix(Self.limit))
            if let newline = text.firstIndex(of: "\n") { text = String(text[text.index(after: newline)...]) }
        }
        nextOffset = result.nextOffset
    }

    /// Lines containing `query` (all lines when it is empty).
    public func lines(matching query: String) -> [String] {
        let all = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        let trimmed = query.trimmingCharacters(in: .whitespaces)
        let lines = all.last == "" ? Array(all.dropLast()) : all
        guard !trimmed.isEmpty else { return lines }
        return lines.filter { $0.localizedCaseInsensitiveContains(trimmed) }
    }
}
#endif
