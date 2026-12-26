import Foundation

/// One finished or running tool call, paired with its result when it arrives.
public struct LocalToolCallEntry: Equatable, Sendable {
    public struct Outcome: Equatable, Sendable {
        public var status: LocalToolStatus
        public var output: String
        public var detail: JSONValue?
        /// Added and removed lines of `detail.diff`, counted once: rows show them on every draw.
        public let lines: LocalLineChanges

        public init(status: LocalToolStatus, output: String, detail: JSONValue?) {
            self.status = status
            self.output = output
            self.detail = detail
            lines = LocalLineChanges(diff: detail?["diff"]?.stringValue ?? "")
        }
    }

    public var callId: String
    public var turnId: LocalTurnID
    /// nil when the result arrived without its call (an older log, or a call before compaction).
    public var name: String?
    public var arguments: JSONValue
    public var result: Outcome?
    /// When the result arrived (the result event's time); nil while the call runs.
    public var finishedAt: LocalMillis?

    /// True until the result arrives.
    public var isRunning: Bool { result == nil }

    /// Unified diff a file-editing tool attached to its result (`detail.diff`).
    public var diff: String? { result?.detail?["diff"]?.stringValue }

    /// The file the tool worked on: `detail.path`, else the `path` / `file_path` argument.
    public var path: String? {
        result?.detail?["path"]?.stringValue ?? arguments["path"]?.stringValue ?? arguments["file_path"]?.stringValue
    }

    /// One line describing the call: the command, the path, or the first string argument.
    public var subject: String? {
        if let command = arguments["command"]?.stringValue { return command }
        if let path { return path }
        if case .object(let fields) = arguments {
            return fields.sorted { $0.key < $1.key }.lazy.compactMap { $0.value.stringValue }.first
        }
        return nil
    }

    /// Task the call started (`detail.task_id`), for tools that run in the background.
    public var taskId: LocalTaskID? { result?.detail?["task_id"]?.stringValue }
}

/// A call of the session bus tools (`sessions_list`, `session_send`), read for a readable row
/// title. The daemon puts the target's title and the delivery into `detail`.
public enum LocalSessionBusCall: Equatable, Sendable {
    public enum Delivery: String, Equatable, Sendable {
        /// The call has no result yet.
        case pending
        /// The target was idle and started a turn on the message.
        case delivered
        /// The target was busy and reads the message when its turn ends.
        case queued
        /// No message: only a `notify_when_idle` subscription.
        case subscribed
        /// Refused (unknown or own session, a limit).
        case failed
    }

    /// `count` is the number of sessions listed, nil until the result arrives.
    case list(count: Int?)
    /// `title` is the target's title from the result, nil until it arrives.
    case send(to: LocalSessionID, title: String?, delivery: Delivery, message: String?)

    public static let listTool = "sessions_list"
    public static let sendTool = "session_send"

    public init?(_ call: LocalToolCallEntry) {
        switch call.name {
        case Self.listTool:
            let count = call.result.flatMap { result -> Int? in
                if case .array(let sessions)? = result.detail?["sessions"] { return sessions.count }
                return result.status == .ok ? 0 : nil
            }
            self = .list(count: count)
        case Self.sendTool:
            let detail = call.result?.detail
            let to = detail?["to"]?.stringValue ?? call.arguments["to"]?.stringValue ?? ""
            let message = call.arguments["message"]?.stringValue.flatMap { $0.isEmpty ? nil : $0 }
            let delivery: Delivery
            switch call.result {
            case nil: delivery = .pending
            case let result? where result.status != .ok: delivery = .failed
            case let result?: delivery = result.detail?["delivery"]?.stringValue.flatMap(Delivery.init(rawValue:)) ?? .delivered
            }
            self = .send(to: to, title: detail?["to_title"]?.stringValue, delivery: delivery, message: message)
        default:
            return nil
        }
    }
}

extension LocalToolCallEntry {
    /// Set for `sessions_list` and `session_send` calls.
    public var sessionBus: LocalSessionBusCall? { LocalSessionBusCall(self) }
}

/// An approval card, pending until `decision` is set.
public struct LocalApprovalEntry: Equatable, Sendable {
    public var turnId: LocalTurnID
    public var approval: LocalApproval
    public var decision: LocalDecision?
    public var decidedBy: LocalMessageSource?

    public var isPending: Bool { decision == nil }
}

/// One row of a session's transcript.
public struct LocalTranscriptItem: Identifiable, Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        case message(source: LocalMessageSource, text: String)
        case assistant(turnId: LocalTurnID, text: String)
        case reasoning(turnId: LocalTurnID, text: String)
        case tool(LocalToolCallEntry)
        case approval(LocalApprovalEntry)
        /// End of a turn, with the recap box when the agent wrote one.
        case turnFinished(turnId: LocalTurnID, outcome: LocalTurnOutcome, wrapUp: LocalWrapUp?, usage: LocalUsage)
        /// The step list of one turn, placed where the turn first wrote it and updated in place
        /// by the turn's later step-list events.
        case plan(LocalTodoList)
        /// History up to `throughSeq` is summarized for the model.
        case compacted(throughSeq: UInt64, summary: String)
        /// The user took files back to an earlier point.
        case filesRestored(LocalFilesRestored)
        case taskNote(taskId: LocalTaskID, text: String)
        case error(message: String)
    }

    /// Stable across updates: the seq of the event that created the row.
    public var id: UInt64 { seq }
    public let seq: UInt64
    public let at: LocalMillis
    public let agentPath: [String]
    public var kind: Kind
    /// Attachments and mentions of a message row; nil for every other row and for plain messages.
    public var extras: LocalMessageExtras?
    /// When the turn started, for a `turnFinished` row; nil for every other row and when unknown.
    public var turnStartedAt: LocalMillis?

    /// How long the turn of a `turnFinished` row took, nil when its start is unknown.
    public var turnDuration: LocalMillis? {
        guard case .turnFinished = kind, let turnStartedAt, at >= turnStartedAt else { return nil }
        return at - turnStartedAt
    }

    /// True when a subagent, not the session's main agent, produced the row.
    public var isFromSubagent: Bool { agentPath.count > 1 }
}

