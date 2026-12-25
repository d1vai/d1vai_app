#if os(iOS)
import SwiftUI

/// The models of the computer, by provider, with search and reasoning effort.
struct RemoteModelSheet: View {
    let catalog: LocalModelsListResult?
    let choice: LocalModelChoice?
    /// Why nothing can be chosen.
    let disabledReason: String?
    let pick: (LocalModelChoice) -> Void
    @State private var query = ""
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Group {
                if let catalog {
                    list(catalog)
                } else {
                    ProgressView("Loading…").frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .navigationTitle("Model")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .presentationDetents([.large])
    }

    private func list(_ catalog: LocalModelsListResult) -> some View {
        let providers = RemoteModels.filtered(catalog.providers, query: query)
        return List {
            if let disabledReason {
                Section { Label(disabledReason, systemImage: "lock").foregroundStyle(.secondary) }
            }
            if let model = RemoteModels.model(choice, in: catalog), model.supportsEffort, query.isEmpty {
                Section("Effort") {
                    Picker("Effort", selection: effort) {
                        ForEach(LocalEffort.offered, id: \.self) { effort in
                            Text(verbatim: effort.title).tag(Optional(effort))
                        }
                    }
                    .pickerStyle(.segmented)
                    .disabled(disabledReason != nil)
                }
            }
            ForEach(providers, id: \.key) { provider in
                Section {
                    ForEach(provider.models) { model in
                        row(model, of: provider)
                    }
                } header: {
                    Text(verbatim: RemoteModels.providerName(provider)).textCase(nil)
                } footer: {
                    if !provider.available { Text(verbatim: provider.reason ?? String(localized: "Unavailable")) }
                }
            }
        }
        .overlay {
            if providers.isEmpty { ContentUnavailableView.search(text: query) }
        }
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: Text("Search models and providers"))
        .autocorrectionDisabled()
        .textInputAutocapitalization(.never)
    }

    private var effort: Binding<LocalEffort?> {
        Binding(get: { choice?.effort }, set: { value in
            guard var next = choice, let value else { return }
            next.effort = value
            pick(next)
        })
    }

    private func row(_ model: LocalModelInfo, of provider: LocalModelProvider) -> some View {
        let current = choice?.provider == provider.id && choice?.model == model.id
        return Button {
            pick(LocalModelChoice(provider: provider.id, model: model.id, effort: model.supportsEffort ? choice?.effort : nil))
            if !model.supportsEffort { dismiss() }
        } label: {
            HStack(spacing: DS.Spacing.s) {
                Text(verbatim: model.displayName)
                Spacer(minLength: DS.Spacing.s)
                if model.free {
                    Text("Free").font(.caption.weight(.semibold)).foregroundStyle(.green)
                }
                Image(systemName: "checkmark")
                    .fontWeight(.semibold)
                    .foregroundStyle(Color.accentColor)
                    .opacity(current ? 1 : 0)
                    .accessibilityHidden(true)
            }
            .frame(minHeight: 28)
            .contentShape(Rectangle())
        }
        .tint(.primary)
        .disabled(!provider.available || disabledReason != nil)
        .accessibilityAddTraits(current ? .isSelected : [])
    }
}

/// The permission modes. Those not allowed stay visible, with why. Bypass Permissions asks for
/// the device's owner every time, then for a confirmation.
struct RemotePermissionSheet: View {
    let current: LocalPermissionPreset
    let computer: String
    let options: [RemotePermissionOption]
    let pick: (LocalPermissionPreset) -> Void
    var owner: any RemoteOwnerAuthenticating = RemotePermissionSheet.defaultOwner
    @State private var confirming = false
    @State private var refused = false
    @Environment(\.dismiss) private var dismiss

    static var defaultOwner: any RemoteOwnerAuthenticating {
        #if DEBUG
        if RemoteDemoScreen.fakesOwner { return RemoteDemoOwner() }
        #endif
        return DeviceRemoteOwner()
    }

    var body: some View {
        NavigationStack {
            List {
                ForEach(options) { option in
                    row(option)
                }
            }
            .navigationTitle("Permission Mode")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .presentationDetents([.large])
        .alert("Bypass Permissions?", isPresented: $confirming) {
            Button("Turn On", role: .destructive) { apply(.fullAccess) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("The agent will edit files and run any command on \(computer) without asking.")
        }
        .alert("Passcode Required", isPresented: $refused) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Set a passcode on this device to use Bypass Permissions.")
        }
        #if DEBUG
        .task {
            if RemoteDemoScreen.take(.permissions) == "bypass",
               options.contains(where: { $0.preset == .fullAccess && $0.reason == nil }) {
                await choose(.fullAccess)
            }
        }
        #endif
    }

    private func row(_ option: RemotePermissionOption) -> some View {
        let bypass = option.preset == .fullAccess
        let label = HStack(alignment: .firstTextBaseline, spacing: DS.Spacing.m) {
                Image(systemName: RemotePermissionOption.symbol(option.preset))
                    .foregroundStyle(option.reason != nil ? Color.secondary : bypass ? Color.orange : Color.accentColor)
                    .frame(minWidth: 24)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(verbatim: RemotePermissionOption.title(option.preset))
                        .foregroundStyle(option.reason != nil ? Color.secondary : bypass ? Color.orange : Color.primary)
                    Text(verbatim: RemotePermissionOption.detail(option.preset))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    if let reason = option.reason {
                        Label(reason, systemImage: "lock")
                            .labelStyle(RemoteTightLabelStyle())
                            .font(.footnote.weight(.medium))
                            .foregroundStyle(.secondary)
                    }
                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: "checkmark")
                    .fontWeight(.semibold)
                    .foregroundStyle(Color.accentColor)
                    .opacity(option.preset == current ? 1 : 0)
                    .accessibilityHidden(true)
            }
            .padding(.vertical, DS.Spacing.xs)
            .contentShape(Rectangle())
        return Group {
            if option.reason == nil {
                Button { Task { await choose(option.preset) } } label: { label }
                    .buttonStyle(.plain)
            } else {
                // Not a button: a disabled one would fade the reason too.
                label.accessibilityElement(children: .combine)
            }
        }
        .accessibilityAddTraits(option.preset == current ? .isSelected : [])
    }

    private func choose(_ preset: LocalPermissionPreset) async {
        guard preset != current else { return dismiss() }
        guard preset == .fullAccess else { return apply(preset) }
        switch await RemoteBypassGate.check(owner) {
        case .refused: refused = true
        case .confirm: confirming = true
        case .cancelled: break
        }
    }

    private func apply(_ preset: LocalPermissionPreset) {
        pick(preset)
        dismiss()
    }
}

/// The two chips of the composer.
struct RemoteChip: View {
    let symbol: String
    let title: String
    var tint: Color = .secondary
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: symbol).imageScale(.small)
                Text(verbatim: title).lineLimit(1)
                Image(systemName: "chevron.up.chevron.down").imageScale(.small).opacity(0.5)
            }
            .font(.footnote.weight(.medium))
            .foregroundStyle(tint)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(tint.opacity(0.11), in: Capsule())
            .expandedHitArea(7)
        }
        .buttonStyle(.plain)
    }
}
#endif
