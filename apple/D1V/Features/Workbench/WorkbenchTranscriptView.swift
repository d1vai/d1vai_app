#if os(macOS)
import SwiftUI

/// The rows of a session: messages, assistant text (Markdown, from the chat feature), tool calls,
/// step lists, approvals, recaps and markers, then any live text and the live status line.
struct WorkbenchTranscriptView: View {
    let store: LocalAgentStore
    let session: LocalSessionInfo
    let transcript: LocalTranscript

    /// Follows the end while the reader is there; scrolling up stops it (see `TranscriptFollow`).
    @State private var follow = TranscriptFollow()
    @State private var userIsScrolling = false

    @State private var showProgress = false
    @State private var place = TranscriptPlace()

    var body: some View {
        if store.isLoaded(session.id) {
            reader
        } else {
            VStack(spacing: DS.Spacing.m) {
                if let error = store.transcriptStates[session.id]?.loadError {
                    Text(verbatim: error).foregroundStyle(.secondary)
                    Button("Retry") { store.open(session.id) }
                } else if showProgress {
                    ProgressView("Loading…").controlSize(.small)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .task {
                do { try await Task.sleep(for: .milliseconds(120)) } catch { return }
                showProgress = true
            }
        }
    }

    // The first layout already has the latest page. No proxy jump from an empty list.
    private var reader: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if transcript.items.isEmpty && transcript.live.isEmpty {
                        Text("Ask the agent to do something in this folder.")
                            .font(WorkbenchTheme.Fonts.body)
                            .foregroundStyle(WorkbenchTheme.tertiaryText)
                            .frame(maxWidth: .infinity)
                            .padding(.top, 60)
                    }
                    // Reads the rows itself, so live text streaming in does not evaluate or diff them.
                    TranscriptItemRows(store: store, sessionId: session.id, before: transcript.hasEarlier ? transcript.firstHeldSeq : nil,
                                       isFollowing: follow.isFollowing, place: place)
                    // A thought after a step group is shown by the group's own line.
                    let folds = transcript.endsWithLiveStepGroup && transcript.items.last?.isFromSubagent == false
                    let pull = transcript.items.last?.isToolRow == true ? TranscriptItemRows.toolSpacing - TranscriptItemRows.spacing : 0
                    // As the step group counts it, so the time goes on when the thought joins one.
                    let since = transcript.items.last?.at ?? transcript.runningTurnStartedAt
                    ForEach(transcript.live) { stream in
                        let isThought = stream.key.channel == .reasoning
                        if !(folds && isThought && stream.key.agentPath.count <= 1) {
                            LiveStreamRow(stream: stream, state: store.transcriptStates[session.id], since: since)
                                .padding(.leading, stream.key.agentPath.count > 1 ? 22 : 0)
                                .padding(.top, isThought ? pull : 0)
                        }
                    }
                    if transcript.runningTurnId != nil, transcript.live.isEmpty, transcript.pendingApprovals.isEmpty,
                       !transcript.endsWithLiveStepGroup {
                        LiveLine(label: String(localized: "Thinking"), since: since)
                            .padding(.top, pull)
                    }
                    // Messages the session has not taken yet, after everything it is working on.
                    PendingMessageRows(store: store, sessionId: session.id)
                    Color.clear.frame(height: 1).id(bottomID)
                }
                .frame(maxWidth: WorkbenchTheme.Metrics.contentWidth, alignment: .leading)
                .markdownStyle(.workbench)
                .padding(.horizontal, DS.Spacing.xl)
                // Room under the window toolbar, whose title and status chips hang over the top
                // of the scroll view: the first message never sits against them.
                .padding(.top, WorkbenchTheme.Metrics.transcriptTopInset)
                .padding(.bottom, DS.Spacing.l)
                .frame(maxWidth: .infinity)
                .transcriptFollowProbe($follow, userIsScrolling: $userIsScrolling)
                .background(TranscriptPlaceProbe(place: place))
            }
            // Opens at the end, and stays there as rows change. Away from it, `place` holds on.
            .defaultScrollAnchor(.bottom)
            .trackingTranscriptFollow($follow, userIsScrolling: $userIsScrolling)
            // Off the toolbar's edge and clipped: scrolled text never shows through under the
            // session title and the status chips.
            .padding(.top, 1)
            .clipped()
            .overlay(alignment: .bottom) {
                if !follow.isFollowing {
                    JumpToLatestButton {
                        follow.resume()
                        withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo(bottomID, anchor: .bottom) }
                    }
                    .padding(.bottom, DS.Spacing.m)
                    .transition(.opacity)
                }
            }
            .animation(.easeOut(duration: 0.15), value: follow.isFollowing)
            .onChange(of: transcript.lastSeq) { _, _ in
                // The reader's own message brings the end back.
                if case .message(let source, _)? = transcript.items.last?.kind, source == .user || source == .remoteUser {
                    follow.resume()
                }
                guard shouldFollow else { return }
                proxy.scrollTo(bottomID, anchor: .bottom)
            }
            // A thought keeps its height as it grows; only an answer pushes the end down.
            .onChange(of: transcript.live.reduce(0) { $0 + ($1.key.channel == .reasoning ? 1 : $1.text.utf8.count) }) { _, _ in
                guard shouldFollow else { return }
                proxy.scrollTo(bottomID, anchor: .bottom)
            }
            .onChange(of: store.pendingMessages(for: session.id).map(\.id)) { old, new in
                // A message queued just now: the reader wants to see it.
                if new.count > old.count { follow.resume() }
                guard shouldFollow else { return }
                proxy.scrollTo(bottomID, anchor: .bottom)
            }
        }
    }

    /// Scrolls to new rows only while following, and never against a gesture in progress.
    private var shouldFollow: Bool { follow.isFollowing && !userIsScrolling }

    private let bottomID = "transcript-bottom"

}

