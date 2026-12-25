#if os(iOS)
import SwiftUI

/// Waiting for the computer to let this device in.
struct RemotePairingView: View {
    let computers: RemoteComputers
    let computer: RemoteComputer
    /// Allowed: go on into the sessions.
    let approved: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var successes = 0
    @ScaledMetric(relativeTo: .largeTitle) private var codeSize: CGFloat = 52

    private var state: RemotePairingState {
        guard let pairing = computers.pairing, pairing.id == computer.id else { return .connecting }
        return pairing.state
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: DS.Spacing.xl) {
                    Image(systemName: symbol)
                        .font(.system(size: 56, weight: .light))
                        .foregroundStyle(tint)
                        .accessibilityHidden(true)
                    Text(verbatim: computer.name)
                        .font(.title2.weight(.semibold))
                    stateContent
                }
                .multilineTextAlignment(.center)
                .padding(DS.Spacing.xl)
                .frame(maxWidth: 440)
                .frame(maxWidth: .infinity)
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
            .navigationBarTitleDisplayMode(.inline)
        }
        .onAppear { computers.pair(computer) }
        .onDisappear {
            if case .approved = state { return }
            computers.pairing?.cancel()
        }
        .sensoryFeedback(.success, trigger: successes)
        .onChange(of: state) { _, state in
            guard case .approved = state else { return }
            successes += 1
            Task {
                try? await Task.sleep(for: .milliseconds(800))
                approved()
            }
        }
    }

    private var symbol: String {
        switch state {
        case .approved: "checkmark.circle"
        case .declined: "hand.raised"
        case .expired: "clock.badge.exclamationmark"
        case .failed: "exclamationmark.triangle"
        case .connecting, .waiting: RemoteComputerText.symbol(name: computer.name, platform: computer.platform)
        }
    }

    private var tint: Color {
        switch state {
        case .approved: .green
        case .declined, .expired, .failed: .orange
        case .connecting, .waiting: .accentColor
        }
    }

    @ViewBuilder
    private var stateContent: some View {
        switch state {
        case .connecting:
            ProgressView("Connecting…")
        case .waiting(let code):
            VStack(spacing: DS.Spacing.l) {
                Text(verbatim: RemoteCrypto.formatted(code: code))
                    .font(.system(size: codeSize, weight: .semibold, design: .monospaced))
                    .lineLimit(1)
                    .minimumScaleFactor(0.4)
                    .padding(.vertical, DS.Spacing.l)
                    .frame(maxWidth: .infinity)
                    .background(Color(uiColor: .secondarySystemBackground),
                                in: RoundedRectangle(cornerRadius: DS.Radius.card, style: .continuous))
                    .accessibilityLabel(Text("Code \(code.map(String.init).joined(separator: " "))"))
                Text("On \(computer.name), check that the code matches and click Allow.")
                    .font(.body)
                HStack(spacing: DS.Spacing.s) {
                    ProgressView()
                    Text("Waiting for approval…").foregroundStyle(.secondary)
                }
                .font(.subheadline)
                .accessibilityElement(children: .combine)
            }
        case .approved(let access):
            Text("Allowed · \(RemoteComputerText.title(access))")
                .font(.headline)
        case .declined:
            retry(Text("The computer did not allow this device."))
        case .expired:
            retry(Text("The request expired. Try again."))
        case .failed(let message):
            retry(Text(verbatim: message))
        }
    }

    private func retry(_ message: Text) -> some View {
        VStack(spacing: DS.Spacing.l) {
            message.foregroundStyle(.secondary)
            Button {
                computers.pair(computer)
            } label: {
                Text("Try Again").frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
        }
    }
}
#endif
