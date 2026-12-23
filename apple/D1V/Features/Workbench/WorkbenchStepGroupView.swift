#if os(macOS)
import SwiftUI

/// Consecutive quiet steps of a turn (thinking, reads, searches, commands) as one summary row,
/// "Read 3 files, ran a command ›", collapsed by default. While the group is still growing it
/// shows the step in progress with a spinner. Expanded, it lists one compact row per step in a
/// bordered card; each row opens to the step's detail. Failures are counted in the collapsed summary.
struct StepGroupRow: View {
    let items: ArraySlice<LocalTranscriptItem>
    /// Time of the row before the group, for how long a leading thought took.
    let previousAt: LocalMillis?
    /// The group ends the transcript and its turn is still running.
    let isLive: Bool
    /// The transcript the live group is in: what the agent streams meanwhile.
    var state: LocalTranscriptState? = nil
    /// The session, for the computer-use card; nil leaves the card out.
    var sessionId: LocalSessionID? = nil
    /// Title of a session by id, for the session bus tools' rows.
    let sessionTitle: (LocalSessionID) -> String?
    /// Opens another session: the sender of a message step.
    var openSession: (LocalSessionID) -> Void = { _ in }
    /// The task a `task` step reports on, if the board still has it.
    var task: (LocalTaskID) -> LocalTaskInfo? = { _ in nil }
    var openTask: (LocalTaskID) -> Void = { _ in }
    @State private var expanded = false

    var body: some View {
        let group = LocalStepGroup(items: items, previousAt: previousAt)
        let phase = isLive ? state?.livePhase ?? .waiting : .waiting
        let running = (isLive && phase != .writing) || group.isRunning
        let thinking = running && phase == .thinking
        VStack(alignment: .leading, spacing: 6) {
            if let first = items.first, first.isFromSubagent {
                AgentTag(path: first.agentPath)
            }
            if let sessionId, group.counts[.computer] != nil {
                ComputerUseCard(sessionId: sessionId, steps: group.steps.filter { $0.kind == .computer }, isLive: running)
            }
            HStack(spacing: 8) {
                summaryButton(group, running: running, thinking: thinking)
                if let read = group.imageRead {
                    Spacer(minLength: 0)
                    StepImagePreview(url: read.url, sequence: read.id)
                        .id(read.id)
                }
            }
            if expanded {
                StepCard(steps: group.steps, sessionTitle: sessionTitle, openSession: openSession, task: task, openTask: openTask)
                    .transition(.opacity)
                if thinking, let state { LiveThoughtText(state: state, key: nil) }
            }
        }
    }

    /// While it runs, the line says what happens now: the running step, or "Thinking" while the
    /// model does. Finished, it sums the steps up. Its height never changes.
    private func summaryButton(_ group: LocalStepGroup, running: Bool, thinking: Bool) -> some View {
        let label = running ? (group.liveLabel ?? String(localized: "Thinking")) : group.summary
        let duration = running ? nil : LocalDurationFormat.shown(group.duration)
        return Button {
            withAnimation(.snappy(duration: 0.15)) { expanded.toggle() }
        } label: {
            if running {
                LiveLine(label: label, note: group.failureSummary, since: group.startedAt, expanded: expanded,
                         thought: thinking && !expanded ? state : nil)
            } else {
                HStack(spacing: 6) {
                    Text(verbatim: label)
                        .foregroundStyle(WorkbenchTheme.secondaryText)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if let failure = group.failureSummary {
                        Text(verbatim: "(\(failure))")
                            .foregroundStyle(WorkbenchTheme.secondaryText)
                            .fixedSize()
                    }
                    RowChevron(expanded: expanded)
                }
                .font(WorkbenchTheme.Fonts.step)
                .padding(.vertical, 2)
                .contentShape(Rectangle())
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(verbatim: running ? [label, group.failureSummary].compactMap { $0 }.joined(separator: ", ") : [group.fullSummary, duration].compactMap { $0 }.joined(separator: ", ")))
        .accessibilityValue(expanded ? Text("Expanded") : Text("Collapsed"))
        .help(Text(verbatim: [group.fullSummary, duration].compactMap { $0 }.joined(separator: " · ")))
    }
}

private struct StepImagePreview: View {
    let url: URL
    let sequence: UInt64
    @State private var image: NSImage?

