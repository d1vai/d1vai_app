#if os(macOS)
import AppKit
import SwiftUI

/// Right pane of the workbench: the session's file changes, a terminal, its tasks, and its side
/// chats (`/btw`).
struct WorkbenchInspector: View {
    enum Pane: String, CaseIterable, Identifiable {
        case changes, terminal, tasks, sideChat
        var id: String { rawValue }
    }

    let store: LocalAgentStore
    let session: LocalSessionInfo
    /// Chosen by the tabs in the window toolbar (`WorkbenchInspectorTabs`).
    @Binding var pane: Pane

    /// The Side Chat tab is offered while the session has side chats or one is being asked.
    static func showsSideChat(store: LocalAgentStore, sessionId: LocalSessionID) -> Bool {
        ComposerCenter.shared.openingSide.contains(sessionId) || !store.directory.sideSessions(of: sessionId).isEmpty
    }

    var body: some View {
        VStack(spacing: 0) {
            WorkbenchInspectorHeader(store: store, session: session, pane: $pane)
            Divider()
            Group {
                switch pane {
                case .changes: ChangesPane(changes: store.transcriptChanges(for: session.id))
                case .terminal: LocalTerminalPane(sessionId: session.id, cwd: session.cwd)
                case .tasks: SessionTasksPane(store: store, session: session)
                case .sideChat: SideChatPane(store: store, parent: session) { pane = .changes }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(WorkbenchTheme.sidebar)
        // Shells of sessions that were deleted go with them.
        .onChange(of: store.sessions.map(\.id)) { _, ids in LocalTerminalPool.keepOnly(Set(ids)) }
    }
}

/// The side panel's own header: its tabs, and the actions of the tab shown.
private struct WorkbenchInspectorHeader: View {
    let store: LocalAgentStore
    let session: LocalSessionInfo
    @Binding var pane: WorkbenchInspector.Pane

    var body: some View {
        let changes = store.transcriptChanges(for: session.id).count
        let tasks = store.board.tasks(of: session.id).count
        // Tabs share the panel's width and truncate rather than push the panel wider.
        HStack(spacing: 2) {
            tab(.changes, Text("Changes"), count: changes)
            tab(.terminal, Text("Terminal"))
            tab(.tasks, Text("Tasks"), count: tasks)
            if WorkbenchInspector.showsSideChat(store: store, sessionId: session.id) || pane == .sideChat {
                tab(.sideChat, Text("Side Chat"))
            }
        }
        .padding(2)
        .background(WorkbenchTheme.text.opacity(0.06), in: RoundedRectangle(cornerRadius: 7))
        .padding(.horizontal, DS.Spacing.s)
        .frame(maxWidth: .infinity, minHeight: 36, maxHeight: 36)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text("Side Panel"))
    }

    private func tab(_ value: WorkbenchInspector.Pane, _ title: Text, count: Int = 0) -> some View {
        let selected = pane == value
        return Button {
            pane = value
        } label: {
            HStack(spacing: 4) {
                title
                    .lineLimit(1)
                    .truncationMode(.tail)
                if count > 0 {
                    Text(verbatim: "\(count)")
                        .font(.system(size: 10, weight: .semibold).monospacedDigit())
                        .foregroundStyle(WorkbenchTheme.secondaryText)
                        .fixedSize()
                }
            }
            .font(.system(size: 12, weight: selected ? .semibold : .regular))
            .foregroundStyle(selected ? WorkbenchTheme.text : WorkbenchTheme.secondaryText)
            .padding(.horizontal, 6)
            .frame(minWidth: 0, maxWidth: .infinity, minHeight: 24)
            .background {
                if selected {
                    RoundedRectangle(cornerRadius: 5).fill(WorkbenchTheme.text.opacity(0.12))
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(title)
        .accessibilityAddTraits(selected ? [.isSelected] : [])
        .accessibilityValue(count > 0 ? Text(verbatim: "\(count)") : Text(verbatim: ""))
    }
}

/// Shows or hides the side panel, at the trailing end of the window toolbar. The panel's tabs
/// live in the panel itself.
struct WorkbenchInspectorTabs: View {
    @Binding var isVisible: Bool

    var body: some View {
        Button {
            withAnimation(.snappy(duration: 0.2)) { isVisible.toggle() }
        } label: {
            Image(systemName: "sidebar.trailing")
        }
        .help(isVisible ? Text("Hide Side Panel") : Text("Show Side Panel"))
        .accessibilityLabel(isVisible ? Text("Hide Side Panel") : Text("Show Side Panel"))
    }
}

/// Diffs from the session's file edits. A placeholder for the full Changes pane (revert, stage).
private struct ChangesPane: View {
    let changes: [LocalFileChange]

    var body: some View {
        if changes.isEmpty {
            PaneEmptyState(systemImage: "doc.badge.plus", text: Text("Files the agent edits show up here."))
        } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 8) {
                    ForEach(changes) { change in
                        ChangeRow(change: change)
                    }
                }
                .padding(DS.Spacing.s)
            }
        }
    }
}

private struct ChangeRow: View {
    let change: LocalFileChange
    @State private var expanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button {
                expanded.toggle()
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "doc.text").foregroundStyle(WorkbenchTheme.secondaryText)
                    Text(verbatim: (change.path as NSString).lastPathComponent)
                        .font(WorkbenchTheme.Fonts.rowTitle)
                        .foregroundStyle(WorkbenchTheme.text)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    let stats = change.stats
                    Text(verbatim: "+\(stats.added)").font(WorkbenchTheme.Fonts.chip).foregroundStyle(WorkbenchTheme.Status.success)
                    Text(verbatim: "−\(stats.removed)").font(WorkbenchTheme.Fonts.chip).foregroundStyle(WorkbenchTheme.Status.failure)
                }
                .padding(.horizontal, 6)
                .frame(minHeight: WorkbenchTheme.Metrics.sidebarRowHeight)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .hoverHighlight()
            .help(Text(verbatim: change.path))
            if expanded {
                UnifiedDiffView(diff: change.diff, maxHeight: 400)
            }
        }
    }
}

