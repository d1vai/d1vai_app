#if os(macOS)
import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// UI state of the local sessions in the main sidebar that more than one view touches: the
/// search, the row being renamed, the emoji picker and the folder picker.
@MainActor
@Observable
final class LocalSidebarState {
    var query = ""
    /// Bound to `searchable(isPresented:)`; setting it focuses the sidebar's search field (⌘K).
    var isSearching = false
    var renamingSessionId: LocalSessionID?
    var emojiSessionId: LocalSessionID?
    var pickingFolder = false

    var isFiltering: Bool { !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
}

/// Local sidebar preference. Hiding a project does not archive its individual sessions.
enum ArchivedSidebarProjects {
    static let key = "workbench.sidebar.archivedProjects"

    static func paths(_ storage: String) -> Set<String> {
        Set(storage.split(separator: "\n").compactMap {
            Data(base64Encoded: String($0)).flatMap { String(data: $0, encoding: .utf8) }
        })
    }

    static func storage(_ paths: Set<String>) -> String {
        paths.sorted().map { Data($0.utf8).base64EncodedString() }.joined(separator: "\n")
    }
}

/// Session actions shared by the sidebar rows, their menus, the shortcuts and the detail header.
@MainActor
enum LocalSessionActions {
    @Observable final class ClosedTabs {
        private static let key = "workbench.sidebar.closedSessions"
        var ids = Set(UserDefaults.standard.stringArray(forKey: key) ?? []) {
            didSet { if ids != oldValue { UserDefaults.standard.set(Array(ids), forKey: Self.key) } }
        }
    }
    static let tabs = ClosedTabs()

    static func close(_ id: LocalSessionID, store: LocalAgentStore, query: String = "", hide: Bool = true) {
        let selected = store.selectedSessionId == id
        if hide && VoiceSession.current(in: store.sessions)?.id != id { tabs.ids.insert(id) }
        guard selected else { return }
        let closed = tabs.ids
        let defaults = UserDefaults.standard
        let hidden = ArchivedSidebarProjects.paths(defaults.string(forKey: ArchivedSidebarProjects.key) ?? "")
        let groups = SessionSidebarModel.groups(sessions: VoiceSession.listed(store.sessions).filter { $0.id == id || !closed.contains($0.id) }, query: query)
        let gone = Set(groups.filter { hidden.contains($0.folder) }.flatMap(SessionSidebarModel.allIds))
        let collapse = SidebarCollapseState(storage: defaults.string(forKey: SidebarCollapseState.storageKey) ?? "")
        // A next session in a collapsed project is revealed by the sidebar when it is selected.
        store.selectedSessionId = SessionSidebarModel.afterClosing(
            id, in: groups, collapse: collapse, expandAll: !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
            isGone: { gone.contains($0) || closed.contains($0) })
    }

    /// Selects a session and shows it in the main window's detail.
    static func select(_ sessionId: LocalSessionID, store: LocalAgentStore, router: AppRouter) {
        NewSessionCenter.shared.dismiss()
        tabs.ids.remove(sessionId)
        if store.selectedSessionId != sessionId { store.selectedSessionId = sessionId }
        if router.selection != .workbench { router.selection = .workbench }
    }

    /// New Session (⌘N): shows the New Session page, where the folder and options are chosen.
    static func newSession(store: LocalAgentStore, ui: LocalSidebarState, router: AppRouter) {
        _ = ui
        start(in: nil, store: store, router: router)
    }

    /// Shows the New Session page, switched to `folder` when one is given.
    static func start(in folder: URL?, store: LocalAgentStore, router: AppRouter) {
        store.connect(launchDaemon: true)
        router.selection = .workbench
        NewSessionCenter.shared.present(folder: folder)
    }

    static func revealInFinder(_ path: String) {
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
    }

    static func copyPath(_ path: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(path, forType: .string)
    }

