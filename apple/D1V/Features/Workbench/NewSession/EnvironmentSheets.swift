#if os(macOS)
import SwiftUI

/// "Create New Environment…": the dashboard's Create Project Environment dialog, native. A
/// project name and the services as a searchable grid of cards (all on, "Sign in with d1v" needs
/// another one), then the environment is created and its variables go into the folder's `.env`.
/// The header and the footer stay put; only the services scroll, so more can be added.
struct CreateEnvironmentSheet: View {
    let defaultName: String
    /// Creates the environment and merges it; returns a merge still to confirm.
    let create: (String, Set<DevEnvironmentService>) async throws -> PendingEnvMerge?
    let onFinished: (PendingEnvMerge?) -> Void
    /// Starts the session without creating anything; offered when the sheet was opened by
    /// starting a session that can run without an environment of its own.
    var onSkip: (() -> Void)?

    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var services = DevEnvironmentService.defaultSelection
    @State private var query = ""
    @State private var isCreating = false
    @State private var error: String?
    @FocusState private var nameFocused: Bool

    private static let columns = [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)]

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider()
            if isCreating {
                progress
            } else {
                serviceGrid
            }
            Divider()
            footer
        }
        .frame(width: 600)
        .interactiveDismissDisabled(isCreating)
        .onAppear {
            name = defaultName
            nameFocused = true
        }
    }

    // MARK: Header and footer

    private var header: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Label("Create Project Environment", systemImage: "key")
                    .font(.headline)
                Text("Set up a project with the services and credentials it needs. Its variables are written to this folder's .env.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            LabeledContent {
                TextField("Project Name", text: $name)
                    .textFieldStyle(.roundedBorder)
                    .labelsHidden()
                    .focused($nameFocused)
                    .onSubmit(submit)
                    .disabled(isCreating)
            } label: {
                Text("Project Name")
                    .frame(width: 92, alignment: .leading)
            }
            HStack(spacing: 10) {
                Text("Services")
                    .frame(width: 92, alignment: .leading)
                ServiceSearchField(text: $query)
                    .disabled(isCreating)
                Text("\(selectedCount) of \(DevEnvironmentService.allCases.count) selected")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                    .fixedSize()
            }
        }
        .padding(20)
    }

    private var footer: some View {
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
            if let onSkip {
                Button("Start Without Environment") {
                    dismiss()
                    onSkip()
                }
                .disabled(isCreating)
                .help(Text("Starts the session with the account's default environment instead."))
            }
            Button("Create Environment", action: submit)
                .keyboardShortcut(.defaultAction)
                .disabled(!canCreate)
        }
        .padding(16)
    }

    // MARK: Services

    private var serviceGrid: some View {
        let shown = DevEnvironmentService.matching(query)
        return ScrollView {
            if shown.isEmpty {
                ContentUnavailableView.search(text: query)
                    .frame(maxWidth: .infinity, minHeight: 240)
            } else {
                LazyVGrid(columns: Self.columns, spacing: 10) {
                    ForEach(shown) { service in
                        ServiceCard(service: service, isOn: binding(service),
                                    canToggle: DevEnvironmentService.canDeselect(service, in: services))
                    }
                }
                .padding(16)
            }
        }
        .frame(height: 340)
        .background(WorkbenchTheme.fill.opacity(0.5))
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
        .frame(maxWidth: .infinity)
        .frame(height: 340)
        .accessibilityElement(children: .combine)
    }

    private var selectedCount: Int { services.count }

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

/// One service of the creation form: icon, title, a short description and its switch. Clicking
/// anywhere on the card flips it, unless it is the last core service still on.
private struct ServiceCard: View {
    let service: DevEnvironmentService
    @Binding var isOn: Bool
    let canToggle: Bool

    @State private var hovering = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: service.systemImage)
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(isOn ? WorkbenchTheme.accent : WorkbenchTheme.secondaryText)
                .frame(width: 32, height: 32)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(isOn ? WorkbenchTheme.accent.opacity(0.12) : WorkbenchTheme.fill))
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: service.title)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(WorkbenchTheme.text)
                    .lineLimit(1)
                Text(verbatim: service.detail)
                    .font(.caption)
                    .foregroundStyle(WorkbenchTheme.secondaryText)
                    .lineLimit(2, reservesSpace: true)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Toggle("", isOn: $isOn)
                .toggleStyle(.switch)
                .controlSize(.mini)
                .labelsHidden()
                .disabled(!canToggle)
        }
        .padding(12)
        .background(shape.fill(WorkbenchTheme.surface))
        .overlay(shape.strokeBorder(isOn ? WorkbenchTheme.accent.opacity(0.55) : WorkbenchTheme.divider,
                                    lineWidth: isOn ? 1.5 : 1))
        .overlay(shape.fill(hovering && canToggle ? WorkbenchTheme.hover : .clear).allowsHitTesting(false))
        .contentShape(shape)
        .onTapGesture { if canToggle { isOn.toggle() } }
        .onHover { hovering = $0 }
        .help(Text(verbatim: canToggle ? service.detail : String(localized: "At least one service besides Sign in with d1v stays on.")))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: service.title))
        .accessibilityHint(Text(verbatim: service.detail))
        .accessibilityAddTraits(isOn ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction { if canToggle { isOn.toggle() } }
    }
}