/// Which rows of a conversation are drawn: the latest ones, and more as the reader scrolls up.
/// It is held by the first row drawn, so rows added at the end or the front never move it.
struct TranscriptWindow {
    static let batch = 12
    /// More than this while the reader is at the end: the oldest go.
    static let limit = 60

    private var first: LocalTranscriptSegment.ID?

    func start(in ids: [LocalTranscriptSegment.ID]) -> Int {
        // Ids go up. Earlier rows can join the first one, which then has a lower id.
        first.flatMap { first in ids.lastIndex { $0 <= first } } ?? max(0, ids.count - Self.batch)
    }

    mutating func extend(in ids: [LocalTranscriptSegment.ID]) {
        let start = max(0, start(in: ids) - Self.batch)
        first = ids.indices.contains(start) ? ids[start] : nil
    }

    mutating func trim(in ids: [LocalTranscriptSegment.ID]) {
        let start = ids.count - start(in: ids) > Self.limit ? ids.count - Self.batch : start(in: ids)
        first = ids.indices.contains(start) ? ids[start] : nil
    }
}

/// The transcript's rows. Observes only the rows (`LocalAgentStore.transcriptItems`), not the
/// live text, so its body runs when events arrive rather than on every delta.
private struct TranscriptItemRows: View {
    let store: LocalAgentStore
    let sessionId: LocalSessionID

    let before: UInt64?
    /// The reader is at the end, so rows far above it can go.
    let isFollowing: Bool
    let place: TranscriptPlace
    /// Between rows, and between two rows of tool work, which belong together.
    static let spacing: CGFloat = 16
    static let toolSpacing: CGFloat = 8
    @State private var window = TranscriptWindow()
    @State private var hover = TurnHoverState()
    @Environment(AppRouter.self) private var router

    var body: some View {
        let items = store.transcriptItems(for: sessionId)
        let segments = store.transcriptSegments(for: sessionId)
        let runningTurnId = store.runningTurnId(for: sessionId)
        // Only the latest recap offers its action buttons.
        let latestTurnEndSeq = items.last { item in
            if case .turnFinished = item.kind { return true }
            return false
        }?.seq
        // Which finished answer each row belongs to: pointing at any of them shows its actions.
        let endSeqs = LocalTurnAnswer.endSeqs(for: items)
        // Every row here has its real height. A LazyVStack guesses the heights of rows it has not
        // drawn, and each new guess moved the bottom-anchored viewport, which drew other rows
        // and changed the guess again: the conversation kept scrolling by itself.
        let start = window.start(in: segments.map(\.id))
        if start > 0 || before != nil {
            Group {
                if start == 0, let error = store.transcriptStates[sessionId]?.earlierError {
                    Button("Retry") { store.loadEarlier(sessionId) }.help(error)
                } else {
                    ProgressView().controlSize(.small)
                }
            }
            .frame(maxWidth: .infinity, minHeight: 32)
            // Near enough to scroll into view: the rows above are added before it does.
            .onAppear {
                place.onWantsRows = { addRowsAbove() }
                if place.wantsRows { addRowsAbove() }
            }
            // It holds this view, which holds `place`.
            .onDisappear { place.onWantsRows = nil }
            // An earlier page of the log arrived.
            .onChange(of: before) { _, _ in
                if place.wantsRows { addRowsAbove() }
            }
        }
        VStack(alignment: .leading, spacing: Self.spacing) {
            rows(segments[start...], items: items, endSeqs: endSeqs, latest: latestTurnEndSeq, running: runningTurnId)
        }
        // Also at first, which pins the first row: from then on new rows push none out above
        // a reader who scrolled up.
        .onChange(of: segments.count, initial: true) { _, _ in
            if isFollowing { window.trim(in: segments.map(\.id)) }
        }
    }

    /// Shows the next rows above, or loads the page of the log before them.
    private func addRowsAbove() {
        let ids = store.transcriptSegments(for: sessionId).map(\.id)
        if window.start(in: ids) > 0 {
            place.keep()
            window.extend(in: ids)
        } else {
            Task {
                // Opening a conversation passes the top on the way to the end.
                try? await Task.sleep(for: .milliseconds(80))
                if place.wantsRows { store.loadEarlier(sessionId) }
            }
        }
    }

    private func rows(_ segments: ArraySlice<LocalTranscriptSegment>, items: [LocalTranscriptItem],
                      endSeqs: [UInt64?], latest latestTurnEndSeq: UInt64?, running runningTurnId: LocalTurnID?) -> some View {
        ForEach(segments) { segment in
            let first = items[segment.range.lowerBound]
            let endSeq = endSeqs[segment.range.lowerBound]
            let row = segment.range.lowerBound
            let followsTool = segment.id != segments.first?.id && first.isToolRow && items[row - 1].isToolRow
            Group {
                if segment.isStepGroup {
                    // The trailing group of the running turn is still growing.
                    let isLive = segment.range.upperBound == items.count && runningTurnId != nil
                        && (first.stepKind == .message || items[segment.range].lastStepTurnId == runningTurnId)
                    StepGroupRow(items: items[segment.range],
                                 previousAt: segment.range.lowerBound > 0 ? items[segment.range.lowerBound - 1].at : nil,
                                 isLive: isLive, state: isLive ? store.transcriptStates[sessionId] : nil, sessionId: sessionId,
                                 sessionTitle: { store.session($0)?.title },
                                 openSession: { store.selectedSessionId = $0 },
                                 task: { store.board[$0] },
                                 openTask: { id in
                                     store.selectedTaskId = id
                                     router.selection = .tasks
                                 })
                } else if segment.kind == .edits {
                    EditGroupRow(items: items[segment.range])
                } else {
                    TranscriptRow(store: store, sessionId: sessionId, item: first, isLatestTurnEnd: first.seq == latestTurnEndSeq,
                                  runningTurnId: runningTurnId, hover: hover)
                }
            }
            .padding(.leading, first.isFromSubagent ? 22 : 0)
            .padding(.top, followsTool ? Self.toolSpacing - Self.spacing : 0)
            .onHover { inside in
                if let endSeq { hover.set(endSeq, inside: inside) }
            }
        }
    }
}

