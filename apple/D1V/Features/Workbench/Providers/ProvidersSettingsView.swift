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

    @State private var login: ProviderLogin?

    private var store: LocalAgentStore { environment.localAgent }

    var body: some View {
        HStack(spacing: 0) {
            providerForm
            if let login {
                Divider()
                ProviderLoginTerminal(login: login) { self.login = nil }
                    .id(login.id)
                    .frame(idealWidth: 360, maxWidth: 420)
            }
        }
    }

    private var providerForm: some View {
        Form {
            AgentUsageSection(store: store, loginOpen: login != nil) { login = $0 }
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

private struct AgentUsageSnapshot: Decodable, Sendable {
    struct Provider: Decodable, Identifiable, Sendable {
        struct Window: Decodable, Sendable {
            let label: String
            let used: Double
        }
        let id, name, status, account: String
        let accounts: [String]
        let windows: [Window]
        var login: ProviderLogin? {
            if id == "codebuddy" && status != "not_installed" { return .codebuddy }
            guard ["denied", "no_credentials"].contains(status) else { return nil }
            return ProviderLogin(rawValue: id)
        }
        var reason: LocalizedStringKey {
            switch status {
            case "denied": "Access denied. Check your login."
            case "not_installed": "CLI not found"
            case "no_credentials": "No readable login"
            default: "Usage unavailable"
            }
        }
    }
    let providers: [Provider]
}

private struct AgentUsageSection: View {
    let store: LocalAgentStore
    let loginOpen: Bool
    let openLogin: (ProviderLogin) -> Void
    @State private var rows: [AgentUsageSnapshot.Provider] = []
    @State private var loading = false
    @State private var failed = false

    var body: some View {
        Section {
            if failed { Text("Usage unavailable").foregroundStyle(.secondary) }
            ForEach(rows) { row in
                HStack {
                    VStack(alignment: .leading) {
                        Text(verbatim: row.name)
                        if row.accounts.count > 1 {
                            Menu {
                                ForEach(row.accounts, id: \.self) { account in
                                    Button(account) { Task { await refresh(row.id, account) } }
                                }
                            } label: { Text(verbatim: row.account) }
                            .fixedSize()
                        } else {
                            Text("System default").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                    if row.windows.isEmpty {
                        Text(row.reason).foregroundStyle(.secondary)
                        if let login = row.login {
                            Button { openLogin(login) } label: {
                                Label("Sign In", systemImage: "terminal")
                            }
                            .disabled(loginOpen)
                        }
                    } else {
                        VStack(alignment: .trailing) {
                            ForEach(row.windows.indices, id: \.self) { index in
                                let window = row.windows[index]
                                HStack {
                                    Text(verbatim: window.label)
                                    ProgressView(value: window.used, total: 100).frame(width: 90)
                                    Text(window.used / 100, format: .percent.precision(.fractionLength(0)))
                                        .monospacedDigit().frame(width: 45, alignment: .trailing)
                                }
                            }
                        }
                    }
                }
            }
        } header: {
            HStack {
                Text("Local agent usage")
                Spacer()
                if loading { ProgressView().controlSize(.small) }
                Button("Refresh usage") { Task { await refresh() } }
            }
        } footer: {
            Text("Local agents receive the conversation history. Usage comes from the provider.")
        }
        .disabled(loading || !store.connection.isConnected)
        .task(id: store.connection.isConnected && !loginOpen) {
            if store.connection.isConnected && !loginOpen { await refresh() }
        }
    }

    private func refresh(_ id: String? = nil, _ account: String? = nil) async {
        guard !loading else { return }
        loading = true
        defer { loading = false }
        do {
            if let id, let account {
                _ = try await store.client.call("account.switch", ["id": id, "account": account], as: LocalEmpty.self)
            }
            rows = try await store.client.call("usage.list", LocalEmpty(), as: AgentUsageSnapshot.self, timeout: .seconds(15)).providers
            failed = false
        } catch {
            rows = []
            failed = true
        }
    }
}
/// Each provider contributes at most once to each ring. A percentage is used as
/// reported, since providers do not expose comparable quota sizes.
struct LocalUsageRings: View {
    @State private var snapshot: AgentUsageSnapshot?
    @State private var loading = false
    @State private var showUsage = false
    let store: LocalAgentStore
    let openSettings: () -> Void

    private var averages: (short: Double?, week: Double?) {
        var short: [Double] = []
        var week: [Double] = []
        for provider in snapshot?.providers ?? [] {
            let windows = provider.windows.filter { $0.used.isFinite && (0...100).contains($0.used) }
            if let value = windows.first(where: { ["5h", "5-hour", "five_hour"].contains($0.label.lowercased()) }) {
                short.append(value.used)
            }
            // Prefer a weekly window. Longer fixed windows count once, capped at a week.
            if let value = windows.first(where: { ["7d", "168h", "weekly", "week"].contains($0.label.lowercased()) })
                ?? windows.first(where: { item in
                    let label = item.label.lowercased()
                    guard let suffix = label.last, suffix == "d" || suffix == "h",
                          let count = Double(label.dropLast()) else { return false }
                    return suffix == "d" ? count > 7 : count > 168
                }) {
                week.append(value.used)
            }
        }
        func mean(_ values: [Double]) -> Double? {
            values.isEmpty ? nil : values.reduce(0, +) / Double(values.count)
        }
        return (mean(short), mean(week))
    }

    // Resolve a concrete color before handing it to any AppKit-backed progress control.
    private static let usageBlue = Color(red: 0.12, green: 0.59, blue: 0.94)

    var body: some View {
        let usage = averages
        Button {
            showUsage.toggle()
            if showUsage { Task { await refresh() } }
        } label: {
            ZStack {
                ring(usage.week, tint: Self.usageBlue.opacity(0.55))
                ring(usage.short, tint: Self.usageBlue).padding(4)
            }
            .frame(width: 20, height: 20)
            .frame(width: 32, height: 32)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(Text("Model usage"))
        .accessibilityLabel(Text("Model usage"))
        .popover(isPresented:$showUsage,arrowEdge:.bottom) {
            card.frame(width: 364).padding(16)
        }
        .task(id: store.connection.isConnected) {
            if store.connection.isConnected { await refresh() }
        }
    }


    private func ring(_ value: Double?, tint: Color) -> some View {
        ZStack {
            Circle().strokeBorder(.quaternary, lineWidth: 2)
            if let value, value > 0 {
                Circle().trim(from: 0, to: value / 100)
                    .stroke(tint, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .padding(1)
            }
        }
    }

    private var card: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Model usage").font(.headline)
                if loading { ProgressView().controlSize(.small) }
                Spacer()
                Button {
                    showUsage = false
                    openSettings()
                } label: {
                    Label("See all", systemImage: "arrow.up.right")
                }
                .buttonStyle(.bordered)
            }
            HStack(alignment: .top, spacing: 16) {
                usageLine(Text("5-hour limit"), value: averages.short)
                usageLine(Text("Weekly · all models"), value: averages.week)
            }
            .padding(12)
            .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 10))
            if let providers = snapshot?.providers, !providers.isEmpty {
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(providers) { provider in
                            VStack(alignment: .leading, spacing: 7) {
                                Text(verbatim: provider.name).font(.subheadline.weight(.semibold))
                                if provider.windows.isEmpty {
                                    Text(provider.reason).font(.caption).foregroundStyle(.secondary)
                                } else {
                                    HStack(alignment: .top, spacing: 16) {
                                        ForEach(Array(provider.windows.enumerated()), id: \.offset) { entry in
                                            usageLine(Text(verbatim: entry.element.label), value: entry.element.used)
                                        }
                                    }
                                }
                            }
                            .padding(.vertical, 9)
                            if provider.id != providers.last?.id { Divider() }
                        }
                    }
                }
                .frame(height: CGFloat(min(providers.count, 5)) * 56)
            } else if !loading {
                Text("Usage unavailable").font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func usageLine(_ title: Text, value: Double?) -> some View {
        VStack(spacing: 5) {
            HStack {
                title
                Spacer(minLength: 4)
                Text(value.map { ($0 / 100).formatted(.percent.precision(.fractionLength(0))) } ?? "—")
                    .monospacedDigit()
            }
            .font(.caption.weight(.medium))
            GeometryReader { geometry in
                Capsule().fill(.quaternary)
                    .overlay(alignment: .leading) {
                        if let value, value.isFinite, (0...100).contains(value), value > 0 {
                            Capsule().fill(Self.usageBlue)
                                .frame(width: geometry.size.width * value / 100)
                        }
                    }
            }
            .frame(height: 4)
            .accessibilityHidden(true)
        }
    }

    private func refresh() async {
        guard !loading else{return}
        loading=true
        defer{loading=false}
        do { snapshot=try await store.client.call("usage.list",LocalEmpty(),as:AgentUsageSnapshot.self,timeout:.seconds(15)) }
        catch { /* Keep the last successful snapshot until a refresh succeeds. */ }
    }

}

#endif
