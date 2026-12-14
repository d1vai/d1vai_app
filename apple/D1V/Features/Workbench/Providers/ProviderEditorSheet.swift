#if os(macOS)
import SwiftUI

/// Adds or edits a provider. While the user types an address, known providers are suggested;
/// an address that matches one is labelled with its name and a link to get a key, and any other
/// address is labelled a third-party provider.
struct ProviderEditorSheet: View {
    let onSaved: () async -> Void

    @Environment(AppEnvironment.self) private var environment
    @Environment(\.dismiss) private var dismiss

    @State private var draft: ProviderDraft
    @State private var showSuggestions: Bool
    @State private var advanced = false
    @State private var testing = false
    @State private var test: LocalProvidersTestResult?
    @State private var saving = false
    @State private var saveError: String?
    @FocusState private var addressFocused: Bool

    init(initial: ProviderDraft, onSaved: @escaping () async -> Void) {
        self.onSaved = onSaved
        _draft = State(initialValue: initial)
        _showSuggestions = State(initialValue: !initial.isEditing && initial.known == nil)
        _advanced = State(initialValue: initial.protocol != .auto || !initial.models.isEmpty)
    }

    private var client: LocalClient { environment.localAgent.client }

    var body: some View {
        VStack(spacing: 0) {
            Form {
                addressSection
                Section {
                    SecureField(text: $draft.key, prompt: Text(keyPrompt)) {
                        Text("API Key")
                    }
                    .onChange(of: draft.key) { test = nil }
                    TextField(text: $draft.name, prompt: Text(verbatim: draft.known?.name ?? draft.host ?? "")) {
                        Text("Name")
                    }
                    .onChange(of: draft.name) { _, name in
                        // Typing a name keeps it; clearing it lets the address name it again.
                        draft.nameEdited = !name.isEmpty && name != draft.known?.name
                    }
                    Toggle("Use for folders without a D1V key", isOn: $draft.makeDefault)
                } footer: {
                    if draft.hostChanged {
                        Text("The address moved to another host, so enter its key again. The saved key is never sent to a new host.")
                    }
                }
                Section {
                    DisclosureGroup("Advanced", isExpanded: $advanced) {
                        Picker("Protocol", selection: $draft.protocol) {
                            ForEach(LocalProfileProtocol.offered, id: \.self) { value in
                                Text(verbatim: Self.title(value)).tag(value)
                            }
                        }
                        TextField(text: $draft.modelsText, prompt: Text("Empty uses the provider's list")) {
                            Text("Models")
                        }
                    }
                }
                testSection
            }
            .formStyle(.grouped)
            Divider()
            HStack {
                if let saveError {
                    Text(verbatim: saveError).foregroundStyle(.red).font(.callout).lineLimit(2)
                }
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(draft.isEditing ? "Save" : "Add") { Task { await save() } }
                    .keyboardShortcut(.defaultAction)
                    .disabled(draft.saveParams() == nil || saving)
            }
            .padding(12)
        }
        .frame(width: 520, height: 560)
        .navigationTitle(draft.isEditing ? Text("Edit Provider") : Text("Add Provider"))
        .onAppear { if !draft.isEditing { addressFocused = true } }
    }

    // MARK: Address