private struct TranscriptRow: View {
    @Environment(AppRouter.self) private var router
    let store: LocalAgentStore
    let sessionId: LocalSessionID
    let item: LocalTranscriptItem
    let isLatestTurnEnd: Bool
    /// The session's running turn, for the step list that is still counting.
    var runningTurnId: LocalTurnID?
    let hover: TurnHoverState

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if item.isFromSubagent, showsAgentTag {
                AgentTag(path: item.agentPath)
            }
            content
        }
    }

    private var showsAgentTag: Bool {
        switch item.kind {
        case .assistant, .tool, .message: return true
        default: return false
        }
    }

    @ViewBuilder
    private var content: some View {
        TranscriptItemContent(store: store, sessionId: sessionId, item: item, isLatestTurnEnd: isLatestTurnEnd,
                              runningTurnId: runningTurnId, hover: hover)
    }
}

/// What one transcript row shows, for the main conversation and the Side Chat pane alike. The
/// switch over `Kind` has no `default`: a new kind fails to compile here until it is drawn, so
/// no screen can silently drop it. `hover == nil` is the compact form (Side Chat): no turn
/// action bar and no rewind or fork on user messages.
struct TranscriptItemContent: View {
    @Environment(AppRouter.self) private var router
    let store: LocalAgentStore
    let sessionId: LocalSessionID
    let item: LocalTranscriptItem
    var isLatestTurnEnd = false
    var runningTurnId: LocalTurnID?
    var hover: TurnHoverState?

    var body: some View {
        switch item.kind {
        case let .message(source, text):
            if let result = LocalBackgroundResult.parse(text) {
                let task = result.taskId.flatMap { store.board[$0] }
                BackgroundResultRow(result: result, task: task) {
                    guard let task else { return }
                    store.selectedTaskId = task.id
                    router.selection = .tasks
                }
            } else if source == .system, let session = store.session(sessionId), session.originNoteSeq == item.seq {
                // The note a fork or a linked subtask starts with is for the model: a divider here.
                SessionOriginRow(session: session, origin: store.session(session.forkedFrom ?? session.reportTo ?? ""), note: text) {
                    if let origin = session.forkedFrom ?? session.reportTo { store.selectedSessionId = origin }
                }
            } else if source == .system, let notice = LocalSessionIdleNotice.parse(text) {
                SessionIdleRow(notice: notice, session: store.session(notice.sessionId)) {
                    store.selectedSessionId = notice.sessionId
                }
            } else {
                let bubble = MessageBubble(source: source, text: text, sessions: store, extras: item.extras,
                                           typedCommand: ComposerCenter.shared.typedCommand(for: text, in: sessionId))
                if hover != nil, source == .user || source == .remoteUser {
                    UserMessageRow(store: store, sessionId: sessionId, item: item, text: text) { bubble }
                } else {
                    bubble
                }
            }
        case let .assistant(_, text):
            if let proposed = item.proposedPlan {
                VStack(alignment: .leading, spacing: 12) {
                    if !proposed.before.isEmpty { MarkdownView(text: proposed.before).textSelection(.enabled) }
                    ProposedPlanCard(store: store, sessionId: sessionId, seq: item.seq, plan: proposed.plan)
                    if !proposed.after.isEmpty { MarkdownView(text: proposed.after).textSelection(.enabled) }
                }
            } else {
                MarkdownView(text: text)
                    .textSelection(.enabled)
            }
        case let .reasoning(_, text):
            ReasoningRow(text: text)
        case .tool(let call):
            if call.asksToConnectBrowser, store.browser.isSupported {
                BrowserConnectCard(store: store)
            } else {
                ToolCallRow(call: call) { store.session($0)?.title }
            }
        case .approval(let entry):
            ApprovalCard(entry: entry) { decision, feedback in
                Task { _ = await store.respondAuthenticated(to: entry.approval, in: sessionId, with: decision, feedback: feedback) }
            }
        case let .turnFinished(_, outcome, wrapUp, usage):
            let detail = LocalAgentStyle.turnDetail(duration: item.turnDuration, usage: usage)
            VStack(alignment: .leading, spacing: 6) {
                if let wrapUp {
                    WrapUpBox(wrapUp: wrapUp, showsActions: isLatestTurnEnd) { label in
                        store.send(label, to: sessionId)
                    }
                } else if outcome != .completed {
                    // A turn that did not finish says so all the time, not only under the pointer.
                    MarkerRow(systemImage: "exclamationmark.circle", text: LocalAgentStyle.outcomeTitle(outcome), detail: nil)
                }
                if !item.isFromSubagent, let hover {
                    TurnActionBar(store: store, sessionId: sessionId, endSeq: item.seq, detail: detail, hover: hover)
                } else if wrapUp == nil, outcome == .completed, item.isFromSubagent {
                    MarkerRow(systemImage: "checkmark.circle", text: LocalAgentStyle.outcomeTitle(outcome), detail: detail)
                }
            }
        case .plan(let list):
            StepListCard(list: list, isLive: list.endedAt == nil && list.turnId == runningTurnId)
        case let .compacted(_, summary):
            CompactionMarker(summary: summary)
        case .filesRestored(let restored):
            FilesRestoredRow(store: store, sessionId: sessionId, seq: item.seq, restored: restored, canUndo: hover != nil)
        case let .taskNote(taskId, text):
            TaskNoteRow(text: text, task: store.board[taskId]) {
                store.selectedTaskId = taskId
                router.selection = .tasks
            }
        case .error(let message):
            InlineBanner(verbatim: message)
        }
    }
}

