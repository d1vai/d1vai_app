#if os(macOS)
import AppKit
import SwiftUI

/// Right pane of the workbench, with tabs like a browser's: the session's file changes, its
/// files, a terminal, its background tasks and its side chats (`/btw`). The tabs open in each
/// session are kept in `InspectorTabStore`.
struct WorkbenchInspector: View {
    enum Pane: String, CaseIterable, Identifiable {
        case changes, files, terminal, tasks, sideChat, simulator, android
        var id: String { rawValue }
    }

    let store: LocalAgentStore
    let session: LocalSessionInfo
    var tabStore: InspectorTabStore = .shared

    var body: some View {
        let tabs = tabStore.tabs(for: session.id)
        VStack(spacing: 0) {
            Group {
                if let pane = tabs.selected {
                    content(pane)
                } else {
                    InspectorNoTabs(store: store, session: session, tabStore: tabStore)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(WorkbenchTheme.sidebar)
        // Shells and file trees of sessions that were deleted go with them.
        .onChange(of: store.sessions.map(\.id)) { _, ids in
            LocalTerminalPool.keepOnly(Set(ids))
            FilesBrowserModel.keepOnly(Set(ids))
        }
    }

    @ViewBuilder
    private func content(_ pane: Pane) -> some View {
        switch pane {
        case .simulator: SimulatorPanel(sessionID: session.id).id(session.id)
        case .android: AndroidEmulatorPanel(sessionID: session.id).id(session.id)
        case .changes: ChangesPane(store: store, session: session, changes: store.transcriptChanges(for: session.id)).id(session.id)
        // Closing the tab leaves the shell running: reopening it shows the same one.
        case .terminal:
            // The session's own shell returns when the sign-in ends.
            if ComposerCenter.shared.providerLoginSession == session.id,
               let login = AgentUsageCenter.shared.login, let terminal = AgentUsageCenter.shared.terminal {
                ProviderLoginTerminal(login: login, terminal: terminal, store: store)
            } else {
                LocalTerminalPane(sessionId: session.id, cwd: session.cwd)
            }
        case .files: FilesPane(store: store, sessionId: session.id, cwd: session.cwd)
        case .tasks: SessionTasksPane(store: store, session: session)
        case .sideChat: SideChatPane(store: store, parent: session) { tabStore.close(.sideChat, in: session.id) }
        }
    }
}

extension WorkbenchInspector.Pane {
    /// The title of the pane's tab.
    var title: String {
        switch self {
        case .simulator: return String(localized: "iOS Simulator")
        case .android: return String(localized: "Android Emulator")
        case .changes: return String(localized: "Changes")
        case .files: return String(localized: "Files")
        case .terminal: return String(localized: "Terminal")
        case .tasks: return String(localized: "Background Tasks")
        case .sideChat: return String(localized: "Side Chat")
        }
    }

    var systemImage: String {
        switch self {
        case .simulator: return "iphone"
        case .android: return "smartphone"
        case .changes: return "plusminus.circle"
        case .files: return "folder"
        case .terminal: return "apple.terminal"
        case .tasks: return "list.bullet.rectangle"
        case .sideChat: return "bubble.left.and.text.bubble.right"
        }
    }

    /// The shortcut that opens the pane's tab, while a session is shown.
    var shortcut: KeyboardShortcut? {
        switch self {
        case .changes: return KeyboardShortcut("d", modifiers: [.command, .shift])
        case .files: return KeyboardShortcut("f", modifiers: [.command, .shift])
        case .terminal: return KeyboardShortcut("j", modifiers: .command)
        case .tasks, .sideChat, .simulator, .android: return nil
        }
    }

    /// How menus spell `shortcut` (⇧⌘D).
    var shortcutLabel: String? {
        switch self {
        case .changes: return "⇧⌘D"
        case .files: return "⇧⌘F"
        case .terminal: return "⌘J"
        case .tasks, .sideChat, .simulator, .android: return nil
        }
    }
}

/// The open tabs, closable, and the + button that adds one. The tabs share the panel's width and
/// shrink to their icon rather than push the panel wider.
struct InspectorTabStrip: View {
    let store: LocalAgentStore
    let session: LocalSessionInfo
    let tabStore: InspectorTabStore

    var selectedOnly = false
    @State private var adding = false

    var body: some View {
        let tabs = tabStore.tabs(for: session.id)
        let visible = selectedOnly ? tabs.tabs.filter { $0 == tabs.selected } : tabs.tabs
        InspectorTabStripLayout(selectedIndex: tabs.selected.flatMap { visible.firstIndex(of: $0) }) {
            ForEach(visible) { pane in
                InspectorTab(pane: pane, isSelected: tabs.selected == pane) {
                    tabStore.select(pane, in: session.id)
                } close: {
                    tabStore.closeTab(pane, in: session.id, store: store)
                }
            }
            Button {
                adding = true
            } label: {
                Image(systemName: "plus")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(WorkbenchTheme.secondaryText)
                    .frame(width: 22, height: 22)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .hoverHighlight(cornerRadius: 5)
            .fixedSize()
            .help(Text("Add Tab"))
            .accessibilityLabel(Text("Add Tab"))
            .popover(isPresented: $adding, arrowEdge: .bottom) {
                InspectorAddTabMenu(store: store, session: session, tabStore: tabStore) { adding = false }
                    .padding(6)
                    .frame(width: 250)
            }
        }
        .padding(.trailing, 4)
        .frame(minWidth: 0, maxWidth: .infinity, minHeight: 34, maxHeight: 34)
        .clipped()
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text("Side Panel"))
    }
}

/// Lays out the tabs and, last, the + button in a row, left to right. Tabs are as wide as their
/// titles while there is room; past that the selected tab keeps its title if it can and the others
/// share the rest, the widest giving way first, down to their icon. Never wider than offered.
struct InspectorTabStripLayout: Layout {
    var selectedIndex: Int?
    var spacing: CGFloat = 2
    /// Icon only.
    static let minimumWidth: CGFloat = 30
    /// Icon and ×.
    static let selectedMinimumWidth: CGFloat = 46

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let sizes = subviews.map { $0.sizeThatFits(.unspecified) }
        let total = sizes.map(\.width).reduce(0, +) + spacing * CGFloat(max(subviews.count - 1, 0))
        let height = sizes.map(\.height).max() ?? 0
        return CGSize(width: proposal.width ?? total, height: proposal.height ?? height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let button = subviews.last else { return }
        let tabs = subviews.dropLast()
        let buttonWidth = button.sizeThatFits(.unspecified).width
        let available = bounds.width - buttonWidth - spacing * CGFloat(tabs.count)
        let widths = Self.widths(ideals: tabs.map { $0.sizeThatFits(.unspecified).width }, selected: selectedIndex, available: available)
        var x = bounds.minX
        for (index, tab) in tabs.enumerated() {
            tab.place(at: CGPoint(x: x, y: bounds.midY), anchor: .leading, proposal: ProposedViewSize(width: widths[index], height: bounds.height))
            x += widths[index] + spacing
        }
        button.place(at: CGPoint(x: x, y: bounds.midY), anchor: .leading, proposal: .unspecified)
    }

    /// The tabs' widths: their ideal widths when they fit in `available`, else the selected tab's
    /// ideal (as far as the others' minimums allow), and the rest shared out, narrowest first,
    /// none below its minimum.
    static func widths(ideals: [CGFloat], selected: Int?, available: CGFloat) -> [CGFloat] {
        guard ideals.reduce(0, +) > available else { return ideals }
        let minimums = ideals.indices.map { min(ideals[$0], $0 == selected ? selectedMinimumWidth : minimumWidth) }
        var widths = minimums
        var remaining = available
        var others = Array(ideals.indices)
        if let selected, ideals.indices.contains(selected) {
            others.removeAll { $0 == selected }
            let othersMinimum = others.map { minimums[$0] }.reduce(0, +)
            widths[selected] = max(minimums[selected], min(ideals[selected], remaining - othersMinimum))
            remaining -= widths[selected]
        }
        others.sort { ideals[$0] < ideals[$1] }
        for (position, index) in others.enumerated() {
            let share = remaining / CGFloat(others.count - position)
            widths[index] = max(minimums[index], min(ideals[index], share))
            remaining -= widths[index]
        }
        return widths
    }
}

/// One tab: icon and title, and × (always on the selected tab, on hover on the others).
private struct InspectorTab: View {
    let pane: WorkbenchInspector.Pane
    let isSelected: Bool
    let select: () -> Void
    let close: () -> Void

    @State private var hovering = false

    var body: some View {
        let showsClose = isSelected || hovering
        ZStack(alignment: .trailing) {
            Button(action: select) {
                HStack(spacing: 5) {
                    Image(systemName: pane.systemImage)
                        .font(.system(size: 11))
                        .frame(width: 14)
                    // The whole title, else as much as fits with "…", else none (a sliver of a
                    // word reads worse than the icon alone).
                    ViewThatFits(in: .horizontal) {
                        title.fixedSize()
                        title.truncationMode(.tail).frame(minWidth: 20, idealWidth: 20, maxWidth: .infinity, alignment: .leading)
                        Color.clear.frame(width: 0, height: 0)
                    }
                    // Room for × on the selected tab, so its title never runs under it.
                    if isSelected { Color.clear.frame(width: 14) }
                }
                .foregroundStyle(isSelected ? WorkbenchTheme.text : WorkbenchTheme.secondaryText)
                .padding(.leading, 7)
                .padding(.trailing, isSelected ? 4 : 8)
                .frame(minHeight: 28, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text(verbatim: pane.title))
            .accessibilityAddTraits(isSelected ? [.isSelected] : [])
            .accessibilityAction(named: Text("Close \(pane.title)"), close)
            if showsClose {
                Button(action: close) {
                    Image(systemName: "xmark")
                        .font(.system(size: 8, weight: .bold))
                        .foregroundStyle(WorkbenchTheme.secondaryText)
                        .frame(width: 16, height: 16)
                        .background {
                            // Over the title of a narrow tab, on hover.
                            if !isSelected {
                                RoundedRectangle(cornerRadius: 4).fill(WorkbenchTheme.hover)
                                    .background(RoundedRectangle(cornerRadius: 4).fill(WorkbenchTheme.sidebar))
                            }
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .hoverHighlight(cornerRadius: 4)
                .padding(.trailing, 4)
                .help(Text("Close \(pane.title)"))
                .accessibilityLabel(Text("Close \(pane.title)"))
            }
        }
        // As wide as its title; `InspectorTabStripLayout` narrows it when the strip is short of room.
        .frame(alignment: .leading)
        .background {
            let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
            shape.fill(isSelected ? WorkbenchTheme.text.opacity(0.09) : hovering ? WorkbenchTheme.hover : .clear)
                .overlay(shape.strokeBorder(.primary.opacity(isSelected ? 0.09 : 0), lineWidth: 0.5))
        }
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .onHover { hovering = $0 }
        .help(Text(verbatim: pane.title))
    }

    private var title: some View {
        Text(verbatim: pane.title)
            .font(.system(size: 12, weight: isSelected ? .medium : .regular))
            .lineLimit(1)
    }
}

/// What the + button offers, also listed when no tab is open: the panes with their shortcuts,
/// then a new side chat and the session's background tasks.
struct InspectorAddTabMenu: View {
    let store: LocalAgentStore
    let session: LocalSessionInfo
    let tabStore: InspectorTabStore
    /// After a choice.
    var done: () -> Void = {}

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            row(.changes)
            row(.files)
            row(.terminal)
            row(.simulator)
            row(.android)
            Divider().padding(.vertical, 4).padding(.horizontal, 6)
            item(systemImage: WorkbenchInspector.Pane.sideChat.systemImage, title: String(localized: "New Side Chat")) {
                ComposerCenter.shared.startSideChat(for: session.id)
                tabStore.open(.sideChat, in: session.id)
            }
            item(systemImage: WorkbenchInspector.Pane.tasks.systemImage, title: String(localized: "Background Tasks")) {
                tabStore.open(.tasks, in: session.id)
            } trailing: {
                let running = store.board.tasks(of: session.id).filter { $0.state.isActive }.count
                if running > 0 {
                    Text(verbatim: "\(running)")
                        .font(.system(size: 11, weight: .medium).monospacedDigit())
                        .foregroundStyle(WorkbenchTheme.secondaryText)
                }
            }
        }
    }

    private func row(_ pane: WorkbenchInspector.Pane) -> some View {
        item(systemImage: pane.systemImage, title: pane.title, shortcut: pane.shortcutLabel) {
            tabStore.open(pane, in: session.id)
        } trailing: {
            if pane == .changes {
                let changes = store.transcriptChanges(for: session.id)
                if !changes.isEmpty {
                    HStack(spacing: 3) {
                        Text(verbatim: "+\(changes.reduce(0) { $0 + $1.stats.added })")
                            .foregroundStyle(WorkbenchTheme.Status.success)
                        Text(verbatim: "−\(changes.reduce(0) { $0 + $1.stats.removed })")
                            .foregroundStyle(WorkbenchTheme.Status.failure)
                    }
                    .font(.system(size: 11, weight: .medium).monospacedDigit())
                }
            }
        }
    }

    private func item(systemImage: String, title: String, shortcut: String? = nil, action: @escaping () -> Void,
                      @ViewBuilder trailing: () -> some View = { EmptyView() }) -> some View {
        Button {
            action()
            done()
        } label: {
            HStack(spacing: 8) {
                Image(systemName: systemImage)
                    .font(.system(size: 12))
                    .foregroundStyle(WorkbenchTheme.secondaryText)
                    .frame(width: 18)
                Text(verbatim: title)
                    .font(.system(size: 13))
                    .foregroundStyle(WorkbenchTheme.text)
                    .lineLimit(1)
                trailing()
                Spacer(minLength: 8)
                if let shortcut {
                    Text(verbatim: shortcut)
                        .font(.system(size: 12))
                        .foregroundStyle(WorkbenchTheme.tertiaryText)
                        .accessibilityHidden(true)
                }
            }
            .padding(.horizontal, 8)
            .frame(minHeight: 28)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .hoverHighlight(cornerRadius: 5)
        .accessibilityLabel(Text(verbatim: title))
    }
}

/// The panel with every tab closed: what the + button offers, in the middle.
private struct InspectorNoTabs: View {
    let store: LocalAgentStore
    let session: LocalSessionInfo
    let tabStore: InspectorTabStore

    var body: some View {
        VStack(spacing: DS.Spacing.m) {
            Image(systemName: "plus.square.on.square")
                .font(.system(size: 22))
                .foregroundStyle(WorkbenchTheme.tertiaryText)
            Text("Open a Tab")
                .font(WorkbenchTheme.Fonts.sectionLabel)
                .foregroundStyle(WorkbenchTheme.secondaryText)
            InspectorAddTabMenu(store: store, session: session, tabStore: tabStore)
                .padding(6)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(WorkbenchTheme.surface))
                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(WorkbenchTheme.divider))
                .frame(maxWidth: 260)
        }
        .padding(DS.Spacing.m)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// The shortcuts that open the panes' tabs (⇧⌘D, ⇧⌘F, ⌘J), as invisible buttons of the session's
/// view, so they act on the session of the window they are pressed in.
struct InspectorTabShortcuts: View {
    let open: (WorkbenchInspector.Pane) -> Void

    var body: some View {
        ZStack {
            ForEach([WorkbenchInspector.Pane.changes, .files, .terminal]) { pane in
                if let shortcut = pane.shortcut {
                    Button(pane.title) { open(pane) }
                        .keyboardShortcut(shortcut)
                }
            }
        }
        .frame(width: 0, height: 0)
        .opacity(0)
        .accessibilityHidden(true)
    }
}

/// Each row represents one tool edit, including repeated edits to the same path.
private struct ChangesPane: View {
    let store: LocalAgentStore
    let session: LocalSessionInfo
    let changes: [LocalFileChange]

    var body: some View {
        if changes.isEmpty {
            PaneEmptyState(systemImage: "doc.badge.plus", text: Text("Files the agent edits show up here."))
        } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 8) {
                    ForEach(changes) { change in
                        ChangeRow(store: store, session: session, change: change)
                    }
                }
                .padding(DS.Spacing.s)
            }
        }
    }
}

private struct ChangeRow: View {
    let store: LocalAgentStore
    let session: LocalSessionInfo
    let change: LocalFileChange
    @State private var expanded = false
    @State private var confirming = false
    @State private var undoing = false
    @State private var undone = false
    @State private var error: String?

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Button { expanded.toggle() } label: {
                    HStack(spacing: 7) {
                        Image(systemName: expanded ? "chevron.down" : "chevron.right")
                            .font(.system(size: 10, weight: .semibold)).frame(width: 12)
                        Image(systemName: "doc.text").foregroundStyle(.secondary)
                        Text(verbatim: (change.path as NSString).lastPathComponent)
                            .font(.system(size: 13, weight: .medium)).lineLimit(1).truncationMode(.middle)
                        Spacer(minLength: 2)
                        let stats = change.stats
                        Text(verbatim: "+\(stats.added)").foregroundStyle(.green)
                        Text(verbatim: "−\(stats.removed)").foregroundStyle(.red)
                    }
                    .font(.caption.monospacedDigit()).frame(minHeight: 32)
                    .contentShape(Rectangle())
                }
                .help(Text(verbatim: change.path))
                Divider().frame(height: 13)
                Button { confirming = true } label: {
                    Image(systemName: undone ? "checkmark" : "arrow.uturn.backward")
                        .frame(width: 24, height: 26).contentShape(Rectangle())
                }
                .disabled(undoing || undone)
                .help(undone ? Text("Edit undone") : Text("Undo edit"))
                .accessibilityLabel(undone ? Text("Edit undone") : Text("Undo edit"))
            }
            .buttonStyle(.plain).padding(.leading, 8).padding(.trailing, 4).hoverHighlight()
            if let error { Text(verbatim: error).font(.caption).foregroundStyle(.red).padding(8) }
            if expanded {
                Divider()
                ReviewCodeView(store: store, sessionID: session.id, path: change.path, source: change.diff, diff: true)
                    .frame(height: min(480, max(210, CGFloat(change.diff.prefix(8192).filter { $0 == "\n" }.count) * 20)))
            }
        }
        .background(Color(nsColor: .textBackgroundColor).opacity(expanded ? 0.52 : 0.2))
        .clipShape(RoundedRectangle(cornerRadius: 9))
        .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(.primary.opacity(0.09)).allowsHitTesting(false))
        .alert("Undo this edit?", isPresented: $confirming) {
            Button("Cancel", role: .cancel) {}
            Button("Undo edit", role: .destructive) {
                undoing = true
                error = nil
                let cwd = session.cwd
                Task {
                    defer { undoing = false }
                    do {
                        try await Task.detached(priority: .userInitiated) { [change] in
                            try ReviewPatch.undo(change, cwd: cwd)
                        }.value
                        undone = true
                        FilesBrowserModel.model(for: session.id, cwd: cwd).refresh()
                    } catch { self.error = error.localizedDescription }
                }
            }
        } message: {
            Text(verbatim: change.path + "\n\n" + String(localized: "Only this edit will be reversed. Newly created files will be left empty."))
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