    @ViewBuilder private var addressSection: some View {
        Section {
            TextField(text: $draft.address, prompt: Text(verbatim: "https://api.example.com/v1")) {
                Text("Address")
            }
            .focused($addressFocused)
            .onChange(of: draft.address) {
                draft.addressChanged()
                test = nil
                saveError = nil
                showSuggestions = addressFocused && draft.known?.baseURL != draft.normalizedAddress
            }
            .onSubmit { showSuggestions = false }
            if showSuggestions, !suggestions.isEmpty {
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(suggestions) { provider in
                            Button {
                                draft.apply(provider)
                                showSuggestions = false
                                test = nil
                            } label: {
                                SuggestionRow(provider: provider)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .frame(maxHeight: 180)
            }
        } header: {
            Text("Provider")
        } footer: {
            match
        }
    }

    private var suggestions: [KnownProvider] {
        KnownProvider.suggestions(for: draft.address)
    }

    @ViewBuilder private var match: some View {
        if let known = draft.known {
            HStack(spacing: 6) {
                Image(systemName: "checkmark.seal.fill").foregroundStyle(.green)
                Text(verbatim: known.name)
                if known.isLocal {
                    Text("Runs on this Mac; no key needed.")
                } else if let page = known.keyPage {
                    Link(destination: page) { Text("Get a key") }
                }
            }
        } else if draft.isThirdParty, draft.isOnLocalNetwork {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Image(systemName: "network").foregroundStyle(.green)
                    Text("On this Mac or your local network")
                }
                Text("Works without the internet. A key is optional: leave it empty if the server needs none. Use Test Connection to list its models.")
            }
        } else if draft.isThirdParty {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Image(systemName: "globe").foregroundStyle(.orange)
                    Text("Third-party provider")
                }
                Text("Any OpenAI- or Anthropic-compatible service works. Your key is sent to this address, so only add services you trust.")
            }
        } else if draft.problem == .badAddress, !showSuggestions || suggestions.isEmpty {
            Text("Enter an address such as https://api.example.com/v1.")
        }
    }

    // MARK: Test

    @ViewBuilder private var testSection: some View {
        Section {
            HStack(alignment: .firstTextBaseline) {
                Button {
                    Task { await runTest() }
                } label: {
                    Text("Test Connection")
                }
                .disabled(draft.testParams() == nil || testing)
                if testing { ProgressView().controlSize(.small) }
                if let test {
                    if test.ok {
                        Label {
                            Text(test.models.isEmpty ? String(localized: "Connected") : String(localized: "Connected · \(test.models.count) models"))
                        } icon: {
                            Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                        }
                    } else {
                        Label {
                            Text(verbatim: test.error ?? String(localized: "Could not connect"))
                                .lineLimit(3)
                        } icon: {
                            Image(systemName: "xmark.octagon.fill").foregroundStyle(.red)
                        }
                    }
                }
            }
            if let test, test.ok, !test.models.isEmpty {
                Text(verbatim: test.models.prefix(8).map(\.id).joined(separator: ", ") + (test.models.count > 8 ? ", …" : ""))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
        }
    }

    private func runTest() async {
        guard let params = draft.testParams() else { return }
        testing = true
        defer { testing = false }
        do {
            test = try await client.testProvider(params)
        } catch where error.isMethodNotFound {
            test = LocalProvidersTestResult(ok: false, error: String(localized: "Update D1V to test providers."))
        } catch {
            test = LocalProvidersTestResult(ok: false, error: error.localizedDescription)
        }
    }

    private func save() async {
        guard let params = draft.saveParams() else { return }
        saving = true
        defer { saving = false }
        do {
            try await client.saveProvider(params)
            await onSaved()
            dismiss()
        } catch where error.isMethodNotFound {
            saveError = String(localized: "Update D1V to add providers.")
        } catch {
            saveError = error.localizedDescription
        }
    }

    private var keyPrompt: String {
        if draft.isEditing { return String(localized: "Saved; leave empty to keep it") }
        if draft.isLocal { return String(localized: "Not needed") }
        if draft.isOnLocalNetwork { return String(localized: "Optional") }
        return String(localized: "Paste your key")
    }

    static func title(_ value: LocalProfileProtocol) -> String {
        switch value {
        case .auto, .unknown: String(localized: "Automatic")
        case .chat: String(localized: "OpenAI Chat Completions")
        case .responses: String(localized: "OpenAI Responses")
        case .anthropic: String(localized: "Anthropic Messages")
        }
    }
}

private struct SuggestionRow: View {
    let provider: KnownProvider
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 8) {
            ProviderBadge(known: provider)
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: provider.name)
                Text(verbatim: provider.baseURL).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            if provider.isLocal {
                Text("This Mac").font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 4)
        .padding(.horizontal, 6)
        .contentShape(Rectangle())
        .background(hovering ? Color.accentColor.opacity(0.12) : .clear, in: RoundedRectangle(cornerRadius: 6))
        .onHover { hovering = $0 }
    }
}
#endif