/// A user message on the right; messages from other sessions or the system on the left, labelled.
private struct MessageBubble: View {
    let source: LocalMessageSource
    let text: String
    let sessions: LocalAgentStore
    /// Attachments and mentions sent with the message.
    var extras: LocalMessageExtras?
    /// The custom command the user typed when `text` is what it expanded to.
    var typedCommand: String?

    var body: some View {
        switch source {
        case .user, .remoteUser:
            VStack(alignment: .trailing, spacing: 3) {
                if source == .remoteUser {
                    Text("From your phone or the web")
                        .font(WorkbenchTheme.Fonts.caption)
                        .foregroundStyle(WorkbenchTheme.tertiaryText)
                }
                if let extras, !extras.isEmpty {
                    MessageExtrasView(extras: extras)
                }
                // A message can be attachments only.
                if !text.isEmpty {
                    // A custom command shows as typed; what it expanded to is one hover away.
                    Text(verbatim: typedCommand ?? text)
                        .font(WorkbenchTheme.Fonts.body)
                        .foregroundStyle(WorkbenchTheme.text)
                        .textSelection(.enabled)
                        .lineSpacing(3)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 9)
                        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(WorkbenchTheme.fill))
                        .help(typedCommand == nil ? Text(verbatim: "") : Text(verbatim: text))
                        .accessibilityHint(typedCommand == nil ? Text(verbatim: "") : Text(verbatim: text))
                }
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
            .padding(.leading, 60)
        case let .session(sessionId, title):
            SessionMessageRow(sessionId: sessionId, sentTitle: title, session: sessions.session(sessionId), text: text) {
                sessions.selectedSessionId = sessionId
            }
        case .system, .unknown:
            if text.contains(where: \.isNewline) {
                // Only its first line; the rest folds out.
                TaskNoteRow(text: text, task: nil) {}
            } else {
                MarkerRow(systemImage: "gearshape", text: text, detail: nil)
            }
        }
    }
}

/// A message another session sent with `session_send`: a teammate's request, not the user's.
/// The header opens the sending session.
private struct SessionMessageRow: View {
    let sessionId: LocalSessionID
    /// The sender's title when it sent the message.
    let sentTitle: String?
    let session: LocalSessionInfo?
    let text: String
    let open: () -> Void

    private var title: String { LocalAgentStyle.sessionTitle(sessionId, session: session, fallback: sentTitle) }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button(action: open) {
                HStack(spacing: 6) {
                    Image(systemName: "bubble.left.and.bubble.right")
                        .font(WorkbenchTheme.Fonts.rowIcon)
                        .foregroundStyle(WorkbenchTheme.sessionColor(session?.color ?? 11))
                    Text("From \(title)")
                        .font(WorkbenchTheme.Fonts.toolTitle)
                        .foregroundStyle(WorkbenchTheme.text)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Image(systemName: "arrow.up.right")
                        .font(WorkbenchTheme.Fonts.chevron)
                        .foregroundStyle(WorkbenchTheme.tertiaryText)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(Text("Open this session"))
            .accessibilityLabel(Text("From \(title)"))
            Text(verbatim: text)
                .font(WorkbenchTheme.Fonts.body)
                .foregroundStyle(WorkbenchTheme.text)
                .textSelection(.enabled)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(WorkbenchTheme.sessionColor(session?.color ?? 11).opacity(0.5), lineWidth: 1)
        )
        .padding(.trailing, 60)
    }
}

/// The `<session-idle>` notice: one compact line, like a background result; opens that session.
struct SessionIdleRow: View {
    let notice: LocalSessionIdleNotice
    let session: LocalSessionInfo?
    let open: () -> Void

    var body: some View {
        let title = LocalAgentStyle.sessionTitle(notice.sessionId, session: session, fallback: notice.title)
        Button(action: open) {
            HStack(spacing: 8) {
                Image(systemName: notice.state == .deleted ? "archivebox" : "moon.zzz")
                    .font(WorkbenchTheme.Fonts.rowIcon)
                    .foregroundStyle(WorkbenchTheme.secondaryText)
                    .frame(width: 14)
                Text(notice.state == .deleted ? "\(title) was archived" : "\(title) is idle")
                    .font(WorkbenchTheme.Fonts.toolTitle)
                    .foregroundStyle(WorkbenchTheme.text)
                    .lineLimit(1)
                    .truncationMode(.middle)
                if let outcome = notice.outcome, outcome != "completed" {
                    Text(verbatim: "· \(outcome)")
                        .font(WorkbenchTheme.Fonts.caption)
                        .foregroundStyle(WorkbenchTheme.tertiaryText)
                }
                Spacer(minLength: 4)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .hoverHighlight()
        .help(Text("Open this session"))
    }
}

private struct ReasoningRow: View {
    let text: String
    @State private var expanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Button {
                withAnimation(.snappy(duration: 0.15)) { expanded.toggle() }
            } label: {
                Label {
                    Text("Thought")
                } icon: {
                    Image(systemName: expanded ? "chevron.down" : "chevron.right").font(WorkbenchTheme.Fonts.chevron)
                }
                .font(WorkbenchTheme.Fonts.caption)
            }
            .buttonStyle(.ghost)
            if expanded {
                Text(verbatim: text)
                    .font(WorkbenchTheme.Fonts.caption)
                    .foregroundStyle(WorkbenchTheme.secondaryText)
                    .textSelection(.enabled)
                    .padding(.leading, 18)
            }
        }
    }
}

/// A tool call as a collapsible row: name and subject, then arguments, output and diff.
struct ToolCallRow: View {
    let call: LocalToolCallEntry
    /// Title of a session by id, for the session bus tools' rows.
    let sessionTitle: (LocalSessionID) -> String?
    @State private var expanded = false

