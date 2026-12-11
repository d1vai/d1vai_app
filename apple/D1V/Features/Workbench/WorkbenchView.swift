#if os(macOS)
import AppKit
import SwiftUI

/// The detail of the main window while a local session is selected in the sidebar: the session's
/// transcript and composer, with Changes / Terminal / Tasks on the right. Sessions themselves are
/// listed in the main sidebar (`LocalSessionsSidebarSections`).
struct WorkbenchView: View {
    @Environment(AppEnvironment.self) private var environment

    var body: some View {
        let store = environment.localAgent
        let showsNewSession = NewSessionCenter.shared.isPresented || (store.selectedSession == nil && store.connection.isConnected)
        Group {
            if showsNewSession {
                NewSessionPage(store: store)
            } else if let session = store.selectedSession {
                WorkbenchSessionDetail(store: store, session: session)
            } else {
                WorkbenchEmptyState(store: store)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .sceneBackdrop(slot: .workbench)
        .navigationTitle(showsNewSession ? Text("New Session") : store.selectedSession.map { Text(verbatim: $0.title) } ?? Text("Local Workbench"))
        .task { store.connect(launchDaemon: true) }
    }
}

/// Transcript and composer of one session, with the inspector on the right. Used by the main
/// window and by a session's own window.
struct WorkbenchSessionDetail: View {
    let store: LocalAgentStore
    let session: LocalSessionInfo

    @State private var pane: WorkbenchInspector.Pane = .changes
    @AppStorage("localWorkbench.inspectorVisible") private var inspectorVisible = true

    var body: some View {
        HSplitView {
            WorkbenchSessionView(store: store, session: session)
                .frame(minWidth: 380, maxWidth: .infinity, maxHeight: .infinity)
                .layoutPriority(1)
            if inspectorVisible {
                WorkbenchInspector(store: store, session: session, pane: $pane)
                    .frame(minWidth: 260, idealWidth: 320, maxWidth: 400, maxHeight: .infinity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // Slash commands (`/tasks`, `/btw` ...) ask for a pane: show it.
        .onChange(of: ComposerCenter.shared.paneRequest) { _, request in
            guard let request, request.sessionId == session.id else { return }
            pane = request.pane
            if !inspectorVisible { withAnimation(.snappy(duration: 0.2)) { inspectorVisible = true } }
        }
        .onChange(of: session.id) { _, _ in
            // Another session may have no side chats: fall back to Changes.
            if pane == .sideChat, !WorkbenchInspector.showsSideChat(store: store, sessionId: session.id) { pane = .changes }
        }
        // The session's title lives in the window toolbar, once: the window title itself is kept
        // for the Window menu and Mission Control but not drawn a second time.
        .toolbarTitleHidden()
        .toolbar {
            ToolbarItem(placement: .navigation) {
                // Its own identity per session, so an edit in progress never lands on the next one.
                WorkbenchSessionHeader(store: store, session: session, part: .title)
                    .id(session.id)
            }
            ToolbarItem { Spacer() }
            // One item, so the pieces share a row and give way in order as the window narrows.
            ToolbarItem(placement: .primaryAction) {
                ViewThatFits(in: .horizontal) {
                    trailing(showsAccessories: true)
                    trailing(showsAccessories: false)
                }
            }
        }
    }

    private func trailing(showsAccessories: Bool) -> some View {
        HStack(spacing: DS.Spacing.m) {
            if showsAccessories {
                WorkbenchSessionHeader(store: store, session: session, part: .accessories)
            }
            WorkbenchInspectorTabs(pane: $pane, isVisible: $inspectorVisible,
                                   showsSideChat: WorkbenchInspector.showsSideChat(store: store, sessionId: session.id))
        }
        .padding(.horizontal, 4)
    }
}

/// Shown before a session is chosen, when there is none yet, or while the daemon is not reachable.
private struct WorkbenchEmptyState: View {
    let store: LocalAgentStore
    @Environment(AppRouter.self) private var router
    @State private var pickingFolder = false

    var body: some View {
        Group {
            if !store.connection.isConnected {
                ContentUnavailableView {
                    Label {
                        Text(verbatim: LocalAgentStyle.connectionTitle(store.connection))
                    } icon: {
                        Image(systemName: "laptopcomputer")
                    }
                } description: {
                    Text("Sessions run in the local agent on this Mac.")
                }
            } else if store.sessions.isEmpty {
                ContentUnavailableView {
                    Label("No Sessions", systemImage: "bubble.left.and.text.bubble.right")
                } description: {
                    Text("Start a session in a folder on this Mac, or drop a folder on the sidebar.")
                } actions: {
                    Button("Open Folder…") { pickingFolder = true }
                        .buttonStyle(.borderedProminent)
                }
            } else {
                ContentUnavailableView("No Session Selected", systemImage: "sidebar.left",
                                       description: Text("Pick a session in the sidebar."))
            }
        }
        .fileImporter(isPresented: $pickingFolder, allowedContentTypes: [.folder]) { result in
            guard case .success(let folder) = result else { return }
            LocalSessionActions.start(in: folder, store: store, router: router)
        }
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
            if let error = store.lastError {
                InlineBanner(verbatim: error)
                    .onTapGesture { store.lastError = nil }
                    .padding(DS.Spacing.s)
            }
            WorkbenchTranscriptView(store: store, session: session, transcript: transcript)
            WorkbenchComposer(store: store, session: session, isRunning: isRunning(transcript))
        }
        // Files dropped anywhere on the session become attachments of its composer.
        .modifier(ComposerDropTarget(state: ComposerCenter.shared.state(for: session.id, store: store)))
    }

    private func isRunning(_ transcript: LocalTranscript) -> Bool {
        session.state == .running || session.state == .waiting || transcript.runningTurnId != nil
    }
}

/// Emoji and title (both editable), state, branch and folder of a session.
private struct WorkbenchSessionHeader: View {
    /// The header is split over the two ends of the toolbar.
    enum Part { case title, accessories }

    let store: LocalAgentStore
    let session: LocalSessionInfo
    let part: Part

    @State private var draft = ""
    @State private var pickingEmoji = false
    @FocusState private var titleFocused: Bool

    var body: some View {
        switch part {
        case .title: title
        case .accessories: accessories
        }
    }

    private var title: some View {
        HStack(spacing: DS.Spacing.s) {
            Button {
                pickingEmoji = true
            } label: {
                Text(verbatim: SessionSidebarModel.emoji(session))
                    .font(.system(size: 18))
                    .frame(width: 26, height: 26)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(Text("Change Emoji…"))
            .accessibilityLabel(Text("Change Emoji…"))
            .popover(isPresented: $pickingEmoji, arrowEdge: .bottom) {
                SessionEmojiPicker(current: session.emoji) { emoji in
                    store.setEmoji(emoji, for: session.id)
                    pickingEmoji = false
                }
            }
            TextField("Session Title", text: $draft)
                .textFieldStyle(.plain)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(WorkbenchTheme.text)
                .lineLimit(1)
                .focused($titleFocused)
                .onSubmit(commit)
                .onExitCommand {
                    draft = session.title
                    titleFocused = false
                }
                .onChange(of: session.title, initial: true) { _, title in
                    if !titleFocused { draft = title }
                }
                .onChange(of: titleFocused) { _, focused in
                    if !focused { commit() }
                }
                .help(Text("Rename"))
                .layoutPriority(1)
        }
        .frame(minWidth: 160, idealWidth: 300, maxWidth: 380, alignment: .leading)
    }

    private var accessories: some View {
        HStack(spacing: DS.Spacing.s) {
            TagChip(verbatim: LocalAgentStyle.title(session.state), color: LocalAgentStyle.color(session.state))
            if let branch = session.branch {
                Label {
                    Text(verbatim: branch).lineLimit(1).truncationMode(.middle)
                } icon: {
                    // A worktree of its own gets a distinct glyph.
                    Image(systemName: session.worktree ? "square.stack.3d.down.right" : "arrow.triangle.branch")
                }
                // Toolbars default to icon-only labels, and already draw their own glass.
                .labelStyle(.titleAndIcon)
                .font(WorkbenchTheme.Fonts.chip)
                .foregroundStyle(.secondary)
                .fixedSize()
                .help(session.worktree ? Text("Branch of the session's own worktree") : Text("Branch"))
                .accessibilityElement(children: .combine)
                .accessibilityLabel(session.worktree ? Text("Worktree branch") : Text("Branch"))
                .accessibilityValue(Text(verbatim: branch))
            }
            Button {
                LocalSessionActions.revealInFinder(session.cwd)
            } label: {
                Image(systemName: "folder")
            }
            .buttonStyle(.ghost)
            // The path is one hover away; spelling it out crowded the branch out of the toolbar.
            .help(Text(verbatim: (session.folder as NSString).abbreviatingWithTildeInPath))
            .accessibilityLabel(Text("Show in Finder"))
        }
    }

    private func commit() {
        let trimmed = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            draft = session.title
        } else {
            store.rename(session.id, to: trimmed)
        }
    }
}

extension View {
    /// Keeps the window title out of the toolbar: the view draws its own there. The title stays
    /// set, for the Window menu and Mission Control.
    @ViewBuilder
    func toolbarTitleHidden() -> some View {
        if #available(macOS 15.0, *) {
            toolbar(removing: .title)
        } else {
            // macOS 14 has no SwiftUI call for this; AppKit's own switch does the same.
            background(WindowTitleHider())
        }
    }

    /// A capsule behind a small chip: Liquid Glass on macOS 26 and later, a material before.
    @ViewBuilder
    func workbenchChipBackground() -> some View {
        if #available(macOS 26.0, *) {
            glassEffect(.regular, in: .capsule)
        } else {
            background(.regularMaterial, in: Capsule())
        }
    }
}
/// Hides the title text of the window this view is in, and shows it again when the view leaves.
private struct WindowTitleHider: NSViewRepresentable {
    final class Probe: NSView {
        private weak var hiddenIn: NSWindow?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            restore()
            if let window {
                window.titleVisibility = .hidden
                hiddenIn = window
            }
        }

        func restore() {
            hiddenIn?.titleVisibility = .visible
            hiddenIn = nil
        }
    }

    func makeNSView(context: Context) -> Probe { Probe() }
    func updateNSView(_ nsView: Probe, context: Context) {}
    static func dismantleNSView(_ nsView: Probe, coordinator: ()) { nsView.restore() }
}
#endif
