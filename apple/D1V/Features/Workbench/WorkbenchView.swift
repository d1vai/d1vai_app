#if os(macOS)
import AppKit
import SwiftUI

private struct InspectorSessionKey: FocusedValueKey {
    typealias Value = LocalSessionID
}

extension FocusedValues {
    var inspectorSession: LocalSessionID? {
        get { self[InspectorSessionKey.self] }
        set { self[InspectorSessionKey.self] = newValue }
    }
}

// Receive ⌘W before AppKit resolves File > Close Window, including with a terminal
// or text editor focused. Each monitor only handles its own key window.
private struct InspectorCloseShortcut: NSViewRepresentable {
    let close: () -> Bool

    func makeNSView(context: Context) -> Listener { Listener() }
    func updateNSView(_ view: Listener, context: Context) { view.close = close }
    static func dismantleNSView(_ view: Listener, coordinator: ()) { view.stop() }

    final class Listener: NSView {
        var close: (() -> Bool)?
        private var monitor: Any?

        func stop() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stop()
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self, let window = self.window, window.isKeyWindow, event.window === window,
                      window.attachedSheet == nil, !self.isHiddenOrHasHiddenAncestor,
                      event.modifierFlags.intersection([.command, .control, .shift, .option]) == .command,
                      event.charactersIgnoringModifiers?.lowercased() == "w" else { return event }
                if event.isARepeat { return nil }
                return self.close?() == true ? nil : event
            }
        }
    }
}

enum InspectorSizing {
    static func width(available: CGFloat, requested: CGFloat) -> CGFloat {
        let ideal = requested > 0 ? requested : min(600, max(460, (available * 0.52).rounded()))
        return min(max(320, ideal), max(260, available - 360))
    }
}

/// Only a deliberate drag changes the stored width. Resizing a window, expanding a tab
/// or switching sessions can constrain the displayed width without overwriting it.
private struct InspectorGrip: NSViewRepresentable {
    let width: CGFloat
    let available: CGFloat
    let resize: (CGFloat) -> Void

    func makeNSView(context: Context) -> Grip { Grip() }
    func updateNSView(_ view: Grip, context: Context) {
        view.width = width
        view.available = available
        view.resize = resize
    }

    final class Grip: NSView {
        var width: CGFloat = 0
        var available: CGFloat = 0
        var resize: ((CGFloat) -> Void)?
        private var origin: CGFloat = 0

        override func resetCursorRects() { addCursorRect(bounds, cursor: .resizeLeftRight) }
        override func mouseDown(with event: NSEvent) {
            if event.clickCount == 2 { resize?(0) }
            origin = event.locationInWindow.x + width
        }
        override func mouseDragged(with event: NSEvent) {
            resize?(InspectorSizing.width(available: available, requested: max(1, origin - event.locationInWindow.x)))
        }
    }
}

/// The detail of the main window while a local session is selected in the sidebar: the session's
/// transcript and composer, with the side panel's tabs (Changes, Files, Terminal …) on the right. Sessions themselves are
/// listed in the main sidebar (`LocalSessionsSidebarSections`).
struct WorkbenchView: View {
    @Environment(LocalSidebarState.self) private var sidebar
    @Environment(AppEnvironment.self) private var environment

