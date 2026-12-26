#if os(iOS)
import SwiftUI

/// One transcript row that is neither a step group nor a run of edits. The switch has no
/// `default`, so a new kind of row cannot be dropped silently.
struct RemoteTranscriptRow: View {
    let session: RemoteComputerSession
    let sessionId: LocalSessionID
    let item: LocalTranscriptItem
    let isLast: Bool
    let openDiff: (RemoteDiff) -> Void

    private var store: LocalAgentStore { session.store }

    var body: some View {
        switch item.kind {
        case let .message(source, text):
            message(source, text)
        case let .assistant(_, text):
            if let proposed = item.proposedPlan {
                VStack(alignment: .leading, spacing: 12) {
                    if !proposed.before.isEmpty { MarkdownView(text: proposed.before).textSelection(.enabled) }
                    RemoteProposedPlanCard(plan: proposed.plan)
                    if !proposed.after.isEmpty { MarkdownView(text: proposed.after).textSelection(.enabled) }
                }
            } else {
                MarkdownView(text: LocalProposedPlan.plain(text))
                    .textSelection(.enabled)
            }
        case let .reasoning(_, text):
            RemoteDisclosure(title: String(localized: "Thought"), symbol: "brain") {
                Text(verbatim: text).font(.footnote).foregroundStyle(.secondary)
            }
        case .tool(let call):
            RemoteDisclosure(title: RemoteTurnText.tool(call), symbol: "wrench.and.screwdriver", running: call.isRunning,
                             failed: call.hasFailed) {
                RemoteToolDetail(call: call, openDiff: openDiff)
            }
        case .approval(let entry):
            // A pending one is the card above the composer.
            if let decision = entry.decision {
                RemoteMarker(symbol: decision.allows ? "checkmark.circle" : "xmark.circle",
                             text: RemoteTurnText.decision(decision) + " · " + entry.approval.summary)
            }
        case let .turnFinished(_, outcome, wrapUp, _):
            VStack(alignment: .leading, spacing: DS.Spacing.s) {
                if let wrapUp {
                    wrapUpCard(wrapUp)
                } else if outcome != .completed {
                    RemoteMarker(symbol: "exclamationmark.circle", text: RemoteTurnText.outcome(outcome))
                }
            }
        case .plan(let list):
            RemoteStepListCard(list: list)
        case let .compacted(_, summary):
            RemoteDisclosure(title: String(localized: "Earlier messages summarized"), symbol: "rectangle.compress.vertical") {
                Text(verbatim: summary).font(.footnote).foregroundStyle(.secondary)
            }
        case .filesRestored:
            RemoteMarker(symbol: "arrow.uturn.backward", text: String(localized: "Files restored on the computer"))
        case let .taskNote(_, text):
            folded(text, symbol: "bell")
        case .error(let text):
            InlineBanner(verbatim: text)
        }
    }