/// Text of a step that is still streaming, merged from `stream.delta` notifications.
public struct LocalLiveStream: Equatable, Sendable, Identifiable {
    public struct Key: Hashable, Sendable {
        public var turnId: LocalTurnID
        public var agentPath: [String]
        public var channel: LocalStreamChannel
    }

    public var key: Key
    public private(set) var text: String
    public var id: Key { key }
    /// UTF-8 length of the leading part of `text` that is settled: it ends where Markdown blocks
    /// cannot run on into what follows, so it renders the same on its own and only the rest has to
    /// be parsed again as deltas arrive. Zero until such a point is far enough back.
    public private(set) var settledLength = 0
    private var splitter = LiveMarkdownSplitter()

    public init(key: Key, text: String) {
        self.key = key
        self.text = ""
        append(text)
    }

    mutating func append(_ delta: String) {
        text += delta
        if let settled = splitter.advance(text, settled: settledLength) { settledLength = settled }
    }

    /// `text` up to `settledLength`, and the rest.
    public var settledText: Substring { text[..<splitIndex] }
    public var unsettledText: Substring { text[splitIndex...] }

    private var splitIndex: String.Index { text.utf8.index(text.utf8.startIndex, offsetBy: settledLength) }
}

/// Finds where streaming Markdown can be cut so `MarkdownDocument.parse(prefix) + parse(rest)`
/// equals `parse(prefix + rest)`: at the start of a line that follows a blank line, outside a code
/// fence, not indented and not a list item, with something other than blank lines before it.
/// After a blank line, a paragraph, quote or table has ended, and a list only goes on with an
/// indented line or another item. Scans each complete line once, as text is appended.
struct LiveMarkdownSplitter: Equatable, Sendable {
    /// Unsettled text shorter than this is re-parsed as a whole rather than moving the cut, so
    /// the settled part (parsed again whenever it moves) changes rarely.
    static let minimumTail = 2_048

    /// UTF-8 offset of the next line to classify.
    private var scanned = 0
    /// UTF-8 length already searched for a newline.
    private var searched = 0
    private var fence: (character: Character, count: Int)?
    private var blankBefore = false
    private var sawContent = false
    /// The latest safe cut found.
    private var candidate = 0
    /// Carriage returns and tabs are rewritten by the parser; such text is never cut.
    private var disabled = false

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.scanned == rhs.scanned && lhs.candidate == rhs.candidate && lhs.blankBefore == rhs.blankBefore
            && lhs.sawContent == rhs.sawContent && lhs.disabled == rhs.disabled
            && lhs.fence?.character == rhs.fence?.character && lhs.fence?.count == rhs.fence?.count
    }

    /// Classifies the lines `text` completed since the last call. Returns a new settled length
    /// when the cut should move forward.
    mutating func advance(_ text: String, settled: Int) -> Int? {
        guard !disabled else { return nil }
        // Integer offsets into the contiguous bytes: only the bytes after `scanned` are read.
        var text = text
        let lines: [(line: String, offset: Int)] = text.withUTF8 { bytes in
            var found: [(String, Int)] = []
            var start = scanned
            // Bytes of an unfinished line were already searched for a newline.
            var index = max(scanned, searched)
            defer { searched = bytes.count }
            while index < bytes.count {
                if bytes[index] == 0x0A {
                    found.append((String(decoding: UnsafeBufferPointer(rebasing: bytes[start..<index]), as: UTF8.self), start))
                    start = index + 1
                }
                index += 1
            }
            return found
        }
        for (line, offset) in lines {
            scanned = offset + line.utf8.count + 1
            if line.contains("\r") || line.contains("\t") {
                disabled = true
                return nil
            }
            classify(line, at: offset)
        }
        let total = text.utf8.count
        guard candidate > settled, total - settled > Self.minimumTail else { return nil }
        return candidate
    }

    private mutating func classify(_ line: String, at offset: Int) {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        if let open = fence {
            if trimmed.count >= open.count, trimmed.allSatisfy({ $0 == open.character }) { fence = nil }
            blankBefore = false
            return
        }
        if trimmed.isEmpty {
            blankBefore = true
            return
        }
        if blankBefore, sawContent, line.first != " ", !Self.isListItem(line) {
            candidate = offset
        }
        blankBefore = false
        sawContent = true
        fence = Self.fenceOpening(trimmed)
        // An indented fence may belong to a list item, which the parser can end before the
        // fence closes; this scanner does not follow that, so it stops cutting.
        if fence != nil, line.first == " " { disabled = true }
    }

    /// The parser's `fenceMarker`: three or more backticks or tildes; a backtick fence's info
    /// string may not contain a backtick.
    private static func fenceOpening(_ trimmed: String) -> (character: Character, count: Int)? {
        for character in ["`", "~"] as [Character] {
            let run = trimmed.prefix { $0 == character }.count
            guard run >= 3 else { continue }
            if character == "`", trimmed.dropFirst(run).contains("`") { return nil }
            return (character, run)
        }
        return nil
    }

    /// `-`, `*` or `+` and a space, or digits, `.` or `)` and a space, at the start of the line.
    private static func isListItem(_ line: String) -> Bool {
        guard let first = line.first else { return false }
        if "-*+".contains(first) { return line.dropFirst().first == " " }
        let digits = line.prefix { $0.isASCII && $0.isNumber }
        guard !digits.isEmpty else { return false }
        let rest = line.dropFirst(digits.count)
        return (rest.first == "." || rest.first == ")") && rest.dropFirst().first == " "
    }
}

