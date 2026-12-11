#if os(macOS)
import SwiftUI

/// Message field of a session. While a turn runs, the message either steers the running turn
/// or waits in the queue until it ends, and the turn can be interrupted.
struct WorkbenchComposer: View {
    let store: LocalAgentStore
    let session: LocalSessionInfo
    let isRunning: Bool

    @State private var text = ""
    @State private var delivery: LocalDelivery = .queue
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            TextField(isRunning ? LocalizedStringKey("Add to the running turn…") : LocalizedStringKey("Message the agent…"), text: $text, axis: .vertical)
                .textFieldStyle(.plain)
                .font(WorkbenchTheme.Fonts.body)
                .foregroundStyle(WorkbenchTheme.text)
                .lineLimit(1...8)
                .focused($focused)
                .onSubmit(send)
            HStack(spacing: 8) {
                if isRunning {
                    Picker(selection: $delivery) {
                        Text("Queue").tag(LocalDelivery.queue)
                        Text("Steer").tag(LocalDelivery.steer)
                    } label: {
                        EmptyView()
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .fixedSize()
                    .help(delivery == .steer ? Text("Sent before the agent's next step") : Text("Sent when the running turn ends"))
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
                TagChip(verbatim: session.model, color: WorkbenchTheme.tertiaryText, filled: false)
                Button(action: send) {
                    Image(systemName: "arrow.up")
                        .font(.system(size: 12, weight: .bold))
                        .frame(width: 22, height: 22)
                        .foregroundStyle(.white)
                        .background(Circle().fill(canSend ? WorkbenchTheme.accent : WorkbenchTheme.tertiaryText))
                }
                .buttonStyle(.plain)
                .disabled(!canSend)
                .keyboardShortcut(.return, modifiers: .command)
                .help(Text("Send"))
                .accessibilityLabel(Text("Send"))
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(WorkbenchTheme.surface))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(WorkbenchTheme.divider))
        .frame(maxWidth: WorkbenchTheme.Metrics.contentWidth)
        .padding(.horizontal, DS.Spacing.xl)
        .padding(.bottom, DS.Spacing.l)
        .padding(.top, DS.Spacing.s)
        .frame(maxWidth: .infinity)
        .onAppear { focused = true }
    }

    private var canSend: Bool {
        !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && store.connection.isConnected
    }

    private func send() {
        guard canSend else { return }
        store.send(text, to: session.id, delivery: isRunning ? delivery : .queue)
        text = ""
    }
}
#endif
