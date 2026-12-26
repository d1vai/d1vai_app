import Foundation

/// What a quiet step of a turn did. Thinking and tool calls that change nothing (reads, searches,
/// shell commands, browser reads, step-list updates) collapse into one summary row per run of
/// such steps, like the Claude app's "Read 3 files, ran a command ›".
public enum LocalStepKind: Int, CaseIterable, Comparable, Sendable {
    // Raw values order the parts of a summary.
    /// A message another session sent (`session_send`): what the steps after it answer.
    case message
    case read
    case search
    case command
    /// A background task ended (its note to the session): kept with the commands around it.
    case task
    case browse
    /// Operating another app on the Mac (`computer_*`).
    case computer
    case todo
    case other
    case thought

    public static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }

    /// Tool names by kind. A tool not listed here (file edits and writes, patches, subagents,
    /// background tasks, questions, messages to other sessions, unknown tools) gets its own row.
    static let toolKinds: [String: LocalStepKind] = {
        var kinds: [String: LocalStepKind] = [:]
        for name in ["read", "read_file", "view", "view_file", "cat", "ls", "list", "list_dir", "list_directory", "list_files"] {
            kinds[name] = .read
        }
        for name in ["glob", "grep", "search", "find", "find_files", "codebase_search", "web_search"] {
            kinds[name] = .search
        }
        for name in ["shell", "run", "bash", "exec", "run_command", "task_output"] {
            kinds[name] = .command
        }
        for name in ["web_fetch", "fetch", "browser_open"] {
            kinds[name] = .browse
        }
        for name in ["todo", "todo_write", "update_plan", "update_todos"] {
            kinds[name] = .todo
        }
        kinds[LocalSessionBusCall.listTool] = .other
        return kinds
    }()

    /// The kind of a tool call, nil when it is shown on its own row.
    static func of(toolName: String) -> LocalStepKind? {
        if let kind = toolKinds[toolName] { return kind }
        if toolName.hasPrefix("chrome_") { return .browse }
        if toolName.hasPrefix("computer_") { return .computer }
        return nil
    }
}

extension LocalToolCallEntry {
    /// The kind of step this call is in a collapsed group; nil when it needs its own row (it
    /// changes files, starts work elsewhere, or its name is unknown).
    public var stepKind: LocalStepKind? {
        guard let name, let kind = LocalStepKind.of(toolName: name) else { return nil }
        // A result with a diff changed a file: it gets its diff card.
        if let diff, !diff.isEmpty { return nil }
        return kind
    }

    /// It changes files: consecutive ones share one card.
    public var isEdit: Bool {
        if let diff, !diff.isEmpty { return true }
        return name.map(Self.editTools.contains) ?? false
    }

    private static let editTools: Set<String> = ["edit", "write", "apply_patch", "multi_edit", "edit_file", "write_file", "create_file"]

    /// Claude Code says every 30 seconds that a long call still runs, under an id of its own.
    static func isHeartbeat(_ callId: String) -> Bool { callId.contains("-heartbeat-") }

    /// The result reported a failure (an error, a denial, or the daemon stopping first).
    public var hasFailed: Bool {
        guard let status = result?.status else { return false }
        return status != .ok && status != .unknown
    }
}

extension LocalTranscriptItem {
    /// The kind of step this row is in a collapsed group; nil for rows shown on their own.
    public var stepKind: LocalStepKind? {
        switch kind {
        case .reasoning: return .thought
        case .tool(let call): return call.stepKind
        case .message(.session, let text): return LocalBackgroundResult.parse(text) == nil ? .message : nil
        case .taskNote: return .task
        default: return nil
        }
    }

    /// Tool work: a quiet step, an edit or another call.
    var isToolRow: Bool {
        if case .tool = kind { return true }
        return stepKind != nil
    }

    /// The session that sent this row's message and its title then, for a `message` step.
    public var messageSender: (id: LocalSessionID, title: String?)? {
        if case .message(.session(let id, let title), _) = kind { return (id, title) }
        return nil
    }

    /// The turn of a reasoning or tool row.
    var stepTurnId: LocalTurnID? {
        switch kind {
        case .reasoning(let turnId, _): return turnId
        case .tool(let call): return call.turnId
        default: return nil
        }
    }
}