/// When one step of a step list started and finished, from the times of the step-list events.
public struct LocalTodoStepTiming: Equatable, Sendable {
    /// When the step was first seen in progress; for a step that went straight to completed,
    /// the previous step's completion or the list's first event.
    public var startedAt: LocalMillis?
    /// When the step was first seen completed.
    public var finishedAt: LocalMillis?

    public init(startedAt: LocalMillis? = nil, finishedAt: LocalMillis? = nil) {
        self.startedAt = startedAt
        self.finishedAt = finishedAt
    }
}

/// The step list of a turn, with how long each step took.
public struct LocalTodoList: Equatable, Sendable {
    public var turnId: LocalTurnID
    public var agentPath: [String]
    public var items: [LocalTodoItem]
    /// One per item.
    public var timings: [LocalTodoStepTiming]
    /// Time of the turn's first step-list event.
    public var firstAt: LocalMillis
    /// When the turn ended; a step still in progress stops counting here.
    public var endedAt: LocalMillis?

    public init(turnId: LocalTurnID, agentPath: [String], items: [LocalTodoItem], timings: [LocalTodoStepTiming]? = nil,
                firstAt: LocalMillis = 0, endedAt: LocalMillis? = nil) {
        self.turnId = turnId
        self.agentPath = agentPath
        self.items = items
        self.timings = timings ?? Array(repeating: LocalTodoStepTiming(), count: items.count)
        self.firstAt = firstAt
        self.endedAt = endedAt
    }

    public var completedCount: Int { items.filter { $0.status == .completed }.count }

    /// How long step `index` took: start to completion for a finished step, start to `now` (or
    /// to the turn's end) for the step in progress, nil for a pending step or an unknown start.
    public func duration(of index: Int, now: LocalMillis) -> LocalMillis? {
        guard items.indices.contains(index), timings.indices.contains(index),
              let start = timings[index].startedAt else { return nil }
        switch items[index].status {
        case .completed:
            guard let end = timings[index].finishedAt else { return nil }
            return max(0, end - start)
        case .inProgress:
            return max(0, (endedAt ?? now) - start)
        case .pending, .unknown:
            return nil
        }
    }

    /// True while a step is in progress and the turn has not ended: its time is still counting.
    public var isTicking: Bool {
        endedAt == nil && items.contains { $0.status == .inProgress }
    }

    /// The list after a step-list event at `at`. Only the previous list and the event are read,
    /// so replaying the same events always gives the same times.
    ///
    /// Steps are matched to the previous list by their text. A step keeps the time it was first
    /// seen in progress (within one turn) and the time it was first seen completed. A step that
    /// is completed without having been seen in progress is timed from the completion of the
    /// steps before it, or from the turn's first step-list event.
    public static func next(after previous: LocalTodoList?, turnId: LocalTurnID, agentPath: [String],
                            items: [LocalTodoItem], at: LocalMillis) -> LocalTodoList {
        let sameTurn = previous.map { $0.turnId == turnId && $0.agentPath == agentPath } ?? false
        let firstAt = sameTurn ? (previous?.firstAt ?? at) : at
        // Indexes of the previous list's steps by text, first match first.
        var earlier: [String: [Int]] = [:]
        if let previous {
            for (index, item) in previous.items.enumerated() { earlier[item.content, default: []].append(index) }
        }
        var timings: [LocalTodoStepTiming] = []
        timings.reserveCapacity(items.count)
        // Latest completion among the steps before the current one.
        var lastFinish: LocalMillis?
        for item in items {
            var before: (status: LocalTodoStatus, timing: LocalTodoStepTiming)?
            if let previous, var indexes = earlier[item.content], !indexes.isEmpty {
                let index = indexes.removeFirst()
                earlier[item.content] = indexes
                before = (previous.items[index].status, previous.timings.indices.contains(index) ? previous.timings[index] : LocalTodoStepTiming())
            }
            var timing = LocalTodoStepTiming()
            switch item.status {
            case .inProgress:
                if sameTurn, let before, before.status == .inProgress, let start = before.timing.startedAt {
                    timing.startedAt = start
                } else {
                    timing.startedAt = at
                }
            case .completed:
                if let before, before.status == .completed, before.timing.finishedAt != nil {
                    timing = before.timing
                } else {
                    timing.finishedAt = at
                    if sameTurn, let before, before.status == .inProgress, let start = before.timing.startedAt {
                        timing.startedAt = start
                    } else {
                        timing.startedAt = min(at, max(lastFinish ?? firstAt, firstAt))
                    }
                }
            case .pending, .unknown:
                break
            }
            if let finish = timing.finishedAt { lastFinish = max(lastFinish ?? finish, finish) }
            timings.append(timing)
        }
        let endedAt = sameTurn ? previous?.endedAt : nil
        return LocalTodoList(turnId: turnId, agentPath: agentPath, items: items, timings: timings, firstAt: firstAt, endedAt: endedAt)
    }
}