    var body: some View {
        let store = environment.localAgent
        let showsNewSession = NewSessionCenter.shared.isPresented || (store.selectedSession == nil && store.connection.isConnected)
        Group {
            if showsNewSession {
                NewSessionPage(store: store)
            } else if let session = store.selectedSession {
                WorkbenchSessionDetail(store: store, session: session, windowToolbar: true) {
                    LocalSessionActions.close(session.id, store: store, query: sidebar.query)
                }
            } else {
                WorkbenchEmptyState(store: store)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .sceneBackdrop(slot: .workbench)
        .navigationTitle(showsNewSession ? Text("New Session") : store.selectedSession.map { Text(verbatim: $0.title) } ?? Text("Local Workbench"))
        .task { store.connect(launchDaemon: true) }
        .sheet(isPresented: Bindable(SessionImportCenter.shared).isPresented) { SessionImportSheet(store: store) }
    }
}

/// Transcript and composer of one session, with the inspector on the right. Used by the main
/// window and by a session's own window.
struct WorkbenchSessionDetail: View {
    let store: LocalAgentStore
    let session: LocalSessionInfo

    var windowToolbar = false
    var closeSession: (() -> Void)? = nil
    private var tabStore: InspectorTabStore { .shared }
    @State private var capture = InspectorCapture()
    @State private var simulatorFeed = SimulatorFeed()
    @SceneStorage("workbench.inspector.userWidth") private var requestedWidth: Double = 0
    private var panelWidth: CGFloat {
        if tabStore.tabs(for: session.id).mode == .expanded { return detailWidth }
        return InspectorSizing.width(available: detailWidth, requested: requestedWidth)
    }
    @State private var detailWidth: CGFloat = 800

    var body: some View {
        let tabs = tabStore.tabs(for: session.id)
        // Measure the parent proposal, never a transcript's intrinsic width.
        GeometryReader { bounds in
            let width = InspectorSizing.width(available: bounds.size.width, requested: requestedWidth)
            HStack(spacing: 0) {
                if tabs.mode != .expanded {
                    WorkbenchSessionView(store: store, session: session, tabs: tabs)
                        .frame(width: max(0, bounds.size.width - (tabs.mode == .split ? width : 0)))
                        .frame(maxHeight: .infinity)
                        .clipped()
                }
                if tabs.mode != .hidden {
                    VStack(spacing: 0) {
                        if !windowToolbar {
                            panelBar(tabs)
                            Divider()
                        }
                        WorkbenchInspector(store: store, session: session)
                            .background(InspectorAnchor(capture: capture))
                    }
                    .frame(width: tabs.mode == .split ? width : bounds.size.width)
                    .frame(maxHeight: .infinity)
                    .overlay(alignment: .leading) {
                        if tabs.mode == .split {
                            Rectangle().fill(WorkbenchTheme.divider).frame(width: 1).allowsHitTesting(false)
                            InspectorGrip(width: width, available: bounds.size.width) { requestedWidth = $0 }
                                .frame(width: 9).offset(x: -4)
                                .accessibilityElement()
                                .accessibilityLabel(Text("Side Panel"))
                                .accessibilityValue(Text(verbatim: String(Int(width))))
                                .accessibilityAdjustableAction { direction in
                                    requestedWidth = InspectorSizing.width(available: bounds.size.width,
                                        requested: width + (direction == .increment ? 24 : -24))
                                }
                        }
                    }
                }
            }
        }
        .environment(simulatorFeed)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { detailWidth = $0 }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // ⇧⌘D, ⇧⌘F, ⌘J open their tabs.
        .focusedSceneValue(\.inspectorSession, tabs.mode != .hidden && tabs.selected != nil ? session.id : nil)
        .background(InspectorCloseShortcut {
            let current = tabStore.tabs(for: session.id)
            if current.mode != .hidden {
                if current.selected == nil { tabStore.show(.hidden, in: session.id) }
                else { tabStore.closeVisibleTab(in: session.id, store: store) }
                return true
            }
            guard let closeSession else { return false }
            closeSession()
            return true
        }.frame(width: 0, height: 0))
        .background(InspectorTabShortcuts { pane in openTab(pane) })
        // Slash commands (`/tasks`, `/btw` ...) and "New Side Chat" ask for a pane: open its tab.
        .onChange(of: ComposerCenter.shared.paneRequest) { _, request in
            guard let request, request.sessionId == session.id else { return }
            openTab(request.pane)
        }
        // The session's title lives in the window toolbar, once: the window title itself is kept
        // for the Window menu and Mission Control but not drawn a second time.
        .toolbarTitleHidden()
        .toolbar {
            if tabs.mode != .expanded {
                ToolbarItem(placement: .navigation) {
                    HStack(spacing: 8) {
                        WorkbenchSessionHeader(store: store, session: session, part: .title)
                            .id(session.id)
                            .frame(width: titleWidth, alignment: .leading)
                        if availableTitleWidth >= 330 {
                            Divider().frame(height: 14)
                            WorkbenchSessionHeader(store: store, session: session, part: .accessories, showBranch: availableTitleWidth >= 490)
                        }
                    }
                }
                .workbenchChrome()
            }
            ToolbarItem { Spacer() }
            ToolbarItem(placement: .primaryAction) {
                if tabs.mode == .hidden {
                    toggle(tabs)
                } else if windowToolbar {
                    panelBar(tabs)
                        .frame(width: max(250, min(panelWidth - 10, detailWidth - (tabs.mode == .expanded ? 106 : 232))))
                }
            }
            .workbenchChrome()
        }
    }

    private var titleWidth: CGFloat {
        let reserve: CGFloat = availableTitleWidth >= 490 ? 226 : availableTitleWidth >= 330 ? 125 : 48
        let natural = (session.title as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 13, weight: .semibold)]).width
        return max(138, min(460, availableTitleWidth - reserve, ceil(natural) + 46))
    }

    private var availableTitleWidth: CGFloat {
        detailWidth - (tabStore.tabs(for: session.id).mode == .hidden ? 0 : panelWidth)
    }

    private func openTab(_ pane: WorkbenchInspector.Pane) {
        tabStore.open(pane, in: session.id)
    }

    private func toggle(_ tabs: InspectorTabs) -> some View {
        let label = tabs.mode == .hidden ? Text("Show Side Panel") : Text("Hide Side Panel")
        return Button {
            tabStore.show(tabs.mode == .hidden ? .split : .hidden, in: session.id)
        } label: {
            Image(systemName: "sidebar.trailing").frame(width: 24, height: 26)
        }
        .help(label).accessibilityLabel(label)
    }

