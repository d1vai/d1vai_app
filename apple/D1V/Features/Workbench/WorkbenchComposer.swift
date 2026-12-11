#if os(macOS)
import AppKit
import SwiftUI

/// Message field of a session: a native text view with `/` commands, `@` mentions of files and
/// sessions, attachments (the + menu, paste, drag and drop) and prompt history. While a turn
/// runs, the message either steers the running turn or waits in the queue until it ends, and
/// the turn can be interrupted. The draft belongs to the session (`ComposerSessionState`), so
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
            ComposerTextView(state: state, placeholder: placeholder, font: state.font, focusRequest: state.focusRequest)
                .frame(height: min(max(state.textHeight, 17), Self.maxTextHeight))
                .id(session.id)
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
            controls(state)
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(WorkbenchTheme.surface))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
            .strokeBorder(state.dropTargeted ? WorkbenchTheme.accent : WorkbenchTheme.divider, lineWidth: state.dropTargeted ? 2 : 1))
        .composerMenu(state, edge: .top)
        .frame(maxWidth: WorkbenchTheme.Metrics.contentWidth)
        .padding(.horizontal, DS.Spacing.xl)
        .padding(.bottom, DS.Spacing.l)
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
    }

    /// About eight lines; taller drafts scroll.
    static let maxTextHeight: CGFloat = 8 * 17 + 2

    private var placeholder: String {
        isRunning ? String(localized: "Add to the running turn…") : String(localized: "Message the agent, / for commands, @ for files…")
    }

    private func controls(_ state: ComposerSessionState) -> some View {
        HStack(spacing: 8) {
            ComposerAttachMenu(state: state)
            if isRunning {
                Picker(selection: Binding(get: { state.delivery }, set: { state.delivery = $0 })) {
                    Text("Queue").tag(LocalDelivery.queue)
                    Text("Steer").tag(LocalDelivery.steer)
                } label: {
                    EmptyView()
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                .help(state.delivery == .steer ? Text("Sent before the agent's next step") : Text("Sent when the running turn ends"))
                Button {
                    store.interrupt(session.id)
                } label: {
                    Label("Interrupt", systemImage: "stop.circle")
                }
                .buttonStyle(.ghost)
                .fixedSize()
                .keyboardShortcut(".", modifiers: .command)
            }
            Spacer()
            SessionOptionControls(store: store, session: session)
            Button {
                state.submit()
            } label: {
                Group {
                    if state.isSending {
                        ProgressView().controlSize(.mini).tint(.white)
                    } else {
                        Image(systemName: "arrow.up").font(.system(size: 12, weight: .bold))
                    }
                }
                .frame(width: 22, height: 22)
                .foregroundStyle(.white)
                .background(Circle().fill(state.canSend ? WorkbenchTheme.accent : WorkbenchTheme.tertiaryText))
            }
            .buttonStyle(.plain)
            .disabled(!state.canSend)
            .keyboardShortcut(.return, modifiers: .command)
            .help(state.hasPendingEncodes ? Text("Sends when the images are ready") : Text("Send"))
            .accessibilityLabel(Text("Send"))
        }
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