/// A file change taken from a tool result's diff, for the Changes pane.
public struct LocalFileChange: Identifiable, Equatable, Sendable {
    public var id: String { callId }
    public var callId: String
    public var path: String
    public var diff: String
    public var seq: UInt64

    /// Added and removed line counts of the diff.
    public var stats: (added: Int, removed: Int) {
        let lines = LocalLineChanges(diff: diff)
        return (lines.added, lines.removed)
    }

    public static func == (lhs: LocalFileChange, rhs: LocalFileChange) -> Bool {
        lhs.callId == rhs.callId && lhs.path == rhs.path && lhs.diff == rhs.diff && lhs.seq == rhs.seq
    }
}

/// Added and removed line counts of a unified diff.
public struct LocalLineChanges: Equatable, Sendable {
    public var added = 0
    public var removed = 0

    public init(diff: String) {
        for line in diff.utf8.split(separator: UInt8(ascii: "\n")) {
            if line.starts(with: "+++".utf8) || line.starts(with: "---".utf8) { continue }
            if line.first == UInt8(ascii: "+") { added += 1 } else if line.first == UInt8(ascii: "-") { removed += 1 }
        }
    }
}

/// A session's transcript, reduced from its event log and live deltas.
///
/// Events are applied in `seq` order exactly once: duplicates (a replay after reconnect, or the
/// same event through two subscriptions) are dropped, and an event that arrives ahead of a gap
/// waits until the gap is filled. Unknown event types advance `lastSeq` without adding a row.
///
/// A `rewound` event takes the transcript back to how it was right after its `throughSeq`: the
/// rows after it go (a tail cut) and every change later events made to earlier rows, and to the
/// running turn, step list and turn starts, is undone from a log of those changes. So applying the
/// log live and replaying it from the start give the same transcript as one that never saw the
/// undone events.
public struct LocalTranscript: Equatable, Sendable {
    public let sessionId: LocalSessionID
    /// Highest seq applied; every seq up to it has been applied.
    public private(set) var lastSeq: UInt64 = 0
    public private(set) var items: [LocalTranscriptItem] = []
    /// `items` as shown: single rows, and runs of quiet steps (thinking, reads, searches,
    /// commands) collapsed into groups. Kept up to date as rows are appended.
    public private(set) var segments: [LocalTranscriptSegment] = []
    /// The latest step list, of any turn.
    public private(set) var todo: LocalTodoList?
    /// The main agent's turn in progress.
    public private(set) var runningTurnId: LocalTurnID?
    /// When the running turn started, nil when unknown (a turn first seen through a delta).
    public private(set) var runningTurnStartedAt: LocalMillis?
    /// Text still streaming, in the order the streams started.
    public private(set) var live: [LocalLiveStream] = []
    /// Events of types this client does not know.
    public private(set) var unknownEventCount = 0

    private var buffered: [UInt64: LocalEvent] = [:]
    private var toolRows: [String: Int] = [:]
    private var approvalRows: [String: Int] = [:]
    /// Rows of approvals still waiting, so `pendingApprovals` does not scan the whole transcript.
    private var pendingApprovalRows: Set<Int> = []
    /// Rows of tool calls whose result carries a diff, for `changes`.
    private var diffRows: Set<Int> = []
    /// The step-list row of each turn, by `planKey`.
    private var planRows: [String: Int] = [:]
    /// When each turn started: its `turn_started`, else the first event of the turn.
    private var turnStarts: [LocalTurnID: LocalMillis] = [:]
    /// What events changed in place, oldest first, so a rewind can undo it (see `Undo`).
    private var undoLog: [Undo] = []

    /// A change an event made to state that existed before it: a row it updated in place, a turn
    /// start it noted, the running turn or the latest step list it replaced. `seq` is the event's.
    private enum Undo: Equatable, Sendable {
        case row(seq: UInt64, row: Int, kind: LocalTranscriptItem.Kind)
        case turnStart(seq: UInt64, turnId: LocalTurnID)
        case running(seq: UInt64, turnId: LocalTurnID?, startedAt: LocalMillis?)
        case todo(seq: UInt64, list: LocalTodoList?)

        var seq: UInt64 {
            switch self {
            case let .row(seq, _, _), let .turnStart(seq, _), let .running(seq, _, _), let .todo(seq, _): return seq
            }
        }
    }

    /// Largest number of out-of-order events kept while waiting for a gap to fill.
    public static let maxBuffered = 2_000

    public init(sessionId: LocalSessionID) {
        self.sessionId = sessionId
    }

    /// The log is only held from `firstHeldSeq` on: older events exist and are loaded when asked for.
    public private(set) var hasEarlier = false
    /// Seq of the first event held, when the log does not start at 1.
    public private(set) var firstHeldSeq: UInt64?
    /// The events applied since `begin`, so an earlier page can be put in front (only while some are not loaded).
    private var heldLog: [LocalEvent] = []

    /// Starts an empty transcript at `fromSeq` (the first event of a tail page) instead of at 1.
    public mutating func begin(from fromSeq: UInt64, hasEarlier: Bool) {
        guard items.isEmpty, lastSeq == 0, fromSeq > 1 else { return }
        lastSeq = fromSeq - 1
        firstHeldSeq = fromSeq
        self.hasEarlier = hasEarlier
        // Events that arrived before the page and now follow on from it.
        buffered = buffered.filter { $0.key > lastSeq }
        drainBuffered()
    }