    var body: some View {
        Group {
            if let image {
                Button {
                    ComposerQuickLook.shared.preview([url])
                } label: {
                    Image(nsImage: image).resizable().scaledToFit()
                        .frame(width: 22, height: 22).padding(2)
                        .background(.quaternary, in: RoundedRectangle(cornerRadius: 5))
                        .clipShape(RoundedRectangle(cornerRadius: 5))
                }
                .buttonStyle(.plain)
                .help(url.lastPathComponent)
                .accessibilityLabel(Text(verbatim: url.lastPathComponent))
            } else {
                Color.clear.frame(width: 0, height: 0)
            }
        }
        .task(id: url) {
            image = await ComposerThumbnails.shared.thumbnail(for: url, size: 26, revision: sequence)
        }
    }
}

/// A small animated mark in front of the step in progress.
struct LiveActivityIndicator: View {
    var body: some View {
        Image(systemName: "ellipsis")
            .font(.system(size: 13, weight: .bold))
            .foregroundStyle(WorkbenchTheme.Status.waiting)
            .symbolEffect(.variableColor.iterative.dimInactiveLayers, options: .repeating)
            .frame(width: 18, height: 14)
            .accessibilityHidden(true)
    }
}

/// Time since `since`, ticking every second ("42s", "3m 05s"); with `until`, a fixed duration.
/// Only this label is redrawn each second, not the rows around it.
struct ElapsedLabel: View {
    let since: LocalMillis
    var until: LocalMillis?

    var body: some View {
        Group {
            if let until {
                Text(verbatim: LocalDurationFormat.compact(until - since))
            } else {
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    Text(verbatim: LocalDurationFormat.compact(LocalDurationFormat.millis(context.date) - since))
                }
            }
        }
        .monospacedDigit()
        .foregroundStyle(WorkbenchTheme.tertiaryText)
        .lineLimit(1)
        .fixedSize()
    }
}

/// The steps of a group in a rounded, bordered card, separated by hairlines.
private struct StepCard: View {
    let steps: [LocalStepGroup.Step]
    let sessionTitle: (LocalSessionID) -> String?
    let openSession: (LocalSessionID) -> Void
    let task: (LocalTaskID) -> LocalTaskInfo?
    let openTask: (LocalTaskID) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(steps.enumerated()), id: \.element.id) { index, step in
                if index > 0 {
                    Rectangle().fill(WorkbenchTheme.divider).frame(height: 1)
                }
                StepRow(step: step, sessionTitle: sessionTitle, openSession: openSession, task: task, openTask: openTask)
            }
        }
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(WorkbenchTheme.surface))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(WorkbenchTheme.divider))
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
    }
}

/// One step: icon, "Read README.md", chevron; expands to the thinking text or the tool's detail.
private struct StepRow: View {
    let step: LocalStepGroup.Step
    let sessionTitle: (LocalSessionID) -> String?
    let openSession: (LocalSessionID) -> Void
    let task: (LocalTaskID) -> LocalTaskInfo?
    let openTask: (LocalTaskID) -> Void
    @State private var expanded = false

    private var title: String {
        if let sender = step.item.messageSender {
            let name = sessionTitle(sender.id) ?? sender.title ?? String(sender.id.prefix(8))
            return String(localized: "From \(name)")
        }
        if let bus = step.call?.sessionBus { return LocalAgentStyle.busTitle(bus, sessionTitle: sessionTitle) }
        return step.title(running: step.isRunning)
    }

