import SwiftUI

/// Terminal tab: shell sessions for the user's workspaces. Hosted in a navigation stack.
///
/// iPhone shows one session at a time; iPad and Mac keep several open in a tab strip.
struct TerminalRootView: View {
    @Environment(AppEnvironment.self) private var environment
    @Environment(\.scenePhase) private var scenePhase
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    #endif

    init() {}

    private var store: TerminalStore { environment.terminal }

    private var supportsMultipleSessions: Bool {
        #if os(iOS)
        horizontalSizeClass == .regular
        #else
        true
        #endif
    }

    var body: some View {
        Group {
            if let session = store.selected {
                TerminalSessionScreen(store: store, session: session, multiple: supportsMultipleSessions)
            } else {
                TerminalStartView { target in
                    store.open(target, replacing: !supportsMultipleSessions)
                }
            }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { store.resumeAll() }
        }
        #if DEBUG
        .task { openDemoRouteIfNeeded() }
        #endif
    }

    #if DEBUG
    private static var didOpenDemoRoute = false

    private func openDemoRouteIfNeeded() {
        guard !TerminalRootView.didOpenDemoRoute, let route = DemoMode.route, route.hasPrefix("terminal-") else { return }
        TerminalRootView.didOpenDemoRoute = true
        let project = ShellTarget.project(id: "demo-1", name: "Bloom Florist")
        switch route {
        case "terminal-session":
            store.open(project, replacing: true)
        case "terminal-multi":
            store.open(.workspace)
            store.open(.project(id: "demo-2", name: "Trailhead"))
            store.open(project)
        default:
            break
        }
    }
    #endif
}

// MARK: - Start

/// Pick what to open a shell in: the cloud workspace or one of the projects.
struct TerminalStartView: View {
    @Environment(ProjectListStore.self) private var projects
    @Environment(MembershipStore.self) private var membership
    @Environment(AppRouter.self) private var router
    @State private var query = ""
    let open: (ShellTarget) -> Void

    var body: some View {
        List {
            if !membership.canUseCloudWorkspace {
                Section { TerminalQuotaBanner() }
            }

            Section {
                Button {
                    open(.workspace)
                } label: {
                    TerminalTargetRow(systemImage: "cloud", title: Text("Workspace"),
                                      subtitle: Text("A shell in your personal cloud workspace."))
                }
                .buttonStyle(.plain)
            } header: {
                Text("Cloud Workspace")
            }

            Section {
                projectRows
            } header: {
                Text("Projects")
            } footer: {
                Text("Sessions run in the cloud and count toward your plan's monthly workspace hours.")
            }
        }
        .platformGroupedListStyle()
        .navigationTitle("Terminal")
        .searchable(text: $query, prompt: Text("Search projects"))
        .refreshable { await reload() }
        .task { await projects.load() }
        .onChange(of: router.refreshToken) { _, _ in
            Task { await reload() }
        }
    }