    private func panelBar(_ tabs: InspectorTabs) -> some View {
        let expanded = tabs.mode == .expanded
        let overflow = tabs.tabs.count > 1 && panelWidth < CGFloat(tabs.tabs.count * 40 + (expanded ? 320 : 204))
        return HStack(spacing: 5) {
            InspectorTabStrip(store: store, session: session, tabStore: tabStore, selectedOnly: overflow)
            if overflow {
                Menu {
                    ForEach(tabs.tabs) { pane in
                        Button(pane.title, systemImage: pane.systemImage) { openTab(pane) }
                    }
                } label: { Image(systemName: "chevron.down") }
                .menuIndicator(.hidden).menuStyle(.borderlessButton).fixedSize().help(Text("Side Panel"))
            }
            Divider().frame(height: 16).padding(.horizontal, 3)
            if let selected = tabs.selected {
                Button {
                    capture.save(session.id, selected)
                    tabStore.minimize(in: session.id)
                } label: { Image(systemName: "pip.enter").frame(width: 24, height: 26) }
                .help(Text("Minimize")).accessibilityLabel(Text("Minimize"))
                Button {
                    tabStore.show(expanded ? .split : .expanded, in: session.id)
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: expanded ? "arrow.down.right.and.arrow.up.left" : "arrow.up.right.and.arrow.down.left")
                        if expanded && detailWidth > 540 { Text("Show Session").fixedSize() }
                    }.frame(minWidth: 24, minHeight: 26)
                }
                .keyboardShortcut("\\", modifiers: [.command, .shift])
                .help(expanded ? Text("Show Session") : Text("Expand"))
                .accessibilityLabel(expanded ? Text("Show Session") : Text("Expand"))
            }
            toggle(tabs)
        }
        .buttonStyle(.plain)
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
                LocalAgentConnectingView(store: store)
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

    var tabs: InspectorTabs?

    var body: some View {
        let transcript = store.transcript(for: session.id)
        VStack(spacing: 0) {
            if let error = store.lastError {
                InlineBanner(verbatim: error)
                    .onTapGesture { store.lastError = nil }
                    .padding(DS.Spacing.s)
            }
            WorkbenchTranscriptView(store: store, session: session, transcript: transcript)
                .id(session.id)
                .overlay(alignment: .bottomTrailing) {
                    if let tabs {
                        InspectorPreviewStack(id: session.id, transcript: transcript, tabs: tabs,
                                              working: store.isWorking(session.id))
                            .id(session.id)
                    }
                }
            BackgroundTasksPill(store: store, sessionId: session.id)
                // The composer's own width and margins, so their left edges line up.
                .frame(maxWidth: WorkbenchTheme.Metrics.contentWidth)
                .padding(.horizontal, DS.Spacing.xl)
            WorkbenchComposer(store: store, session: session, isRunning: isRunning(transcript))
        }
        // Files dropped anywhere on the session become attachments of its composer.
        .modifier(ComposerDropTarget(state: ComposerCenter.shared.state(for: session.id, store: store)))
    }

    private func isRunning(_ transcript: LocalTranscript) -> Bool {
        session.state == .running || session.state == .waiting || transcript.runningTurnId != nil
    }
}

private extension ToolbarContent {
    @ToolbarContentBuilder
    func workbenchChrome() -> some ToolbarContent {
        if #available(macOS 26, *) {
            sharedBackgroundVisibility(.hidden)
        } else {
            self
        }
    }
}

/// Emoji and title (both editable), state, branch and folder of a session.
private struct WorkbenchSessionHeader: View {
    /// The header is split over the two ends of the toolbar.
    enum Part { case title, accessories }

    let store: LocalAgentStore
    let session: LocalSessionInfo
    let part: Part
    var showBranch = true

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
        HStack(spacing: 6) {
            Button {
                pickingEmoji = true
            } label: {
                SessionIcon(emoji: SessionSidebarModel.emoji(session), size: 14)
                    .frame(width: 22, height: 22)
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
                // The size of a window title, so the pill sits in the toolbar like one.
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(titleFocused ? WorkbenchTheme.text : .clear)
                .overlay(alignment: .leading) {
                    if !titleFocused {
                        Text(verbatim: session.title)
                            .font(.system(size: 13, weight: .semibold))
                            .lineLimit(1).truncationMode(.middle)
                            .allowsHitTesting(false).accessibilityHidden(true)
                    }
                }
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
                .help(Text(verbatim: session.title))
                .accessibilityLabel(Text("Rename"))
                .layoutPriority(1)
        }
        .padding(.leading, 4)
        .padding(.trailing, DS.Spacing.s)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var accessories: some View {
        HStack(spacing: 9) {
            HStack(spacing: 5) {
                Circle().fill(session.state == .idle ? Color.secondary : LocalAgentStyle.color(session.state))
                    .frame(width: 6, height: 6)
                Text(verbatim: LocalAgentStyle.title(session.state))
                    .font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
            }
            .fixedSize()
            .accessibilityElement(children: .combine)
            if showBranch, let branch = session.branch {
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
                .fixedSize(horizontal: false, vertical: true)
                .frame(width: min(98, ceil((branch as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 12, weight: .medium)]).width) + 27), alignment: .leading)
                .help(Text(verbatim: branch))
                .accessibilityElement(children: .combine)
                .accessibilityLabel(session.worktree ? Text("Worktree branch") : Text("Branch"))
                .accessibilityValue(Text(verbatim: branch))
            }
            ProjectOpenMenu(folder: session.cwd)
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