    init(call: LocalToolCallEntry, sessionTitle: @escaping (LocalSessionID) -> String? = { _ in nil }) {
        self.call = call
        self.sessionTitle = sessionTitle
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                withAnimation(.snappy(duration: 0.15)) { expanded.toggle() }
            } label: {
                HStack(spacing: 8) {
                    statusIcon.frame(width: 14)
                    if let bus = call.sessionBus {
                        Text(verbatim: LocalAgentStyle.busTitle(bus, sessionTitle: sessionTitle))
                            .font(WorkbenchTheme.Fonts.toolTitle)
                            .foregroundStyle(WorkbenchTheme.text)
                            .lineLimit(1)
                    } else {
                        Text(verbatim: call.name ?? String(localized: "Tool"))
                            .font(WorkbenchTheme.Fonts.monoTitle)
                            .foregroundStyle(WorkbenchTheme.text)
                    }
                    if let subject = call.sessionBus.map(LocalAgentStyle.busSubject) ?? call.subject {
                        Text(verbatim: subject)
                            .font(WorkbenchTheme.Fonts.mono)
                            .foregroundStyle(WorkbenchTheme.secondaryText)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    Spacer(minLength: 4)
                    Image(systemName: "chevron.right")
                        .font(WorkbenchTheme.Fonts.chevron)
                        .foregroundStyle(WorkbenchTheme.tertiaryText)
                        .rotationEffect(.degrees(expanded ? 90 : 0))
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .hoverHighlight()
            if expanded {
                ToolCallDetail(call: call)
                    .padding(.horizontal, 10)
                    .padding(.bottom, 8)
            }
        }
        .background(RoundedRectangle(cornerRadius: WorkbenchTheme.Metrics.cornerRadius).fill(WorkbenchTheme.fill.opacity(0.6)))
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder
    private var statusIcon: some View {
        switch call.result?.status {
        case nil: ProgressView().controlSize(.mini)
        case .ok?: Image(systemName: "checkmark").font(.system(size: 10, weight: .bold)).foregroundStyle(WorkbenchTheme.Status.success)
        case .denied?: Image(systemName: "hand.raised").font(.system(size: 10)).foregroundStyle(WorkbenchTheme.Status.waiting)
        default: Image(systemName: "xmark").font(.system(size: 10, weight: .bold)).foregroundStyle(WorkbenchTheme.Status.failure)
        }
    }
}

/// What a tool call did: the command (or the arguments), the diff, and the output, each in a box
/// with a copy button.
struct ToolCallDetail: View {
    let call: LocalToolCallEntry

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let command = call.arguments["command"]?.stringValue {
                CodeBlockView(code: command, language: "bash")
            } else if let line = Self.targetLine(call) {
                // Reads and searches: the path or the pattern says it all.
                Text(verbatim: line)
                    .font(WorkbenchTheme.Fonts.mono)
                    .foregroundStyle(WorkbenchTheme.tertiaryText)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
            } else if call.arguments != .null {
                CodeBlockView(code: LocalAgentStyle.prettyJSON(call.arguments), language: "json")
            }
            if let diff = call.diff {
                UnifiedDiffView(diff: diff)
            }
            if let output = call.result?.output, !output.isEmpty {
                ToolOutputBox(output: output, failed: call.hasFailed)
            }
        }
    }

    /// One line in place of the arguments for reads ("src/a.ts") and searches ("*.md  in src").
    static func targetLine(_ call: LocalToolCallEntry) -> String? {
        switch call.stepKind {
        case .read?:
            return call.path
        case .search?:
            guard let pattern = call.arguments["pattern"]?.stringValue ?? call.arguments["query"]?.stringValue else { return nil }
            guard let path = call.arguments["path"]?.stringValue, !path.isEmpty, path != "." else { return pattern }
            return "\(pattern)  ·  \(path)"
        default:
            return nil
        }
    }
}

/// A tool's output: monospaced, scrolling past a few hundred points, with a copy button.
struct ToolOutputBox: View {
    let output: String
    var failed = false
    @State private var copied = false

    /// Characters shown; the copy button copies all of it.
    static let shownLength = 4_000

    var body: some View {
        ZStack(alignment: .topTrailing) {
            ScrollView(.vertical) {
                Text(verbatim: String(output.prefix(Self.shownLength)))
                    .font(WorkbenchTheme.Fonts.mono)
                    .foregroundStyle(failed ? WorkbenchTheme.Status.failure : WorkbenchTheme.secondaryText)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(10)
                    .padding(.trailing, 24)
            }
            .frame(maxHeight: 240)
            .fixedSize(horizontal: false, vertical: true)
            Button {
                ChatPasteboard.copy(output)
                copied = true
                Task {
                    try? await Task.sleep(for: .seconds(1.5))
                    copied = false
                }
            } label: {
                Image(systemName: copied ? "checkmark" : "doc.on.doc")
                    .font(WorkbenchTheme.Fonts.rowIcon)
                    .contentTransition(.symbolEffect(.replace))
                    .frame(width: 22, height: 22)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(copied ? WorkbenchTheme.Status.success : WorkbenchTheme.tertiaryText)
            .help(copied ? Text("Copied") : Text("Copy"))
            .accessibilityLabel(copied ? Text("Copied") : Text("Copy"))
            .padding(4)
        }
        .background(RoundedRectangle(cornerRadius: WorkbenchTheme.Metrics.cornerRadius, style: .continuous).fill(WorkbenchTheme.fill.opacity(0.6)))
        .overlay(RoundedRectangle(cornerRadius: WorkbenchTheme.Metrics.cornerRadius, style: .continuous).strokeBorder(WorkbenchTheme.divider))
    }
}

/// Asks to run a tool; shows the diff for edits. Allow once / Always allow / Reject.
///
/// Reject alone ends the turn. "Reject with Note…" opens a field under the buttons: with text in
/// it, Reject (or ⌘↩) tells the agent what to do instead and the turn goes on; Esc closes it.
struct ApprovalCard: View {
    let entry: LocalApprovalEntry
    /// The decision, and for a rejection the note for the agent (nil when there is none).
    let respond: (LocalDecision, String?) -> Void