    @ViewBuilder
    private func message(_ source: LocalMessageSource, _ text: String) -> some View {
        if let result = LocalBackgroundResult.parse(text) {
            RemoteDisclosure(title: [String(localized: "Background result"), result.name].compactMap { $0 }.joined(separator: " · "),
                             symbol: "tray.and.arrow.down") {
                MarkdownView(text: result.body.isEmpty ? String(localized: "No output") : result.body)
            }
        } else {
            switch source {
            case .user, .remoteUser:
                Text(verbatim: text)
                    .textSelection(.enabled)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 9)
                    .background(Color.accentColor.opacity(0.14), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                    .frame(maxWidth: .infinity, alignment: .trailing)
                    .padding(.leading, 48)
                    .accessibilityLabel(Text("You: \(text)"))
            case let .session(id, title):
                VStack(alignment: .leading, spacing: DS.Spacing.xs) {
                    Label("From \(store.session(id)?.title ?? title ?? String(id.prefix(8)))", systemImage: "arrow.turn.down.right")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                    Text(verbatim: text).textSelection(.enabled)
                }
                .padding(DS.Spacing.m)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: DS.Radius.card, style: .continuous))
            case .system, .unknown:
                if let notice = LocalSessionIdleNotice.parse(text) {
                    RemoteMarker(symbol: "gearshape", text: String(localized: "\(notice.title ?? String(localized: "a session")) finished its turn"))
                } else {
                    folded(text, symbol: "gearshape")
                }
            }
        }
    }

    /// One line; the output or the rest of the text folds out.
    @ViewBuilder
    private func folded(_ text: String, symbol: String) -> some View {
        let note = LocalTaskNote.parse(text)
        if note.detail.isEmpty {
            RemoteMarker(symbol: symbol, text: note.title ?? note.status)
        } else {
            RemoteDisclosure(title: note.title ?? note.status, symbol: symbol) {
                Text(verbatim: note.detail).font(.system(.caption, design: .monospaced)).foregroundStyle(.secondary).textSelection(.enabled)
            }
        }
    }

    private func wrapUpCard(_ wrapUp: LocalWrapUp) -> some View {
        VStack(alignment: .leading, spacing: DS.Spacing.s) {
            Label("Where things stand", systemImage: "flag.checkered")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.secondary)
            MarkdownView(text: wrapUp.recap)
            // The latest question and its buttons are pinned above the composer.
            if let ask = wrapUp.ask, !(isLast && !wrapUp.actions.isEmpty) {
                Text(verbatim: ask).fontWeight(.semibold)
            }
            if isLast, wrapUp.ask == nil, session.may(.send, in: sessionId) {
                ForEach(wrapUp.actions, id: \.self) { action in
                    Button(action) { store.send(action, to: sessionId) }
                        .buttonStyle(.bordered)
                }
            }
        }
        .padding(DS.Spacing.m)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: DS.Radius.card, style: .continuous))
    }
}

/// A quiet line between messages.
struct RemoteMarker: View {
    let symbol: String
    let text: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: symbol).accessibilityHidden(true)
            Text(verbatim: text).lineLimit(3)
        }
        .font(.footnote)
        .foregroundStyle(.secondary)
        .accessibilityElement(children: .combine)
    }
}

/// A one-line row that opens into its details.
struct RemoteDisclosure<Detail: View>: View {
    let title: String
    let symbol: String
    var running = false
    var failed = false
    var note: String?
    @ViewBuilder let detail: () -> Detail
    @State private var expanded = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.s) {
            Button {
                withAnimation(reduceMotion ? nil : .snappy(duration: 0.2)) { expanded.toggle() }
            } label: {
                HStack(spacing: DS.Spacing.s) {
                    Group {
                        if running {
                            ProgressView().controlSize(.small)
                        } else {
                            Image(systemName: failed ? "xmark.circle" : symbol)
                                .foregroundStyle(failed ? Color.red : Color.secondary)
                        }
                    }
                    .frame(minWidth: 20)
                    .accessibilityHidden(true)
                    Text(verbatim: title)
                        .lineLimit(typeSize.isAccessibilitySize ? 4 : 2)
                        .truncationMode(.middle)
                        .multilineTextAlignment(.leading)
                    if let note {
                        Text(verbatim: note).foregroundStyle(failed ? Color.red : Color.secondary).fixedSize()
                    }
                    Image(systemName: "chevron.right")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.tertiary)
                        .rotationEffect(.degrees(expanded ? 90 : 0))
                        .accessibilityHidden(true)
                }
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .frame(minHeight: 30)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(expanded ? Text("Expanded") : Text("Collapsed"))
            if expanded {
                detail()
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Quiet steps of a turn as one row, "Ran 3 commands".
struct RemoteStepGroupRow: View {
    let items: ArraySlice<LocalTranscriptItem>
    let previousAt: LocalMillis?
    let isLive: Bool
    let sessionTitle: (LocalSessionID) -> String?

    var body: some View {
        let group = LocalStepGroup(items: items, previousAt: previousAt)
        let running = isLive || group.isRunning
        RemoteDisclosure(title: running ? (group.liveLabel ?? String(localized: "Thinking")) : group.summary,
                         symbol: "square.stack", running: running, note: group.failureSummary) {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(group.steps) { step in
                    if step.id != group.steps.first?.id { Divider() }
                    stepRow(step)
                }
            }
            .padding(.horizontal, DS.Spacing.m)
            .background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: DS.Radius.control, style: .continuous))
        }
    }

    private func stepRow(_ step: LocalStepGroup.Step) -> some View {
        let title: String = if let sender = step.item.messageSender {
            String(localized: "From \(sessionTitle(sender.id) ?? sender.title ?? String(sender.id.prefix(8)))")
        } else {
            step.title(running: step.isRunning)
        }
        return RemoteDisclosure(title: title, symbol: Self.symbol(step.kind), running: step.isRunning, failed: step.hasFailed) {
            Group {
                if let call = step.call {
                    RemoteToolDetail(call: call, openDiff: { _ in })
                } else {
                    switch step.item.kind {
                    case .reasoning(_, let text), .message(_, let text), .taskNote(_, let text):
                        Text(verbatim: text).font(.footnote).foregroundStyle(.secondary).textSelection(.enabled)
                    default:
                        EmptyView()
                    }
                }
            }
            .padding(.bottom, DS.Spacing.s)
        }
        .padding(.vertical, DS.Spacing.xs)
    }

    static func symbol(_ kind: LocalStepKind) -> String {
        switch kind {
        case .message: "bubble.left"
        case .read: "doc.text"
        case .search: "magnifyingglass"
        case .command: "terminal"
        case .task: "bell"
        case .browse: "globe"
        case .computer: "macwindow"
        case .todo: "checklist"
        case .other: "wrench.and.screwdriver"
        case .thought: "brain"
        }
    }
}

