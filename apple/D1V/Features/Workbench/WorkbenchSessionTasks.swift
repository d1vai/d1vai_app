#if os(macOS)
import SwiftUI

/// A session's background tasks split the way its side panel tab and the pill under the
/// transcript show them: what is still going, and what has ended.
struct SessionTaskSummary: Equatable {
    /// Queued, running or waiting, longest running first.
    let running: [LocalTaskInfo]
    /// Ended, most recently ended first.
    let finished: [LocalTaskInfo]

    init(_ tasks: [LocalTaskInfo]) {
        let sorted = TaskBoardModel.sorted(tasks)
        running = sorted.filter { $0.state.isActive }
        finished = sorted.filter { !$0.state.isActive }
            .sorted { ($0.endedAt ?? $0.createdAt) > ($1.endedAt ?? $1.createdAt) }
    }

    var failedCount: Int { finished.filter { $0.state == .failed || $0.state == .lost }.count }
    var isEmpty: Bool { running.isEmpty && finished.isEmpty }
}

/// "3 background tasks running" under the last message, while any of the session's tasks is
/// going. Opens the session's Background Tasks tab in the side panel.
struct BackgroundTasksPill: View {
    let store: LocalAgentStore
    let sessionId: LocalSessionID

    var body: some View {
        let running = store.board.tasks(of: sessionId).filter { $0.state.isActive }.count
        if running > 0 {
            Button {
                ComposerCenter.shared.showPane(.tasks, for: sessionId)
            } label: {
                Text("\(running) background tasks running")
                    .font(WorkbenchTheme.Fonts.caption)
                    .foregroundStyle(WorkbenchTheme.accent)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(Capsule().fill(WorkbenchTheme.accent.opacity(0.12)))
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .help(Text("Show the session's background tasks"))
            .frame(maxWidth: .infinity, alignment: .leading)
            .transition(.opacity)
        }
    }
}

/// The session's background tasks in the side panel: running ones as cards with a stop button,
/// finished ones folded under one line.
struct SessionTasksPane: View {
    @Environment(AppRouter.self) private var router
    let store: LocalAgentStore
    let session: LocalSessionInfo
    @State private var showsFinished = false

    var body: some View {
        let summary = SessionTaskSummary(store.board.tasks(of: session.id))
        if summary.isEmpty {
            PaneEmptyState(systemImage: "list.bullet.rectangle", text: Text("Commands and servers the agent starts show up here."))
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    if !summary.running.isEmpty {
                        HStack {
                            Text("Running \(summary.running.count)")
                                .font(WorkbenchTheme.Fonts.sectionLabel)
                                .foregroundStyle(WorkbenchTheme.tertiaryText)
                            Spacer()
                            if summary.running.count > 1 {
                                Button("Stop All") { store.stopAllTasks(of: session.id) }
                                    .buttonStyle(.ghost)
                                    .font(WorkbenchTheme.Fonts.caption)
                            }
                        }
                        .padding(.horizontal, 4)
                        ForEach(summary.running) { task in
                            RunningTaskCard(task: task, stop: { store.stopTask(task.id) }, open: { open(task) })
                        }
                    }
                    if !summary.finished.isEmpty {
                        finishedHeader(summary)
                            .padding(.top, summary.running.isEmpty ? 0 : 6)
                        if showsFinished {
                            VStack(spacing: 0) {
                                ForEach(summary.finished) { task in
                                    FinishedTaskRow(task: task) { open(task) }
                                }
                            }
                        }
                    }
                }
                .padding(DS.Spacing.s)
                .animation(.snappy(duration: 0.15), value: showsFinished)
            }
        }
    }

    private func finishedHeader(_ summary: SessionTaskSummary) -> some View {
        Button {
            showsFinished.toggle()
        } label: {
            HStack(spacing: 4) {
                Text("Finished \(summary.finished.count)")
                    .foregroundStyle(WorkbenchTheme.secondaryText)
                if summary.failedCount > 0 {
                    Text(verbatim: "·").foregroundStyle(WorkbenchTheme.tertiaryText)
                    Text("\(summary.failedCount) failed")
                        .foregroundStyle(WorkbenchTheme.Status.failure)
                }
                Image(systemName: "chevron.right")
                    .font(WorkbenchTheme.Fonts.chevron)
                    .foregroundStyle(WorkbenchTheme.tertiaryText)
                    .rotationEffect(.degrees(showsFinished ? 90 : 0))
                Spacer(minLength: 0)
            }
            .font(WorkbenchTheme.Fonts.caption)
            .padding(.horizontal, 4)
            .padding(.vertical, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text("Finished \(summary.finished.count)"))
        .accessibilityValue(showsFinished ? Text("Expanded") : Text("Collapsed"))
    }

    private func open(_ task: LocalTaskInfo) {
        store.selectedTaskId = task.id
        router.selection = .tasks
    }
}

/// A running task: its title, how long it has run, and a stop button.
private struct RunningTaskCard: View {
    let task: LocalTaskInfo
    let stop: () -> Void
    let open: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            VStack(alignment: .leading, spacing: 4) {
                Text(verbatim: task.title)
                    .font(WorkbenchTheme.Fonts.rowTitle)
                    .foregroundStyle(WorkbenchTheme.text)
                    .lineLimit(4)
                    .multilineTextAlignment(.leading)
                if let command = task.command, command != task.title {
                    Text(verbatim: command)
                        .font(WorkbenchTheme.Fonts.mono)
                        .foregroundStyle(WorkbenchTheme.tertiaryText)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            Spacer(minLength: 4)
            TimelineView(.periodic(from: .now, by: 1)) { context in
                Text(verbatim: TaskBoardModel.statusText(task, now: context.date))
                    .font(WorkbenchTheme.Fonts.caption.monospacedDigit())
                    .foregroundStyle(WorkbenchTheme.secondaryText)
            }
            Button(action: stop) {
                Image(systemName: "stop.fill")
                    .font(.system(size: 10))
                    .foregroundStyle(WorkbenchTheme.text)
                    .frame(width: 20, height: 20)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(Text("Stop"))
            .accessibilityLabel(Text("Stop"))
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: WorkbenchTheme.Metrics.cornerRadius).fill(WorkbenchTheme.fill.opacity(0.6)))
        .contentShape(Rectangle())
        .onTapGesture(perform: open)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text(verbatim: task.title))
    }
}

/// A finished task: one line with its state dot, title and how it ended.
private struct FinishedTaskRow: View {
    let task: LocalTaskInfo
    let open: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            StatusDot(LocalAgentStyle.color(task.state), size: 6)
            Text(verbatim: task.title)
                .font(WorkbenchTheme.Fonts.caption)
                .foregroundStyle(WorkbenchTheme.secondaryText)
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: 4)
            Text(verbatim: TaskBoardModel.statusText(task, now: .now))
                .font(WorkbenchTheme.Fonts.caption.monospacedDigit())
                .foregroundStyle(task.state == .failed ? WorkbenchTheme.Status.failure : WorkbenchTheme.tertiaryText)
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 5)
        .contentShape(Rectangle())
        .hoverHighlight()
        .onTapGesture(perform: open)
        .help(Text(verbatim: task.title))
    }
}
#endif
