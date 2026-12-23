#if os(macOS)
import AppKit
import SwiftUI

/// Message field of a session: a native text view with `/` commands, `@` mentions of files and
/// sessions, attachments (the + menu, paste, drag and drop) and prompt history. While a turn
/// runs, Return steers the running turn, Cmd+Return queues the message until it ends, and the
/// trailing button stops the turn. The draft belongs to the session (`ComposerSessionState`), so
/// it survives switching sessions.
struct WorkbenchComposer: View {
    let store: LocalAgentStore
    let session: LocalSessionInfo
    let isRunning: Bool

    private var center: ComposerCenter { .shared }
    private var state: ComposerSessionState { center.state(for: session.id, store: store) }

    var body: some View {
        let state = state
        VStack(alignment: .leading, spacing: 8) {
            if let agent = signedOutAgent, let login = agent.login {
                Button {
                    center.openLogin(login, installing: !agent.isInstalled, for: session.id)
                } label: {
                    Label("Sign In to \(agent.name)", systemImage: "terminal")
                        .font(WorkbenchTheme.Fonts.caption)
                }
                .buttonStyle(.ghost)
            }
            if let notice = state.notice {
                noticeRow(notice, state: state)
            }
            if !state.attachments.isEmpty {
                ComposerAttachmentStrip(attachments: state.attachments, onRemove: {
                    state.removeAttachment($0)
                    // The removed card had the focus: give it back to the field.
                    state.requestFocus()
                }, onEdit: {
                    state.updatePastedText($0, to: $1)
                    state.requestFocus()
                })
            }
            // One row while the draft is one line: attach, the field, stop or send. A longer
            // draft grows upwards and the buttons stay on its last line.
            HStack(alignment: .bottom, spacing: 10) {
                ComposerAttachMenu(state: state)
                    .frame(height: 24)
                ComposerTextView(state: state, placeholder: placeholder, font: state.font, focusRequest: state.focusRequest)
                    .frame(height: min(max(state.textHeight, 17), Self.maxTextHeight))
                    .padding(.vertical, 3)
                    .id(session.id)
                sendControls(state)
            }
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
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(WorkbenchTheme.surface))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
            .strokeBorder(state.dropTargeted ? WorkbenchTheme.accent : WorkbenchTheme.divider, lineWidth: state.dropTargeted ? 2 : 1))
        .composerMenu(state, edge: .top)
        .padding(.bottom, 30)
        // Model, effort and permission mode sit under the field, not in it.
        .overlay(alignment: .bottomTrailing) {
            SessionOptionControls(store: store, session: session)
                .padding(.trailing, 6)
                .frame(height: 24)
        }
        .frame(maxWidth: WorkbenchTheme.Metrics.contentWidth)
        .padding(.horizontal, DS.Spacing.xl)
        .padding(.bottom, DS.Spacing.s)
        .padding(.top, DS.Spacing.s)
        .frame(maxWidth: .infinity)
        .bypassPermissionsConfirmation(isPresented: Binding(get: { state.confirmingBypass }, set: { state.confirmingBypass = $0 })) {
            PermissionPresetMemory().confirmBypass()
            NewSessionCenter.shared.draft.refreshDefaultPreset()
            store.setPreset(.fullAccess, for: session.id)
        }
        .onChange(of: session.id, initial: true) {
            ComposerOutbox.pruneOnce()
            center.noteConnection(store.connection)
            // A first message that could not be sent from the New Session page.
            if let handed = NewSessionCenter.shared.composerDrafts.removeValue(forKey: session.id), state.isEmpty {
                state.setPlainText(handed)
            }
            state.requestFocus()
        }
        // A turn may have ended because the sign-in expired.
        .onChange(of: isRunning) { _, running in
            if !running, session.provider?.hasPrefix("agent:") == true { Task { await AgentUsageCenter.shared.refresh(store) } }
        }
    }

    /// The session's agent, when it cannot answer until the user signs in.
    private var signedOutAgent: AgentUsage? {
        AgentUsageCenter.shared.providers.first { "agent:\($0.id)" == session.provider && $0.requiresSignIn }
    }

    /// About eight lines; taller drafts scroll.
    static let maxTextHeight: CGFloat = 8 * 17 + 2

    private var placeholder: String {
        isRunning ? String(localized: "Steer the agent, ⌘↩ to queue") : String(localized: "Message the agent, / for commands, @ for files…")
    }

    private func sendControls(_ state: ComposerSessionState) -> some View {
        HStack(spacing: 8) {
            if isRunning {
                // Like Claude: while the agent works, the trailing button stops it.
                Button {
                    store.interrupt(session.id)
                } label: {
                    RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                        .fill(WorkbenchTheme.page)
                        .frame(width: 9, height: 9)
                        .frame(width: 24, height: 24)
                        .background(Circle().fill(WorkbenchTheme.text))
                }
                .buttonStyle(.plain)
                .keyboardShortcut(".", modifiers: .command)
                .help(Text("Stop (⌘.)"))
                .accessibilityLabel(Text("Interrupt"))
            }
            if !isRunning || state.canSend || state.isSending {
                Button {
                    // From the button or ⌘Return outside the field: while a turn runs it queues.
                    if isRunning { state.submitQueued() } else { state.submit() }
                } label: {
                    Group {
                        if state.isSending {
                            ProgressView().controlSize(.mini).tint(.white)
                        } else {
                            Image(systemName: "arrow.up").font(.system(size: 12, weight: .bold))
                        }
                    }
                    .frame(width: 24, height: 24)
                    .foregroundStyle(.white)
                    .background(Circle().fill(state.canSend ? WorkbenchTheme.accent : WorkbenchTheme.tertiaryText))
                }
                .buttonStyle(.plain)
                .disabled(!state.canSend)
                .keyboardShortcut(.return, modifiers: .command)
                .help(sendHelp(state))
                .accessibilityLabel(Text("Send"))
            }
        }
    }

    private func sendHelp(_ state: ComposerSessionState) -> Text {
        if state.hasPendingEncodes { return Text("Sends when the images are ready") }
        return isRunning ? Text("Return sends now, ⌘Return queues until the turn ends") : Text("Send")
    }

    private func noticeRow(_ notice: ComposerNotice, state: ComposerSessionState) -> some View {
        HStack(spacing: 8) {
            Image(systemName: notice.systemImage)
                .foregroundStyle(WorkbenchTheme.Status.success)
            Text(verbatim: notice.text)
                .foregroundStyle(WorkbenchTheme.secondaryText)
                .lineLimit(2)
            Spacer(minLength: 4)
            if let sessionId = notice.sessionId {
                Button("Open") { store.selectedSessionId = sessionId }
                    .buttonStyle(.ghost)
                    .help(Text(verbatim: store.session(sessionId)?.title ?? ""))
            }
            Button {
                state.notice = nil
            } label: {
                Image(systemName: "xmark")
            }
            .buttonStyle(.plain)
            .foregroundStyle(WorkbenchTheme.tertiaryText)
            .accessibilityLabel(Text("Dismiss"))
        }
        .font(WorkbenchTheme.Fonts.caption)
    }
}