extension Collection where Element == LocalTranscriptItem {
    /// The turn of the last row that has one: a background task's note has none.
    var lastStepTurnId: LocalTurnID? {
        reversed().lazy.compactMap(\.stepTurnId).first
    }
}

/// A run of transcript rows shown as one: a single row, consecutive quiet steps of one agent's
/// turn collapsed into a summary, or its consecutive file edits in one card.
public struct LocalTranscriptSegment: Identifiable, Equatable, Sendable {
    public enum Kind: Sendable {
        case row, steps, edits

        static func of(_ item: LocalTranscriptItem) -> Kind {
            if item.stepKind != nil { return .steps }
            if case .tool(let call) = item.kind, call.isEdit { return .edits }
            return .row
        }
    }

    /// Rows of `LocalTranscript.items`.
    public var range: Range<Int>
    public var kind: Kind
    public var isStepGroup: Bool { kind == .steps }
    /// The seq of the first row: stable while a group grows.
    public let id: UInt64

    /// Adds row `index` of `items` (the row after the last segment) to `segments`: it joins the
    /// trailing group when both are quiet steps of the same agent and turn.
    static func append(row index: Int, of items: [LocalTranscriptItem], to segments: inout [LocalTranscriptSegment]) {
        let item = items[index]
        let kind = Kind.of(item)
        // The trailing group's last row is a step; only its agent and turn need comparing.
        // A message from another session opens the turn that answers it: the main agent's steps
        // right after it join its group, "Received a message, ran 2 commands".
        // A background task's note belongs to no turn: it joins the steps before and after it.
        let previousKind = index > 0 ? items[index - 1].stepKind : nil
        let opensTurn = previousKind == .message || previousKind == .task
        let joins: Bool
        if opensTurn {
            joins = !item.isFromSubagent
        } else if item.stepKind == .task {
            joins = index > 0 && previousKind != nil && !items[index - 1].isFromSubagent && !item.isFromSubagent
        } else {
            joins = index > 0 && items[index - 1].agentPath == item.agentPath && items[index - 1].stepTurnId == item.stepTurnId
        }
        if kind != .row, let last = segments.last, last.kind == kind, last.range.upperBound == index, joins {
            segments[segments.count - 1].range = last.range.lowerBound..<(index + 1)
        } else {
            segments.append(LocalTranscriptSegment(range: index..<(index + 1), kind: kind, id: item.seq))
        }
    }

    /// Segments of a whole transcript.
    static func build(_ items: [LocalTranscriptItem]) -> [LocalTranscriptSegment] {
        var segments: [LocalTranscriptSegment] = []
        for index in items.indices { append(row: index, of: items, to: &segments) }
        return segments
    }
}

/// One collapsed run of quiet steps: counts per kind, failures, and the texts of its summary row,
/// its live label and its step rows.
public struct LocalStepGroup: Equatable, Sendable {
    public struct Step: Identifiable, Equatable, Sendable {
        public var item: LocalTranscriptItem
        public var kind: LocalStepKind
        /// Whole seconds a thought took (from the row before it), nil when under a second or unknown.
        public var thoughtSeconds: Int?
        public var id: UInt64 { item.seq }

        public var call: LocalToolCallEntry? {
            if case .tool(let call) = item.kind { return call }
            return nil
        }

        public var isRunning: Bool { call?.isRunning ?? false }
        public var hasFailed: Bool {
            if kind == .task, case .taskNote(_, let text) = item.kind { return LocalTaskNote.failed(text) }
            return call?.hasFailed ?? false
        }

        /// The task a `task` step reports on.
        public var taskId: LocalTaskID? {
            if case .taskNote(let id, _) = item.kind { return id }
            return nil
        }
    }

    public var steps: [Step]
    /// When the group's first step began: the row before a leading thought (a thought arrives
    /// when it ends), else the first step's call. Nil for an empty group.
    public var startedAt: LocalMillis?
    /// When the group's last step ended: the latest result, or the latest row when none is newer.
    public var endedAt: LocalMillis?

