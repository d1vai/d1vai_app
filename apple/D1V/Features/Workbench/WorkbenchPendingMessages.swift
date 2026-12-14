#if os(macOS)
import AppKit
import SwiftUI

/// The user's messages the session has not taken yet, under the transcript. Observes only the
/// pending list, so streaming text does not evaluate it.
struct PendingMessageRows: View {
    let store: LocalAgentStore
    let sessionId: LocalSessionID

    var body: some View {
        ForEach(store.pendingMessages(for: sessionId)) { item in
            PendingMessageRow(store: store, sessionId: sessionId, item: item)
        }
    }
}

/// One pending message: a dimmed bubble on the right, labelled as not sent yet, with its actions
/// always shown under it: Send now (a queued message while the agent works), Cancel and edit
/// (back into the composer), Copy.
struct PendingMessageRow: View {
    let store: LocalAgentStore
    let sessionId: LocalSessionID
    let item: LocalInboxEntry

    @State private var busy = false
    @State private var copied = false

    var body: some View {
        let center = ComposerCenter.shared
        let typed = center.typedCommand(for: item.text, in: sessionId)
        VStack(alignment: .trailing, spacing: 4) {
            HStack(spacing: 4) {
                Image(systemName: item.delivery == .steer ? "arrow.up.circle" : "clock")
                    .font(.system(size: 10, weight: .medium))
                Text(caption)
            }
            .font(WorkbenchTheme.Fonts.caption)
            .foregroundStyle(WorkbenchTheme.tertiaryText)
            if !item.extras.isEmpty {
                MessageExtrasView(extras: item.extras)
                    .opacity(0.7)
            }
            if !item.text.isEmpty {
                Text(verbatim: typed ?? item.text)
                    .font(WorkbenchTheme.Fonts.body)
                    .foregroundStyle(WorkbenchTheme.secondaryText)
                    .textSelection(.enabled)
                    .lineSpacing(3)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 9)
                    .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(WorkbenchTheme.fill.opacity(0.55)))
                    .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(WorkbenchTheme.divider, style: StrokeStyle(lineWidth: 1, dash: [4, 3])))
                    .help(typed == nil ? Text(verbatim: "") : Text(verbatim: item.text))
            }
            actions(typed: typed)
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
        .padding(.leading, 60)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text("Not sent yet"))
    }

    private var caption: LocalizedStringKey {
        item.delivery == .steer ? "Sending…" : "Queued"
    }

    @ViewBuilder
    private func actions(typed: String?) -> some View {
        let connected = store.connection.isConnected
        HStack(spacing: 2) {
            if item.delivery == .queue, store.isWorking(sessionId) {
                Button {
                    promote()
                } label: {
                    Text("Send now")
                        .font(WorkbenchTheme.Fonts.caption.weight(.medium))
                        .padding(.horizontal, 8)
                        .frame(height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(PendingTextButtonStyle())
                .actionTooltip(Text("Send now"), detail: Text("The agent reads it before its next step instead of after this turn."))
                .accessibilityHint(Text("The agent reads it before its next step instead of after this turn."))
                .disabled(busy || !connected)
            }
            TurnActionButton(systemImage: TurnActionSymbol.cancel, title: Text("Cancel and edit"),
                             detail: Text("Takes the message back and puts it in the message field.")) {
                cancelAndEdit()
            }
            .disabled(busy || !connected)
            TurnActionButton(systemImage: copied ? TurnActionSymbol.done : TurnActionSymbol.copy,
                             title: copied ? Text("Copied") : Text("Copy")) {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(typed ?? item.text, forType: .string)
                copied = true
                Task {
                    try? await Task.sleep(for: .seconds(1.5))
                    copied = false
                }
            }
        }
        .padding(.trailing, -5)
    }

    private func cancelAndEdit() {
        guard !busy else { return }
        busy = true
        let composer = ComposerCenter.shared.state(for: sessionId, store: store)
        Task {
            defer { busy = false }
            do {
                switch try await store.cancelPending(item.id, in: sessionId) {
                case .done(let cancelled):
                    composer.restoreCancelled(cancelled)
                case .alreadySent:
                    composer.show(ComposerNotice(text: String(localized: "Too late to edit: the agent has already read that message."),
                                                 sessionId: sessionId, systemImage: "info.circle"))
                }
            } catch {
                ComposerCenter.shared.noteFailure(error, method: LocalMethod.inboxCancel)
                composer.error = LocalAgentStore.message(for: error)
            }
        }
    }

    private func promote() {
        guard !busy else { return }
        busy = true
        let composer = ComposerCenter.shared.state(for: sessionId, store: store)
        Task {
            defer { busy = false }
            do {
                // Taken already: it is on its way anyway, nothing to say.
                _ = try await store.promotePending(item.id, in: sessionId)
            } catch {
                ComposerCenter.shared.noteFailure(error, method: LocalMethod.inboxPromote)
                composer.error = LocalAgentStore.message(for: error)
            }
        }
    }
}

/// A small text button under a pending message, in the look of `TurnActionButton`.
private struct PendingTextButtonStyle: ButtonStyle {
    @State private var hovered = false
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(hovered ? WorkbenchTheme.text : WorkbenchTheme.secondaryText)
            .background(RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(WorkbenchTheme.text.opacity(configuration.isPressed ? 0.14 : hovered ? 0.08 : 0)))
            .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(WorkbenchTheme.divider))
            .opacity(isEnabled ? 1 : 0.4)
            .onHover { hovered = $0 }
    }
}
#endif
