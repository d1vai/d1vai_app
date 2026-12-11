#if os(macOS)
import SwiftUI

/// The global background-tasks page: every task of every local session, grouped and filtered,
/// with a detail pane for the selected task.
struct BackgroundTasksView: View {
    @Environment(AppEnvironment.self) private var environment
    @State private var filter = TaskFilter()
    @State private var grouping: TaskGrouping = .session
    /// Groups whose finished tasks are shown; finished tasks are collapsed by default.
    @State private var expandedFinished: Set<TaskGroup.Key> = []

    var body: some View {
        let store = environment.localAgent
        let sessions = store.sessions
        let groups = TaskBoardModel.groups(tasks: store.tasks, sessions: sessions, filter: filter, grouping: grouping)
        HSplitView {
            VStack(spacing: 0) {
                TaskFilterBar(filter: $filter, grouping: $grouping, sessions: sessions)
                Rectangle().fill(WorkbenchTheme.divider).frame(height: 1)
                if groups.isEmpty {
                    PaneEmptyState(systemImage: "checklist",
                                   text: filter.isActive ? Text("No tasks match these filters.")
                                       : Text("Dev servers, builds, tests and subagents started by local sessions show up here."))
                    Spacer()
                } else {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 14) {
                            ForEach(groups) { group in
                                TaskGroupSection(store: store, group: group, grouping: grouping,
                                                 showsFinished: expandedFinished.contains(group.key)) {
                                    if expandedFinished.contains(group.key) {
                                        expandedFinished.remove(group.key)
                                    } else {
                                        expandedFinished.insert(group.key)
                                    }
                                }
                            }
                        }
                        .padding(DS.Spacing.l)
                    }
                }
            }
            .frame(minWidth: 520, maxWidth: .infinity, maxHeight: .infinity)
            if let taskId = store.selectedTaskId, let task = store.board[taskId] {
                TaskDetailView(store: store, task: task)
                    .frame(minWidth: 320, idealWidth: 400, maxWidth: 560, maxHeight: .infinity)
                    .background(WorkbenchTheme.sidebar)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .sceneBackdrop(slot: .tasks)
        .navigationTitle(Text("Background Tasks"))
        .task { store.connect(launchDaemon: true) }
    }
}

/// Session, kind, state and port filters, grouping, and search.
private struct TaskFilterBar: View {
    @Binding var filter: TaskFilter
    @Binding var grouping: TaskGrouping
    let sessions: [LocalSessionInfo]

    var body: some View {
        HStack(spacing: 6) {
            Menu {
                Button("All Sessions") { filter.sessionId = nil }
                Divider()
                ForEach(sessions) { session in
                    Button { filter.sessionId = session.id } label: { Text(verbatim: session.title) }
                }
            } label: {
                filterLabel(icon: "bubble.left.and.bubble.right",
                            text: filter.sessionId.map { id in TaskBoardModel.sessionTitle(id, sessions.first { $0.id == id }) }
                                ?? String(localized: "All Sessions"))
            }
            .menuStyle(.borderlessButton)
            .fixedSize()

            Menu {
                Button("All Kinds") { filter.kind = nil }
                Divider()
                ForEach(LocalTaskKind.allCases.filter { $0 != .unknown }, id: \.self) { kind in
                    Button { filter.kind = kind } label: {
                        Label { Text(verbatim: TaskBoardModel.kindTitle(kind)) } icon: { Image(systemName: TaskBoardModel.kindSymbol(kind)) }
                    }
                }
            } label: {
                filterLabel(icon: "square.grid.2x2", text: filter.kind.map(TaskBoardModel.kindTitle) ?? String(localized: "All Kinds"))
            }
            .menuStyle(.borderlessButton)
            .fixedSize()

            Menu {
                Button("All States") { filter.state = .all }
                Button("Active") { filter.state = .active }
                Button("Finished") { filter.state = .finished }
                Divider()
                ForEach([LocalTaskState.running, .waiting, .queued, .succeeded, .failed, .stopped, .lost], id: \.self) { state in
                    Button { filter.state = .state(state) } label: { Text(verbatim: TaskBoardModel.stateTitle(state)) }
                }
            } label: {
                filterLabel(icon: "circle.lefthalf.filled", text: stateLabel)
            }
            .menuStyle(.borderlessButton)
            .fixedSize()

            Toggle(isOn: $filter.hasPorts) {
                Label("Has Ports", systemImage: "network")
                    .font(WorkbenchTheme.Fonts.caption)
            }
            .toggleStyle(.button)
            .buttonStyle(.ghost)

            Spacer(minLength: 8)

            TextField("Search", text: $filter.search)
                .textFieldStyle(.roundedBorder)
                .frame(maxWidth: 180)

            Picker(selection: $grouping) {
                Text("By Session").tag(TaskGrouping.session)
                Text("By Kind").tag(TaskGrouping.kind)
                Text("No Groups").tag(TaskGrouping.none)
            } label: {
                EmptyView()
            }
            .labelsHidden()
            .fixedSize()
            .help(Text("Group tasks"))
        }
        .padding(.horizontal, DS.Spacing.m)
        .padding(.vertical, DS.Spacing.s)
    }