    /// True for a URL that names an existing folder (a Finder drop may carry files too).
    static func isFolder(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
    }
}

// MARK: - Sections

/// The "On This Mac" rows and the sessions grouped by project folder. Lives inside the main
/// sidebar's `List`, so selection, outline disclosure, VoiceOver and the arrow keys are the List's.
struct LocalSessionsSidebarSections: View {
    let store: LocalAgentStore
    let ui: LocalSidebarState
    @Environment(AppRouter.self) private var router
    @AppStorage(SidebarCollapseState.storageKey) private var collapseStorage = ""
    @AppStorage(ArchivedSidebarProjects.key) private var archivedStorage = ""

    var body: some View {
        let searching = ui.isFiltering
        let archived = ArchivedSidebarProjects.paths(archivedStorage)
        let closed = LocalSessionActions.tabs.ids
        let groups = SessionSidebarModel.groups(sessions: VoiceSession.listed(store.sessions).filter { !closed.contains($0.id) }, query: ui.query)
            .filter { !archived.contains($0.folder) }
        let voice = VoiceSession.current(in: store.sessions)
        let context = SessionRowContext(store: store, ui: ui, counts: store.activeTaskCountBySession, searching: searching,
                                        collapseStorage: $collapseStorage)
        Section("On This Mac") {
            SidebarNavigationRows(items: navigationItems(voice: voice), selected: navigationSelection(voice: voice))
                .selectionDisabled()
                .background(SidebarSelectionProbe())
                .contextMenu {
                    Button("New Session in Folder…") { ui.pickingFolder = true }
                }
        }
        Section {
            if groups.isEmpty {
                Group {
                    if searching {
                        Text("No Matching Sessions")
                    } else if !store.connection.isConnected {
                        LocalAgentConnectingRow(store: store)
                    } else {
                        Text("No Sessions Yet")
                    }
                }
                .foregroundStyle(.secondary)
                .lineLimit(2)
                .selectionDisabled()
            }
            ForEach(groups) { group in
                // Flat rows, not nested disclosures: the system's triangle is faint on the dark
                // sidebar and cannot be restyled, and a flat row keeps its own selection and tag.
                let expanded = context.folderExpanded(group.folder)
                SidebarFolderRow(group: group, isExpanded: expanded, store: store, router: router) {
                    archivedStorage = ArchivedSidebarProjects.storage(archived.union([group.folder]))
                    if let selected = store.selectedSession,
                       SessionSidebarModel.normalizedFolder(selected.folder) == group.folder {
                        let id = selected.id
                        LocalSessionActions.close(id, store: store, hide: false)
                    }
                }
                if expanded.wrappedValue {
                    ForEach(SessionRowsFlattener.rows(group.nodes, expanded: context.isSessionExpanded)) { row in
                        SessionNodeRow(row: row, context: context)
                    }
                }
            }
        } header: {
            HStack {
                Text("Sessions")
                SessionImportButton()
                if !closed.isEmpty {
                    Menu {
                        ForEach(store.sessions.filter { closed.contains($0.id) && !archived.contains(SessionSidebarModel.normalizedFolder($0.folder)) }, id: \.id) { session in
                            Button(session.title) { LocalSessionActions.select(session.id, store: store, router: router) }
                                .help(session.cwd)
                        }
                    } label: { Image(systemName: "clock.arrow.circlepath") }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .help(Text("Reopen Closed Session"))
                }
                if !archived.isEmpty {
                    Menu {
                        ForEach(archived.sorted(), id: \.self) { path in
                            Button(URL(fileURLWithPath: path).lastPathComponent) {
                                archivedStorage = ArchivedSidebarProjects.storage(archived.subtracting([path]))
                            }
                            .help(path)
                        }
                    } label: {
                        Image(systemName: "archivebox")
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .help(Text("Restore Archived Projects"))
                }
                Spacer(minLength: 0)
            }
        }
        .onChange(of: store.selectedSessionId) { _, id in
            // A session selected from elsewhere (a task's session tag, ⌘1…⌘9) is made visible.
            guard let id else { return }
            if closed.contains(id) { LocalSessionActions.tabs.ids.remove(id) }
            var collapse = SidebarCollapseState(storage: collapseStorage)
            collapse.reveal(id, in: groups)
            let stored = collapse.storage
            if stored != collapseStorage { collapseStorage = stored }
        }
    }

    private func navigationItems(voice: LocalSessionInfo?) -> [SidebarNavigationItem] {
        var items = [
            SidebarNavigationItem(
                id: "new", title: "New Session", systemImage: "square.and.pencil",
                help: "Describe a task and choose its folder, environment, model and permissions. Right-click to pick a folder first."
            ) { LocalSessionActions.newSession(store: store, ui: ui, router: router) },
            SidebarNavigationItem(
                id: "tasks", title: AppRoute.tasks.title, systemImage: AppRoute.tasks.systemImage,
                badge: store.activeTaskCount
            ) { router.selection = .tasks },
        ]
        // Everything said to the agent by voice, in one session.
        if voice != nil || SystemIntegrationSettings.bool(SystemIntegrationSettings.voiceControl) {
            items.append(SidebarNavigationItem(
                id: "voice", title: "Voice Control", systemImage: "mic",
                help: "What you asked by voice, in one session"
            ) {
                if let voice {
                    LocalSessionActions.select(voice.id, store: store, router: router)
                } else {
                    Task {
                        if let id = await VoiceControlCenter.shared.openVoiceSession(store: store) {
                            LocalSessionActions.select(id, store: store, router: router)
                        }
                    }
                }
            })
        }
        return items
    }

    private func navigationSelection(voice: LocalSessionInfo?) -> String? {
        if router.selection == .tasks { return "tasks" }
        guard router.selection == .workbench else { return nil }
        if NewSessionCenter.shared.isPresented { return "new" }
        if let voice, store.selectedSessionId == voice.id { return "voice" }
        return nil
    }
}

/// What every session row needs from the sections above it.
struct SessionRowContext {
    let store: LocalAgentStore
    let ui: LocalSidebarState
    let counts: [LocalSessionID: Int]
    /// While searching, every group and parent is shown expanded.
    let searching: Bool
    let collapseStorage: Binding<String>