    /// `previousAt` is the time of the row before the group, for how long a leading thought took.
    public init(items: some Collection<LocalTranscriptItem>, previousAt: LocalMillis?) {
        var steps: [Step] = []
        steps.reserveCapacity(items.count)
        var before = previousAt
        for item in items {
            guard let kind = item.stepKind else { continue }
            var seconds: Int?
            if kind == .thought, let before, item.at > before {
                let whole = Int((item.at - before) / 1000)
                seconds = whole >= 1 ? whole : nil
            }
            steps.append(Step(item: item, kind: kind, thoughtSeconds: seconds))
            before = item.at
            if startedAt == nil {
                startedAt = kind == .thought ? min(previousAt ?? item.at, item.at) : item.at
            }
            let end = steps[steps.count - 1].call?.finishedAt ?? item.at
            endedAt = max(endedAt ?? end, end)
        }
        self.steps = steps
    }

    /// How long the group took, start of its first step to end of its last; nil when unknown.
    public var duration: LocalMillis? {
        guard let startedAt, let endedAt, endedAt >= startedAt else { return nil }
        return endedAt - startedAt
    }

    public var counts: [LocalStepKind: Int] {
        steps.reduce(into: [:]) { $0[$1.kind, default: 0] += 1 }
    }

    public var failedCount: Int { steps.filter(\.hasFailed).count }
    public var failedSteps: [Step] { steps.filter(\.hasFailed) }
    public var isRunning: Bool { steps.contains(where: \.isRunning) }

    /// Only the daemon's successful image reads carry media_type. Its output
    /// contains the resolved absolute path, even for relative tool arguments.
    public var imageRead: (id: UInt64, url: URL)? {
        let prefix = "Image read successfully: "
        for step in steps.reversed() where step.kind == .read {
            guard let result = step.call?.result, result.status == .ok,
                  result.detail?["media_type"]?.stringValue?.hasPrefix("image/") == true,
                  result.output.hasPrefix(prefix + "/") else { continue }
            // The agent appends an attachment note on a separate line.
            let path = result.output.dropFirst(prefix.count).prefix { !$0.isNewline }
            return (step.id, URL(fileURLWithPath: String(path)))
        }
        return nil
    }

    // MARK: Text

    /// Past-tense summary from the counts per kind: "Read 3 files, ran 2 searches, and thought".
    public var summary: String {
        let counts = counts
        let parts = counts.keys.sorted().map { kind in
            Self.part(kind, count: counts[kind] ?? 0, single: steps.first { $0.kind == kind })
        }
        let joined = ListFormatter.localizedString(byJoining: parts)
        return joined.prefix(1).localizedUppercase + joined.dropFirst()
    }

    /// "1 failed", when a step failed.
    public var failureSummary: String? {
        let failed = failedCount
        return failed > 0 ? String(localized: "\(failed) failed") : nil
    }

    /// The summary with the failures, as read by VoiceOver.
    public var fullSummary: String {
        guard let failureSummary else { return summary }
        return summary + " (" + failureSummary + ")"
    }

    /// The step in progress, "Reading README.md…": the last running tool call, nil when none is.
    public var liveLabel: String? {
        steps.last(where: \.isRunning).map { $0.title(running: true) }
    }

    /// Longest command named in a summary; a longer one reads "ran a command".
    static let namedCommandLength = 40

    /// `single` is the step of that kind, used when there is exactly one: a lone read names its
    /// file ("read README.md") and a lone short command names itself ("ran npm test").
    private static func part(_ kind: LocalStepKind, count: Int, single: Step?) -> String {
        switch kind {
        case .message: return count == 1 ? String(localized: "received a message") : String(localized: "received \(count) messages")
        case .read:
            if count == 1, let name = single?.readTarget { return String(localized: "read \(name)") }
            return count == 1 ? String(localized: "read a file") : String(localized: "read \(count) files")
        case .search: return count == 1 ? String(localized: "ran a search") : String(localized: "ran \(count) searches")
        case .command:
            if count == 1, let command = single?.shortCommand { return String(localized: "ran \(command)") }
            return count == 1 ? String(localized: "ran a command") : String(localized: "ran \(count) commands")
        case .task: return count == 1 ? String(localized: "a background task ended") : String(localized: "\(count) background tasks ended")
        case .browse: return count == 1 ? String(localized: "used the browser") : String(localized: "used the browser \(count) times")
        case .computer: return count == 1 ? String(localized: "used an app") : String(localized: "took \(count) steps in apps")
        case .todo: return String(localized: "updated the steps")
        case .other: return count == 1 ? String(localized: "used a tool") : String(localized: "used \(count) tools")
        case .thought: return String(localized: "thought")
        }
    }
}

