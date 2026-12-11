#if os(macOS)
import SwiftUI

/// "Create New Environment…": the dashboard's Create Project Environment dialog, native. A
/// project name and the six services (all on, "Sign in with d1v" needs another one), then the
/// environment is created and its variables go into the folder's `.env`.
struct CreateEnvironmentSheet: View {
    let defaultName: String
    /// Creates the environment and merges it; returns a merge still to confirm.
    let create: (String, Set<DevEnvironmentService>) async throws -> PendingEnvMerge?
    let onFinished: (PendingEnvMerge?) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var services = DevEnvironmentService.defaultSelection
    @State private var isCreating = false
    @State private var error: String?
    @FocusState private var nameFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                Label("Create Project Environment", systemImage: "key")
                    .font(.headline)
                Text("Set up a project with the services and credentials it needs. Its variables are written to this folder's .env.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(20)
            Divider()
            if isCreating {
                progress
            } else {
                form
            }
            Divider()
            HStack {
                if let error {
                    Label {
                        Text(verbatim: error)
                    } icon: {
                        Image(systemName: "exclamationmark.triangle.fill")
                    }
                    .foregroundStyle(WorkbenchTheme.Status.failure)
                    .font(.callout)
                    .lineLimit(3)
                    .textSelection(.enabled)
                }
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .disabled(isCreating)
                Button("Create Environment", action: submit)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!canCreate)
            }
            .padding(16)
        }
        .frame(width: 520)
        .interactiveDismissDisabled(isCreating)
        .onAppear {
            name = defaultName
            nameFocused = true
        }
    }

    private var form: some View {
        Form {
            TextField("Project Name", text: $name)
                .focused($nameFocused)
                .onSubmit(submit)
            Section("Services") {
                ForEach(DevEnvironmentService.allCases) { service in
                    Toggle(isOn: binding(service)) {
                        Label {
                            Text(verbatim: service.title)
                            Text(verbatim: service.detail)
                        } icon: {
                            Image(systemName: service.systemImage)
                        }
                    }
                    .disabled(!DevEnvironmentService.canDeselect(service, in: services))
                    .accessibilityHint(Text(verbatim: service.detail))
                }
            }
        }
        .formStyle(.grouped)
        .scrollDisabled(true)
        .frame(height: 400)
    }

    private var progress: some View {
        VStack(spacing: 12) {
            ProgressView()
            Text("Creating project environment")
                .font(.headline)
            Text("Creating the GitHub repository and provisioning the selected services. This can take a few minutes.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            Text(verbatim: DevEnvironmentService.allCases.filter(services.contains).map(\.title).joined(separator: " · "))
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(32)
        .frame(maxWidth: .infinity, minHeight: 400)
        .accessibilityElement(children: .combine)
    }

    private var trimmedName: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }

    private var canCreate: Bool {
        !isCreating && !trimmedName.isEmpty && DevEnvironmentService.isValid(services)
    }

    private func binding(_ service: DevEnvironmentService) -> Binding<Bool> {
        Binding(get: { services.contains(service) }, set: { on in
            if on {
                services.insert(service)
            } else if DevEnvironmentService.canDeselect(service, in: services) {
                services.remove(service)
            }
        })
    }

    private func submit() {
        guard canCreate else { return }
        isCreating = true
        error = nil
        Task {
            do {
                let pending = try await create(trimmedName, services)
                isCreating = false
                dismiss()
                onFinished(pending)
            } catch {
                isCreating = false
                self.error = LocalAgentStore.message(for: error)
            }
        }
    }
}

/// Asks how cloud variables go into a folder's existing `.env`, listing the key names that would
/// be added, replaced and kept. Values are never shown.
struct EnvMergeSheet: View {
    let pending: PendingEnvMerge
    let onMerge: (LocalEnvMergeMode) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var mode: LocalEnvMergeMode = .fill

    var body: some View {
        let preview = pending.preview(mode)
        VStack(alignment: .leading, spacing: 14) {
            Text("Add \(pending.projectName) to .env?")
                .font(.headline)
            Text("This folder already has a .env file with \(pending.existingKeys.count) keys. Choose how the environment's keys go in.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Picker("Merge", selection: $mode) {
                Text("Fill in missing keys").tag(LocalEnvMergeMode.fill)
                Text("Replace cloud keys").tag(LocalEnvMergeMode.replace)
            }
            .pickerStyle(.radioGroup)
            .labelsHidden()
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    KeyList(title: Text("Added (\(preview.added.count))"), systemImage: "plus.circle", keys: preview.added)
                    KeyList(title: Text("Replaced (\(preview.replaced.count))"), systemImage: "arrow.triangle.2.circlepath", keys: preview.replaced)
                    KeyList(title: Text("Kept (\(preview.kept.count))"), systemImage: "equal.circle", keys: preview.kept)
                    Text(mode == .replace
                         ? "A key whose value is already the same is kept."
                         : "A key that is already in .env keeps its value; an empty one is filled in and counts as replaced.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(height: 220)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Write .env") {
                    dismiss()
                    onMerge(mode)
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 460)
    }

    private struct KeyList: View {
        let title: Text
        let systemImage: String
        let keys: [String]

        var body: some View {
            VStack(alignment: .leading, spacing: 4) {
                Label { title } icon: { Image(systemName: systemImage) }
                    .font(.subheadline.weight(.semibold))
                if keys.isEmpty {
                    Text("None")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    Text(verbatim: keys.joined(separator: "  "))
                        .font(WorkbenchTheme.Fonts.mono)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .accessibilityElement(children: .combine)
        }
    }
}
#endif