    @State private var composingNote = false
    @State private var note = ""
    @FocusState private var noteFocused: Bool

    private var feedback: String? { LocalApprovalsRespondParams.normalized(note) }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: entry.isPending ? "hand.raised.fill" : "checkmark.shield")
                    .foregroundStyle(entry.isPending ? WorkbenchTheme.Status.waiting : WorkbenchTheme.secondaryText)
                Text(verbatim: entry.approval.summary)
                    .font(WorkbenchTheme.Fonts.rowTitle)
                    .foregroundStyle(WorkbenchTheme.text)
                Spacer()
                TagChip(verbatim: entry.approval.tool, color: WorkbenchTheme.secondaryText, filled: false)
            }
            Text(verbatim: entry.approval.subject)
                .font(WorkbenchTheme.Fonts.mono)
                .foregroundStyle(WorkbenchTheme.secondaryText)
                .textSelection(.enabled)
            if let diff = entry.approval.diff, !diff.isEmpty {
                UnifiedDiffView(diff: diff, maxHeight: 260)
            }
            if let decision = entry.decision {
                Label {
                    Text(verbatim: decision == .allowOnce && entry.approval.isLasting ? String(localized: "Allowed") : LocalAgentStyle.decisionTitle(decision))
                } icon: {
                    Image(systemName: decision.allows ? "checkmark.circle.fill" : "xmark.circle.fill")
                        .foregroundStyle(decision.allows ? WorkbenchTheme.Status.success : WorkbenchTheme.Status.failure)
                }
                .font(WorkbenchTheme.Fonts.caption)
                .foregroundStyle(WorkbenchTheme.secondaryText)
            } else {
                buttons
                if composingNote {
                    noteField
                }
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(WorkbenchTheme.surface))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous)
            .strokeBorder(entry.isPending ? WorkbenchTheme.Status.waiting.opacity(0.6) : WorkbenchTheme.divider))
        .sceneBackdrop(slot: .approval)
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    private var buttons: some View {
        HStack(spacing: 8) {
            Button(entry.approval.isLasting ? "Allow" : "Allow Once") { respond(.allowOnce, nil) }
                .buttonStyle(WorkbenchFilledButtonStyle())
                // Return belongs to the note field while it is open.
                .keyboardShortcut(composingNote ? nil : .defaultAction)
            if let pattern = entry.approval.grantPattern {
                Button("Always Allow") { respond(.allowAlways, nil) }
                    .buttonStyle(WorkbenchOutlineButtonStyle())
                    .help(Text("Allows \(entry.approval.tool) on \(pattern) without asking again"))
            }
            Button(action: reject) {
                if feedback == nil {
                    Text("Reject")
                } else {
                    Text("Reject with Note")
                }
            }
            .buttonStyle(WorkbenchOutlineButtonStyle())
            .keyboardShortcut(composingNote ? KeyboardShortcut(.return, modifiers: .command) : nil)
            .help(feedback == nil
                  ? Text("Rejects this call and stops the turn")
                  : Text("Rejects this call; the agent continues with your note"))
            if !composingNote {
                Button {
                    withAnimation(.snappy(duration: 0.15)) { composingNote = true }
                    noteFocused = true
                } label: {
                    Label("Reject with Note…", systemImage: "text.bubble")
                        .font(WorkbenchTheme.Fonts.caption)
                }
                .buttonStyle(.ghost)
                .help(Text("Tell the agent what to do instead…"))
            }
            Spacer()
            if entry.approval.localOnly {
                Text("Confirm on this Mac")
                    .font(WorkbenchTheme.Fonts.caption)
                    .foregroundStyle(WorkbenchTheme.tertiaryText)
            }
        }
    }

    private var noteField: some View {
        VStack(alignment: .leading, spacing: 4) {
            TextField("Tell the agent what to do instead…", text: $note, axis: .vertical)
                .textFieldStyle(.plain)
                .font(WorkbenchTheme.Fonts.body)
                .lineLimit(1...5)
                .focused($noteFocused)
                .onSubmit { if feedback != nil { reject() } }
                .onExitCommand(perform: cancelNote)
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
                .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(WorkbenchTheme.fill))
                .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .strokeBorder(noteFocused ? Color.accentColor.opacity(0.6) : WorkbenchTheme.divider))
            HStack(spacing: 8) {
                if feedback == nil {
                    Text("Rejecting without a note stops the turn.")
                } else {
                    Text("The agent will continue with your note. ⌘↩ to send.")
                }
                Spacer()
                Button("Cancel", action: cancelNote)
                    .buttonStyle(.ghost)
                    .keyboardShortcut(.cancelAction)
            }
            .font(WorkbenchTheme.Fonts.caption)
            .foregroundStyle(WorkbenchTheme.tertiaryText)
        }
        .transition(.opacity)
    }

    private func reject() {
        respond(.reject, feedback)
    }

    private func cancelNote() {
        withAnimation(.snappy(duration: 0.15)) { composingNote = false }
        note = ""
        noteFocused = false
    }
}

