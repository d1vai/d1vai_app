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
            Group {
                switch pane {
                case .changes: ChangesPane(changes: store.transcriptChanges(for: session.id))
                case .terminal: TerminalPlaceholderPane(cwd: session.cwd)
                case .tasks: SessionTasksPane(store: store, session: session)
                case .sideChat: SideChatPane(store: store, parent: session) { pane = .changes }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(WorkbenchTheme.sidebar)
    }
}

/// The inspector's tabs and its show/hide button, at the trailing end of the window toolbar.
struct WorkbenchInspectorTabs: View {
    @Binding var pane: WorkbenchInspector.Pane
    @Binding var isVisible: Bool
    var showsSideChat = false

    var body: some View {
        HStack(spacing: DS.Spacing.s) {
            if isVisible {
                Picker(selection: $pane) {
                    Text("Changes").tag(WorkbenchInspector.Pane.changes)
                    Text("Terminal").tag(WorkbenchInspector.Pane.terminal)
                    Text("Tasks").tag(WorkbenchInspector.Pane.tasks)
                    if showsSideChat || pane == .sideChat {
                        Text("Side Chat").tag(WorkbenchInspector.Pane.sideChat)
                    }
                } label: {
                    Text("Side Panel")
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
            }
            Button {
                withAnimation(.snappy(duration: 0.2)) { isVisible.toggle() }
            } label: {
                Image(systemName: "sidebar.trailing")
            }
            .help(isVisible ? Text("Hide Side Panel") : Text("Show Side Panel"))
            .accessibilityLabel(isVisible ? Text("Hide Side Panel") : Text("Show Side Panel"))
        }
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

/// Stands in for an embedded terminal in the session's folder.
private struct TerminalPlaceholderPane: View {
    let cwd: String

    var body: some View {
        VStack(spacing: DS.Spacing.m) {
            PaneEmptyState(systemImage: "terminal", text: Text("A terminal in this session's folder will appear here."))
            Button("Open in Terminal") {
                let folder = URL(fileURLWithPath: cwd, isDirectory: true)
                if let terminal = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Terminal") {
                    NSWorkspace.shared.open([folder], withApplicationAt: terminal, configuration: NSWorkspace.OpenConfiguration())
                }
            }
            .buttonStyle(WorkbenchOutlineButtonStyle())
            Spacer()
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
