#if os(iOS)
import SwiftUI

/// The sessions of one computer. In a wide window the conversation sits beside the list.
struct RemoteSessionsView: View {
    let session: RemoteComputerSession
    let platform: String

    @State private var selected: LocalSessionID?
    @State private var search = ""
    @State private var creating = false
    @State private var wide = false
    @Environment(\.horizontalSizeClass) private var sizeClass

    private var store: LocalAgentStore { session.store }

    var body: some View {
        GeometryReader { geometry in
            Group {
                if fits(geometry.size.width) {
                    HStack(spacing: 0) {
                        list.frame(width: min(360, geometry.size.width * 0.38))
                        Divider().ignoresSafeArea()
                        detail
                    }
                } else {
                    list
                }
            }
            .onChange(of: fits(geometry.size.width), initial: true) { _, value in wide = value }
        }
        .navigationTitle(Text(verbatim: session.name))
        .navigationBarTitleDisplayMode(.inline)
        .navigationDestination(item: Binding(get: { wide ? nil : selected }, set: { if !wide { selected = $0 } })) { id in
            RemoteConversationView(session: session, sessionId: id, embedded: false)
        }
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Menu {
                    if let access = session.access {
                        Section(RemoteComputerText.explanation(access)) {
                            Label(RemoteComputerText.title(access), systemImage: "checkmark.shield")
                        }
                    }
                } label: {
                    Image(systemName: "info.circle")
                }
                .accessibilityLabel(Text("Access"))
                Button { creating = true } label: { Image(systemName: "square.and.pencil") }
                    .disabled(!session.may(.createSession))
                    .accessibilityLabel(Text("New Session"))
                    .accessibilityHint(Text(verbatim: session.reason(for: .createSession) ?? ""))
                    .keyboardShortcut("n", modifiers: [.command, .shift])
            }
        }
        .sheet(isPresented: $creating) {
            RemoteNewSessionView(session: session) { id in
                creating = false
                selected = id
            }
        }
        .errorAlert("Something Went Wrong", message: Binding(get: { selected == nil ? store.lastError : nil },
                                                            set: { store.lastError = $0 }))
        #if DEBUG
        .task { await openDemoScreen() }
        #endif
    }

    @ViewBuilder
    private var detail: some View {
        if let selected, store.session(selected) != nil {
            RemoteConversationView(session: session, sessionId: selected, embedded: true)
                .id(selected)
        } else {
            ContentUnavailableView("Select a Session", systemImage: "bubble.left.and.text.bubble.right")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    /// Two columns need a regular width and room for both.
    private func fits(_ width: CGFloat) -> Bool { sizeClass == .regular && width >= 680 }

    private var list: some View {
        let pending = Set(store.transcriptStates.filter { !$0.value.pendingApprovals.isEmpty }.keys)
        let sections = RemoteSessionList.sections(store.sessions, search: search, pending: pending)
        return List {
            ForEach(sections) { section in
                Section {
                    ForEach(section.sessions) { info in
                        row(info, needsAnswer: section.needsAnswer, pending: pending.contains(info.id))
                    }
                } header: {
                    header(section)
                }
            }
        }
        .listStyle(.insetGrouped)
        .modifier(RemoteSessionSearch(text: $search, inColumn: wide))
        .refreshable {
            session.retry()
            await store.reload()
        }
        .overlay {
            if sections.isEmpty { emptyState }
        }
        .safeAreaInset(edge: .top, spacing: 0) { RemoteConnectionBar(session: session) }
    }

    @ViewBuilder
    private var emptyState: some View {
        if !search.isEmpty, !store.sessions.isEmpty {
            ContentUnavailableView.search(text: search)
        } else if session.isConnected, store.hasListed {
            ContentUnavailableView {
                Label("No Sessions Yet", systemImage: "bubble.left.and.text.bubble.right")
            } description: {
                Text("Start a session in a project folder on the Mac, then new ones can be started from here.")
            }
        } else if session.isConnected {
            ProgressView("Loading…")
        } else if case .connecting = session.state {
            ProgressView("Connecting…")
        } else {
            ContentUnavailableView {
                Label("Not Connected", systemImage: "desktopcomputer.trianglebadge.exclamationmark")
            } description: {
                Text("Sessions appear when the computer is connected again.")
            }
        }
    }

    private func header(_ section: RemoteSessionSection) -> some View {
        Group {
            if section.needsAnswer {
                Text(verbatim: section.title).foregroundStyle(.orange)
            } else {
                Text(verbatim: section.title)
            }
        }
        .font(.subheadline.weight(.semibold))
        .textCase(nil)
        .accessibilityAddTraits(.isHeader)
    }

    private func row(_ info: LocalSessionInfo, needsAnswer: Bool, pending: Bool) -> some View {
        Button {
            selected = info.id
        } label: {
            RemoteSessionRow(info: info, status: RemoteSessionStatus(info, hasPending: pending),
                             folder: needsAnswer ? (info.folder as NSString).lastPathComponent : nil,
                             showsChevron: !wide)
        }
        .tint(.primary)
        .listRowBackground(wide && selected == info.id ? Color.accentColor.opacity(0.14) : Color.cardBackground)
        .accessibilityAddTraits(wide && selected == info.id ? .isSelected : [])
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            if session.may(.changeSettings, in: info.id) {
                Button {
                    if selected == info.id { selected = nil }
                    store.archiveSession(info.id)
                } label: {
                    Label("Archive", systemImage: "archivebox")
                }
                .tint(.indigo)
            }
        }
    }

    #if DEBUG
    private func openDemoScreen() async {
        guard let screen = RemoteDemoScreen.take(.sessions) else { return }
        for _ in 0..<50 where store.sessions.isEmpty { try? await Task.sleep(for: .milliseconds(100)) }
        switch screen {
        case "new": creating = true
        case "sessions", "offline": break
        case "docs": selected = "ses_docs"
        case "release": selected = "ses_release"
        case "plan": selected = "ses_emails"
        default: selected = "ses_checkout"
        }
    }
    #endif
}