/// The composer's + menu: files and photos, the clipboard, a screenshot.
struct ComposerAttachMenu: View {
    let state: ComposerSessionState

    @State private var clipboardHasAttachment = false

    private var center: ComposerCenter { .shared }

    var body: some View {
        Menu {
            Button("Add Files or Photos…") { chooseFiles() }
            if clipboardHasAttachment {
                Button("Paste from Clipboard") {
                    if !state.acceptPasteboard(center.pasteboard) { state.error = String(localized: "The clipboard has no image or file.") }
                }
            }
            if !ComposerSandbox.isSandboxed {
                Button("Take Screenshot") { state.takeScreenshot() }
            }
        } label: {
            Image(systemName: "plus")
                .font(.system(size: 13, weight: .medium))
                .frame(width: 22, height: 22)
                .contentShape(Rectangle())
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .disabled(!state.canAddAttachments)
        .help(Text("Add attachments"))
        .accessibilityLabel(Text("Add Attachments"))
        // The menu is built before it opens: look at the clipboard when the pointer arrives.
        .onHover { if $0 { clipboardHasAttachment = ComposerPasteboard.hasAttachments(center.pasteboard) } }
        .onAppear { clipboardHasAttachment = ComposerPasteboard.hasAttachments(center.pasteboard) }
    }

    private func chooseFiles() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.prompt = String(localized: "Attach")
        let state = state
        let done: (NSApplication.ModalResponse) -> Void = { response in
            guard response == .OK else { return }
            state.addFiles(panel.urls)
            state.requestFocus()
        }
        if let window = state.textView?.window {
            panel.beginSheetModal(for: window, completionHandler: done)
        } else {
            panel.begin(completionHandler: done)
        }
    }
}

