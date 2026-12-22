#if os(macOS)
import SwiftUI

/// The menu bar icon: a bolt, a raised hand while an approval waits, and the number of active tasks.
struct BackgroundTasksMenuBarLabel: View {
    let center: SystemIntegrationCenter

    var body: some View {
        let model = center.menuBar
        Image(systemName: model.symbolName)
            .accessibilityLabel(Text("D1V background tasks"))
        if let badge = model.badgeText {
            Text(verbatim: badge)
        }
    }
}

/// The menu bar extra's window: every session's running background tasks and pending approvals.
struct BackgroundTasksMenuBarContent: View {
    let center: SystemIntegrationCenter
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        let model = center.menuBar
        VStack(alignment: .leading, spacing: 0) {
            header(model)
            Divider()
            if model.isEmpty {
                Text(center.snapshot.isConnected ? "No background tasks are running." : "The local agent is not running.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.vertical, 24)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        ForEach(model.groups) { group in
                            MenuBarSessionSection(center: center, group: group)
                        }
                    }
                    .padding(12)
                }
                .frame(maxHeight: 460)
            }
            Divider()
            footer
        }
        .frame(width: 380)
        .onAppear {
            center.openMainWindowAction = { [openWindow] in openWindow(id: "main") }
        }
    }

    private func header(_ model: MenuBarModel) -> some View {
        HStack {
            Text("Background Tasks").font(.headline)
            Spacer()
            if model.approvalCount > 0 {
                Label(String(localized: "\(model.approvalCount) waiting"), systemImage: "hand.raised.fill")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
            Text(String(localized: "\(model.activeTaskCount) running"))
                .font(.caption)
                .foregroundStyle(.secondary)
                .monospacedDigit()
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    private var footer: some View {
        HStack {
            Button("Open Workbench") { center.openWorkbench() }
            Button("All Tasks") { center.showBackgroundTasks() }
            Spacer()
            Button("New Session…") { center.newSession() }
        }
        .buttonStyle(.borderless)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }
}

private struct MenuBarSessionSection: View {
    let center: SystemIntegrationCenter
    let group: MenuBarSessionGroup

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Circle()
                    .fill(WorkbenchTheme.sessionColor(group.color ?? 11))
                    .frame(width: 8, height: 8)
                Button {
                    center.openSession(group.id)
                } label: {
                    Text(verbatim: group.label)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                }
                .buttonStyle(.plain)
                .disabled(!group.isKnown)
                .help(Text("Open this session"))
                Spacer()
                if !group.tasks.isEmpty {
                    Button("Stop All") { center.stopAllTasks(of: group.id) }
                        .buttonStyle(.borderless)
                        .font(.caption)
                        .help(Text("Stop all background tasks of this session"))
                }
            }
            ForEach(group.approvals) { pending in
                MenuBarApprovalRow(center: center, pending: pending)
            }
            ForEach(group.tasks) { task in
                MenuBarTaskRow(center: center, task: task)
            }
        }
    }
}

private struct MenuBarApprovalRow: View {
    let center: SystemIntegrationCenter
    let pending: SystemPendingApproval

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Label {
                Text(verbatim: pending.approval.summary.isEmpty ? pending.approval.tool : pending.approval.summary)
                    .lineLimit(2)
            } icon: {
                Image(systemName: "hand.raised.fill").foregroundStyle(.orange)
            }
            .font(.callout)
            if !pending.approval.subject.isEmpty {
                Text(verbatim: pending.approval.subject)
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .truncationMode(.middle)
            }
            HStack {
                Spacer()
                Button("Reject", role: .destructive) {
                    center.respond(approvalId: pending.id, in: pending.sessionId, with: .reject)
                }
                Button(pending.approval.isLasting ? "Allow" : "Allow Once") {
                    center.respond(approvalId: pending.id, in: pending.sessionId, with: .allowOnce)
                }
                .keyboardShortcut(.defaultAction)
            }
            .controlSize(.small)
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 6).fill(Color.orange.opacity(0.1)))
    }
}

private struct MenuBarTaskRow: View {
    let center: SystemIntegrationCenter
    let task: LocalTaskInfo

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: TaskBoardModel.kindSymbol(task.kind))
                .foregroundStyle(LocalAgentStyle.color(task.state))
                .frame(width: 16)
                .help(Text(verbatim: TaskBoardModel.kindTitle(task.kind)))
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: task.title)
                    .font(.callout)
                    .lineLimit(1)
                if TaskBoardModel.statusTicks(task) {
                    TimelineView(.periodic(from: .now, by: 1)) { context in
                        status(now: context.date)
                    }
                } else {
                    status(now: .now)
                }
                if !task.ports.isEmpty {
                    HStack(spacing: 4) {
                        ForEach(task.ports, id: \.self) { port in
                            Button {
                                center.openPort(port)
                            } label: {
                                Text(verbatim: ":\(port)")
                            }
                            .buttonStyle(.link)
                            .font(.caption.monospaced())
                            .help(Text(verbatim: "http://localhost:\(port)"))
                        }
                    }
                }
            }
            Spacer(minLength: 4)
            Button {
                center.stopTask(task.id)
            } label: {
                Image(systemName: "stop.circle")
            }
            .buttonStyle(.borderless)
            .help(Text("Stop"))
        }
    }

    private func status(now: Date) -> some View {
        HStack(spacing: 8) {
            if task.origin.agentPath.count > 1 {
                Text(verbatim: TaskBoardModel.agentLabel(task.origin.agentPath))
            }
            Text(verbatim: TaskBoardModel.statusText(task, now: now))
            if task.state == .running {
                Text(verbatim: TaskBoardModel.cpu(task.cpu))
                Text(verbatim: TaskBoardModel.memory(task.rss))
            }
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .monospacedDigit()
    }
}
#endif
