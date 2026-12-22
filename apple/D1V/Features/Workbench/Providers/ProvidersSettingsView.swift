#if os(macOS)
import SwiftUI

/// Settings > Model Providers: the third-party providers the user added with their own key.
/// D1V PAI needs no entry here; it comes from the D1V project of the folder or the account.
struct ProvidersSettingsView: View {
    @Environment(AppEnvironment.self) private var environment
    @Environment(\.isOnline) private var isOnline

    @State private var providers: [LocalModelProvider] = []
    @State private var loaded = false
    @State private var unsupported = false
    @State private var loadError: String?
    @State private var editing: ProviderDraft?
    @State private var removing: LocalModelProvider?

    @State private var width: CGFloat = 0
    private let usage = AgentUsageCenter.shared

    private var store: LocalAgentStore { environment.localAgent }

    /// The sign-in terminal sits beside the form where there is room, and under it otherwise.
    var body: some View {
        let beside = width >= 780
        let layout = beside ? AnyLayout(HStackLayout(spacing: 0)) : AnyLayout(VStackLayout(spacing: 0))
        layout {
            providerForm
            if let login = usage.login, let terminal = usage.terminal {
                Divider()
                ProviderLoginTerminal(login: login, terminal: terminal, store: store)
                    .frame(width: beside ? 380 : nil, height: beside ? nil : 300)
            }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
    }

    private var providerForm: some View {
        Form {
            AgentUsageSection(store: store)
            Section {
                if unsupported {
                    Text("The local agent on this Mac is too old to manage providers. Update D1V to add one.")
                        .foregroundStyle(.secondary)
                } else if !loaded {
                    HStack { ProgressView().controlSize(.small); Text("Loading…").foregroundStyle(.secondary) }
                } else if providers.isEmpty {
                    Text("No providers yet. Add one to use its models with your own key.")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(providers, id: \.key) { provider in
                        ProviderRow(provider: provider) {
                            editing = ProviderDraft(editing: provider)
                        } onRemove: {
                            removing = provider
                        }
                    }
                }
            } header: {
                HStack {
                    Text("Your Providers")
                    Spacer()
                    Button {
                        editing = ProviderDraft()
                    } label: {
                        Label("Add Provider…", systemImage: "plus")
                    }
                    .disabled(unsupported || !store.connection.isConnected)
                }
            } footer: {
                VStack(alignment: .leading, spacing: 4) {
                    if let loadError {
                        Text(verbatim: loadError).foregroundStyle(.red)
                    }
                    Text("Keys stay on this Mac, in a file only your account can read, and are sent only to the provider's address. D1V PAI is always available through your D1V project.")
                }
            }
            localModelsSection
        }
        .formStyle(.grouped)
        .onAppear { store.connect(launchDaemon: true) }
        .task(id: store.connection.isConnected) { await reload() }
        .sheet(item: $editing) { draft in
            ProviderEditorSheet(initial: draft) { await reload() }
                .environment(environment)
        }
        .confirmationDialog(removeTitle, isPresented: removingBinding, titleVisibility: .visible) {
            Button("Remove", role: .destructive) {
                if let provider = removing { Task { await remove(provider) } }
            }
        } message: {
            Text("Its key is deleted from this Mac. Sessions using its models need another model.")
        }
    }

    /// One-click starts for models that run without the internet: on this Mac (Ollama, LM
    /// Studio) or on a server in the local network. Each opens the editor filled in.
    private var localModelsSection: some View {
        Section {
            HStack(spacing: 8) {
                ForEach(LocalModelPresets.onThisMac, id: \.id) { provider in
                    Button {
                        var draft = ProviderDraft()
                        draft.apply(provider)
                        editing = draft
                    } label: {
                        Label(provider.name, systemImage: "desktopcomputer")
                    }
                }
                Button {
                    var draft = ProviderDraft()
                    draft.address = LocalModelPresets.lanExample
                    editing = draft
                } label: {
                    Label("Server on My Network…", systemImage: "network")
                }
                Spacer(minLength: 0)
            }
            .disabled(unsupported || !store.connection.isConnected)
        } header: {
            Text("Local and LAN Models")
        } footer: {
            VStack(alignment: .leading, spacing: 4) {
                if !isOnline {
                    Label("You're offline. Local and LAN models keep working; D1V models need the internet.", systemImage: "wifi.slash")
                }
                Text("Any OpenAI-compatible server works, for example Ollama (http://localhost:11434/v1), LM Studio (http://localhost:1234/v1) or vLLM on another machine (http://192.168.1.20:8000/v1). Turn on \"Use for folders without a D1V key\" to make it the default.")
            }
        }
    }

    private var removeTitle: String {
        String(localized: "Remove \(removing?.name ?? "")?")
    }

    private var removingBinding: Binding<Bool> {
        Binding { removing != nil } set: { if !$0 { removing = nil } }
    }

    private func reload() async {
        guard store.connection.isConnected else { return }
        do {
            let catalog = try await store.client.listModels(cwd: nil)
            providers = catalog.providers.filter { $0.kind == .profile }
            unsupported = !providers.isEmpty && providers.allSatisfy { $0.baseURL == nil }
            loadError = nil
        } catch {
            loadError = error.localizedDescription
        }
        loaded = true
    }

    private func remove(_ provider: LocalModelProvider) async {
        guard let id = provider.id else { return }
        do {
            try await store.client.removeProvider(id: id)
            loadError = nil
        } catch where error.isMethodNotFound {
            unsupported = true
        } catch {
            loadError = error.localizedDescription
        }
        removing = nil
        await reload()
    }
}

private struct ProviderRow: View {
    let provider: LocalModelProvider
    let onEdit: () -> Void
    let onRemove: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            ProviderBadge(known: provider.baseURL.flatMap(KnownProvider.match))
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(verbatim: provider.name).fontWeight(.medium)
                    if provider.isDefault {
                        Text("Default")
                            .font(.caption2)
                            .padding(.horizontal, 5).padding(.vertical, 1)
                            .background(.quaternary, in: Capsule())
                    }
                }
                Text(verbatim: subtitle)
                    .font(.caption)
                    .foregroundStyle(provider.available ? Color.secondary : Color.red)
                    .lineLimit(1)
            }
            Spacer()
            Button("Edit…", action: onEdit)
            Button(role: .destructive, action: onRemove) {
                Image(systemName: "trash")
            }
            .buttonStyle(.borderless)
            .help(Text("Remove"))
            .accessibilityLabel(Text("Remove"))
        }
        .contextMenu {
            Button("Edit…", action: onEdit)
            Button("Remove", role: .destructive, action: onRemove)
        }
    }

    private var subtitle: String {
        if !provider.available, let reason = provider.reason, !reason.isEmpty { return reason }
        let host = provider.baseURL.flatMap(KnownProvider.host(of:)) ?? ""
        let count = String(localized: "\(provider.models.count) models")
        return host.isEmpty ? count : "\(host) · \(count)"
    }
}

/// A chip for a provider: a chip icon for a known provider, a computer for one on this Mac, a
/// globe for a third-party one.
struct ProviderBadge: View {
    let known: KnownProvider?

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 6).fill(.quaternary)
            if let known {
                Image(systemName: known.isLocal ? "desktopcomputer" : "cpu")
                    .font(.system(size: 12, weight: .medium))
                    .accessibilityLabel(Text(verbatim: known.name))
            } else {
                Image(systemName: "globe")
                    .font(.system(size: 12, weight: .medium))
                    .accessibilityLabel(Text("Third-party provider"))
            }
        }
        .frame(width: 26, height: 26)
        .foregroundStyle(.secondary)
    }
}

/// A sheet per draft; a new draft has no id, and only one sheet is open at a time.
extension ProviderDraft: Identifiable {}
/// Starting points for local models.
enum LocalModelPresets {
    /// Ollama and LM Studio, from the known providers.
    static var onThisMac: [KnownProvider] {
        KnownProvider.all.filter(\.isLocal)
    }

    /// Filled into the address of a LAN server, for the user to complete.
    static let lanExample = "http://192.168."
}

#endif