    func folderExpanded(_ folder: String) -> Binding<Bool> {
        Binding(get: { searching || SidebarCollapseState(storage: collapseStorage.wrappedValue).isExpanded(folder: folder) },
                set: { expanded in
                    guard !searching else { return }
                    var state = SidebarCollapseState(storage: collapseStorage.wrappedValue)
                    state.setExpanded(expanded, folder: folder)
                    collapseStorage.wrappedValue = state.storage
                })
    }

    func isSessionExpanded(_ sessionId: LocalSessionID) -> Bool {
        searching || SidebarCollapseState(storage: collapseStorage.wrappedValue).isExpanded(session: sessionId)
    }

    func sessionExpanded(_ sessionId: LocalSessionID) -> Binding<Bool> {
        Binding(get: { searching || SidebarCollapseState(storage: collapseStorage.wrappedValue).isExpanded(session: sessionId) },
                set: { expanded in
                    guard !searching else { return }
                    var state = SidebarCollapseState(storage: collapseStorage.wrappedValue)
                    state.setExpanded(expanded, session: sessionId)
                    collapseStorage.wrappedValue = state.storage
                })
    }
}

/// One visible session row of a folder: the session, how deep it is nested and whether it has
/// sessions of its own below it.
struct SessionFlatRow: Identifiable, Equatable {
    let node: SessionSidebarNode
    let depth: Int
    var id: LocalSessionID { node.id }
    var hasChildren: Bool { !node.children.isEmpty }
}

enum SessionRowsFlattener {
    /// The rows to draw, parents before the sessions they started; a collapsed parent hides them.
    static func rows(_ nodes: [SessionSidebarNode], depth: Int = 0, expanded: (LocalSessionID) -> Bool) -> [SessionFlatRow] {
        nodes.flatMap { node -> [SessionFlatRow] in
            var rows = [SessionFlatRow(node: node, depth: depth)]
            if !node.children.isEmpty, expanded(node.id) {
                rows += Self.rows(node.children, depth: depth + 1, expanded: expanded)
            }
            return rows
        }
    }
}

/// The fold / unfold control of folders and parent sessions: a bold chevron on a real button
/// area, bright enough to find on the dark sidebar and on the selected row.
struct SidebarChevron: View {
    let isExpanded: Bool
    var width: CGFloat = 22
    let toggle: () -> Void
    @Environment(\.backgroundProminence) private var prominence
    @State private var hovering = false