extension LocalStepGroup.Step {
    /// The file a read step names, nil when it reads a folder like "." or names nothing.
    var readTarget: String? {
        guard kind == .read, let call else { return nil }
        let name = Self.fileName(call.path ?? call.subject ?? "")
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty || trimmed == "." || trimmed == "/" || trimmed == ".." ? nil : trimmed
    }

    /// A one-line command short enough to name in a summary.
    var shortCommand: String? {
        guard kind == .command, let command = call?.arguments["command"]?.stringValue else { return nil }
        let trimmed = command.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.contains("\n"), trimmed.count <= LocalStepGroup.namedCommandLength else { return nil }
        return trimmed
    }

    /// The step's row title: "Read README.md", or while it runs "Reading README.md…".
    public func title(running: Bool = false) -> String {
        guard let call else {
            if kind == .message { return String(localized: "Received a message") }
            if kind == .task, case .taskNote(_, let text) = item.kind {
                let note = LocalTaskNote.parse(text)
                return note.title ?? note.status
            }
            if let seconds = thoughtSeconds { return String(localized: "Thought for \(seconds)s") }
            return String(localized: "Thought")
        }
        switch kind {
        case .read:
            let target = Self.fileName(call.path ?? call.subject ?? "")
            return running ? String(localized: "Reading \(target)…") : String(localized: "Read \(target)")
        case .search:
            let pattern = call.arguments["pattern"]?.stringValue ?? call.arguments["query"]?.stringValue ?? call.subject ?? ""
            return running ? String(localized: "Searching for \(pattern)…") : String(localized: "Searched for \(pattern)")
        case .command:
            // A running label already ends in "…".
            let command = Self.firstLine(call.arguments["command"]?.stringValue ?? call.subject ?? call.name ?? "", more: running ? "" : " …")
            return running ? String(localized: "Running \(command)…") : String(localized: "Ran \(command)")
        case .browse:
            return running ? String(localized: "Using the browser…") : String(localized: "Used the browser")
        case .computer:
            return Self.computerTitle(call, running: running)
        case .todo:
            return running ? String(localized: "Updating the steps…") : String(localized: "Updated the steps")
        case .other, .thought, .message, .task:
            let name = call.name ?? ""
            return running ? String(localized: "Running \(name)…") : String(localized: "Used \(name)")
        }
    }

    /// "Clicking “Save” in Notes…", "Read the window of Notes".
    static func computerTitle(_ call: LocalToolCallEntry, running: Bool) -> String {
        let app = call.arguments["app"]?.stringValue ?? ""
        #if os(macOS)
        let (act, snapshot, screenshot, requestAccess) =
            (ComputerUseRules.act, ComputerUseRules.snapshot, ComputerUseRules.screenshot, ComputerUseRules.requestAccess)
        #else
        // MacControl is macOS only; a phone only shows what a computer did.
        let (act, snapshot, screenshot, requestAccess) = ("computer_act", "computer_snapshot", "computer_screenshot", "computer_request_access")
        #endif
        switch call.name {
        case act:
            #if os(macOS)
            let first = call.arguments["actions"]?.arrayValue?.first ?? call.arguments
            #endif
            let count = call.arguments["actions"]?.arrayValue?.count ?? 1
            #if os(macOS)
            let label = (try? ComputerAction(first))?.label(target: nil) ?? String(localized: "Acting")
            #else
            let label = String(localized: "Acting")
            #endif
            let more = count > 1 ? String(localized: " (+\(count - 1) more)") : ""
            return running ? String(localized: "\(label) in \(app)…\(more)") : String(localized: "\(label) in \(app)\(more)")
        case snapshot:
            return running ? String(localized: "Reading the window of \(app)…") : String(localized: "Read the window of \(app)")
        case screenshot:
            return running ? String(localized: "Looking at \(app)…") : String(localized: "Looked at \(app)")
        case requestAccess:
            let apps = call.arguments["apps"]?.arrayValue?.compactMap(\.stringValue).joined(separator: ", ") ?? app
            return running ? String(localized: "Asking to use \(apps)…") : String(localized: "Asked to use \(apps)")
        default:
            return running ? String(localized: "Listing apps…") : String(localized: "Listed apps")
        }
    }

