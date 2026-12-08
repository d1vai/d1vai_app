import SwiftUI

/// The areas of a project workspace.
enum ChatArea: String, CaseIterable, Identifiable {
    case chat, preview, code

    var id: String { rawValue }

    var title: LocalizedStringKey {
        switch self {
        case .chat: return "Chat"
        case .preview: return "Preview"
        case .code: return "Code"
        }
    }

    var symbol: String {
        switch self {
        case .chat: return "bubble.left.and.text.bubble.right"
        case .preview: return "safari"
        case .code: return "chevron.left.forwardslash.chevron.right"
        }
    }
}

/// AI chat for a project, with the deployed preview and the project's code.
/// Hosted inside an existing navigation stack.
///
/// Narrow windows switch between Chat, Preview and Code with a segmented control. Wide windows
/// (iPad landscape, Mac) show the chat next to the preview or the code.
struct ProjectChatView: View {
    let project: Project

    @Environment(AppEnvironment.self) private var environment
    @Environment(MembershipStore.self) private var membership
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    #endif

    @State private var store: ChatStore?
    @State private var codeStore: CodeStore?
    /// Area shown in a narrow window.
    @State private var area: ChatArea = .chat
    /// Area shown next to the chat in a wide window.
    @State private var sideArea: ChatArea = .preview
    @State private var showsSide = true

    static let splitThreshold: CGFloat = 860

    init(project: Project) {
        self.project = project
    }