    var body: some View {
        Button(action: toggle) {
            Image(systemName: "chevron.right")
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(prominence == .increased ? Color.white : (hovering ? WorkbenchTheme.text : WorkbenchTheme.secondaryText))
                .rotationEffect(.degrees(isExpanded ? 90 : 0))
                .frame(width: width, height: 24)
                .background(RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill((prominence == .increased ? Color.white : Color.primary).opacity(hovering ? 0.12 : 0)))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityLabel(Text(isExpanded ? "Collapse" : "Expand"))
    }
}

/// A project folder: chevron, icon and name. The whole row folds and unfolds.
struct SidebarFolderRow: View {
    let group: SessionSidebarGroup
    let isExpanded: Binding<Bool>
    let store: LocalAgentStore
    let router: AppRouter
    let archive: () -> Void
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 2) {
            Label {
                Text(verbatim: group.title)
            } icon: {
                ProjectAvatar(folder: group.folder)
            }
            .help(Text(verbatim: group.folder))
            .lineLimit(1)
            SidebarChevron(isExpanded: isExpanded.wrappedValue) { toggle() }
            Spacer(minLength: 0)
            if hovering {
                Menu {
                    folderMenu
                } label: {
                    Image(systemName: "ellipsis").frame(width: 24, height: 24)
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .help(Text("More"))
                Button {
                    LocalSessionActions.start(in: URL(fileURLWithPath: group.folder, isDirectory: true), store: store, router: router)
                } label: {
                    Image(systemName: "plus").frame(width: 24, height: 24)
                }
                .buttonStyle(.plain)
                .help(Text("New Session in This Folder"))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .onTapGesture { toggle() }
        .selectionDisabled()
        .onHover { hovering = $0 }
        .contextMenu { folderMenu }
    }

    @ViewBuilder private var folderMenu: some View {
        Button("New Session in This Folder") {
            LocalSessionActions.start(in: URL(fileURLWithPath: group.folder, isDirectory: true), store: store, router: router)
        }
        Divider()
        Button("Reveal in Finder") { LocalSessionActions.revealInFinder(group.folder) }
        Button("Copy Path") { LocalSessionActions.copyPath(group.folder) }
        Divider()
        Button("Archive Project", action: archive)
    }

    private func toggle() {
        withAnimation(.snappy(duration: 0.15)) { isExpanded.wrappedValue.toggle() }
    }
}

/// A session row of a folder, indented by its depth, with a chevron when it has sessions below.
struct SessionNodeRow: View {
    let row: SessionFlatRow
    let context: SessionRowContext
    @State private var hoverRead: Task<Void, Never>?
    @Environment(AppRouter.self) private var router

    var body: some View {
        HStack(spacing: 2) {
            if row.hasChildren {
                let binding = context.sessionExpanded(row.id)
                SidebarChevron(isExpanded: binding.wrappedValue, width: 16) {
                    withAnimation(.snappy(duration: 0.15)) { binding.wrappedValue.toggle() }
                }
            } else {
                Color.clear.frame(width: 16, height: 24)
            }
            SessionSidebarRow(session: row.node.session, runningTasks: context.counts[row.id] ?? 0, store: context.store, ui: context.ui)
        }
        .padding(.leading, CGFloat(row.depth) * 14)
        .frame(maxWidth: .infinity, minHeight: 28, alignment: .leading)
        .contentShape(Rectangle())
        .onHover { inside in
            hoverRead?.cancel()
            hoverRead = nil
            guard inside else { return }
            let store = context.store
            let id = row.id
            hoverRead = Task {
                do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
                await store.preload(id)
            }
        }
        .onDisappear { hoverRead?.cancel() }
        .modifier(SidebarHighlight(selected: router.selection == .workbench &&
            !NewSessionCenter.shared.isPresented && context.store.selectedSessionId == row.id))
        .tag(SidebarItem.session(row.id))
    }
}

// MARK: - Row

/// `<emoji> <title>` and the state, task count and (on hover) actions of one session.
struct SessionSidebarRow: View {
    let session: LocalSessionInfo
    let runningTasks: Int
    let store: LocalAgentStore
    @Bindable var ui: LocalSidebarState

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovering = false
    @State private var menuHover = false
    @Environment(\.backgroundProminence) private var prominence
    @State private var draft = ""
    @FocusState private var editing: Bool

    private var isRenaming: Bool { ui.renamingSessionId == session.id }

    var body: some View {
        HStack(spacing: 6) {
            SessionIcon(emoji: SessionSidebarModel.emoji(session))
                .frame(width: 18, alignment: .center)
            if isRenaming {
                TextField("Session Title", text: $draft)
                    .textFieldStyle(.plain)
                    .foregroundStyle(Color(nsColor: .textColor))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                    .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
                    .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color.primary.opacity(0.16)))
                    .layoutPriority(1)
                    .focused($editing)
                    .task {
                        // Wait for the field to join the row before asking for focus.
                        await Task.yield()
                        if !Task.isCancelled && isRenaming { editing = true }
                    }
                    .onSubmit(commitRename)
                    .onExitCommand { ui.renamingSessionId = nil }
            } else {
                Text(verbatim: session.title)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .layoutPriority(1)
                    // Titles arrive from the daemon a moment after the first message.
                    .contentTransition(.interpolate)
                    .animation(reduceMotion ? nil : .smooth(duration: 0.35), value: session.title)
            }
            Spacer(minLength: 2)
            if !isRenaming {
                Button {
                    LocalSessionActions.close(session.id, store: store, query: ui.query)
                } label: {
                    Image(systemName: "xmark").font(.system(size: 10, weight: .semibold))
                        .frame(width: 24, height: 24).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .hoverHighlight()
                .opacity(hovering ? 1 : 0)
                .allowsHitTesting(hovering)
                .help(Text("Close Session"))
                .accessibilityLabel(Text("Close Session"))
            }
            // The actions button takes the place of the accessories on hover, so the title keeps the width.
            ZStack(alignment: .trailing) {
                SessionRowAccessories(state: session.state, runningTasks: runningTasks)
                    .opacity(hovering && !isRenaming ? 0 : 1)
                if !isRenaming {
                    // Always in the row, shown on hover: removing it while its menu is open would
                    // close the menu as soon as the pointer moves onto it.
                    Menu {
                        SessionMenuItems(session: session, runningTasks: runningTasks, store: store, ui: ui)
                    } label: {
                        // Drawn by hand: the system's borderless menu image is dark on the dark
                        // sidebar and on the selected row. A real button area, lit under the pointer.
                        Image(systemName: "ellipsis")
                            .font(.system(size: 13, weight: .bold))
                            .foregroundStyle(prominence == .increased ? Color.white : WorkbenchTheme.text)
                            .frame(width: 28, height: 24)
                            .background(RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill((prominence == .increased ? Color.white : Color.primary).opacity(menuHover ? 0.18 : 0.08)))
                            .contentShape(Rectangle())
                            .onHover { menuHover = $0 }
                    }
                    .menuStyle(.button)
                    .buttonStyle(.plain)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .opacity(hovering ? 1 : 0)
                    .allowsHitTesting(hovering)
                    .help(Text("More"))
                    .accessibilityLabel(Text("More"))
                    .accessibilityHidden(true)
                }
            }
        }
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .help(Text(verbatim: "\(session.title)\n\(session.cwd)"))
        .popover(isPresented: emojiPickerShown, arrowEdge: .trailing) {
            SessionEmojiPicker(current: session.emoji) { emoji in
                store.setEmoji(emoji, for: session.id)
                ui.emojiSessionId = nil
            }
        }
        .onChange(of: isRenaming, initial: true) { _, renaming in
            guard renaming else { return }
            draft = session.title
        }
        .onChange(of: store.selectedSessionId) { _, next in
            if isRenaming, next != session.id { commitRename() }
        }
        .onChange(of: editing) { _, focused in
            if !focused, isRenaming { commitRename() }
        }
        .accessibilityElement(children: isRenaming ? .contain : .combine)
        .accessibilityValue(Text(verbatim: accessibilityStatus))
        .accessibilityAction(named: Text("Rename")) { ui.renamingSessionId = session.id }
    }

    private var emojiPickerShown: Binding<Bool> {
        Binding(get: { ui.emojiSessionId == session.id }, set: { if !$0, ui.emojiSessionId == session.id { ui.emojiSessionId = nil } })
    }

    private var accessibilityStatus: String {
        var parts = [LocalAgentStyle.title(session.state)]
        if runningTasks > 0 { parts.append(String(localized: "\(runningTasks) background tasks running")) }
        if let branch = session.branch { parts.append(branch) }
        return parts.joined(separator: ", ")
    }

    private func commitRename() {
        guard isRenaming else { return }
        store.rename(session.id, to: draft)
        ui.renamingSessionId = nil
    }
}

/// State indicator and background-task count at the end of a session row.
struct SessionRowAccessories: View {
    let state: LocalSessionState
    let runningTasks: Int

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        HStack(spacing: 5) {
            if runningTasks > 0 {
                HStack(spacing: 2) {
                    Image(systemName: "arrow.triangle.branch")
                    Text(verbatim: "\(runningTasks)")
                        .monospacedDigit()
                        .contentTransition(.numericText(value: Double(runningTasks)))
                }
                .font(.caption)
                .foregroundStyle(contrast == .increased ? .primary : .secondary)
                .help(Text("Background tasks running"))
            }
            indicator
                .frame(width: 14, height: 14)
                .help(Text(verbatim: LocalAgentStyle.title(state)))
        }
        .animation(reduceMotion ? nil : .default, value: runningTasks)
        .animation(reduceMotion ? nil : .default, value: state)
        .accessibilityHidden(true)
    }