    /// The last path component, or the path itself when it has none (".", "/").
    static func fileName(_ path: String) -> String {
        let name = (path as NSString).lastPathComponent
        return name.isEmpty || name == "." || name == "/" ? path : name
    }

    /// The first line of a command, followed by `more` when more lines follow.
    static func firstLine(_ text: String, more: String = " …") -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let newline = trimmed.firstIndex(of: "\n") else { return trimmed }
        return String(trimmed[..<newline]) + more
    }
}

/// What a background task's note to the session says: the title, how it ended, the output.
public struct LocalTaskNote: Equatable, Sendable {
    /// The task's title, when the note quotes one.
    public let title: String?
    public var taskId: LocalTaskID?
    /// How it ended: "succeeded with exit code 0 after 0.1s".
    public let status: String
    /// The rest of the note: the last output, or "(no output)".
    public let detail: String

    public static func parse(_ text: String) -> LocalTaskNote {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let lines = trimmed.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false)
        let head = lines.first.map(String.init) ?? ""
        let detail = lines.count > 1 ? String(lines[1]).trimmingCharacters(in: .whitespacesAndNewlines) : ""
        if head.hasPrefix("Background task \""),
           let close = head.range(of: "\" (task_", range: head.index(head.startIndex, offsetBy: 17)..<head.endIndex)
            ?? head.range(of: "\" (", range: head.index(head.startIndex, offsetBy: 17)..<head.endIndex),
           let paren = head.range(of: ") ", range: close.upperBound..<head.endIndex) {
            var rest = String(head[paren.upperBound...])
            if rest.hasSuffix(".") { rest.removeLast() }
            let id = head[close.upperBound..<paren.lowerBound]
            return LocalTaskNote(title: String(head[head.index(head.startIndex, offsetBy: 17)..<close.lowerBound]),
                                 taskId: head[close].hasSuffix("task_") ? "task_" + id : String(id), status: rest, detail: detail)
        }
        return LocalTaskNote(title: nil, taskId: nil, status: head, detail: detail)
    }

    /// The task did not end well: it failed, timed out, was lost or stopped with a non-zero exit code.
    public static func failed(_ text: String) -> Bool {
        let status = parse(text).status.lowercased()
        if status.contains("fail") || status.contains("timed out") || status.contains("lost") || status.contains("killed") { return true }
        if let range = status.range(of: "exit code ") {
            let code = status[range.upperBound...].prefix { $0.isNumber || $0 == "-" }
            return !code.isEmpty && code != "0"
        }
        return false
    }
}

/// Compact elapsed times: "42s", "3m 05s", "1h 02m".
public enum LocalDurationFormat {
    /// `milliseconds` as a compact duration, rounded down to the second (or minute past an hour).
    public static func compact(_ milliseconds: LocalMillis) -> String {
        let seconds = max(0, milliseconds / 1000)
        if seconds < 60 {
            return String(localized: "\(seconds)s", comment: "A duration under a minute, e.g. 42s")
        }
        if seconds < 3600 {
            let padded = String(format: "%02lld", seconds % 60)
            return String(localized: "\(seconds / 60)m \(padded)s", comment: "A duration under an hour, e.g. 3m 05s")
        }
        let padded = String(format: "%02lld", (seconds % 3600) / 60)
        return String(localized: "\(seconds / 3600)h \(padded)m", comment: "A duration of an hour or more, e.g. 1h 02m")
    }

    /// The compact duration when it is a second or more, else nil (not worth showing).
    public static func shown(_ milliseconds: LocalMillis?) -> String? {
        guard let milliseconds, milliseconds >= 1000 else { return nil }
        return compact(milliseconds)
    }

    /// Milliseconds since 1970 of `date`, the clock events use.
    public static func millis(_ date: Date) -> LocalMillis {
        LocalMillis((date.timeIntervalSince1970 * 1000).rounded(.down))
    }
}
