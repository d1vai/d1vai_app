#if os(macOS)
import SwiftUI

/// The sidebar row above the account: what Cloud Computer is doing, its settings and its switch.
struct CloudComputerSidebarRow: View {
    let remote: LocalRemoteControl

    var body: some View {
        if remote.isSupported {
            CloudComputerRow(remote: remote)
                .padding(.horizontal, DS.Spacing.s)
                .padding(.top, DS.Spacing.s)
        }
    }
}

struct CloudComputerRow: View {
    let remote: LocalRemoteControl

    @Environment(AppRouter.self) private var router
    @AppStorage("remote.hintShown") private var hintShown = false
    @State private var showsHint = false
    @State private var hovering = false

    var body: some View {
        let state = remote.state
        // The controls share the title's line, so the state below has the row's whole width
        // and stays readable at the narrowest sidebar.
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
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .hoverHighlight()
                .help(Text("Cloud Computer Settings"))
                .accessibilityLabel(Text("Cloud Computer Settings"))

                CloudComputerSwitch(remote: remote)
            }
            // 24 points high, centred on the title.
            .padding(.top, -5)
        }
        // The symbol sits under the avatar of the account row.
        .padding(.leading, 20)
        .padding(.trailing, 6)
        .padding(.vertical, 6)
        .background(hovering || showsHint ? AnyShapeStyle(.quaternary.opacity(0.7)) : AnyShapeStyle(.clear),
                    in: RoundedRectangle(cornerRadius: DS.Radius.control, style: .continuous))
        .onHover { hovering = $0 }
        .popover(isPresented: $showsHint, arrowEdge: .trailing) {
            CloudComputerHint(account: remote.status?.accountLabel, name: remote.status?.name) { showsHint = false }
        }
        .onChange(of: remote.turnedOnCount) {
            guard !hintShown else { return }
            hintShown = true
            showsHint = true
        }
    }

    private func label(_ state: CloudComputerState) -> some View {
        let asking = if case .asking = state { true } else { false }
        let connected = if case .connected = state { true } else { false }
        return HStack(spacing: 6) {
            Image(systemName: "macbook.and.iphone")
                .font(.system(size: 13))
                .foregroundStyle(asking ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.secondary))
                .frame(width: 22)
                .overlay(alignment: .bottomTrailing) {
                    if connected {
                        Circle().fill(Color.green).frame(width: 6, height: 6).offset(x: 1, y: 2)
                    }
                }
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text("Cloud Computer")
                    .font(.subheadline)
                    .foregroundStyle(Color.primary)
                Text(verbatim: state.line)
                    .font(.caption)
                    .foregroundStyle(asking ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.secondary))
            }
            .lineLimit(1)
            .truncationMode(.tail)
            Spacer(minLength: 0)
        }
    }

    /// The row opens the settings page; while a device is asking, its request.
    private func open() {
        if let request = remote.requests.first {
            remote.show(request.id)
        } else {
            openSettings()
        }
    }

    private func openSettings() {
        SettingsTabRequest.cloudComputer()
        router.open(.settings)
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

/// Shown once, the first time it is turned on: what to do next.
struct CloudComputerHint: View {
    let account: String?
    let name: String?
    let close: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.m) {
            Text("Now on your phone")
                .font(.headline)
            Text("Open D1V on your iPhone or iPad, sign in with \(account ?? "D1V") and choose \(name ?? String(localized: "this Mac")).")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("Got It", action: close)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(DS.Spacing.l)
        .frame(width: 280)
    }
}
#endif
