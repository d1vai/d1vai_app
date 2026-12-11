#if os(macOS)
import SwiftUI

/// One task: state, kind, title, origin tags, runtime or exit code, ports, CPU and memory,
/// who it wakes, and its actions.
struct TaskRowView: View {
    @Environment(AppRouter.self) private var router
    let store: LocalAgentStore
    let task: LocalTaskInfo
    /// The narrow layout of the workbench's Tasks pane.
    let compact: Bool
    var showsSessionTag = true
    let isSelected: Bool
    let select: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            StatusDot(LocalAgentStyle.color(task.state), active: task.state == .running)
                .help(Text(verbatim: TaskBoardModel.stateTitle(task.state)))
            Image(systemName: TaskBoardModel.kindSymbol(task.kind))
                .font(.system(size: 12))
                .foregroundStyle(WorkbenchTheme.secondaryText)
                .frame(width: 16)
                .help(Text(verbatim: TaskBoardModel.kindTitle(task.kind)))
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: task.title)
                    .font(WorkbenchTheme.Fonts.rowTitle)
                    .foregroundStyle(task.state.isTerminal ? WorkbenchTheme.secondaryText : WorkbenchTheme.text)
                    .lineLimit(1)
                HStack(spacing: 4) {
                    if showsSessionTag {
                        SessionTag(session: store.session(task.origin.sessionId), sessionId: task.origin.sessionId, action: openSession)
                    }
                    AgentTag(path: task.origin.agentPath)
                    if task.lifetime == .pinned {
                        Image(systemName: "pin.fill")
                            .font(.system(size: 9))
                            .foregroundStyle(WorkbenchTheme.tertiaryText)
                            .help(Text("Pinned: kept after its session ends"))
                    }
                    if compact { ports }
                }
            }
            Spacer(minLength: 8)
            if !compact {
                ports
                resources
                    .frame(width: 112, alignment: .trailing)
            }
            Group {
                // Only a running task's clock ticks; finished and queued rows do not redraw every second.
                if TaskBoardModel.statusTicks(task) {
                    TimelineView(.periodic(from: .now, by: 1)) { context in
                        statusLabel(now: context.date)
                    }
                } else {
                    statusLabel(now: .now)
                }
            }
            .frame(width: compact ? 58 : 70, alignment: .trailing)
            if !compact {
                Image(systemName: wakeSymbol)
                    .font(.system(size: 11))
                    .foregroundStyle(WorkbenchTheme.tertiaryText)
                    .frame(width: 16)
                    .help(Text(verbatim: TaskBoardModel.wakeText(task.wake, sessions: store.directory.byId)))
            }
            actions
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .contentShape(Rectangle())
        .hoverHighlight(selected: isSelected)
        .onTapGesture(perform: select)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text(verbatim: "\(task.title), \(TaskBoardModel.stateTitle(task.state))"))
    }

    private func statusLabel(now: Date) -> some View {
        Text(verbatim: TaskBoardModel.statusText(task, now: now))
            .font(WorkbenchTheme.Fonts.caption.monospacedDigit())
            .foregroundStyle(task.state == .failed ? WorkbenchTheme.Status.failure : WorkbenchTheme.secondaryText)
    }

    private func openSession() {
        store.selectedSessionId = task.origin.sessionId
        router.selection = .workbench
    }

    private var wakeSymbol: String {
        switch task.wake {
        case .none: return "bell.slash"
        default: return "bell"
        }
    }

    @ViewBuilder
    private var ports: some View {
        ForEach(task.ports, id: \.self) { port in
            TagChip(verbatim: ":\(port)", color: WorkbenchTheme.accent, systemImage: "arrow.up.right") {
                LocalAgentStyle.openPort(port)
            }
            .help(Text(verbatim: "http://localhost:\(port)"))
        }
    }

    @ViewBuilder
    private var resources: some View {
        if task.state.isActive, task.pid != nil {
            HStack(spacing: 8) {
                Text(verbatim: TaskBoardModel.cpu(task.cpu))
                Text(verbatim: TaskBoardModel.memory(task.rss))
            }
            .font(WorkbenchTheme.Fonts.caption.monospacedDigit())
            .foregroundStyle(WorkbenchTheme.tertiaryText)
            .help(Text("CPU and memory of the task's processes"))
        }
    }

    private var actions: some View {
        Menu {
            if task.state.isActive {
                Button("Stop", systemImage: "stop.fill") { store.stopTask(task.id) }
            }
            Button("Restart", systemImage: "arrow.clockwise") { store.restartTask(task.id) }
            if task.lifetime == .pinned {
                Button("Unpin", systemImage: "pin.slash") { store.setPinned(false, taskId: task.id) }
            } else {
                Button("Pin", systemImage: "pin") { store.setPinned(true, taskId: task.id) }
            }
            Button("Show Output", systemImage: "text.alignleft") {
                store.selectedTaskId = task.id
                if compact { router.selection = .tasks }
            }
            Divider()
            Button("Open Session", systemImage: "bubble.left.and.bubble.right", action: openSession)
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(WorkbenchTheme.secondaryText)
                .frame(width: 22, height: 22)
                .contentShape(Rectangle())
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help(Text("Task actions"))
    }
}
#endif
