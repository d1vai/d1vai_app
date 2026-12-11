#if os(macOS)
import SwiftUI

/// Consecutive quiet steps of a turn (thinking, reads, searches, commands) as one summary row,
/// "Read 3 files, ran a command ›", collapsed by default. While the group is still growing it
/// shows the step in progress with a spinner. Expanded, it lists one compact row per step in a
/// bordered card; each row opens to the step's detail. Failed steps stay visible when collapsed.
struct StepGroupRow: View {
    let items: ArraySlice<LocalTranscriptItem>
    /// Time of the row before the group, for how long a leading thought took.
    let previousAt: LocalMillis?
    /// The group ends the transcript and its turn is still running.
    let isLive: Bool
    /// The session, for the computer-use card; nil leaves the card out.
    var sessionId: LocalSessionID? = nil
    /// Title of a session by id, for the session bus tools' rows.
    let sessionTitle: (LocalSessionID) -> String?
    @State private var expanded = false

    var body: some View {
        let group = LocalStepGroup(items: items, previousAt: previousAt)
        let running = isLive || group.isRunning
        let failed = group.failedSteps
        VStack(alignment: .leading, spacing: 6) {
            if let first = items.first, first.isFromSubagent {
                AgentTag(path: first.agentPath)
            }
            if let sessionId, group.counts[.computer] != nil {
                ComputerUseCard(sessionId: sessionId, steps: group.steps.filter { $0.kind == .computer }, isLive: running)
            }
            summaryButton(group, running: running)
            if expanded {
                StepCard(steps: group.steps, sessionTitle: sessionTitle)
                    .transition(.opacity)
            } else if !failed.isEmpty {
                StepCard(steps: failed, sessionTitle: sessionTitle)
            }
        }
    }

    private func summaryButton(_ group: LocalStepGroup, running: Bool) -> some View {
        let label = running ? (group.liveLabel ?? group.summary) : group.summary
        return Button {
            withAnimation(.snappy(duration: 0.15)) { expanded.toggle() }
        } label: {
            HStack(spacing: 6) {
                if running {
                    ProgressView().controlSize(.mini)
                }
                Text(verbatim: label)
                    .foregroundStyle(WorkbenchTheme.secondaryText)
                    .lineLimit(1)
                    .truncationMode(.middle)
                if let failure = group.failureSummary {
                    Text(verbatim: "· \(failure)")
                        .foregroundStyle(WorkbenchTheme.Status.failure)
                }
                Image(systemName: "chevron.right")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(WorkbenchTheme.tertiaryText)
                    .rotationEffect(.degrees(expanded ? 90 : 0))
            }
            .font(.system(size: 13))
            .padding(.vertical, 2)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(verbatim: running ? label : group.fullSummary))
        .accessibilityValue(expanded ? Text("Expanded") : Text("Collapsed"))
        .help(Text(verbatim: group.fullSummary))
    }
}

/// The steps of a group in a rounded, bordered card, separated by hairlines.
private struct StepCard: View {
    let steps: [LocalStepGroup.Step]
    let sessionTitle: (LocalSessionID) -> String?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(steps.enumerated()), id: \.element.id) { index, step in
                if index > 0 {
                    Rectangle().fill(WorkbenchTheme.divider).frame(height: 1)
                }
                StepRow(step: step, sessionTitle: sessionTitle)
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
    @State private var expanded = false

    private var title: String {
        if let bus = step.call?.sessionBus { return LocalAgentStyle.busTitle(bus, sessionTitle: sessionTitle) }
        return step.title(running: step.isRunning)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                withAnimation(.snappy(duration: 0.15)) { expanded.toggle() }
            } label: {
                HStack(spacing: 8) {
                    icon.frame(width: 14)
                    Text(verbatim: title)
                        .font(.system(size: 12))
                        .foregroundStyle(step.hasFailed ? WorkbenchTheme.Status.failure : WorkbenchTheme.text)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Spacer(minLength: 4)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 9, weight: .semibold))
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
                .font(.system(size: 11))
                .foregroundStyle(WorkbenchTheme.tertiaryText)
        }
    }

    private static func symbol(_ kind: LocalStepKind) -> String {
        switch kind {
        case .read: return "doc.text"
        case .search: return "magnifyingglass"
        case .command: return "terminal"
        case .browse: return "globe"
        case .computer: return "macwindow.on.rectangle"
        case .todo: return "checklist"
        case .other: return "wrench.and.screwdriver"
        case .thought: return "brain"
        }
    }
}
#endif