    /// Nothing older is left to load.
    public mutating func endEarlier() {
        hasEarlier = false
        heldLog.removeAll()
    }

    /// This transcript with `page` (oldest first, ending right before the first event held) in
    /// front, rebuilt from the page and the events held; nil when the page does not join up.
    /// Text still streaming carries over.
    public func prepending(_ page: [LocalEvent], hasEarlier: Bool) -> LocalTranscript? {
        guard self.hasEarlier, let first = page.first, let held = firstHeldSeq, page.last!.seq + 1 == held else { return nil }
        var rebuilt = LocalTranscript(sessionId: sessionId)
        rebuilt.begin(from: first.seq, hasEarlier: hasEarlier)
        rebuilt.apply(page)
        rebuilt.apply(heldLog)
        guard rebuilt.lastSeq == lastSeq else { return nil }
        rebuilt.live = live
        return rebuilt
    }

    private mutating func drainBuffered() {
        while let next = buffered.removeValue(forKey: lastSeq + 1) {
            if hasEarlier { heldLog.append(next) }
            reduce(next)
            lastSeq = next.seq
        }
    }

    /// True when the rows end with a step group of the running turn: that group shows the
    /// turn's progress itself.
    public var endsWithLiveStepGroup: Bool {
        guard let runningTurnId, let last = segments.last, last.isStepGroup,
              last.range.upperBound == items.count else { return false }
        // A group that opens with another session's message belongs to the turn that answers it.
        return items[last.range.lowerBound].stepKind == .message || items[last.range].lastStepTurnId == runningTurnId
    }

    /// True while events are waiting for earlier ones; the store backfills with `events.list`.
    public var hasGap: Bool { !buffered.isEmpty }

    /// Closes an approval card the daemon says is no longer waiting (it was answered elsewhere,
    /// or the daemon restarted while it waited). The card stays as a record, answered as
    /// `unavailable`; it no longer counts as pending.
    @discardableResult
    public mutating func closeApproval(_ approvalId: String) -> Bool {
        guard let row = approvalRows[approvalId], case .approval(var entry) = items[row].kind, entry.isPending else { return false }
        entry.decision = .unavailable
        update(row: row, to: .approval(entry), seq: items[row].seq)
        pendingApprovalRows.remove(row)
        return true
    }

    /// Approvals not answered yet. Read from the rows that hold one, not from every row.
    public var pendingApprovals: [LocalApprovalEntry] {
        pendingApprovalRows.sorted().compactMap { row in
            if case .approval(let entry) = items[row].kind, entry.isPending { return entry }
            return nil
        }
    }

    /// Diffs of file edits, newest first; a later edit of the same path comes first.
    public var changes: [LocalFileChange] {
        diffRows.sorted(by: >).compactMap { row in
            let item = items[row]
            guard case .tool(let call) = item.kind, let diff = call.diff, !diff.isEmpty else { return nil }
            return LocalFileChange(callId: call.callId, path: call.path ?? call.name ?? "", diff: diff, seq: item.seq)
        }
    }

    /// The recap of the last finished turn, if it wrote one and no turn has started since.
    public var latestWrapUp: LocalWrapUp? {
        guard runningTurnId == nil else { return nil }
        for item in items.reversed() {
            switch item.kind {
            case .turnFinished(_, _, let wrapUp, _): return wrapUp
            case .message: return nil
            default: continue
            }
        }
        return nil
    }

    /// Notes the session received about one task.
    public func notes(for taskId: LocalTaskID) -> [LocalTranscriptItem] {
        items.filter { item in
            if case .taskNote(let id, _) = item.kind { return id == taskId }
            return false
        }
    }

    // MARK: Events

    /// Applies one event. Returns false when it was a duplicate or had to wait for a gap.
    @discardableResult
    public mutating func apply(_ event: LocalEvent) -> Bool {
        guard event.sessionId == sessionId, event.seq > lastSeq else { return false }
        guard event.seq == lastSeq + 1 else {
            if buffered.count < Self.maxBuffered { buffered[event.seq] = event }
            return false
        }
        if hasEarlier { heldLog.append(event) }
        reduce(event)
        lastSeq = event.seq
        if !buffered.isEmpty {
            drainBuffered()
            buffered = buffered.filter { $0.key > lastSeq }
        }
        return true
    }

    public mutating func apply(_ events: [LocalEvent]) {
        for event in events { apply(event) }
    }

    private mutating func append(_ event: LocalEvent, _ kind: LocalTranscriptItem.Kind) {
        items.append(LocalTranscriptItem(seq: event.seq, at: event.at, agentPath: event.agentPath, kind: kind))
        LocalTranscriptSegment.append(row: items.count - 1, of: items, to: &segments)
    }

    /// Replaces a tool row's call in place. A call that changes its step kind (its name arrived
    /// late, or its result carries a diff) moves in or out of a group: the segments are rebuilt.
    /// `old` is the call before; the kinds are only compared when the name or the diff changed.
    private mutating func replaceCall(at row: Int, old: LocalToolCallEntry, with call: LocalToolCallEntry, seq: UInt64) {
        undoLog.append(.row(seq: seq, row: row, kind: items[row].kind))
        items[row].kind = .tool(call)
        guard old.name != call.name || old.diff != call.diff else { return }
        if (old.stepKind == nil) != (call.stepKind == nil) || old.isEdit != call.isEdit {
            segments = LocalTranscriptSegment.build(items)
        }
    }