    @ViewBuilder
    private var projectRows: some View {
        switch projects.state {
        case .idle, .loading:
            ForEach(0..<3, id: \.self) { _ in
                TerminalTargetRow(emoji: "📦", title: Text(verbatim: "Project name"), subtitle: Text(verbatim: "Short project description"))
            }
            .redacted(reason: .placeholder)
            .accessibilityHidden(true)
        case .failed(let error):
            ErrorStateView(error: error) { Task { await projects.load(force: true) } }
                .listRowBackground(Color.clear)
        case .loaded(let all):
            let visible = projects.filtered(by: query).filter { $0.status.lowercased() != "archived" }
            if all.isEmpty {
                Text("Projects you create appear here.")
                    .foregroundStyle(.secondary)
            } else if visible.isEmpty {
                ContentUnavailableView.search(text: query)
                    .listRowBackground(Color.clear)
            } else {
                ForEach(visible) { project in
                    Button {
                        open(.project(id: project.id, name: project.name))
                    } label: {
                        TerminalTargetRow(emoji: project.emoji, title: Text(verbatim: project.name.isEmpty ? project.id : project.name),
                                          subtitle: project.summary.isEmpty ? nil : Text(verbatim: project.summary))
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private func reload() async {
        async let list: Void = projects.load(force: true)
        async let plan: Void = membership.refresh()
        _ = await (list, plan)
    }
}

private struct TerminalTargetRow: View {
    var systemImage: String?
    var emoji: String?
    let title: Text
    let subtitle: Text?

    init(systemImage: String? = nil, emoji: String? = nil, title: Text, subtitle: Text?) {
        self.systemImage = systemImage
        self.emoji = emoji
        self.title = title
        self.subtitle = subtitle
    }

    var body: some View {
        HStack(spacing: DS.Spacing.m) {
            EmojiAvatar(emoji: emoji, fallbackSystemImage: systemImage ?? "shippingbox.fill", size: 36)
            VStack(alignment: .leading, spacing: 2) {
                title.font(.body.weight(.medium)).lineLimit(1)
                subtitle?.font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
            }
            Spacer(minLength: DS.Spacing.s)
            Image(systemName: "terminal")
                .foregroundStyle(.tertiary)
                .accessibilityHidden(true)
        }
        .padding(.vertical, 2)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
    }
}

// MARK: - Session

struct TerminalSessionScreen: View {
    @Environment(ProjectListStore.self) private var projects
    let store: TerminalStore
    let session: TerminalSession
    let multiple: Bool

    @State private var confirmEnd = false

    var body: some View {
        VStack(spacing: 0) {
            if multiple {
                TerminalTabStrip(store: store, newSessionMenu: { AnyView(newSessionItems) })
                Divider()
            }
            content
        }
        .navigationTitle(Text(verbatim: session.target.displayName))
        .inlineNavigationTitle()
        .toolbar { toolbar }
        .confirmationDialog("End this session?", isPresented: $confirmEnd, titleVisibility: .visible) {
            Button("End Session", role: .destructive) { store.close(session) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Programs still running in this shell will be stopped.")
        }
    }

    @ViewBuilder
    private var content: some View {
        if session.phase == .quotaExhausted {
            TerminalQuotaView { store.close(session) }
        } else {
            VStack(spacing: 0) {
                TerminalStatusBar(session: session)
                Divider()
                TerminalSurface(session: session)
                    .id(session.id)
                    .overlay { TerminalPhaseOverlay(session: session, restart: restart, close: { store.close(session) }) }
                    #if os(iOS)
                    .ignoresSafeArea(.container, edges: .bottom)
                    #endif
            }
        }
    }

    @ViewBuilder
    private var newSessionItems: some View {
        Button {
            store.open(.workspace)
        } label: {
            Label("Workspace", systemImage: "cloud")
        }
        let available = projects.projects.filter { $0.status.lowercased() != "archived" }
        if !available.isEmpty {
            Section("Projects") {
                ForEach(available.prefix(30)) { project in
                    Button {
                        store.open(.project(id: project.id, name: project.name))
                    } label: {
                        Text(verbatim: project.name.isEmpty ? project.id : project.name)
                    }
                }
            }
        }
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .primaryAction) {
            Menu {
                Section {
                    Button {
                        session.interrupt()
                    } label: {
                        Label("Send Ctrl-C", systemImage: "stop.circle")
                    }
                    .disabled(!session.acceptsInput)
                    Button {
                        session.clear()
                    } label: {
                        Label("Clear", systemImage: "eraser")
                    }
                    .keyboardShortcut("k", modifiers: .command)
                }
                Section {
                    Button {
                        if let text = session.view.getSelection(), !text.isEmpty { PlatformPasteboard.copy(text) }
                    } label: {
                        Label("Copy Selection", systemImage: "doc.on.doc")
                    }
                    Button {
                        if let text = PlatformPasteboard.string, !text.isEmpty { session.send(text: text) }
                    } label: {
                        Label("Paste", systemImage: "doc.on.clipboard")
                    }
                    .disabled(!session.acceptsInput)
                }
                Section {
                    Button {
                        store.adjustFontSize(by: 1)
                    } label: {
                        Label("Bigger Text", systemImage: "textformat.size.larger")
                    }
                    .keyboardShortcut("+", modifiers: .command)
                    .disabled(store.fontSize >= TerminalStore.fontSizeRange.upperBound)
                    Button {
                        store.adjustFontSize(by: -1)
                    } label: {
                        Label("Smaller Text", systemImage: "textformat.size.smaller")
                    }
                    .keyboardShortcut("-", modifiers: .command)
                    .disabled(store.fontSize <= TerminalStore.fontSizeRange.lowerBound)
                    Button {
                        store.resetFontSize()
                    } label: {
                        Label("Default Text Size", systemImage: "textformat.size")
                    }
                    .keyboardShortcut("0", modifiers: .command)
                }
                Section {
                    if case .failed = session.phase {
                        Button {
                            session.retry()
                        } label: {
                            Label("Reconnect", systemImage: "arrow.clockwise")
                        }
                    }
                    Button(role: .destructive) {
                        if session.isLive { confirmEnd = true } else { store.close(session) }
                    } label: {
                        Label("End Session", systemImage: "xmark.circle")
                    }
                }
            } label: {
                Label("Session Actions", systemImage: "ellipsis.circle")
            }
        }
        #if os(macOS)
        ToolbarItem {
            Button {
                session.interrupt()
            } label: {
                Label("Send Ctrl-C", systemImage: "stop.circle")
            }
            .disabled(!session.acceptsInput)
            .help(Text("Send Ctrl-C"))
        }
        #endif
    }

    private func restart() {
        let target = session.target
        store.close(session)
        store.open(target)
    }
}

/// Connection state and the shell's current directory.
private struct TerminalStatusBar: View {
    let session: TerminalSession

    var body: some View {
        HStack(spacing: DS.Spacing.s) {
            pill
            if !session.cwd.isEmpty {
                Label {
                    Text(verbatim: session.cwd)
                        .font(.caption.monospaced())
                        .lineLimit(1)
                        .truncationMode(.head)
                } icon: {
                    Image(systemName: "folder")
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                .accessibilityLabel(Text("Current directory: \(session.cwd)"))
                .contextMenu {
                    Button {
                        PlatformPasteboard.copy(session.cwd)
                    } label: {
                        Label("Copy Path", systemImage: "doc.on.doc")
                    }
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, DS.Spacing.m)
        .padding(.vertical, 6)
        .background(.bar)
    }

    @ViewBuilder
    private var pill: some View {
        switch session.phase {
        case .starting: StatusPill("Starting", systemImage: "hourglass", tone: .warning)
        case .connecting: StatusPill("Connecting", systemImage: "bolt.horizontal", tone: .warning)
        case .ready: StatusPill("Connected", systemImage: "circle.fill", tone: .success)
        case .reconnecting: StatusPill("Reconnecting", systemImage: "arrow.triangle.2.circlepath", tone: .warning)
        case .exited, .ended: StatusPill("Ended", systemImage: "stop.fill", tone: .neutral)
        case .failed: StatusPill("Disconnected", systemImage: "bolt.slash", tone: .danger)
        case .quotaExhausted: StatusPill("Limit Reached", systemImage: "clock.badge.exclamationmark", tone: .danger)
        }
    }
}

/// What is drawn over the terminal while it is not usable.
private struct TerminalPhaseOverlay: View {
    let session: TerminalSession
    let restart: () -> Void
    let close: () -> Void

    var body: some View {
        switch session.phase {
        case .starting:
            progress(Text("Starting your workspace…"))
        case .connecting:
            progress(Text("Connecting…"))
        case .reconnecting(let attempt):
            progress(Text("Connection lost. Reconnecting (attempt \(attempt))…"))
        case .exited(let code, let signal):
            card(title: Text("Session Ended"), message: TerminalPhaseOverlay.exitText(code: code, signal: signal)) {
                Button("New Session", action: restart).buttonStyle(.borderedProminent)
                Button("Close", action: close).buttonStyle(.bordered)
            }
        case .failed(let message, let canRetry):
            card(title: Text("Disconnected"), message: Text(verbatim: message)) {
                if canRetry {
                    Button("Reconnect") { session.retry() }.buttonStyle(.borderedProminent)
                } else {
                    Button("New Session", action: restart).buttonStyle(.borderedProminent)
                }
                Button("Close", action: close).buttonStyle(.bordered)
            }
        case .ready, .quotaExhausted, .ended:
            EmptyView()
        }
    }

    private static func exitText(code: Int?, signal: String?) -> Text {
        if let signal, !signal.isEmpty { return Text("The shell was stopped by \(signal).") }
        if let code { return Text("The shell exited with code \(code).") }
        return Text("The shell exited.")
    }

    private func progress(_ text: Text) -> some View {
        HStack(spacing: DS.Spacing.s) {
            ProgressView().controlSize(.small)
            text.font(.subheadline)
        }
        .padding(.horizontal, DS.Spacing.l)
        .padding(.vertical, DS.Spacing.m)
        .background(.regularMaterial, in: Capsule())
        .shadow(color: .black.opacity(0.12), radius: 8, y: 2)
        .accessibilityElement(children: .combine)
    }

    private func card(title: Text, message: Text, @ViewBuilder actions: () -> some View) -> some View {
        VStack(spacing: DS.Spacing.m) {
            title.font(.headline)
            message.font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
            HStack(spacing: DS.Spacing.m) { actions() }
        }
        .padding(DS.Spacing.xl)
        .frame(maxWidth: 340)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: DS.Radius.card, style: .continuous))
        .shadow(color: .black.opacity(0.15), radius: 12, y: 4)
        .padding(DS.Spacing.l)
    }
}

/// Open sessions as tabs, with a menu to start another (iPad and Mac).
private struct TerminalTabStrip: View {
    let store: TerminalStore
    let newSessionMenu: () -> AnyView

    var body: some View {
        HStack(spacing: 0) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(store.sessions) { session in
                        TerminalTab(session: session, isSelected: session.id == store.selected?.id,
                                    select: { store.selectedID = session.id }, close: { store.close(session) })
                    }
                }
                .padding(.horizontal, DS.Spacing.s)
                .padding(.vertical, TerminalTabMetrics.stripPadding)
            }
            Divider().frame(height: 20)
            Menu {
                newSessionMenu()
            } label: {
                Label("New Session", systemImage: "plus")
                    .labelStyle(.iconOnly)
                    .frame(width: TerminalTabMetrics.newSessionWidth, height: TerminalTabMetrics.height)
                    .contentShape(Rectangle())
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .keyboardShortcut("t", modifiers: .command)
            .help(Text("New Session"))
        }
        .background(.bar)
    }
}

/// Touch needs taller tabs and a wider close button than a pointer does.
private enum TerminalTabMetrics {
    #if os(iOS)
    static let height: CGFloat = 36
    static let closeWidth: CGFloat = 32
    static let newSessionWidth: CGFloat = 44
    static let trailingPadding: CGFloat = 0
    static let verticalPadding: CGFloat = 0
    static let stripPadding: CGFloat = 4
    #else
    static let height: CGFloat = 16
    static let closeWidth: CGFloat = 16
    static let newSessionWidth: CGFloat = 36
    static let trailingPadding: CGFloat = 6
    static let verticalPadding: CGFloat = 5
    static let stripPadding: CGFloat = 6
    #endif
}

private struct TerminalTab: View {
    let session: TerminalSession
    let isSelected: Bool
    let select: () -> Void
    let close: () -> Void
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 6) {
            Button(action: select) {
                HStack(spacing: 6) {
                    Circle()
                        .fill(indicator)
                        .frame(width: 7, height: 7)
                        .accessibilityHidden(true)
                    Text(verbatim: session.target.displayName)
                        .font(.subheadline)
                        .lineLimit(1)
                }
                .frame(minHeight: TerminalTabMetrics.height)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(isSelected ? .isSelected : [])
            Button(action: close) {
                Image(systemName: "xmark")
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(.secondary)
                    .frame(width: TerminalTabMetrics.closeWidth, height: TerminalTabMetrics.height)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .opacity(isSelected || hovering ? 1 : 0.4)
            .accessibilityLabel(Text("End Session"))
        }
        .padding(.leading, 10)
        .padding(.trailing, TerminalTabMetrics.trailingPadding)
        .padding(.vertical, TerminalTabMetrics.verticalPadding)
        .background(isSelected ? AnyShapeStyle(Color.accentColor.opacity(0.16)) : AnyShapeStyle(.quaternary.opacity(hovering ? 0.9 : 0.5)),
                    in: RoundedRectangle(cornerRadius: 7, style: .continuous))
        .onHover { hovering = $0 }
        .contextMenu {
            Button(role: .destructive, action: close) {
                Label("End Session", systemImage: "xmark.circle")
            }
        }
    }

    private var indicator: Color {
        switch session.phase {
        case .ready: return .green
        case .starting, .connecting, .reconnecting: return .orange
        case .failed, .quotaExhausted: return .red
        case .exited, .ended: return .secondary
        }
    }
}

#if DEBUG
#Preview {
    NavigationStack { TerminalRootView() }
        .appEnvironment(.demo())
}
#endif