extension View {
    /// Shows the composer's `/` and `@` menu above (`.top`) or below (`.bottom`) the view.
    func composerMenu(_ state: ComposerSessionState, edge: VerticalEdge, maxHeight: CGFloat = 300) -> some View {
        overlay(alignment: edge == .top ? .top : .bottom) {
            // A zero-height line along the composer's edge; the menu hangs from it, so it grows
            // away from the field whatever its height.
            Color.clear
                .frame(height: 0)
                .frame(maxWidth: .infinity)
                .overlay(alignment: edge == .top ? .bottom : .top) {
                    if let menu = state.menu {
                        ComposerMenuView(menu: menu, onSelect: { state.select($0) }, onAccept: { state.accept($0) }, maxHeight: maxHeight)
                            .padding(edge == .top ? .bottom : .top, 6)
                            .transition(.opacity)
                    }
                }
        }
    }
}

/// Accepts files and images dropped anywhere on a session (the transcript too) as attachments
/// of its composer, with a highlight while they hover.
struct ComposerDropTarget: ViewModifier {
    let state: ComposerSessionState
    @State private var targeted = false

    func body(content: Content) -> some View {
        content
            .overlay {
                if targeted {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(WorkbenchTheme.accent, style: StrokeStyle(lineWidth: 2, dash: [6, 4]))
                        .background(WorkbenchTheme.accent.opacity(0.05))
                        .overlay {
                            // On a pill of its own, so the transcript under it does not show through.
                            Label("Drop to attach", systemImage: "paperclip")
                                .font(WorkbenchTheme.Fonts.rowTitle)
                                .foregroundStyle(WorkbenchTheme.accent)
                                .padding(.horizontal, 14)
                                .padding(.vertical, 8)
                                .background(Capsule().fill(WorkbenchTheme.surface))
                                .overlay(Capsule().strokeBorder(WorkbenchTheme.accent.opacity(0.5)))
                                .shadow(color: .black.opacity(0.15), radius: 8, y: 2)
                        }
                        .padding(8)
                        .allowsHitTesting(false)
                }
            }
            .onDrop(of: [.fileURL, .image], isTargeted: $targeted) { providers in
                load(providers)
                return true
            }
    }

    private func load(_ providers: [NSItemProvider]) {
        for provider in providers {
            if provider.hasItemConformingToTypeIdentifier("public.file-url") {
                _ = provider.loadObject(ofClass: URL.self) { url, _ in
                    guard let url else { return }
                    Task { @MainActor in state.addFiles([url]) }
                }
            } else if provider.canLoadObject(ofClass: NSImage.self) {
                _ = provider.loadDataRepresentation(forTypeIdentifier: "public.image") { data, _ in
                    guard let data else { return }
                    Task { @MainActor in state.addImageData(data) }
                }
            }
        }
    }
}
#endif