    /// How long a finished tool call took, when a second or more.
    private var stepDuration: String? {
        guard let finishedAt = step.call?.finishedAt else { return nil }
        return LocalDurationFormat.shown(finishedAt - step.item.at)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                withAnimation(.snappy(duration: 0.15)) { expanded.toggle() }
            } label: {
                HStack(spacing: 8) {
                    icon.frame(width: 14)
                    Text(verbatim: title)
                        .font(WorkbenchTheme.Fonts.caption)
                        .foregroundStyle(step.hasFailed ? WorkbenchTheme.Status.failure : WorkbenchTheme.text)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Spacer(minLength: 4)
                    if let duration = stepDuration {
                        Text(verbatim: duration)
                            .font(WorkbenchTheme.Fonts.caption.monospacedDigit())
                            .foregroundStyle(WorkbenchTheme.tertiaryText)
                    }
                    Image(systemName: "chevron.right")
                        .font(WorkbenchTheme.Fonts.chevron)
                        .foregroundStyle(WorkbenchTheme.tertiaryText)
                        .rotationEffect(.degrees(expanded ? 90 : 0))
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .hoverHighlight(cornerRadius: 0)
            .accessibilityLabel(Text(verbatim: title))
            .accessibilityValue(expanded ? Text("Expanded") : Text("Collapsed"))
            .help(Text(verbatim: step.call?.subject ?? title))
            if expanded {
                detail
                    .padding(.horizontal, 10)
                    .padding(.bottom, 10)
                    .padding(.leading, 22)
            }
        }
    }

    @ViewBuilder
    private var detail: some View {
        if let call = step.call {
            ToolCallDetail(call: call)
        } else if let sender = step.item.messageSender, case .message(_, let text) = step.item.kind {
            VStack(alignment: .leading, spacing: 6) {
                Text(verbatim: text)
                    .font(WorkbenchTheme.Fonts.caption)
                    .foregroundStyle(WorkbenchTheme.text)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Button("Open this session") { openSession(sender.id) }
                    .buttonStyle(.ghost)
                    .font(WorkbenchTheme.Fonts.caption)
            }
        } else if case .taskNote(let taskId, let text) = step.item.kind {
            let note = LocalTaskNote.parse(text)
            VStack(alignment: .leading, spacing: 6) {
                Text(verbatim: note.status)
                    .font(WorkbenchTheme.Fonts.caption)
                    .foregroundStyle(step.hasFailed ? WorkbenchTheme.Status.failure : WorkbenchTheme.secondaryText)
                if !note.detail.isEmpty {
                    Text(verbatim: note.detail)
                        .font(WorkbenchTheme.Fonts.mono)
                        .foregroundStyle(WorkbenchTheme.secondaryText)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                if task(taskId) != nil {
                    Button("Show Task") { openTask(taskId) }
                        .buttonStyle(.ghost)
                        .font(WorkbenchTheme.Fonts.caption)
                }
            }
        } else if case .reasoning(_, let text) = step.item.kind {
            Text(verbatim: text)
                .font(WorkbenchTheme.Fonts.caption)
                .foregroundStyle(WorkbenchTheme.secondaryText)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    @ViewBuilder
    private var icon: some View {
        if step.isRunning {
            ProgressView().controlSize(.mini)
        } else if step.hasFailed {
            Image(systemName: step.call?.result?.status == .denied ? "hand.raised" : "xmark")
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(step.call?.result?.status == .denied ? WorkbenchTheme.Status.waiting : WorkbenchTheme.Status.failure)
        } else {
            Image(systemName: Self.symbol(step.kind))
                .font(WorkbenchTheme.Fonts.rowIcon)
                .foregroundStyle(WorkbenchTheme.tertiaryText)
        }
    }

    private static func symbol(_ kind: LocalStepKind) -> String {
        switch kind {
        case .message: return "bubble.left.and.bubble.right"
        case .read: return "doc.text"
        case .search: return "magnifyingglass"
        case .command: return "terminal"
        case .task: return "checkmark.circle"
        case .browse: return "globe"
        case .computer: return "macwindow.on.rectangle"
        case .todo: return "checklist"
        case .other: return "wrench.and.screwdriver"
        case .thought: return "brain"
        }
    }
}
#endif