    var body: some View {
        Group {
            if let store, let codeStore {
                GeometryReader { geometry in
                    let wide = geometry.size.width >= ProjectChatView.splitThreshold
                    layout(store: store, codeStore: codeStore, wide: wide, width: geometry.size.width)
                        .toolbar { toolbar(wide: wide) }
                }
                .errorAlert("Something Went Wrong", message: Binding(get: { store.notice }, set: { store.notice = $0 }))
                .onAppear { store.appear() }
                .onDisappear { store.disappear() }
                .onChange(of: membership.canUseCloudWorkspace) { store.entitlementChanged() }
            } else {
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .navigationTitle(Text(verbatim: project.name))
        .inlineNavigationTitle()
        #if os(iOS)
        // The composer needs the bottom edge on iPhone; the tab bar returns when leaving the chat.
        .toolbar(horizontalSizeClass == .compact ? .hidden : .automatic, for: .tabBar)
        #endif
        .task { prepare() }
    }

    private func prepare() {
        guard store == nil else { return }
        var stream: ChatStreamProviding = ChatSocket(api: environment.api)
        #if DEBUG
        if environment.isDemo {
            DemoChat.install()
            stream = DemoChatStream()
            if let tab = DemoChat.initialTab.flatMap(ChatArea.init(rawValue:)) {
                area = tab
                if tab != .chat { sideArea = tab }
            }
        }
        #endif
        let chat = ChatStore(project: project, api: environment.api, stream: stream, membership: membership)
        store = chat
        codeStore = CodeStore(projectId: project.id, api: environment.api)
        #if DEBUG
        if environment.isDemo, let prompt = DemoChat.autoSendPrompt {
            Task {
                try? await Task.sleep(for: .seconds(1.2))
                chat.send(text: prompt)
            }
        }
        #endif
    }

    // MARK: - Layout

    @ViewBuilder
    private func layout(store: ChatStore, codeStore: CodeStore, wide: Bool, width: CGFloat) -> some View {
        if wide {
            #if os(macOS)
            HSplitView {
                chatPane(store)
                    .frame(minWidth: 340, idealWidth: 460, maxWidth: showsSide ? 640 : .infinity)
                if showsSide {
                    sidePane(store: store, codeStore: codeStore)
                        .frame(minWidth: 380, maxWidth: .infinity)
                }
            }
            #else
            HStack(spacing: 0) {
                chatPane(store)
                    .frame(width: showsSide ? min(max(width * 0.42, 360), 520) : nil)
                if showsSide {
                    Divider()
                    sidePane(store: store, codeStore: codeStore)
                }
            }
            #endif
        } else {
            switch area {
            case .chat: chatPane(store)
            case .preview: previewPane(store)
            case .code: CodePane(store: codeStore)
            }
        }
    }

    private func chatPane(_ store: ChatStore) -> some View {
        VStack(spacing: 0) {
            ChatStatusBar(store: store)
            Group {
                switch store.historyPhase {
                case .loading:
                    ChatSkeleton()
                case .failed(let error):
                    ErrorStateView(error: error) { Task { await store.loadHistory() } }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                case .loaded:
                    if store.messages.isEmpty {
                        ChatEmptyState(projectName: project.name, disabled: !store.canCompose) { store.draft = $0 }
                    } else {
                        ChatTranscriptView(store: store, openPreview: showPreview)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            ChatComposer(store: store)
        }
        .background(Color.groupedBackground)
    }

    @ViewBuilder
    private func sidePane(store: ChatStore, codeStore: CodeStore) -> some View {
        if sideArea == .code {
            CodePane(store: codeStore)
        } else {
            previewPane(store)
        }
    }

    private func previewPane(_ store: ChatStore) -> some View {
        PreviewPane(store: store, isDemo: environment.isDemo) {
            store.draft = String(localized: "Deploy a preview of the project.")
            area = .chat
        }
    }

    private func showPreview() {
        area = .preview
        sideArea = .preview
        showsSide = true
    }

    // MARK: - Toolbar

    @ToolbarContentBuilder
    private func toolbar(wide: Bool) -> some ToolbarContent {
        if wide {
            ToolbarItem(placement: .primaryAction) {
                Picker(selection: $sideArea) {
                    Label(ChatArea.preview.title, systemImage: ChatArea.preview.symbol).tag(ChatArea.preview)
                    Label(ChatArea.code.title, systemImage: ChatArea.code.symbol).tag(ChatArea.code)
                } label: {
                    Text("Side panel")
                }
                .pickerStyle(.segmented)
                .labelStyle(.titleOnly)
                .fixedSize()
                .disabled(!showsSide)
                .help(Text("Show the preview or the code next to the chat"))
            }
            ToolbarItem(placement: .primaryAction) {
                Button {
                    withAnimation(.snappy(duration: 0.25)) { showsSide.toggle() }
                } label: {
                    Label {
                        showsSide ? Text("Hide Side Panel") : Text("Show Side Panel")
                    } icon: {
                        Image(systemName: "sidebar.trailing")
                    }
                }
                .keyboardShortcut("0", modifiers: [.command, .option])
            }
        } else {
            ToolbarItem(placement: .principal) {
                Picker(selection: $area) {
                    ForEach(ChatArea.allCases) { item in
                        Text(item.title).tag(item)
                    }
                } label: {
                    Text("Area")
                }
                .pickerStyle(.segmented)
                .fixedSize()
            }
        }
    }
}

/// Placeholder rows while history loads.
private struct ChatSkeleton: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text(verbatim: "Add a delivery slot picker to the checkout page")
                .padding(.horizontal, 14)
                .padding(.vertical, 9)
                .background(Color.secondary.opacity(0.2), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                .frame(maxWidth: .infinity, alignment: .trailing)
            ForEach(0..<3, id: \.self) { _ in
                VStack(alignment: .leading, spacing: 6) {
                    Text(verbatim: "The slot picker is in place and the checkout form uses it now.")
                    Text(verbatim: "Same-day slots close at two in the afternoon.")
                }
            }
            Spacer()
        }
        .redacted(reason: .placeholder)
        .frame(maxWidth: 760, alignment: .leading)
        .padding(DS.Spacing.l)
        .frame(maxWidth: .infinity)
        .accessibilityHidden(true)
    }
}

#if DEBUG
#Preview {
    NavigationStack {
        ProjectChatView(project: DemoData.projects[0])
    }
    .appEnvironment(.demo())
}
#endif