    @ViewBuilder
    private var indicator: some View {
        switch state {
        case .running:
            if reduceMotion {
                Image(systemName: "circle.dotted")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
            } else {
                ProgressView()
                    .controlSize(.mini)
                    .transition(.opacity)
            }
        case .waiting:
            Circle()
                .fill(Color.orange)
                .frame(width: 7, height: 7)
                .overlay {
                    if contrast == .increased { Circle().strokeBorder(Color.primary, lineWidth: 1) }
                }
                .transition(.scale.combined(with: .opacity))
        case .interrupted:
            InterruptedGlyph()
                .transition(.opacity)
        case .idle, .archived, .unknown:
            Color.clear
        }
    }
}

/// The warning shown for an interrupted session; bounces once when it appears.
private struct InterruptedGlyph: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var bounces = 0

    var body: some View {
        Image(systemName: "exclamationmark.triangle.fill")
            .symbolRenderingMode(.multicolor)
            .font(.system(size: 11))
            .symbolEffect(.bounce, value: bounces)
            .onAppear { if !reduceMotion { bounces += 1 } }
    }
}

/// The session menu: the row's "…" button, its context menu, and the detail header.
struct SessionMenuItems: View {
    let session: LocalSessionInfo
    let runningTasks: Int
    let store: LocalAgentStore
    let ui: LocalSidebarState
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button("Rename") { ui.renamingSessionId = session.id }
        Button("Change Emoji…") { ui.emojiSessionId = session.id }
        Button("Open in New Window") { openWindow(value: LocalSessionWindowID(sessionId: session.id)) }
        Divider()
        Button("Reveal Folder in Finder") { LocalSessionActions.revealInFinder(session.cwd) }
        Button("Copy Path") { LocalSessionActions.copyPath(session.cwd) }
        Divider()
        Button("Stop All Tasks of This Session") { store.stopAllTasks(of: session.id) }
            .disabled(runningTasks == 0)
        Button("Archive") { store.archiveSession(session.id) }
    }
}