/// A background task's result reported to this session (`<background-result>`): one compact row
/// with the subagent or task name, expandable to the result.
struct BackgroundResultRow: View {
    let result: LocalBackgroundResult
    /// The task, when the envelope names one this client knows.
    let task: LocalTaskInfo?
    let showTask: () -> Void
    @State private var expanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Button {
                    withAnimation(.snappy(duration: 0.15)) { expanded.toggle() }
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "tray.and.arrow.down")
                            .font(WorkbenchTheme.Fonts.rowIcon)
                            .foregroundStyle(statusColor)
                            .frame(width: 14)
                        Text("Background result")
                            .font(WorkbenchTheme.Fonts.toolTitle)
                            .foregroundStyle(WorkbenchTheme.text)
                        if let name = result.name ?? task?.title {
                            Text(verbatim: name)
                                .font(WorkbenchTheme.Fonts.mono)
                                .foregroundStyle(WorkbenchTheme.secondaryText)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                        if let status = result.status {
                            Text(verbatim: "· \(status)")
                                .font(WorkbenchTheme.Fonts.caption)
                                .foregroundStyle(WorkbenchTheme.tertiaryText)
                        }
                        Spacer(minLength: 4)
                        Image(systemName: "chevron.right")
                            .font(WorkbenchTheme.Fonts.chevron)
                            .foregroundStyle(WorkbenchTheme.tertiaryText)
                            .rotationEffect(.degrees(expanded ? 90 : 0))
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text("Background result"))
                .accessibilityValue(Text(verbatim: result.name ?? task?.title ?? ""))
                if task != nil {
                    Button("Show Task", action: showTask)
                        .buttonStyle(.ghost)
                        .font(WorkbenchTheme.Fonts.caption)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .hoverHighlight()
            if expanded {
                Group {
                    if result.body.isEmpty {
                        Text("No output")
                            .font(WorkbenchTheme.Fonts.caption)
                            .foregroundStyle(WorkbenchTheme.tertiaryText)
                    } else {
                        MarkdownView(text: result.body)
                            .textSelection(.enabled)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 10)
                .padding(.bottom, 8)
            }
        }
        .background(RoundedRectangle(cornerRadius: WorkbenchTheme.Metrics.cornerRadius).fill(WorkbenchTheme.fill.opacity(0.6)))
        .accessibilityElement(children: .contain)
    }

    private var statusColor: Color {
        switch result.status?.lowercased() {
        case "completed", "succeeded", "success", "ok", "done": return WorkbenchTheme.Status.success
        case "failed", "error", "lost", "timed_out", "timeout": return WorkbenchTheme.Status.failure
        case nil: return WorkbenchTheme.secondaryText
        default: return WorkbenchTheme.Status.waiting
        }
    }
}

/// The turn's recap, an optional question, and buttons that send their label as a message.
struct WrapUpBox: View {
    let wrapUp: LocalWrapUp
    let showsActions: Bool
    let send: (String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label {
                Text("Where things stand")
            } icon: {
                Image(systemName: "flag.checkered")
            }
            .font(WorkbenchTheme.Fonts.sectionLabel)
            .foregroundStyle(WorkbenchTheme.secondaryText)
            MarkdownView(text: wrapUp.recap)
            if let ask = wrapUp.ask {
                Text(verbatim: ask)
                    .font(.system(size: WorkbenchTheme.Fonts.Size.body, weight: .semibold))
                    .foregroundStyle(WorkbenchTheme.text)
            }
            if showsActions, !wrapUp.actions.isEmpty {
                HStack(spacing: 8) {
                    ForEach(Array(wrapUp.actions.enumerated()), id: \.offset) { index, action in
                        if index == 0 {
                            Button { send(action) } label: { Text(verbatim: action) }
                                .buttonStyle(WorkbenchFilledButtonStyle())
                        } else {
                            Button { send(action) } label: { Text(verbatim: action) }
                                .buttonStyle(WorkbenchOutlineButtonStyle())
                        }
                    }
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(WorkbenchTheme.fill))
    }
}

/// A turn's step list, inline where the turn wrote it, like the Claude app's plan: a bordered
/// card with one row per step. A finished step shows a check and how long it took, the step in
/// progress a live glyph and its ticking time, a pending step a dashed circle.
struct StepListCard: View {
    let list: LocalTodoList
    /// The turn is still running: the step in progress ticks.
    let isLive: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Steps")
                .font(WorkbenchTheme.Fonts.sectionLabel)
                .foregroundStyle(WorkbenchTheme.secondaryText)
                .padding(.horizontal, 14)
                .padding(.top, 11)
                .padding(.bottom, 5)
                .accessibilityHidden(true)
            ForEach(Array(list.items.enumerated()), id: \.offset) { index, item in
                StepListRow(item: item, list: list, index: index, isLive: isLive)
            }
        }
        .padding(.bottom, 7)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(WorkbenchTheme.surface))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(WorkbenchTheme.divider))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text("Steps"))
        .accessibilityValue(Text("\(list.completedCount) of \(list.items.count) steps done"))
    }
}

private struct StepListRow: View {
    let item: LocalTodoItem
    let list: LocalTodoList
    let index: Int
    let isLive: Bool

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            symbol
                .frame(width: 16)
            Text(verbatim: item.content)
                .font(WorkbenchTheme.Fonts.step)
                .foregroundStyle(item.status == .completed ? WorkbenchTheme.secondaryText : WorkbenchTheme.text)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            duration
                .font(WorkbenchTheme.Fonts.caption)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 5)
        .accessibilityElement(children: .combine)
        .accessibilityValue(Text(verbatim: statusTitle))
    }

    @ViewBuilder
    private var symbol: some View {
        switch item.status {
        case .completed:
            Image(systemName: "checkmark.circle")
                .font(WorkbenchTheme.Fonts.step)
                .foregroundStyle(WorkbenchTheme.secondaryText)
        case .inProgress:
            Image(systemName: "circle.dotted.circle")
                .font(WorkbenchTheme.Fonts.step.weight(.semibold))
                .foregroundStyle(WorkbenchTheme.Status.running)
                .symbolEffect(.pulse, isActive: isLive)
        case .pending, .unknown:
            Image(systemName: "circle.dashed")
                .font(WorkbenchTheme.Fonts.step)
                .foregroundStyle(WorkbenchTheme.tertiaryText)
        }
    }

    @ViewBuilder
    private var duration: some View {
        let timing = list.timings.indices.contains(index) ? list.timings[index] : LocalTodoStepTiming()
        switch item.status {
        case .completed:
            if let text = LocalDurationFormat.shown(list.duration(of: index, now: timing.finishedAt ?? 0)) {
                Text(verbatim: text)
                    .monospacedDigit()
                    .foregroundStyle(WorkbenchTheme.tertiaryText)
            }
        case .inProgress:
            if let start = timing.startedAt {
                if isLive {
                    ElapsedLabel(since: start)
                } else if let end = list.endedAt {
                    ElapsedLabel(since: start, until: end)
                }
            }
        case .pending, .unknown:
            EmptyView()
        }
    }

    private var statusTitle: String {
        switch item.status {
        case .completed: return String(localized: "Done")
        case .inProgress: return String(localized: "In progress")
        case .pending, .unknown: return String(localized: "Not started")
        }
    }
}

