#if os(macOS)
import AppKit
import SwiftUI

/// The local workbench: sessions on the left, the selected session's transcript and composer in
/// the middle, and Changes / Terminal / Tasks panes on the right.
struct WorkbenchView: View {
    @Environment(AppEnvironment.self) private var environment

    var body: some View {
        let store = environment.localAgent
        HSplitView {
            WorkbenchSidebar(store: store)
                .frame(minWidth: 200, idealWidth: 240, maxWidth: 340, maxHeight: .infinity)
            Group {
                if let session = store.selectedSession {
                    WorkbenchSessionView(store: store, session: session)
                } else {
                    WorkbenchEmptyState(store: store)
                }
            }
            .frame(minWidth: 380, maxWidth: .infinity, maxHeight: .infinity)
            if let session = store.selectedSession {
                WorkbenchInspector(store: store, session: session)
                    .frame(minWidth: 260, idealWidth: 320, maxWidth: 480, maxHeight: .infinity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .sceneBackdrop(slot: .workbench)
        .navigationTitle(Text("Local Workbench"))
        .task { store.connect(launchDaemon: true) }
    }
}

/// Shown before a session is chosen, or while the daemon is not reachable.
private struct WorkbenchEmptyState: View {
    let store: LocalAgentStore

    var body: some View {
        VStack(spacing: DS.Spacing.m) {
            Image(systemName: "laptopcomputer")
                .font(.system(size: 34))
                .foregroundStyle(WorkbenchTheme.tertiaryText)
            if store.connection.isConnected {
                Text("Pick a session, or start one in a folder on this Mac.")
                    .font(WorkbenchTheme.Fonts.body)
                    .foregroundStyle(WorkbenchTheme.secondaryText)
            } else {
                Text(verbatim: LocalAgentStyle.connectionTitle(store.connection))
                    .font(WorkbenchTheme.Fonts.body)
                    .foregroundStyle(WorkbenchTheme.secondaryText)
            }
        }
        .multilineTextAlignment(.center)
        .padding(DS.Spacing.xl)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - Sidebar

/// Session list, drawn flat like the yuyan sidebar: no system row backgrounds.
struct WorkbenchSidebar: View {
    let store: LocalAgentStore
    @State private var pickingFolder = false

    var body: some View {
        List {
            SidebarActionRow("New Local Session", icon: "plus", muted: true) { pickingFolder = true }
                .workbenchRowChrome()
            SidebarSectionHeader("Sessions") {
                Text(verbatim: "\(store.sessions.count)").font(WorkbenchTheme.Fonts.caption)
            }
            .workbenchRowChrome()
            ForEach(store.sessions) { session in
                WorkbenchSessionRow(session: session,
                                    pendingApprovals: store.transcript(for: session.id).pendingApprovals.count,
                                    runningTasks: store.board.tasks(of: session.id).filter { $0.state.isActive }.count,
                                    isSelected: store.selectedSessionId == session.id) {
                    store.selectedSessionId = session.id
                }
                .contextMenu {
                    Button("Show in Finder") {
                        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: session.cwd)])
                    }
                    Divider()
                    Button("Archive Session") { store.archive(session.id) }
                }
                .workbenchRowChrome()
            }
        }
        .listStyle(.sidebar)
        .scrollContentBackground(.hidden)
        .background(WorkbenchTheme.sidebar)
        .environment(\.defaultMinListRowHeight, WorkbenchTheme.Metrics.sidebarRowHeight)
        .safeAreaInset(edge: .bottom, spacing: 0) { connectionFooter }
        .fileImporter(isPresented: $pickingFolder, allowedContentTypes: [.folder]) { result in
            guard case .success(let folder) = result else { return }
            // Same flow as Open Folder: remembered with a bookmark, so it shows up under recents.
            RecentFolders().remember(folder)
            Task { await store.createSession(in: folder) }
        }
    }

    private var connectionFooter: some View {
        HStack(spacing: 6) {
            StatusDot(store.connection.isConnected ? WorkbenchTheme.Status.success : WorkbenchTheme.Status.waiting, size: 6)
            Text(verbatim: LocalAgentStyle.connectionTitle(store.connection))
                .font(WorkbenchTheme.Fonts.caption)
                .foregroundStyle(WorkbenchTheme.tertiaryText)
                .lineLimit(2)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, DS.Spacing.m)
        .padding(.vertical, DS.Spacing.s)
        .background(WorkbenchTheme.sidebar)
    }
}

/// One session: colour tag, title, folder, state.
private struct WorkbenchSessionRow: View {
    let session: LocalSessionInfo
    let pendingApprovals: Int
    let runningTasks: Int
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                RoundedRectangle(cornerRadius: 1.5)
                    .fill(WorkbenchTheme.sessionColor(session.color))
                    .frame(width: 3, height: 26)
                VStack(alignment: .leading, spacing: 1) {
                    Text(verbatim: session.title)
                        .font(WorkbenchTheme.Fonts.sidebarRow)
                        .foregroundStyle(WorkbenchTheme.sidebarText)
                        .lineLimit(1)
                    Text(verbatim: (session.cwd as NSString).lastPathComponent)
                        .font(WorkbenchTheme.Fonts.caption)
                        .foregroundStyle(WorkbenchTheme.tertiaryText)
                        .lineLimit(1)
                }
                Spacer(minLength: 4)
                if pendingApprovals > 0 {
                    Image(systemName: "hand.raised.fill")
                        .font(.system(size: 10))
                        .foregroundStyle(WorkbenchTheme.Status.waiting)
                        .help(Text("Waiting for your approval"))
                }
                if runningTasks > 0 {
                    Text(verbatim: "\(runningTasks)")
                        .font(WorkbenchTheme.Fonts.chip)
                        .foregroundStyle(WorkbenchTheme.tertiaryText)
                        .help(Text("Background tasks running"))
                }
                StatusDot(LocalAgentStyle.color(session.state), active: session.state == .running, size: 7)
                    .help(Text(verbatim: LocalAgentStyle.title(session.state)))
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 3)
            .frame(minHeight: WorkbenchTheme.Metrics.sidebarRowHeight)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .hoverHighlight(selected: isSelected)
        .accessibilityElement(children: .combine)
        .accessibilityValue(Text(verbatim: LocalAgentStyle.title(session.state)))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

// MARK: - Session

/// Transcript and composer of one session.
struct WorkbenchSessionView: View {
    let store: LocalAgentStore
    let session: LocalSessionInfo

    var body: some View {
        let transcript = store.transcript(for: session.id)
        VStack(spacing: 0) {
            header
            Rectangle().fill(WorkbenchTheme.divider).frame(height: 1)
            if let error = store.lastError {
                InlineBanner(verbatim: error)
                    .onTapGesture { store.lastError = nil }
                    .padding(DS.Spacing.s)
            }
            WorkbenchTranscriptView(store: store, session: session, transcript: transcript)
            WorkbenchComposer(store: store, session: session, isRunning: isRunning(transcript))
        }
    }

    private func isRunning(_ transcript: LocalTranscript) -> Bool {
        session.state == .running || session.state == .waiting || transcript.runningTurnId != nil
    }

    private var header: some View {
        HStack(spacing: DS.Spacing.s) {
            RoundedRectangle(cornerRadius: 2).fill(WorkbenchTheme.sessionColor(session.color)).frame(width: 4, height: 18)
            Text(verbatim: session.title)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(WorkbenchTheme.text)
                .lineLimit(1)
            TagChip(verbatim: LocalAgentStyle.title(session.state), color: LocalAgentStyle.color(session.state))
            Spacer()
            Text(verbatim: session.cwd)
                .font(WorkbenchTheme.Fonts.caption)
                .foregroundStyle(WorkbenchTheme.tertiaryText)
                .lineLimit(1)
                .truncationMode(.head)
            Button {
                NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: session.cwd)])
            } label: {
                Image(systemName: "folder")
            }
            .buttonStyle(.ghost)
            .help(Text("Show in Finder"))
        }
        .padding(.horizontal, DS.Spacing.l)
        .padding(.vertical, DS.Spacing.s)
    }
}
#endif
