#if os(macOS)
import AppKit
import SwiftUI

/// The New Session page (⌘N): a large composer and, under it, where the session runs, its
/// folder, environment, worktree, model and permission mode. Sending starts the session and the
/// page gives way to it. Shown in the workbench detail while `NewSessionCenter.isPresented`.
struct NewSessionPage: View {
    let store: LocalAgentStore

    @Environment(AppEnvironment.self) private var environment
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var composerFocused: Bool
    @State private var dropTargeted = false
    @State private var confirmingBypass = false
    @State private var creatingEnvironment = false

    private var center: NewSessionCenter { .shared }
    private var draft: NewSessionModel { center.draft }

    var body: some View {
        @Bindable var draft = draft
        GeometryReader { proxy in
            ScrollView {
                content
                    .frame(maxWidth: .infinity, minHeight: proxy.size.height)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .overlay {
            if dropTargeted {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(WorkbenchTheme.accent, style: StrokeStyle(lineWidth: 2, dash: [6, 4]))
                    .padding(DS.Spacing.m)
                    .allowsHitTesting(false)
                    .transition(.opacity)
            }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: dropTargeted)
        .dropDestination(for: URL.self) { urls, _ in
            guard let folder = urls.first(where: LocalSessionActions.isFolder) else { return false }
            draft.place = .thisMac
            Task { await draft.select(folder: folder.path, store: store) }
            return true
        } isTargeted: { dropTargeted = $0 }
        .navigationTitle(Text("New Session"))
        .bypassPermissionsConfirmation(isPresented: $confirmingBypass) { draft.confirmBypass() }
        .sheet(item: $draft.pendingMerge) { pending in
            EnvMergeSheet(pending: pending) { mode in
                Task { await draft.merge(pending, mode: mode, store: store) }
            }
        }
        .sheet(isPresented: $creatingEnvironment) {
            CreateEnvironmentSheet(defaultName: defaultEnvironmentName) { name, services in
                try await draft.createEnvironment(name: name, services: services, store: store, api: environment.api,
                                                  projectList: environment.projectList)
            } onFinished: { pending in
                guard let pending else { return }
                // Shown once the creation sheet has gone.
                Task {
                    try? await Task.sleep(for: .milliseconds(350))
                    draft.pendingMerge = pending
                }
            }
        }
        .task {
            store.connect(launchDaemon: true)
            composerFocused = true
            await draft.prepare(store: store, isDemo: environment.isDemo)
        }
        .onChange(of: center.focusRequest) { _, _ in
            composerFocused = true
            Task { await draft.prepare(store: store, isDemo: environment.isDemo) }
        }
        .onChange(of: store.connection.isConnected) { _, connected in
            guard connected else { return }
            Task { await draft.prepare(store: store, isDemo: environment.isDemo) }
        }
    }

    private var content: some View {
        VStack(spacing: DS.Spacing.l) {
            Text("New Session")
                .font(WorkbenchTheme.Fonts.pageTitle)
                .foregroundStyle(WorkbenchTheme.text)
                .accessibilityAddTraits(.isHeader)
            composer
            NewSessionOptionsBar(store: store, draft: draft, confirmingBypass: $confirmingBypass,
                                 creatingEnvironment: $creatingEnvironment)
            statusLine
        }
        .frame(maxWidth: 760)
        .padding(.horizontal, DS.Spacing.xl)
        .padding(.vertical, 48)
    }

    // MARK: Composer

    private var composer: some View {
        @Bindable var draft = draft
        return VStack(alignment: .leading, spacing: 10) {
            TextField("Describe a task or ask a question", text: $draft.text, axis: .vertical)
                .textFieldStyle(.plain)
                .font(.system(size: 16))
                .foregroundStyle(WorkbenchTheme.text)
                .lineLimit(4...14)
                .focused($composerFocused)
                .onSubmit(send)
                .onKeyPress(.tab, phases: .down) { press in
                    guard press.modifiers.contains(.shift) else { return .ignored }
                    center.cyclePermission(store: store)
                    return .handled
                }
                .accessibilityLabel(Text("Task"))
            HStack(spacing: 8) {
                Button {} label: {
                    Image(systemName: "plus")
                        .frame(width: 22, height: 22)
                }
                .buttonStyle(.ghost)
                .disabled(true)
                .help(Text("Attachments are not available yet"))
                .accessibilityLabel(Text("Add Attachment"))
                Spacer()
                sendButton
            }
        }
        .padding(14)
        .newSessionComposerBackground()
    }

    private var sendButton: some View {
        let blocker = blocker
        let enabled = isCloud || blocker == nil
        return Button(action: send) {
            Group {
                if draft.isSending {
                    ProgressView().controlSize(.small)
                } else {
                    Image(systemName: isCloud ? "cloud" : "arrow.up")
                        .font(.system(size: 13, weight: .bold))
                }
            }
            .frame(width: 28, height: 28)
            .foregroundStyle(.white)
            .background(Circle().fill(enabled ? WorkbenchTheme.accent : WorkbenchTheme.tertiaryText))
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .keyboardShortcut(.return, modifiers: .command)
        .help(isCloud ? Text("Open in the cloud project's chat") : Text(verbatim: blocker?.message ?? String(localized: "Start Session")))
        .accessibilityLabel(isCloud ? Text("Open in Cloud") : Text("Start Session"))
        .accessibilityHint(Text(verbatim: blocker?.message ?? ""))
    }

    /// The error, the last notice, or why Send is disabled.
    @ViewBuilder
    private var statusLine: some View {
        if let error = draft.error {
            Label {
                Text(verbatim: error)
            } icon: {
                Image(systemName: "exclamationmark.triangle.fill")
            }
            .foregroundStyle(WorkbenchTheme.Status.failure)
            .font(WorkbenchTheme.Fonts.caption)
            .frame(maxWidth: .infinity, alignment: .leading)
            .textSelection(.enabled)
            .onTapGesture { draft.error = nil }
            .accessibilityAddTraits(.isStaticText)
        } else if case .cloud(let project) = draft.place {
            Text("The text opens in the chat of \(project.name), ready to send.")
                .font(WorkbenchTheme.Fonts.caption)
                .foregroundStyle(WorkbenchTheme.secondaryText)
                .frame(maxWidth: .infinity, alignment: .leading)
        } else if let blocker, blocker != .emptyText, blocker != .sending {
            Label {
                Text(verbatim: blocker.message)
            } icon: {
                Image(systemName: "info.circle")
            }
            .font(WorkbenchTheme.Fonts.caption)
            .foregroundStyle(WorkbenchTheme.secondaryText)
            .frame(maxWidth: .infinity, alignment: .leading)
        } else if let notice = draft.notice {
            Label {
                Text(verbatim: notice)
            } icon: {
                Image(systemName: "checkmark.circle")
            }
            .font(WorkbenchTheme.Fonts.caption)
            .foregroundStyle(WorkbenchTheme.Status.success)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    // MARK: Actions

    private var isCloud: Bool {
        if case .cloud = draft.place { return true }
        return false
    }

    private var blocker: NewSessionBlocker? {
        draft.draftState(isConnected: store.connection.isConnected).blocker
    }

    private var defaultEnvironmentName: String {
        draft.folder.map { ($0 as NSString).lastPathComponent } ?? String(localized: "Project Environment")
    }

    private func send() {
        switch draft.place {
        case .cloud(let project):
            openInCloud(project)
        case .thisMac:
            guard blocker == nil else { return }
            Task { await draft.send(store: store) }
        }
    }

    /// Opens the cloud project's chat with the text as its draft (not sent).
    private func openInCloud(_ project: Project) {
        let text = draft.text.trimmingCharacters(in: .whitespacesAndNewlines)
        if !text.isEmpty { UserDefaults.standard.set(text, forKey: ChatStore.draftKey(project.id)) }
        draft.text = ""
        draft.place = .thisMac
        center.dismiss()
        let router = environment.router
        router.open(project)
        // The chat's destination is registered by the project screen, so push it once that is up.
        Task {
            try? await Task.sleep(for: .milliseconds(600))
            if router.projectsPath.count == 1 { router.projectsPath.append(ProjectDetailRoute.chat) }
        }
    }
}

extension View {
    /// The New Session composer's card: Liquid Glass on macOS 26 and later.
    @ViewBuilder
    func newSessionComposerBackground() -> some View {
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        if #available(macOS 26.0, *) {
            glassEffect(.regular, in: shape)
        } else {
            background(shape.fill(WorkbenchTheme.surface))
                .overlay(shape.strokeBorder(WorkbenchTheme.divider))
                .shadow(color: .black.opacity(0.06), radius: 12, y: 4)
        }
    }
}
#endif