private struct LiveStreamRow: View {
    let stream: LocalLiveStream
    let state: LocalTranscriptState?
    /// When the thought began.
    var since: LocalMillis?
    @Environment(\.markdownStyle) private var markdownStyle

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if stream.key.agentPath.count > 1 { AgentTag(path: stream.key.agentPath) }
            if stream.key.channel == .reasoning {
                LiveReasoningRow(state: state, key: stream.key, since: since)
            } else if stream.settledLength > 0 {
                // The settled part renders the same on its own and is not parsed again while the
                // rest streams in; as far apart as the blocks inside one `MarkdownView`.
                VStack(alignment: .leading, spacing: markdownStyle.blockSpacing) {
                    MarkdownView(text: LocalProposedPlan.plain(String(stream.settledText))).equatable()
                    MarkdownView(text: LocalProposedPlan.plain(String(stream.unsettledText))).equatable()
                }
            } else {
                MarkdownView(text: LocalProposedPlan.plain(stream.text))
            }
        }
    }
}

private struct MarkerRow: View {
    let systemImage: String
    let text: String
    let detail: String?

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: systemImage)
            Text(verbatim: detail.map { "\(text) · \($0)" } ?? text)
        }
        .font(WorkbenchTheme.Fonts.caption)
        .foregroundStyle(WorkbenchTheme.tertiaryText)
    }
}

private struct CompactionMarker: View {
    let summary: String
    @State private var expanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Rectangle().fill(WorkbenchTheme.divider).frame(height: 1)
                Button {
                    expanded.toggle()
                } label: {
                    Label("Earlier messages summarized", systemImage: "rectangle.compress.vertical")
                        .font(WorkbenchTheme.Fonts.caption)
                }
                .buttonStyle(.ghost)
                .fixedSize()
                Rectangle().fill(WorkbenchTheme.divider).frame(height: 1)
            }
            if expanded {
                Text(verbatim: summary)
                    .font(WorkbenchTheme.Fonts.caption)
                    .foregroundStyle(WorkbenchTheme.secondaryText)
                    .frame(maxWidth: .infinity, alignment: .center)
            }
        }
    }
}

/// The daemon's note that a background task ended, split for one compact row (see `LocalTaskNote`).
typealias TaskNoteSummary = LocalTaskNote
extension LocalTaskNote { init(_ text: String) { self = LocalTaskNote.parse(text) } }

/// A background task ended: one line with its state, title and how it ended; the output folds
/// out on click. The session's tasks live in the side panel's Background Tasks tab.
private struct TaskNoteRow: View {
    let text: String
    let task: LocalTaskInfo?
    let select: () -> Void
    @State private var expanded = false

    var body: some View {
        let note = TaskNoteSummary(text)
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Button {
                    withAnimation(.snappy(duration: 0.15)) { expanded.toggle() }
                } label: {
                    HStack(spacing: 8) {
                        if let task {
                            StatusDot(LocalAgentStyle.color(task.state), size: 6)
                        } else {
                            Image(systemName: "bell")
                                .font(WorkbenchTheme.Fonts.rowIcon)
                                .foregroundStyle(WorkbenchTheme.tertiaryText)
                        }
                        Text(verbatim: task?.title ?? note.title ?? note.status)
                            .font(WorkbenchTheme.Fonts.caption)
                            .foregroundStyle(WorkbenchTheme.secondaryText)
                            .lineLimit(1)
                            .truncationMode(.tail)
                        if task != nil || note.title != nil {
                            Text(verbatim: task.map(Self.status) ?? note.status)
                                .font(WorkbenchTheme.Fonts.caption)
                                .foregroundStyle(task?.state == .failed ? WorkbenchTheme.Status.failure : WorkbenchTheme.tertiaryText)
                                .lineLimit(1)
                                .layoutPriority(-1)
                        }
                        if !note.detail.isEmpty {
                            Image(systemName: "chevron.right")
                                .font(WorkbenchTheme.Fonts.chevron)
                                .foregroundStyle(WorkbenchTheme.tertiaryText)
                                .rotationEffect(.degrees(expanded ? 90 : 0))
                        }
                        Spacer(minLength: 0)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(note.detail.isEmpty)
                .accessibilityLabel(Text(verbatim: task?.title ?? note.title ?? note.status))
                .accessibilityValue(Text(verbatim: note.status))
                if task != nil {
                    Button("Show Task", action: select)
                        .buttonStyle(.ghost)
                        .font(WorkbenchTheme.Fonts.caption)
                }
            }
            if expanded, !note.detail.isEmpty {
                Text(verbatim: note.detail)
                    .font(WorkbenchTheme.Fonts.mono)
                    .foregroundStyle(WorkbenchTheme.secondaryText)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.leading, 14)
            }
        }
        .padding(.horizontal, 2)
        .padding(.vertical, 2)
    }

    /// "Succeeded · 0s", "Failed · exit 1 · 3m 05s", in the app's language.
    static func status(_ task: LocalTaskInfo) -> String {
        var parts = [TaskBoardModel.stateTitle(task.state)]
        if let code = task.exitCode, code != 0 { parts.append(String(localized: "exit \(String(code))")) }
        if let runtime = TaskBoardModel.runtime(of: task, now: .now) { parts.append(TaskBoardModel.duration(runtime)) }
        return parts.joined(separator: " · ")
    }
}
#endif
