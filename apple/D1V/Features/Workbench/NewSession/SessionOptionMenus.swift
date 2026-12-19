#if os(macOS)
import SwiftUI

/// Titles, symbols and one-line descriptions of the permission modes.
enum PermissionPresetStyle {
    static func title(_ preset: LocalPermissionPreset) -> String {
        switch preset {
        case .readOnly: return String(localized: "Read Only")
        case .ask: return String(localized: "Ask")
        case .acceptEdits: return String(localized: "Accept Edits")
        case .fullAccess: return String(localized: "Bypass Permissions")
        case .unknown: return String(localized: "Custom")
        }
    }

    static func detail(_ preset: LocalPermissionPreset) -> String {
        switch preset {
        case .readOnly: return String(localized: "Reads and searches; never edits files or runs commands that change things.")
        case .ask: return String(localized: "Asks before editing files or running commands.")
        case .acceptEdits: return String(localized: "Edits files without asking; asks before running commands.")
        case .fullAccess: return String(localized: "Edits files and runs commands without asking.")
        case .unknown: return String(localized: "A mode this app does not know.")
        }
    }

    static func systemImage(_ preset: LocalPermissionPreset) -> String {
        switch preset {
        case .readOnly: return "eye"
        case .ask: return "hand.raised"
        case .acceptEdits: return "pencil.line"
        case .fullAccess: return "exclamationmark.shield"
        case .unknown: return "questionmark.circle"
        }
    }
}

/// Permission mode menu of the New Session page and of a session's composer.
struct PermissionModeMenu: View {
    let preset: LocalPermissionPreset
    let onPick: (LocalPermissionPreset) -> Void

    var body: some View {
        Menu {
            ForEach(LocalPermissionPreset.offered, id: \.self) { option in
                Button {
                    onPick(option)
                } label: {
                    Label {
                        Text(verbatim: PermissionPresetStyle.title(option))
                        Text(verbatim: PermissionPresetStyle.detail(option))
                    } icon: {
                        Image(systemName: option == preset ? "checkmark" : PermissionPresetStyle.systemImage(option))
                    }
                }
                .accessibilityLabel(Text(verbatim: PermissionPresetStyle.title(option)))
                .accessibilityHint(Text(verbatim: PermissionPresetStyle.detail(option)))
                .accessibilityAddTraits(option == preset ? .isSelected : [])
            }
        } label: {
            Label {
                Text(verbatim: PermissionPresetStyle.title(preset))
            } icon: {
                Image(systemName: PermissionPresetStyle.systemImage(preset))
            }
            .foregroundStyle(preset == .fullAccess ? AnyShapeStyle(WorkbenchTheme.Status.waiting) : AnyShapeStyle(.secondary))
        }
        .sessionOptionMenuStyle()
        .help(Text(verbatim: PermissionPresetStyle.detail(preset)))
        .accessibilityLabel(Text("Permission Mode"))
        .accessibilityValue(Text(verbatim: PermissionPresetStyle.title(preset)))
    }
}

/// Model and effort menu: models grouped by provider (unavailable providers disabled, with the
/// reason), and an Effort submenu for models that support one. Without a catalogue (an older
/// daemon) it only shows the current model.
struct ModelEffortMenu: View {
    let catalog: LocalModelsListResult?
    let choice: LocalModelChoice?
    /// Shown when there is no catalogue or no choice yet.
    let fallbackModel: String?
    let onPick: (LocalModelChoice) -> Void

    private let memory = ModelChoiceMemory()
    @Environment(\.openSettings) private var openSettings
    @Environment(\.isOnline) private var isOnline

    var body: some View {
        if let catalog, !catalog.providers.isEmpty {
            Menu {
                ForEach(Array(catalog.providers.enumerated()), id: \.offset) { _, provider in
                    let offline = ModelEffortMenu.isUnreachable(provider, isOnline: isOnline)
                    Section {
                        if offline {
                            Label("Needs an internet connection", systemImage: "wifi.slash")
                            Text("Add a local or LAN model to keep working offline.")
                        } else if !provider.available {
                            Text(verbatim: provider.reason?.isEmpty == false ? provider.reason! : String(localized: "Unavailable"))
                        } else if provider.usesAccountDefault {
                            Text("Using your default D1V project")
                        }
                        ForEach(provider.models) { model in
                            Button {
                                onPick(memory.pick(model, of: provider, current: choice?.effort))
                            } label: {
                                // A native menu row is plain text: the tag follows the name.
                                let title = model.free ? "\(model.displayName) · \(String(localized: "Free"))" : model.displayName
                                if isChosen(model, of: provider) {
                                    Label(title, systemImage: "checkmark")
                                } else {
                                    Text(verbatim: title)
                                }
                            }
                            .disabled(!provider.available || offline)
                            .accessibilityAddTraits(isChosen(model, of: provider) ? .isSelected : [])
                        }
                    } header: {
                        Text(verbatim: provider.name)
                    }
                }
                Divider()
                Picker(selection: effortBinding(catalog)) {
                    ForEach(LocalEffort.offered, id: \.self) { effort in
                        Text(verbatim: effort.title).tag(Optional(effort))
                    }
                } label: {
                    Label("Effort", systemImage: "gauge.with.dots.needle.50percent")
                }
                .pickerStyle(.menu)
                .disabled(currentModel(catalog)?.supportsEffort != true)
                Button {
                    SettingsTabRequest.providers()
                    openSettings()
                } label: {
                    Label("Add Model Provider…", systemImage: "plus")
                }
            } label: {
                Label {
                    Text(verbatim: title(catalog))
                } icon: {
                    Image(systemName: "cpu")
                }
                .foregroundStyle(.secondary)
            }
            .sessionOptionMenuStyle()
            .help(Text("Model and effort"))
            .accessibilityLabel(Text("Model"))
            .accessibilityValue(Text(verbatim: title(catalog)))
        } else if let fallbackModel {
            Label {
                Text(verbatim: fallbackModel)
            } icon: {
                Image(systemName: "cpu")
            }
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .help(Text("Model"))
            .accessibilityLabel(Text("Model"))
            .accessibilityValue(Text(verbatim: fallbackModel))
        }
    }