    private static func planKey(_ turnId: LocalTurnID, _ agentPath: [String]) -> String {
        turnId + "\u{1F}" + agentPath.joined(separator: "/")
    }

    /// Notes the first time a turn is seen.
    private mutating func noteTurn(_ turnId: LocalTurnID, at: LocalMillis, seq: UInt64) {
        if turnStarts[turnId] == nil {
            turnStarts[turnId] = at
            undoLog.append(.turnStart(seq: seq, turnId: turnId))
        }
    }

    /// Changes a row in place, remembering what it was.
    private mutating func update(row: Int, to kind: LocalTranscriptItem.Kind, seq: UInt64) {
        undoLog.append(.row(seq: seq, row: row, kind: items[row].kind))
        items[row].kind = kind
    }

    private mutating func setRunning(_ turnId: LocalTurnID?, startedAt: LocalMillis?, seq: UInt64) {
        undoLog.append(.running(seq: seq, turnId: runningTurnId, startedAt: runningTurnStartedAt))
        runningTurnId = turnId
        runningTurnStartedAt = startedAt
    }

    private mutating func setTodo(_ list: LocalTodoList?, seq: UInt64) {
        undoLog.append(.todo(seq: seq, list: todo))
        todo = list
    }

    /// Takes the transcript back to how it was right after event `throughSeq`. Only the tail goes:
    /// rows after `throughSeq` are cut, and the changes later events made to what is kept are
    /// undone newest first. Costs the size of what is undone, not of the transcript.
    private mutating func rewind(through throughSeq: UInt64) {
        // Rows are in seq order: the first row after the point, by binary search.
        var low = 0
        var high = items.count
        while low < high {
            let middle = (low + high) / 2
            if items[middle].seq <= throughSeq { low = middle + 1 } else { high = middle }
        }
        let kept = low
        // Undo, newest first, what later events changed on kept rows and in the scalar state.
        var restoredRows: Set<Int> = []
        var regroup = false
        while let last = undoLog.last, last.seq > throughSeq {
            undoLog.removeLast()
            switch last {
            case let .row(_, row, kind):
                guard row < kept else { continue }
                let before = LocalTranscriptSegment.Kind.of(items[row])
                items[row].kind = kind
                if LocalTranscriptSegment.Kind.of(items[row]) != before { regroup = true }
                restoredRows.insert(row)
            case let .turnStart(_, turnId):
                turnStarts[turnId] = nil
            case let .running(_, turnId, startedAt):
                runningTurnId = turnId
                runningTurnStartedAt = startedAt
            case let .todo(_, list):
                todo = list
            }
        }
        // Forget the indexes of the rows that go.
        for row in kept..<items.count {
            pendingApprovalRows.remove(row)
            diffRows.remove(row)
            switch items[row].kind {
            case .tool(let call):
                if toolRows[call.callId] == row { toolRows[call.callId] = nil }
            case .approval(let entry):
                if approvalRows[entry.approval.id] == row { approvalRows[entry.approval.id] = nil }
            case .plan(let list):
                let key = Self.planKey(list.turnId, list.agentPath)
                if planRows[key] == row { planRows[key] = nil }
            default:
                break
            }
        }
        items.removeSubrange(kept...)
        // The indexes of restored rows follow what they hold again.
        for row in restoredRows {
            switch items[row].kind {
            case .approval(let entry):
                if entry.isPending { pendingApprovalRows.insert(row) } else { pendingApprovalRows.remove(row) }
            case .tool(let call):
                if let diff = call.diff, !diff.isEmpty { diffRows.insert(row) } else { diffRows.remove(row) }
            default:
                break
            }
        }
        if regroup {
            segments = LocalTranscriptSegment.build(items)
        } else {
            // Segments are in row order too: drop those that start after the cut and shorten a
            // group that runs across it (a prefix of a group is what building it would give).
            while let last = segments.last, last.range.lowerBound >= kept { segments.removeLast() }
            if let last = segments.last, last.range.upperBound > kept {
                segments[segments.count - 1].range = last.range.lowerBound..<kept
            }
        }
        // Nothing streams after a rewind: the daemon refuses one while a turn runs.
        live.removeAll()
    }