// MARK: - Emoji

/// A grid of the gitmoji the daemon picks from, drawn as their line symbols, plus a field that
/// takes any emoji (with the system's Emoji & Symbols palette one click away).
struct SessionEmojiPicker: View {
    /// The daemon's list (d1v-agent/src/title.rs), so a picked icon is one a title could get.
    static let choices = ["✨", "🐛", "♻️", "📝", "🎨", "⚡️", "✅", "🔧", "🚀", "🔒", "🔥", "🚑",
                          "💄", "🏗️", "📦", "🔍", "💬", "🗃️", "🌐", "🧪", "🩹", "👷", "📈", "🧹",
                          "🔀", "🚚", "💡", "🧑‍💻", "♿️", "🤖"]

    let current: String?
    let onPick: (String) -> Void
    @State private var custom = ""
    @FocusState private var customFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            LazyVGrid(columns: Array(repeating: GridItem(.fixed(30), spacing: 2), count: 6), spacing: 2) {
                ForEach(Self.choices, id: \.self) { emoji in
                    Button {
                        onPick(emoji)
                    } label: {
                        SessionIcon(emoji: emoji, size: 16)
                            .frame(width: 30, height: 30)
                            .background(emoji == current ? AnyShapeStyle(.selection) : AnyShapeStyle(.clear),
                                        in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(Text(verbatim: emoji))
                    .accessibilityLabel(Text(verbatim: emoji))
                    .accessibilityAddTraits(emoji == current ? .isSelected : [])
                }
            }
            Divider()
            HStack(spacing: 6) {
                TextField("Any Emoji", text: $custom)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 90)
                    .focused($customFocused)
                    .onSubmit(pickCustom)
                Button("Emoji & Symbols") {
                    customFocused = true
                    NSApp.orderFrontCharacterPalette(nil)
                }
            }
        }
        .padding(10)
        .onChange(of: custom) { _, _ in pickCustom() }
    }

    private func pickCustom() {
        guard let emoji = custom.last(where: SessionSidebarModel.isEmoji) else { return }
        onPick(String(emoji))
    }
}