/// The session's background tasks, with "stop all".
private struct SessionTasksPane: View {
    @Environment(AppRouter.self) private var router
    let store: LocalAgentStore
    let session: LocalSessionInfo

    var body: some View {
        let tasks = TaskBoardModel.sorted(store.board.tasks(of: session.id))
        if tasks.isEmpty {
            PaneEmptyState(systemImage: "list.bullet.rectangle", text: Text("Commands and servers the agent starts show up here."))
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    HStack {
                        Text("\(tasks.filter { $0.state.isActive }.count) running")
                            .font(WorkbenchTheme.Fonts.sectionLabel)
                            .foregroundStyle(WorkbenchTheme.tertiaryText)
                        Spacer()
                        if tasks.contains(where: { $0.state.isActive }) {
                            Button("Stop All") { store.stopAllTasks(of: session.id) }
                                .buttonStyle(.ghost)
                                .font(WorkbenchTheme.Fonts.caption)
                        }
                    }
                    .padding(.horizontal, 6)
                    ForEach(tasks) { task in
                        TaskRowView(store: store, task: task, compact: true, showsSessionTag: false, isSelected: false) {
                            store.selectedTaskId = task.id
                            router.selection = .tasks
                        }
                    }
                }
                .padding(DS.Spacing.s)
            }
        }
    }
}

struct PaneEmptyState: View {
    let systemImage: String
    let text: Text

    var body: some View {
        VStack(spacing: DS.Spacing.s) {
            Image(systemName: systemImage)
                .font(.system(size: 22))
                .foregroundStyle(WorkbenchTheme.tertiaryText)
            text
                .font(WorkbenchTheme.Fonts.caption)
                .foregroundStyle(WorkbenchTheme.secondaryText)
                .multilineTextAlignment(.center)
        }
        .padding(DS.Spacing.l)
        .frame(maxWidth: .infinity)
        .padding(.top, DS.Spacing.xl)
    }
}
#endif