    private mutating func reduce(_ event: LocalEvent) {
        let isMain = !event.isFromSubagent
        switch event.body {
        case let .turnStarted(turnId), let .assistantText(turnId, _), let .reasoning(turnId, _),
             let .toolCall(turnId, _, _, _), let .toolResult(turnId, _, _, _, _), let .approvalRequested(turnId, _),
             let .todo(turnId, _):
            noteTurn(turnId, at: event.at, seq: event.seq)
        default:
            break
        }
        switch event.body {
        case .message(.system, let text, _) where LocalTaskNote.parse(text).taskId != nil:
            // The note of a background task also wakes the session as a message: one row.
            appendTaskNote(event, taskId: LocalTaskNote.parse(text).taskId ?? "", text: text)
        case let .message(source, text, extras):
            append(event, .message(source: source, text: text))
            if !extras.isEmpty { items[items.count - 1].extras = extras }
        case let .turnStarted(turnId):
            if isMain {
                setRunning(turnId, startedAt: turnStarts[turnId] ?? event.at, seq: event.seq)
            }
        case let .assistantText(turnId, text):
            endLive(turnId: turnId, agentPath: event.agentPath, channel: .text)
            append(event, .assistant(turnId: turnId, text: text))
        case let .reasoning(turnId, text):
            endLive(turnId: turnId, agentPath: event.agentPath, channel: .reasoning)
            append(event, .reasoning(turnId: turnId, text: text))
        case .toolCall(_, let callId, _, _) where LocalToolCallEntry.isHeartbeat(callId),
             .toolResult(_, let callId, _, _, _) where LocalToolCallEntry.isHeartbeat(callId):
            // Logs written before the daemon left these out still hold them.
            break
        case let .toolCall(turnId, callId, name, arguments):
            if let row = toolRows[callId], case .tool(let old) = items[row].kind {
                var call = old
                call.name = name
                call.arguments = arguments
                replaceCall(at: row, old: old, with: call, seq: event.seq)
            } else {
                toolRows[callId] = items.count
                append(event, .tool(LocalToolCallEntry(callId: callId, turnId: turnId, name: name, arguments: arguments)))
            }
        case .toolStarted:
            // The call's row already shows it as running; the marker matters to the daemon's replay.
            break
        case let .toolResult(turnId, callId, status, output, detail):
            let outcome = LocalToolCallEntry.Outcome(status: status, output: output, detail: detail)
            let row: Int
            if let existing = toolRows[callId], case .tool(let old) = items[existing].kind {
                row = existing
                var call = old
                call.result = outcome
                call.finishedAt = event.at
                replaceCall(at: row, old: old, with: call, seq: event.seq)
            } else {
                row = items.count
                toolRows[callId] = row
                append(event, .tool(LocalToolCallEntry(callId: callId, turnId: turnId, name: nil, arguments: .null, result: outcome,
                                                       finishedAt: event.at)))
            }
            if let diff = detail?["diff"]?.stringValue, !diff.isEmpty { diffRows.insert(row) } else { diffRows.remove(row) }
        case let .approvalRequested(turnId, approval):
            if let row = approvalRows[approval.id], case .approval(var entry) = items[row].kind {
                entry.approval = approval
                update(row: row, to: .approval(entry), seq: event.seq)
            } else {
                approvalRows[approval.id] = items.count
                pendingApprovalRows.insert(items.count)
                append(event, .approval(LocalApprovalEntry(turnId: turnId, approval: approval)))
            }
        case let .approvalResolved(approvalId, decision, by):
            if let row = approvalRows[approvalId], case .approval(var entry) = items[row].kind {
                entry.decision = decision
                entry.decidedBy = by
                update(row: row, to: .approval(entry), seq: event.seq)
                pendingApprovalRows.remove(row)
            }
        case let .todo(turnId, todoItems):
            let list = LocalTodoList.next(after: todo, turnId: turnId, agentPath: event.agentPath, items: todoItems, at: event.at)
            setTodo(list, seq: event.seq)
            // One card per turn: the first list adds it, later ones update it in place.
            let key = Self.planKey(turnId, event.agentPath)
            if let row = planRows[key], case .plan = items[row].kind {
                update(row: row, to: .plan(list), seq: event.seq)
            } else {
                planRows[key] = items.count
                append(event, .plan(list))
            }
        case let .compacted(throughSeq, summary):
            append(event, .compacted(throughSeq: throughSeq, summary: summary))
        case let .rewound(throughSeq):
            // No row: the undone part simply goes, as in the Claude app.
            rewind(through: throughSeq)
        case let .filesRestored(restored):
            append(event, .filesRestored(restored))
        case let .taskNote(taskId, text):
            // A subagent's report arrives twice: as this note and as the message that wakes
            // the parent. The message is the one shown (as a background-result row).
            if LocalBackgroundResult.parse(text) != nil { break }
            appendTaskNote(event, taskId: taskId, text: text)
        case let .turnFinished(turnId, outcome, wrapUp, usage):
            live.removeAll { $0.key.turnId == turnId && $0.key.agentPath == event.agentPath }
            if isMain, runningTurnId == turnId || runningTurnId == nil, runningTurnId != nil || runningTurnStartedAt != nil {
                setRunning(nil, startedAt: nil, seq: event.seq)
            }
            // The turn's step list stops counting.
            if let row = planRows[Self.planKey(turnId, event.agentPath)], case .plan(var list) = items[row].kind, list.endedAt == nil {
                list.endedAt = event.at
                update(row: row, to: .plan(list), seq: event.seq)
                if todo?.turnId == turnId, todo?.agentPath == event.agentPath { setTodo(list, seq: event.seq) }
            }
            append(event, .turnFinished(turnId: turnId, outcome: outcome, wrapUp: wrapUp, usage: usage))
            items[items.count - 1].turnStartedAt = turnStarts[turnId]
        case let .error(message):
            append(event, .error(message: message))
        case .unknown:
            unknownEventCount += 1
        }
    }

    private mutating func appendTaskNote(_ event: LocalEvent, taskId: LocalTaskID, text: String) {
        let shown = items.suffix(400).contains {
            if case .taskNote(taskId, text) = $0.kind { return true }
            return false
        }
        if !shown { append(event, .taskNote(taskId: taskId, text: text)) }
    }

    private mutating func endLive(turnId: LocalTurnID, agentPath: [String], channel: LocalStreamChannel) {
        live.removeAll { $0.key == LocalLiveStream.Key(turnId: turnId, agentPath: agentPath, channel: channel) }
        // A snapshot from `sessions.get` has no turn id; the step it belonged to is now complete.
        if channel == .text, agentPath.count <= 1 {
            live.removeAll { $0.key.turnId.isEmpty && $0.key.channel == .text }
        }
    }

