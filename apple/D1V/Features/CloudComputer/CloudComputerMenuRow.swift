#if os(macOS)
import SwiftUI

/// Cloud Computer in the account menu: what it is doing, its settings and its switch. The first
/// time it is turned on here, what to do next shows under it until the menu closes.
struct CloudComputerMenuRow: View {
    let remote: LocalRemoteControl
    /// Closes the menu.
    let close: () -> Void

    @Environment(AppRouter.self) private var router
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage("remote.hintShown") private var hintShown = false
    @State private var showsHint = false

    var body: some View {
        if remote.isSupported {
            VStack(alignment: .leading, spacing: 2) {
                row(remote.state)
                if showsHint, remote.isOn {
                    hint
                }
            }
            .onChange(of: remote.turnedOnCount) {
                guard !hintShown else { return }
                hintShown = true
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) { showsHint = true }
            }
        }
    }

    private func row(_ state: CloudComputerState) -> some View {
        // The controls share the title's line, so the state below has the row's whole width.
        ZStack(alignment: .topTrailing) {
            Button(action: open) {
                label(state)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(Text(verbatim: state.line))
            .accessibilityLabel(Text("Cloud Computer"))
            .accessibilityValue(Text(verbatim: state.line))

            HStack(spacing: 2) {
                Button(action: openSettings) {
                    Image(systemName: "gearshape")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .frame(width: 22, height: 22)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .hoverHighlight()
                .help(Text("Cloud Computer Settings"))
                .accessibilityLabel(Text("Cloud Computer Settings"))

                CloudComputerSwitch(remote: remote)
            }
            .frame(height: 24)
            // Centred on the title.
            .padding(.top, 1)
            .padding(.trailing, 6)
        }
        .hoverHighlight()
    }

    private func label(_ state: CloudComputerState) -> some View {
        let asking = if case .asking = state { true } else { false }
        return HStack(alignment: .top, spacing: DS.Spacing.s) {
            Image(systemName: "macbook.and.iphone")
                .foregroundStyle(asking ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.secondary))
                .frame(width: 20, height: 16)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text("Cloud Computer")
                    .frame(height: 16)
                Text(verbatim: state.line)
                    .font(.caption)
                    .foregroundStyle(asking ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.secondary))
            }
            .lineLimit(1)
            .truncationMode(.tail)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
    }

    private var hint: some View {
        let account = remote.status?.accountLabel ?? "D1V"
        let name = remote.status?.name ?? String(localized: "this Mac")
        return Text("Open D1V on your iPhone or iPad, sign in with \(account) and choose \(name).")
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
            // Under the row's text.
            .padding(.leading, 8 + 20 + DS.Spacing.s)
            .padding(.trailing, 8)
            .padding(.bottom, 4)
            .transition(.opacity)
    }

    /// The row opens the settings page; while a device is asking, its request.
    private func open() {
        close()
        if let request = remote.requests.first {
            remote.show(request.id)
        } else {
            showSettings()
        }
    }

    private func openSettings() {
        close()
        showSettings()
    }

    private func showSettings() {
        SettingsTabRequest.cloudComputer()
        router.open(.settings)
    }
}

/// The dot on the account's avatar, which says with the menu closed that a device is connected
/// or asking.
struct CloudComputerDot: View {
    let state: CloudComputerState

    var body: some View {
        if let color = state.dot {
            Circle()
                .fill(color)
                .frame(width: 7, height: 7)
                .padding(1.5)
                .background(Color(nsColor: .windowBackgroundColor), in: Circle())
                .offset(x: 2.5, y: 2.5)
                .accessibilityHidden(true)
        }
    }
}

/// The small switch, with a hit area of at least 24 points.
struct CloudComputerSwitch: View {
    let remote: LocalRemoteControl

    var body: some View {
        Toggle("Cloud Computer", isOn: Binding(get: { remote.isOn }, set: { on in Task { await remote.setEnabled(on) } }))
            .labelsHidden()
            .toggleStyle(.switch)
            .controlSize(.mini)
            .tint(.accentColor)
            .disabled(!remote.canSwitch)
            .frame(minWidth: 30, minHeight: 24)
            // Behind the switch, so a click on the switch itself is not taken twice.
            .background {
                Color.clear
                    .contentShape(Rectangle())
                    .onTapGesture {
                        guard remote.canSwitch else { return }
                        Task { await remote.setEnabled(!remote.isOn) }
                    }
                    .accessibilityHidden(true)
            }
            .help(remote.isOn ? Text("Turn off Cloud Computer") : Text("Turn on Cloud Computer"))
            .accessibilityLabel(Text("Cloud Computer"))
    }
}
#endif
