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

    /// Lists finished tasks older than `TaskBoardModel.recentWindow` too.
    @State private var showsEarlier = false
    /// Bumped every half hour so finished tasks leave the recent window on an idle page; the
    /// window is otherwise evaluated whenever the task list changes or the page appears.
    @State private var clockTick = 0

    @State private var showsSchedules = false

    var body: some View {
        VStack(spacing: 0) {
            Picker("Section", selection: $showsSchedules) {
                Text("Tasks").tag(false)
                Text("Scheduled").tag(true)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            .padding(.vertical, DS.Spacing.s)
            if showsSchedules {
                SchedulesView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            } else {
                board
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .sceneBackdrop(slot: .tasks)
        .navigationTitle(Text("Background Tasks"))
        .task { environment.localAgent.connect(launchDaemon: true) }
        .onChange(of: environment.localAgent.schedules.draft, initial: true) { _, draft in
            if draft != nil { showsSchedules = true }
        }
    }

    @ViewBuilder private var board: some View {
        let store = environment.localAgent
        let sessions = store.sessions
        let _ = clockTick
        let page = TaskBoardModel.page(tasks: store.tasks, sessions: sessions, filter: filter, grouping: grouping,
                                       now: Date(), showsEarlier: showsEarlier, keeping: store.selectedTaskId)
        let groups = page.groups
        HSplitView {
            VStack(spacing: 0) {
                TaskFilterBar(filter: $filter, grouping: $grouping, sessions: sessions)
                Rectangle().fill(WorkbenchTheme.divider).frame(height: 1)
                if groups.isEmpty {
                    PaneEmptyState(systemImage: "checklist",
                                   text: filter.isActive ? Text("No tasks match these filters.")
                                       : page.earlierCount > 0 ? Text("No tasks in the last 24 hours.")
                                       : Text("Dev servers, builds, tests and subagents started by local sessions show up here."))
                    if page.earlierCount > 0 {
                        earlierToggle(page.earlierCount)
                            .frame(maxWidth: .infinity)
                    }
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
                            if page.earlierCount > 0 {
                                earlierToggle(page.earlierCount)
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
        .task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(30 * 60))
                clockTick &+= 1
            }
        }
    }

    /// The quiet row under the list that shows or hides finished tasks older than the window.
    private func earlierToggle(_ count: Int) -> some View {
        Button {
            showsEarlier.toggle()
        } label: {
            showsEarlier ? Text("Hide \(count) earlier finished") : Text("Show \(count) earlier finished")
        }
        .font(WorkbenchTheme.Fonts.caption)
        .foregroundStyle(WorkbenchTheme.tertiaryText)
        .buttonStyle(.ghost)
        .help(Text("Finished tasks that ended more than 24 hours ago"))
    }
}

/// Session, kind, state and port filters, grouping, and search. One row when it fits; on a
/// narrow pane search and grouping move to a second row instead of being squeezed (a squeezed
/// row used to shrink the search field to an empty box and stack "Has Ports" into a tall column
/// with only its icon visible above the row).
struct TaskFilterBar: View {
    @Binding var filter: TaskFilter
    @Binding var grouping: TaskGrouping
    let sessions: [LocalSessionInfo]

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 6) {
                filters
                Spacer(minLength: 8)
                searchField
                groupingPicker
            }
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    filters
                    Spacer(minLength: 0)
                }
                HStack(spacing: 6) {
                    searchField
                    groupingPicker
                }
            }
        }
        .padding(.horizontal, DS.Spacing.m)
        .padding(.vertical, DS.Spacing.s)
    }

    @ViewBuilder private var filters: some View {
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
                .lineLimit(1)
        }
        .toggleStyle(.button)
        .buttonStyle(.ghost)
        .fixedSize()
    }

    private var searchField: some View {
        TextField("Search", text: $filter.search)
            .textFieldStyle(.roundedBorder)
            .frame(minWidth: 120, idealWidth: 180, maxWidth: 180)
    }

    private var groupingPicker: some View {
        Picker(selection: $grouping) {
            Text("By Session").tag(TaskGrouping.session)
            Text("By Kind").tag(TaskGrouping.kind)
            Text("No Groups").tag(TaskGrouping.none)
        } label: {
            Text("Group tasks")
        }
        .labelsHidden()
        .fixedSize()
        .help(Text("Group tasks"))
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