    private var stateLabel: String {
        switch filter.state {
        case .all: return String(localized: "All States")
        case .active: return String(localized: "Active")
        case .finished: return String(localized: "Finished")
        case .state(let state): return TaskBoardModel.stateTitle(state)
        }
    }

    private func filterLabel(icon: String, text: String) -> some View {
        Label { Text(verbatim: text) } icon: { Image(systemName: icon) }
            .font(WorkbenchTheme.Fonts.caption)
            .foregroundStyle(WorkbenchTheme.secondaryText)
    }
}

/// A group header (session tag with "stop all", or a kind) and its rows.
private struct TaskGroupSection: View {
    @Environment(AppRouter.self) private var router
    let store: LocalAgentStore
    let group: TaskGroup
    let grouping: TaskGrouping
    let showsFinished: Bool
    let toggleFinished: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 8) {
                switch group.key {
                case .session(let sessionId):
                    SessionTag(session: store.session(sessionId), sessionId: sessionId) {
                        store.selectedSessionId = sessionId
                        router.selection = .workbench
                    }
                case .kind(let kind):
                    Label { Text(verbatim: group.title) } icon: { Image(systemName: TaskBoardModel.kindSymbol(kind)) }
                        .font(WorkbenchTheme.Fonts.rowTitle)
                        .foregroundStyle(WorkbenchTheme.text)
                case .all:
                    Text(verbatim: group.title)
                        .font(WorkbenchTheme.Fonts.rowTitle)
                        .foregroundStyle(WorkbenchTheme.text)
                }
                Text("\(group.active.count) running")
                    .font(WorkbenchTheme.Fonts.caption)
                    .foregroundStyle(WorkbenchTheme.tertiaryText)
                Spacer()
                if let sessionId = group.sessionId, !group.active.isEmpty {
                    Button {
                        store.stopAllTasks(of: sessionId)
                    } label: {
                        Label("Stop All Tasks of This Session", systemImage: "stop.circle")
                            .font(WorkbenchTheme.Fonts.caption)
                    }
                    .buttonStyle(.ghost)
                }
            }
            .padding(.horizontal, 6)
            .padding(.bottom, 2)

            ForEach(group.active) { task in
                row(task)
            }
            if !group.finished.isEmpty {
                Button(action: toggleFinished) {
                    HStack(spacing: 6) {
                        Image(systemName: "chevron.right")
                            .font(.system(size: 9, weight: .semibold))
                            .rotationEffect(.degrees(showsFinished ? 90 : 0))
                        Text("\(group.finished.count) finished")
                    }
                    .font(WorkbenchTheme.Fonts.caption)
                }
                .buttonStyle(.ghost)
                .padding(.leading, 2)
                if showsFinished {
                    ForEach(group.finished) { task in
                        row(task)
                    }
                }
            }
        }
    }

    private func row(_ task: LocalTaskInfo) -> some View {
        TaskRowView(store: store, task: task, compact: false, showsSessionTag: grouping != .session,
                    isSelected: store.selectedTaskId == task.id) {
            store.selectedTaskId = task.id
        }
    }
}
#endif