    // MARK: Live text

    /// Appends a delta to the stream of its step.
    public mutating func apply(_ delta: LocalStreamDelta) {
        guard delta.sessionId == sessionId, !delta.text.isEmpty else { return }
        let key = LocalLiveStream.Key(turnId: delta.turnId, agentPath: delta.agentPath, channel: delta.channel)
        if let index = live.firstIndex(where: { $0.key == key }) {
            live[index].append(delta.text)
        } else if delta.channel == .text, delta.agentPath.count <= 1,
                  let index = live.firstIndex(where: { $0.key.turnId.isEmpty && $0.key.channel == .text }) {
            // The snapshot read after a reconnect continues with this turn's deltas.
            live[index].key = key
            live[index].append(delta.text)
        } else {
            live.append(LocalLiveStream(key: key, text: delta.text))
        }
        if delta.agentPath.count <= 1, runningTurnId == nil {
            runningTurnId = delta.turnId
            runningTurnStartedAt = turnStarts[delta.turnId]
        }
    }

    /// Replaces the main agent's live text with `sessions.get`'s `live_text` (after a reconnect,
    /// deltas sent while disconnected are lost).
    public mutating func setLiveSnapshot(_ text: String) {
        let turnId = runningTurnId ?? ""
        live.removeAll { $0.key.channel == .text && $0.key.agentPath.count <= 1 }
        guard !text.isEmpty else { return }
        live.append(LocalLiveStream(key: .init(turnId: turnId, agentPath: ["main"], channel: .text), text: text))
    }
}

// MARK: - Sessions

/// The session list, kept sorted: most recently updated first, archived sessions left out.
public struct LocalSessionDirectory: Equatable, Sendable {
    public private(set) var byId: [LocalSessionID: LocalSessionInfo] = [:]

    public init(_ sessions: [LocalSessionInfo] = []) {
        replaceAll(sessions)
    }

    /// Replaces the list with a fresh `sessions.list`, keeping a newer copy received meanwhile.
    public mutating func replaceAll(_ sessions: [LocalSessionInfo]) {
        var next: [LocalSessionID: LocalSessionInfo] = [:]
        for session in sessions {
            if let current = byId[session.id], current.updatedAt > session.updatedAt {
                next[session.id] = current
            } else {
                next[session.id] = session
            }
        }
        byId = next
    }

    /// Applies `session.changed`; an older copy than the one held is ignored.
    public mutating func upsert(_ session: LocalSessionInfo) {
        if let current = byId[session.id], current.updatedAt > session.updatedAt { return }
        byId[session.id] = session
    }

    public subscript(id: LocalSessionID) -> LocalSessionInfo? { byId[id] }

    /// The open side questions of a session, oldest first.
    public func sideSessions(of parentId: LocalSessionID) -> [LocalSessionInfo] {
        byId.values.filter { $0.sideOf == parentId && $0.state != .archived }.sorted {
            $0.createdAt != $1.createdAt ? $0.createdAt < $1.createdAt : $0.id < $1.id
        }
    }

    /// Changes a held session in place, without a version check: an optimistic edit (rename,
    /// emoji) shown until the daemon's `session.changed` replaces it. Returns the copy before.
    @discardableResult
    public mutating func patch(_ id: LocalSessionID, _ change: (inout LocalSessionInfo) -> Void) -> LocalSessionInfo? {
        guard var session = byId[id] else { return nil }
        let before = session
        change(&session)
        byId[id] = session
        return before
    }

    /// Visible sessions, most recently updated first. Side questions (`side_of`) are not sessions
    /// of their own: they only show in their parent's side panel.
    public var sorted: [LocalSessionInfo] {
        byId.values.filter { $0.state != .archived && $0.sideOf == nil }.sorted {
            $0.updatedAt != $1.updatedAt ? $0.updatedAt > $1.updatedAt : $0.id < $1.id
        }
    }
}

// MARK: - Tasks

/// Every task across sessions, updated from `tasks.list` and `task.changed`.
public struct LocalTaskBoard: Equatable, Sendable {
    public private(set) var byId: [LocalTaskID: LocalTaskInfo] = [:]

    public init(_ tasks: [LocalTaskInfo] = []) {
        replaceAll(tasks)
    }

    /// Replaces the board with a fresh `tasks.list`. `TaskInfo` carries no version, so the
    /// list wins over a `task.changed` that crossed it.
    public mutating func replaceAll(_ tasks: [LocalTaskInfo]) {
        byId = Dictionary(tasks.map { ($0.id, $0) }, uniquingKeysWith: { _, last in last })
    }

    public mutating func upsert(_ task: LocalTaskInfo) {
        byId[task.id] = task
    }

    public subscript(id: LocalTaskID) -> LocalTaskInfo? { byId[id] }

    public var all: [LocalTaskInfo] { Array(byId.values) }

    /// Tasks started by one session.
    public func tasks(of sessionId: LocalSessionID) -> [LocalTaskInfo] {
        byId.values.filter { $0.origin.sessionId == sessionId }
    }

    /// Queued, running and waiting tasks: the number on the sidebar badge.
    public var activeCount: Int { byId.values.filter { $0.state.isActive }.count }

    /// Active tasks per session, for the counts on the sidebar's session rows.
    public var activeCountBySession: [LocalSessionID: Int] {
        byId.values.reduce(into: [:]) { counts, task in
            if task.state.isActive { counts[task.origin.sessionId, default: 0] += 1 }
        }
    }
}
