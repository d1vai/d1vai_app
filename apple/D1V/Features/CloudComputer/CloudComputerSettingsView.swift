#if os(macOS)
import SwiftUI

/// Settings > Cloud Computer: the switch, waiting requests and what each device may do.
struct CloudComputerSettingsView: View {
    let remote: LocalRemoteControl

    @Environment(AppRouter.self) private var router
    @State private var granting: LocalRemoteDevice?
    @State private var removing: LocalRemoteDevice?

    var body: some View {
        Form {
            if remote.isPaused { pausedSection }
            switchSection
            if !remote.requests.isEmpty { requestsSection }
            devicesSection
            if remote.isOn, let others = remote.status?.signedIn, !others.isEmpty { signedInSection(others) }
        }
        .formStyle(.grouped)
        .task {
            await remote.refresh()
            await remote.refreshPlan()
        }
        // Back from buying a plan in the browser.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { await remote.refreshPlan() }
        }
        .alert(Text("Give “\(granting?.name ?? "")” full control?"), isPresented: presenting($granting), presenting: granting) { device in
            Button("Give Full Control", role: .destructive) {
                Task { await remote.setAccess(.full, of: device.id) }
            }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("It can run any command on this Mac without asking.")
        }
        .alert(Text("Remove “\(removing?.name ?? "")”?"), isPresented: presenting($removing), presenting: removing) { device in
            Button("Remove", role: .destructive) {
                Task { await remote.remove(device.id) }
            }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("It is disconnected now and has to ask again to use this Mac.")
        }
    }

    private func presenting<Value>(_ value: Binding<Value?>) -> Binding<Bool> {
        Binding(get: { value.wrappedValue != nil }, set: { if !$0 { value.wrappedValue = nil } })
    }

    // MARK: Sections

    private var pausedSection: some View {
        Section {
            VStack(alignment: .leading, spacing: 2) {
                Text("This Mac is paused")
                Text(verbatim: CloudComputerPause.explanation(plan: remote.status?.plan, maxComputers: remote.status?.maxComputers))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .accessibilityElement(children: .combine)
            HStack(spacing: DS.Spacing.s) {
                Spacer()
                if remote.isSwitchingComputer {
                    ProgressView().controlSize(.small)
                }
                Button("Upgrade Plan") { router.open(.plan) }
                Button("Use This Mac Instead") { Task { await remote.useInstead() } }
                    .disabled(remote.isSwitchingComputer)
            }
        } footer: {
            if let message = remote.useError {
                Text(verbatim: message).foregroundStyle(.red)
            }
        }
    }

    private var switchSection: some View {
        Section {
            Toggle(isOn: Binding(get: { remote.isOn }, set: { on in Task { await remote.setEnabled(on) } })) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Cloud Computer")
                    Text(verbatim: remote.state.line)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .disabled(!remote.canSwitch)
            if remote.isOn {
                Toggle(isOn: Binding(get: { remote.status?.keepAwake ?? true },
                                     set: { on in Task { await remote.setKeepAwake(on) } })) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Keep this Mac awake")
                        Text("While plugged in, it does not go to sleep on its own.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        } footer: {
            if let message = remote.error {
                Text(verbatim: message).foregroundStyle(.red)
            } else if remote.state == .offline {
                Text("This Mac cannot reach the relay service. It keeps trying.")
            } else if remote.state == .rejected {
                Text("The relay service no longer accepts this Mac. Turn Cloud Computer off and on again.")
            }
        }
    }

    private var requestsSection: some View {
        Section("Waiting for you") {
            ForEach(remote.requests) { request in
                DeviceRow(platform: request.platform, model: request.model, name: request.name,
                          detail: String(localized: "Code \(CloudComputerDevice.code(request.code))"), active: false) {
                    Button("Review…") {
                        remote.show(request.id)
                        SystemIntegrationCenter.shared.showMainWindow()
                    }
                }
            }
        }
    }

    private var devicesSection: some View {
        Section {
            let devices = remote.status?.devices ?? []
            if devices.isEmpty {
                Text(emptyText)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ForEach(devices) { device in
                DeviceRow(platform: device.platform, model: device.model, name: device.name,
                          detail: CloudComputerDevice.seen(device), active: device.online && remote.isOn) {
                    accessMenu(device)
                }
            }
        } header: {
            Text("Devices")
        } footer: {
            Text("Sessions stay on this Mac. The connection to your devices is end-to-end encrypted.")
        }
    }

    private var emptyText: String {
        if !remote.isSignedIn { return String(localized: "Sign in to D1V, then turn on Cloud Computer to use this Mac from your phone.") }
        if !remote.isOn {
            return String(localized: "Turn on Cloud Computer, then open D1V on your phone or tablet and choose this Mac.")
        }
        let account = remote.status?.accountLabel ?? "D1V"
        return String(localized: "Open D1V on your iPhone or iPad, sign in with \(account) and choose this Mac. You will be asked here before it gets in.")
    }

    private func signedInSection(_ devices: [LocalRemoteDevice]) -> some View {
        Section("Signed in, not connected yet") {
            ForEach(devices) { device in
                DeviceRow(platform: device.platform, model: device.model, name: device.name,
                          detail: String(localized: "Choose this Mac in D1V on it to connect"), active: false) { EmptyView() }
            }
        }
    }

    private func accessMenu(_ device: LocalRemoteDevice) -> some View {
        Menu {
            CloudComputerAccessItems(current: device.access) { level in
                guard level != device.access else { return }
                if level == .full {
                    granting = device
                } else {
                    Task { await remote.setAccess(level, of: device.id) }
                }
            }
            Divider()
            Button("Remove…", role: .destructive) { removing = device }
        } label: {
            Text(verbatim: device.access.title)
        }
        .fixedSize()
        .accessibilityLabel(Text("Access for \(device.name)"))
        .accessibilityValue(Text(verbatim: device.access.title))
    }
}

/// The three levels of the access menu, each with what it allows, the current one checked.
struct CloudComputerAccessItems: View {
    let current: LocalRemoteAccess
    let choose: (LocalRemoteAccess) -> Void

    var body: some View {
        ForEach(LocalRemoteAccess.levels, id: \.self) { level in
            Toggle(isOn: Binding(get: { current == level }, set: { _ in choose(level) })) {
                Text(verbatim: level.title)
                Text(verbatim: level.explanation)
            }
        }
    }
}

private struct DeviceRow<Trailing: View>: View {
    let platform: String
    let model: String
    let name: String
    let detail: String
    let active: Bool
    @ViewBuilder var trailing: Trailing

    var body: some View {
        HStack(spacing: DS.Spacing.m) {
            Image(systemName: CloudComputerDevice.symbol(platform: platform, model: model))
                .font(.system(size: 20, weight: .light))
                .foregroundStyle(.secondary)
                .frame(width: 28)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: name)
                    .lineLimit(1)
                    .truncationMode(.middle)
                HStack(spacing: 5) {
                    if active {
                        Circle().fill(Color.green).frame(width: 6, height: 6).accessibilityHidden(true)
                    }
                    Text(verbatim: model.isEmpty || model == name ? detail : "\(model) · \(detail)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: DS.Spacing.s)
            trailing
        }
        .accessibilityElement(children: .contain)
    }
}
#endif