// MARK: - List behaviour

/// Search, drop, folder picker, double-click / Return to rename, and the session shortcuts,
/// added to the main sidebar's `List` in builds that offer the local workbench.
struct LocalSessionsSidebarBehavior: ViewModifier {
    let ui: LocalSidebarState
    @Environment(AppEnvironment.self) private var environment

    func body(content: Content) -> some View {
        if LocalWorkbench.isAvailable {
            decorated(content, store: environment.localAgent)
        } else {
            content
        }
    }

    private func decorated(_ content: Content, store: LocalAgentStore) -> some View {
        @Bindable var ui = ui
        let router = environment.router
        return content
            .searchable(text: $ui.query, isPresented: $ui.isSearching, placement: .sidebar, prompt: Text("Search Sessions"))
            .contextMenu(forSelectionType: SidebarItem.self) { items in
                if items.count == 1, case .session(let id)? = items.first, let session = store.session(id) {
                    SessionMenuItems(session: session, runningTasks: store.activeTaskCountBySession[id] ?? 0, store: store, ui: ui)
                }
            } primaryAction: { items in
                // Double-click or Return on a session renames it in place.
                if items.count == 1, case .session(let id)? = items.first { ui.renamingSessionId = id }
            }
            .dropDestination(for: URL.self) { urls, _ in
                guard let folder = urls.first(where: LocalSessionActions.isFolder) else { return false }
                LocalSessionActions.start(in: folder, store: store, router: router)
                return true
            }
            .fileImporter(isPresented: $ui.pickingFolder, allowedContentTypes: [.folder]) { result in
                guard case .success(let folder) = result else { return }
                LocalSessionActions.start(in: folder, store: store, router: router)
            }
            .background { LocalSessionShortcuts(store: store, ui: ui) }
    }
}