/// The command and what it printed.
struct RemoteToolDetail: View {
    let call: LocalToolCallEntry
    let openDiff: (RemoteDiff) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.s) {
            if let subject = call.subject { RemoteCodeBox(text: subject) }
            if let output = call.result?.output, !output.isEmpty { RemoteCodeBox(text: output, secondary: true) }
            if let diff = call.diff, !diff.isEmpty {
                Button("View Changes") { openDiff(RemoteDiff(path: call.path ?? "", diff: diff)) }
                    .font(.footnote.weight(.medium))
                    .buttonStyle(.borderless)
            }
        }
    }
}

/// Monospaced text that scrolls within a bounded box.
struct RemoteCodeBox: View {
    let text: String
    var secondary = false
    var maxHeight: CGFloat = 180
    /// Longest text drawn; a phone does not need megabytes of output.
    private static let limit = 6_000

    var body: some View {
        let shown = text.count > Self.limit ? String(text.prefix(Self.limit)) + "\n…" : text
        let label = Text(verbatim: shown)
            .font(.footnote.monospaced())
            .foregroundStyle(secondary ? Color.secondary : Color.primary)
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(DS.Spacing.s)
        RemoteCappedScroll(maxHeight: maxHeight) { label }
        .background(Color(uiColor: .tertiarySystemFill), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }
}

/// The agent's step list.
struct RemoteStepListCard: View {
    let list: LocalTodoList

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.s) {
            HStack {
                Text("Steps").font(.footnote.weight(.semibold))
                Spacer()
                Text(verbatim: "\(list.completedCount)/\(list.items.count)").font(.footnote.monospacedDigit())
            }
            .foregroundStyle(.secondary)
            ForEach(Array(list.items.enumerated()), id: \.offset) { _, step in
                HStack(alignment: .firstTextBaseline, spacing: DS.Spacing.s) {
                    Image(systemName: step.status == .completed ? "checkmark.circle"
                          : step.status == .inProgress ? "circle.dotted.circle" : "circle.dashed")
                        .foregroundStyle(step.status == .inProgress ? Color.accentColor : Color.secondary)
                        .accessibilityHidden(true)
                    Text(verbatim: step.content)
                        .foregroundStyle(step.status == .completed ? Color.secondary : Color.primary)
                }
                .font(.subheadline)
                .accessibilityElement(children: .combine)
                .accessibilityValue(step.status == .completed ? Text("Done") : step.status == .inProgress ? Text("In progress") : Text("Not started"))
            }
        }
        .padding(DS.Spacing.m)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(RoundedRectangle(cornerRadius: DS.Radius.card, style: .continuous).strokeBorder(Color.primary.opacity(0.1)))
    }
}
#endif