/// A rounded search field with a clear button.
private struct ServiceSearchField: View {
    @Binding var text: String

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
            TextField("Search services", text: $text)
                .textFieldStyle(.plain)
            if !text.isEmpty {
                Button {
                    text = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text("Clear Search"))
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(WorkbenchTheme.fill))
    }
}

/// "Choose Environment…": the cloud projects a folder can be bound to, without device default
/// projects, with a search field, a scrolling list and keyboard navigation (↑ ↓, Return, Esc).
struct EnvironmentProjectPicker: View {
    let projects: [Project]
    let isLoading: Bool
    /// The project shown with a checkmark.
    let selectedId: String?
    let onPick: (Project) -> Void

    @State private var query = ""
    @State private var highlighted: String?
    @FocusState private var searchFocused: Bool

    private static let rowHeight: CGFloat = 44

    private var results: [Project] { NewSessionEnvironment.projects(projects, matching: query) }

    var body: some View {
        let results = results
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                TextField("Search projects", text: $query)
                    .textFieldStyle(.plain)
                    .focused($searchFocused)
                    .onSubmit { pickHighlighted(in: results) }
                    .onKeyPress(.downArrow) {
                        move(1, in: results)
                        return .handled
                    }
                    .onKeyPress(.upArrow) {
                        move(-1, in: results)
                        return .handled
                    }
                    .accessibilityLabel(Text("Search projects"))
            }
            .padding(10)
            Divider()
            if results.isEmpty {
                Text(emptyMessage)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity, minHeight: 80)
                    .padding(.horizontal, 12)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 2) {
                            ForEach(results) { project in
                                row(project)
                                    .id(project.id)
                            }
                        }
                        .padding(6)
                    }
                    .frame(height: min(CGFloat(results.count) * (Self.rowHeight + 2) + 12, 320))
                    .onChange(of: highlighted) { _, id in
                        guard let id else { return }
                        proxy.scrollTo(id)
                    }
                }
            }
        }
        .frame(width: 340)
        .onAppear {
            searchFocused = true
            highlighted = results.first { $0.id == selectedId }?.id ?? results.first?.id
        }
        .onChange(of: query) { _, _ in
            highlighted = self.results.first?.id
        }
    }

    private var emptyMessage: String {
        if !query.isEmpty { return String(localized: "No projects match “\(query)”") }
        return isLoading ? String(localized: "Loading projects…") : String(localized: "No projects yet")
    }

    private func row(_ project: Project) -> some View {
        let isHighlighted = project.id == highlighted
        return Button {
            onPick(project)
        } label: {
            HStack(spacing: 10) {
                Image(systemName: "shippingbox")
                    .foregroundStyle(WorkbenchTheme.secondaryText)
                    .frame(width: 18)
                VStack(alignment: .leading, spacing: 1) {
                    Text(verbatim: project.name)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(WorkbenchTheme.text)
                        .lineLimit(1)
                    if !project.summary.isEmpty {
                        Text(verbatim: project.summary)
                            .font(.caption)
                            .foregroundStyle(WorkbenchTheme.secondaryText)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 0)
                if project.id == selectedId {
                    Image(systemName: "checkmark")
                        .foregroundStyle(WorkbenchTheme.accent)
                        .accessibilityLabel(Text("Selected"))
                }
            }
            .padding(.horizontal, 8)
            .frame(height: Self.rowHeight)
            .background(RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(isHighlighted ? WorkbenchTheme.selected : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { if $0 { highlighted = project.id } }
        .accessibilityAddTraits(project.id == selectedId ? .isSelected : [])
    }

    private func move(_ delta: Int, in results: [Project]) {
        guard !results.isEmpty else { return }
        let index = results.firstIndex { $0.id == highlighted } ?? (delta > 0 ? -1 : results.count)
        highlighted = results[min(max(index + delta, 0), results.count - 1)].id
    }

    private func pickHighlighted(in results: [Project]) {
        guard let project = results.first(where: { $0.id == highlighted }) ?? results.first else { return }
        onPick(project)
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
