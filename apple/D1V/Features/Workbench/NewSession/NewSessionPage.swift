#if os(macOS)
import AppKit
import SwiftUI

/// The New Session page (⌘N): a large composer and, under it, where the session runs, its
/// folder, environment, worktree, model and permission mode. Sending starts the session and the
/// page gives way to it. Shown in the workbench detail while `NewSessionCenter.isPresented`.
///
/// The composer is the sessions' own (`ComposerSessionState` without a session): `@` mentions of
/// the folder's files and of sessions, the folder's custom commands, `/model`, `/effort` and
/// `/mode` for the page's options, and attachments. The first message goes with its
/// attachments and mentions in one `sessions.send`.
struct NewSessionPage: View {
    let store: LocalAgentStore

    @Environment(AppEnvironment.self) private var environment
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.cloudAvailability) private var cloudAvailability
    @State private var dropTargeted = false
    @State private var confirmingBypass = false
    @State private var creatingEnvironment = false
    /// The creation sheet was opened by Send: the session starts once the environment is in.
    @State private var environmentStartsSession = false

    private var center: NewSessionCenter { .shared }
    private var draft: NewSessionModel { center.draft }

    /// The composer's state; its draft is the first message.
    private var composerState: ComposerSessionState {
        let state = ComposerCenter.shared.draftState(store: store, host: draft)
        if draft.composer !== state { draft.composer = state }
        return state
    }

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
            // A folder picks the folder; files become attachments of the first message.
            let files = urls.filter { $0.isFileURL && !LocalSessionActions.isFolder($0) }
            if !files.isEmpty { composerState.addFiles(files) }
            guard let folder = urls.first(where: LocalSessionActions.isFolder) else { return !files.isEmpty }
            draft.place = .thisMac
            Task { await draft.select(folder: folder.path, store: store) }
            return true
        } isTargeted: { dropTargeted = $0 }
        .navigationTitle(Text("New Session"))
        .toolbar {
            ToolbarItem(placement: .primaryAction) { SessionImportButton(showsTitle: true) }
        }
        .bypassPermissionsConfirmation(isPresented: $confirmingBypass) { draft.confirmBypass() }
        .sheet(item: $draft.pendingMerge) { pending in
            EnvMergeSheet(pending: pending) { mode in
                Task { await draft.merge(pending, mode: mode, store: store) }
            }
        }
        .sheet(isPresented: $creatingEnvironment, onDismiss: { environmentStartsSession = false }) {
            createEnvironmentSheet
        }
        .task {
            store.connect(launchDaemon: true)
            ComposerOutbox.pruneOnce()
            composerState.requestFocus()
            await draft.prepare(store: store, isDemo: environment.isDemo)
        }
        .onChange(of: center.focusRequest) { _, _ in
            composerState.requestFocus()
            Task { await draft.prepare(store: store, isDemo: environment.isDemo) }
        }
        // Return in the composer, `/mode` picking Bypass Permissions, a folder dropped on the field.
        .onChange(of: cloudAvailability, initial: true) { _, availability in
            draft.setCloudAvailable(availability == .available)
        }
        .onChange(of: draft.submitRequest) { _, _ in send() }
        .onChange(of: draft.bypassRequest) { _, _ in confirmingBypass = true }
        .onChange(of: draft.dropRequest) { _, _ in
            guard let path = draft.requestedDrop else { return }
            Task { await draft.select(folder: path, store: store) }
        }
        .onChange(of: store.connection.isConnected) { _, connected in
            guard connected else { return }
            Task { await draft.prepare(store: store, isDemo: environment.isDemo) }
        }
        .task(id: "\(draft.folder ?? "")|\(draft.catalog?.isPAIDefaultOnly == true)") {
            // The daemon could not read PAI's model list when the page opened; try again
            // until the full catalogue arrives instead of leaving one model on the page.
            while !Task.isCancelled, store.connection.isConnected, draft.catalog?.isPAIDefaultOnly == true {
                try? await Task.sleep(for: .seconds(3))
                guard !Task.isCancelled, store.connection.isConnected, draft.catalog?.isPAIDefaultOnly == true else { return }
                await draft.reload(store: store)
            }
        }
    }

    private var createEnvironmentSheet: some View {
        let startsSession = environmentStartsSession
        // Starting without an environment stays possible when the session can run without one
        // (the account's default environment, or a provider profile).
        let canSkip = startsSession && blocker == nil
        return CreateEnvironmentSheet(
            defaultName: defaultEnvironmentName,
            create: { name, services in
                try await draft.createEnvironment(name: name, services: services, store: store, api: environment.api,
                                                  projectList: environment.projectList, thenStart: startsSession)
            },
            onFinished: { pending in
                guard let pending else { return }
                // Shown once the creation sheet has gone.
                Task {
                    try? await Task.sleep(for: .milliseconds(350))
                    draft.pendingMerge = pending
                }
            },
            onSkip: canSkip ? { Task { await draft.send(store: store) } } : nil)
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
            if let project = draft.isolationWarning {
                isolationNote(project)
            }
            statusLine
        }
        .frame(maxWidth: 760)
        .padding(.horizontal, DS.Spacing.xl)
        .padding(.vertical, 48)
    }

    // MARK: Composer

    /// Four lines of the composer's text at least, fourteen at most; taller drafts scroll.
    private static let lineHeight = NSLayoutManager().defaultLineHeight(for: .systemFont(ofSize: 16))
    private static let minTextHeight = ceil(4 * lineHeight)
    private static let maxTextHeight = ceil(14 * lineHeight)

    private var composer: some View {
        let state = composerState
        return VStack(alignment: .leading, spacing: 10) {
            if !state.attachments.isEmpty {
                ComposerAttachmentStrip(attachments: state.attachments, onRemove: {
                    state.removeAttachment($0)
                    state.requestFocus()
                }, onEdit: {
                    state.updatePastedText($0, to: $1)
                    state.requestFocus()
                })
            }
            ComposerTextView(state: state, placeholder: String(localized: "Describe a task or ask a question"), font: state.font,
                             focusRequest: state.focusRequest)
                .frame(height: min(max(state.textHeight, Self.minTextHeight), Self.maxTextHeight))
            if let error = state.error {
                Label {
                    Text(verbatim: error)
                } icon: {
                    Image(systemName: "exclamationmark.triangle.fill")
                }
                .font(WorkbenchTheme.Fonts.caption)
                .foregroundStyle(WorkbenchTheme.Status.failure)
                .onTapGesture { state.error = nil }
            }
            HStack(spacing: 8) {
                ComposerAttachMenu(state: state)
                Spacer()
                sendButton
            }
        }
        .padding(14)
        .newSessionComposerBackground()
        .overlay {
            if state.dropTargeted {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(WorkbenchTheme.accent, lineWidth: 2)
                    .allowsHitTesting(false)
            }
        }
        // Below the field (above it is the page's title), over the options.
        .composerMenu(state, edge: .bottom, maxHeight: 220)
        .zIndex(1)
    }

    private var sendButton: some View {
        let blocker = sendBlocker
        let enabled = isCloud || blocker == nil
        return Button(action: send) {
            Group {
                if draft.isSending || composerState.isSending {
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
        } else if let blocker = sendBlocker, blocker != .emptyText, blocker != .sending {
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
        } else if draft.environmentChoice == .createNew {
            Label {
                Text("This folder has no D1V environment yet. Starting the session creates a new one for it.")
            } icon: {
                Image(systemName: "plus.circle")
            }
            .font(WorkbenchTheme.Fonts.caption)
            .foregroundStyle(WorkbenchTheme.secondaryText)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    /// Shown after picking an existing project for a folder without an environment of its own.
    private func isolationNote(_ project: Project) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(WorkbenchTheme.Status.waiting)
            VStack(alignment: .leading, spacing: 8) {
                Text("Using an existing project shares its database, storage and keys with this folder. A new environment keeps projects isolated.")
                    .foregroundStyle(WorkbenchTheme.text)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 8) {
                    Button("Use New Environment") { draft.choose(.createNew) }
                        .buttonStyle(.borderedProminent)
                    Button("Keep \(project.name)") {
                        Task { await draft.bind(project, store: store, api: environment.api) }
                    }
                    .disabled(draft.envProgress != nil)
                }
                .controlSize(.small)
            }
            Spacer(minLength: 0)
        }
        .font(WorkbenchTheme.Fonts.caption)
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(WorkbenchTheme.Status.waiting.opacity(0.1)))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(WorkbenchTheme.Status.waiting.opacity(0.35)))
        .accessibilityElement(children: .contain)
    }

    // MARK: Actions

    private var isCloud: Bool {
        if case .cloud = draft.place { return true }
        return false
    }

    /// Why the session cannot start as it is (without creating or binding an environment).
    private var blocker: NewSessionBlocker? {
        draft.draftState(isConnected: store.connection.isConnected).blocker
    }

    /// Why Send is disabled, counting the environment it creates or binds first.
    private var sendBlocker: NewSessionBlocker? {
        draft.sendBlocker(isConnected: store.connection.isConnected)
    }

    private var defaultEnvironmentName: String {
        draft.folder.map { ($0 as NSString).lastPathComponent } ?? String(localized: "Project Environment")
    }

    private func send() {
        switch draft.place {
        case .cloud(let project):
            openInCloud(project)
        case .thisMac:
            guard sendBlocker == nil else { return }
            if draft.preset == .fullAccess { BypassSystemAccess.shared.offer() }
            switch draft.environmentStep {
            case .create:
                environmentStartsSession = true
                creatingEnvironment = true
            case .bind(let project):
                Task { await draft.bind(project, store: store, api: environment.api, thenStart: true) }
            case nil:
                Task { await draft.send(store: store) }
            }
        }
    }

    /// Opens the cloud project's chat with the text as its draft (not sent).
    private func openInCloud(_ project: Project) {
        let text = draft.text.trimmingCharacters(in: .whitespacesAndNewlines)
        if !text.isEmpty { UserDefaults.standard.set(text, forKey: ChatStore.draftKey(project.id)) }
        draft.clearMessage()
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