/// Keyboard shortcuts of the session list, as invisible buttons so they work wherever the main
/// window has focus: ⌘N, ⌘K, ⌘1…⌘9, ⌘⇧[ and ⌘⇧].
private struct LocalSessionShortcuts: View {
    let store: LocalAgentStore
    let ui: LocalSidebarState
    @Environment(AppRouter.self) private var router
    @AppStorage(SidebarCollapseState.storageKey) private var collapseStorage = ""
    @AppStorage(ArchivedSidebarProjects.key) private var archivedStorage = ""

    var body: some View {
        ZStack {
            Button("New Session") { LocalSessionActions.newSession(store: store, ui: ui, router: router) }
                .keyboardShortcut("n", modifiers: .command)
            Button("Search Sessions") { ui.isSearching = true }
                .keyboardShortcut("k", modifiers: .command)
            Button("Previous Session") { go(SessionSidebarNavigation.previous(before: current, in: order)) }
                .keyboardShortcut("[", modifiers: [.command, .shift])
            Button("Next Session") { go(SessionSidebarNavigation.next(after: current, in: order)) }
                .keyboardShortcut("]", modifiers: [.command, .shift])
            ForEach(1...9, id: \.self) { number in
                Button("Session \(number)") { go(SessionSidebarNavigation.nth(number, in: order)) }
                    .keyboardShortcut(KeyEquivalent(Character("\(number)")), modifiers: .command)
            }
        }
        .buttonStyle(.plain)
        .frame(width: 0, height: 0)
        .opacity(0)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    /// The selected session, when the detail shows one.
    private var current: LocalSessionID? {
        router.selection == .workbench ? store.selectedSessionId : nil
    }

    /// Sessions in on-screen order.
    private var order: [LocalSessionID] {
        let archived = ArchivedSidebarProjects.paths(archivedStorage)
        let closed = LocalSessionActions.tabs.ids
        let groups = SessionSidebarModel.groups(sessions: VoiceSession.listed(store.sessions).filter { !closed.contains($0.id) }, query: ui.query)
            .filter { !archived.contains($0.folder) }
        return SessionSidebarModel.visibleOrder(groups, collapse: SidebarCollapseState(storage: collapseStorage), expandAll: ui.isFiltering)
    }

    private func go(_ sessionId: LocalSessionID?) {
        guard let sessionId else { return }
        LocalSessionActions.select(sessionId, store: store, router: router)
    }
}

// MARK: - Calm selection

private struct SidebarHighlight: ViewModifier {
    let selected: Bool
    @Environment(\.colorScheme) private var scheme
    @State private var hovered = false

    func body(content: Content) -> some View {
        content.frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .onHover { inside in
                withAnimation(SidebarMotion.hover) { hovered = inside }
            }
            .background {
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(Color.primary.opacity(selected ? (scheme == .dark ? 0.18 : 0.135) :
                        hovered ? (scheme == .dark ? 0.068 : 0.052) : 0))
                    .padding(.horizontal, -7).padding(.vertical, -1)
                    .background(SidebarSelectionProbe())
                    .allowsHitTesting(false)
            }
    }
}

/// Keep List selection, keyboard navigation and double-click actions. Only the row paints
/// the highlight, even while the table or an inline title editor has keyboard focus.
private struct SidebarSelectionProbe: NSViewRepresentable {
    func makeNSView(context: Context) -> Probe { Probe() }
    func updateNSView(_ view: Probe, context: Context) { view.apply() }

    final class Probe: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            apply()
        }

        func apply() {
            var ancestor = superview
            while let view = ancestor {
                if let row = view as? NSTableRowView, row.selectionHighlightStyle != .none {
                    row.selectionHighlightStyle = .none
                }
                if let table = view as? NSTableView {
                    if table.selectionHighlightStyle != .none { table.selectionHighlightStyle = .none }
                    return
                }
                ancestor = view.superview
            }
        }
    }
}
#endif
