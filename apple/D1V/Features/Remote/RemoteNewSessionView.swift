#if os(iOS)
import SwiftUI

/// Project, model, permission mode and the first message.
struct RemoteNewSessionView: View {
    let session: RemoteComputerSession
    let created: (LocalSessionID) -> Void

    @State private var folder = ""
    @State private var catalog: LocalModelsListResult?
    @State private var choice: LocalModelChoice?
    /// Never Bypass Permissions by default: it is chosen, with the owner check, each time.
    @State private var preset = LocalPermissionPreset.ask
    @State private var message = ""
    @State private var starting = false
    @State private var error: String?
    @State private var showsModels = false
    @State private var showsPermissions = false
    @Environment(\.dismiss) private var dismiss

    private var store: LocalAgentStore { session.store }

    private var disabledReason: String? {
        session.reason(for: .createSession) ?? session.reason(forUsing: preset)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    NavigationLink {
                        RemoteProjectPicker(folders: session.projectFolders, selected: $folder)
                    } label: {
                        RemoteProjectLabel(folder: folder)
                    }
                    .disabled(session.projectFolders.isEmpty)
                } header: {
                    Text("Project")
                } footer: {
                    if session.projectFolders.isEmpty {
                        Text("Start a first session on the computer. After that, its folder can be used from here.")
                    }
                }
                Section {
                    option("Model", symbol: "cpu", value: RemoteModels.title(choice, in: catalog)) { showsModels = true }
                    option("Permission Mode", symbol: RemotePermissionOption.symbol(preset),
                           value: RemotePermissionOption.title(preset), tint: preset == .fullAccess ? .orange : .secondary) {
                        showsPermissions = true
                    }
                }
                Section("First Message") {
                    TextField("What should the agent do?", text: $message, axis: .vertical)
                        .lineLimit(4...12)
                }
                if let disabledReason {
                    Section { Label(disabledReason, systemImage: "lock").foregroundStyle(.secondary) }
                }
            }
            .navigationTitle("New Session")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    if starting {
                        ProgressView()
                    } else {
                        Button("Start", action: start)
                            .fontWeight(.semibold)
                            .disabled(folder.isEmpty || disabledReason != nil
                                      || message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                            .keyboardShortcut(.return, modifiers: .command)
                    }
                }
            }
            .errorAlert("Couldn’t Start the Session", message: $error)
        }
        .interactiveDismissDisabled(!message.isEmpty)
        .onAppear {
            if folder.isEmpty { folder = session.projectFolders.first ?? "" }
        }
        .task(id: folder) {
            guard !folder.isEmpty, let result = try? await store.listModels(cwd: folder) else { return }
            catalog = result
            choice = result.default.map { LocalModelChoice(provider: $0.provider, model: $0.model) }
        }
        .sheet(isPresented: $showsModels) {
            RemoteModelSheet(catalog: catalog, choice: choice, disabledReason: nil) { choice = $0 }
        }
        .sheet(isPresented: $showsPermissions) {
            RemotePermissionSheet(current: preset, computer: session.name,
                                  options: RemotePermissionOption.all { session.reason(forUsing: $0) }) { preset = $0 }
        }
    }

    private func option(_ title: LocalizedStringKey, symbol: String, value: String, tint: Color = .secondary,
                        action: @escaping () -> Void) -> some View {
        Button(action: action) {
            LabeledContent {
                HStack(spacing: 4) {
                    Image(systemName: symbol).imageScale(.small)
                    Text(verbatim: value)
                    Image(systemName: "chevron.up.chevron.down").imageScale(.small).opacity(0.5)
                }
                .foregroundStyle(tint)
            } label: {
                Text(title)
            }
        }
        .tint(.primary)
    }

    private func start() {
        starting = true
        let text = message.trimmingCharacters(in: .whitespacesAndNewlines)
        let params = LocalSessionsCreateParams(cwd: folder, preset: preset, provider: choice?.provider,
                                               model: choice?.model, effort: choice?.effort)
        Task {
            defer { starting = false }
            do {
                let info = try await store.startSession(params, text: "")
                do {
                    try await store.sendMessage(text, to: info.id)
                } catch {
                    // The session is there; the text waits in its composer.
                    session.drafts.restore(text, to: info.id)
                    store.lastError = LocalAgentStore.message(for: error)
                }
                created(info.id)
            } catch {
                self.error = LocalAgentStore.message(for: error)
            }
        }
    }
}

private struct RemoteProjectLabel: View {
    let folder: String

    var body: some View {
        if folder.isEmpty {
            Text("No projects yet").foregroundStyle(.secondary)
        } else {
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: (folder as NSString).lastPathComponent)
                Text(verbatim: folder)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
        }
    }
}

private struct RemoteProjectPicker: View {
    let folders: [String]
    @Binding var selected: String
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        List {
            Section {
                ForEach(folders, id: \.self) { folder in
                    Button {
                        selected = folder
                        dismiss()
                    } label: {
                        HStack {
                            RemoteProjectLabel(folder: folder)
                            Spacer()
                            Image(systemName: "checkmark")
                                .fontWeight(.semibold)
                                .foregroundStyle(Color.accentColor)
                                .opacity(folder == selected ? 1 : 0)
                                .accessibilityHidden(true)
                        }
                    }
                    .tint(.primary)
                    .accessibilityAddTraits(folder == selected ? .isSelected : [])
                }
            } footer: {
                Text("Folders the computer already has sessions in.")
            }
        }
        .navigationTitle("Project")
    }
}
#endif