    /// D1V's own models (PAI) are in the cloud: they cannot answer while offline. Provider
    /// profiles stay enabled, since they may be on this Mac or the local network.
    static func isUnreachable(_ provider: LocalModelProvider, isOnline: Bool) -> Bool {
        !isOnline && provider.kind == .pai
    }

    private func isChosen(_ model: LocalModelInfo, of provider: LocalModelProvider) -> Bool {
        choice?.provider == provider.id && choice?.model == model.id
    }

    private func currentModel(_ catalog: LocalModelsListResult) -> LocalModelInfo? {
        guard let choice else { return nil }
        return catalog.provider(choice.provider)?.model(choice.model)
    }

    /// "kimi-k2.6 · Medium", or the model alone when it has no effort.
    private func title(_ catalog: LocalModelsListResult) -> String {
        guard let choice else { return fallbackModel ?? String(localized: "Default Model") }
        // A session that never chose a model runs on the daemon's default: name that one.
        guard !choice.model.isEmpty else {
            let fallback = catalog.default?.model ?? ""
            return fallback.isEmpty ? String(localized: "Default Model") : fallback
        }
        let name = currentModel(catalog)?.displayName ?? choice.model
        guard let effort = choice.effort, currentModel(catalog)?.supportsEffort == true else { return name }
        return "\(name) · \(effort.title)"
    }

    private func effortBinding(_ catalog: LocalModelsListResult) -> Binding<LocalEffort?> {
        Binding(get: { choice?.effort }, set: { effort in
            guard var next = choice, let effort else { return }
            next.effort = effort
            onPick(next)
        })
    }
}

extension View {
    /// The look of an option menu in the composer bars: borderless and never wrapping. The
    /// font comes from the bar.
    func sessionOptionMenuStyle() -> some View {
        self
            .menuStyle(.borderlessButton)
            .menuIndicator(.visible)
            .fixedSize()
    }

    /// The confirmation shown the first time the user picks Bypass Permissions.
    func bypassPermissionsConfirmation(isPresented: Binding<Bool>, onConfirm: @escaping () -> Void) -> some View {
        alert(Text("Allow Bypass Permissions?"), isPresented: isPresented) {
            Button("Bypass Permissions", role: .destructive, action: onConfirm)
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("The agent will edit files, run commands and use tools without asking you first, with your user's access to this Mac. Only use it in folders you trust. You won't be asked again, and new sessions will start in this mode until you pick another.")
        }
    }
}

/// The model and permission menus of a running session's composer. Changes apply at once
/// (optimistically, rolled back if the daemon refuses); the daemon uses them from the next
/// model request or tool call, even while a turn runs.
struct SessionOptionControls: View {
    let store: LocalAgentStore
    let session: LocalSessionInfo

    @State private var confirmingBypass = false
    private var center: NewSessionCenter { .shared }

    var body: some View {
        HStack(spacing: 10) {
            ModelEffortMenu(catalog: center.catalog(for: session.cwd, store: store),
                            choice: LocalModelChoice(provider: session.provider, model: session.model, effort: session.effort),
                            fallbackModel: session.model) { choice in
                ModelChoiceMemory().remember(choice)
                store.setModel(choice, for: session.id)
            }
            PermissionModeMenu(preset: session.preset) { preset in
                switch PermissionPresetMemory().choose(preset, forNewSession: false) {
                case .apply(let applied): store.setPreset(applied, for: session.id)
                case .confirmBypass: confirmingBypass = true
                }
            }
        }
        .font(WorkbenchTheme.Fonts.chip)
        .bypassPermissionsConfirmation(isPresented: $confirmingBypass) {
            PermissionPresetMemory().confirmBypass()
            center.draft.refreshDefaultPreset()
            store.setPreset(.fullAccess, for: session.id)
        }
        .task(id: "\(session.cwd)|\(store.connection.isConnected)|\(center.catalogRevision)") {
            await center.loadCatalog(cwd: session.cwd, store: store)
            // PAI is usable but only its default model came back: the daemon could not read
            // PAI's model list. Ask again until the full list arrives, instead of keeping the
            // one-model catalogue for the rest of the session.
            while !Task.isCancelled, store.connection.isConnected,
                  center.catalog(for: session.cwd, store: store)?.isPAIDefaultOnly == true {
                try? await Task.sleep(for: .seconds(3))
                guard !Task.isCancelled, store.connection.isConnected else { return }
                await center.loadCatalog(cwd: session.cwd, store: store, force: true)
            }
        }
    }
}
#endif