/// The navigation bar's search field spans the conversation too, so beside it the list has its own.
private struct RemoteSessionSearch: ViewModifier {
    @Binding var text: String
    let inColumn: Bool

    func body(content: Content) -> some View {
        if inColumn {
            content.safeAreaInset(edge: .top, spacing: 0) {
                HStack(spacing: DS.Spacing.s) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary).accessibilityHidden(true)
                    TextField("Search", text: $text)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                    if !text.isEmpty {
                        Button { text = "" } label: {
                            Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary).expandedHitArea(10)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(Text("Clear"))
                    }
                }
                .padding(.horizontal, DS.Spacing.m)
                .frame(minHeight: 40)
                .background(Color(uiColor: .tertiarySystemFill), in: Capsule())
                .padding(.horizontal, DS.Spacing.l)
                .padding(.vertical, DS.Spacing.s)
            }
        } else {
            content.searchable(text: $text, placement: .navigationBarDrawer(displayMode: .automatic), prompt: Text("Search"))
        }
    }
}

private struct RemoteSessionRow: View {
    let info: LocalSessionInfo
    let status: RemoteSessionStatus
    let folder: String?
    let showsChevron: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: DS.Spacing.m) {
            Text(verbatim: info.emoji ?? "💬")
                .font(.title3)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(verbatim: info.title)
                    .font(.body)
                    .lineLimit(typeSize.isAccessibilitySize ? nil : 2)
                // Side by side where it fits, else one under another.
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: DS.Spacing.s) { meta.lineLimit(1) }.fixedSize()
                    VStack(alignment: .leading, spacing: 2) { meta }
                }
                .font(.footnote)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if showsChevron {
                Image(systemName: "chevron.right")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
            }
        }
        .padding(.vertical, 2)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private var meta: some View {
        Label {
            Text(verbatim: status.title)
        } icon: {
            Image(systemName: status.symbol)
                .symbolEffect(.pulse, isActive: status == .running && !reduceMotion)
        }
        .labelStyle(RemoteTightLabelStyle())
        .foregroundStyle(tint)
        Text(Date(timeIntervalSince1970: TimeInterval(info.updatedAt) / 1000), format: .relative(presentation: .named))
            .foregroundStyle(.secondary)
        if let folder {
            Text(verbatim: folder).foregroundStyle(.secondary)
        }
    }

    private var tint: Color {
        switch status {
        case .running: .accentColor
        case .waiting: .orange
        case .interrupted: .red
        case .done, .fresh: .secondary
        }
    }
}

/// Icon and title close together.
struct RemoteTightLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 4) {
            configuration.icon
            configuration.title
        }
    }
}
#endif
