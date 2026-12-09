import SwiftUI

extension EnvScope {
    var title: LocalizedStringKey {
        self == .dev ? "Development" : "Production"
    }
}

/// Environment variables, grouped by environment. Values stay masked until tapped.
struct EnvVarsView: View {
    let store: ProjectDetailStore

    private struct EditorTarget: Identifiable {
        let id = UUID()
        var scope: EnvScope
        var variable: ProjectEnvVar?
        var knownValue: String?
    }

    @State private var query = ""
    @State private var revealed: Set<Int> = []
    @State private var plainValues: [Int: String] = [:]
    @State private var editor: EditorTarget?
    @State private var showImport = false
    @State private var exported: EnvExport?
    @State private var pendingDelete: ProjectEnvVar?
    @State private var isWorking = false

    var body: some View {
        LoadStateView(state: store.devVariables.state, retry: { Task { await reload() } }) { dev in
            let prod = store.prodVariables.value ?? []
            List {
                if dev.isEmpty, prod.isEmpty {
                    ContentUnavailableView {
                        Label("No Environment Variables", systemImage: "key.horizontal")
                    } description: {
                        Text("Add API keys and settings your project reads at run time, or paste a .env file.")
                    } actions: {
                        Button("Add Variable") { editor = EditorTarget(scope: .dev) }
                            .buttonStyle(.borderedProminent)
                        Button("Import .env…") { showImport = true }
                    }
                    .listRowBackground(Color.clear)
                } else {
                    section(.dev, variables: dev)
                    section(.prod, variables: prod)
                }
            }
            .platformGroupedListStyle()
            .refreshableOnCommand { await reload() }
        }
        .searchable(text: $query, prompt: Text("Search variables"))
        .toolbar { toolbar }
        .task {
            await store.loadVariables()
            #if DEBUG
            if DemoLaunch.take("add") { editor = EditorTarget(scope: .dev) }
            if DemoLaunch.take("import") { showImport = true }
            if DemoLaunch.take("reveal"), let first = store.devVariables.value?.first { toggleReveal(first) }
            #endif
        }
        .sheet(item: $editor) { target in
            EnvVarEditor(store: store, scope: target.scope, variable: target.variable, knownValue: target.knownValue) {
                plainValues = [:]
            }
        }
        .sheet(isPresented: $showImport) {
            EnvImportSheet(store: store) { plainValues = [:] }
        }
        .sheet(item: $exported) { export in
            EnvExportSheet(export: export, store: store)
        }
        .confirmationDialog(
            Text("Delete “\(pendingDelete?.key ?? "")”?"),
            isPresented: Binding(get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } }),
            titleVisibility: .visible,
            presenting: pendingDelete
        ) { variable in
            Button("Delete Variable", role: .destructive) { delete(variable) }
            Button("Cancel", role: .cancel) {}
        } message: { variable in
            Text(variable.scope == .prod
                 ? "Your live site stops receiving this value on the next release."
                 : "Your project stops receiving this value the next time it starts.")
        }
    }

    // MARK: - Rows

    @ViewBuilder
    private func section(_ scope: EnvScope, variables: [ProjectEnvVar]) -> some View {
        let visible = filter(variables)
        Section {
            if variables.isEmpty {
                Text(scope == .prod ? "No production variables yet. They are set when you release." : "No development variables yet.")
                    .foregroundStyle(.secondary)
            } else if visible.isEmpty {
                Text("No matches").foregroundStyle(.secondary)
            } else {
                ForEach(visible) { variable in
                    row(variable)
                }
            }
        } header: {
            HStack {
                Text(scope.title)
                Spacer()
                if !variables.isEmpty {
                    Text(verbatim: "\(variables.count)").monospacedDigit()
                }
            }
        } footer: {
            if scope == .prod, !variables.isEmpty {
                Text("Production values are never shown in full.")
            }
        }
    }

    private func filter(_ variables: [ProjectEnvVar]) -> [ProjectEnvVar] {
        let needle = query.trimmingCharacters(in: .whitespaces)
        guard !needle.isEmpty else { return variables }
        return variables.filter {
            $0.key.localizedCaseInsensitiveContains(needle) || ($0.summary ?? "").localizedCaseInsensitiveContains(needle)
        }
    }

    private func displayValue(_ variable: ProjectEnvVar) -> String {
        guard revealed.contains(variable.id) else { return "••••••••" }
        if !variable.isMasked { return variable.value }
        return plainValues[variable.id] ?? variable.maskedText
    }

    private func row(_ variable: ProjectEnvVar) -> some View {
        Button {
            toggleReveal(variable)
        } label: {
            HStack(alignment: .top, spacing: DS.Spacing.m) {
                VStack(alignment: .leading, spacing: DS.Spacing.xs) {
                    HStack(spacing: DS.Spacing.s) {
                        Text(verbatim: variable.key)
                            .font(.callout.monospaced().weight(.medium))
                            .lineLimit(1)
                            .truncationMode(.middle)
                        if variable.isPlatformManaged || variable.isLocked {
                            Image(systemName: "lock.fill")
                                .imageScale(.small)
                                .foregroundStyle(.secondary)
                                .accessibilityLabel(Text("Managed by D1V"))
                        }
                    }
                    Text(verbatim: displayValue(variable))
                        .font(.footnote.monospaced())
                        .foregroundStyle(.secondary)
                        .lineLimit(revealed.contains(variable.id) ? 4 : 1)
                        .truncationMode(.middle)
                    if let summary = variable.summary, !summary.isEmpty {
                        Text(verbatim: summary)
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                            .lineLimit(2)
                    }
                }
                Spacer(minLength: DS.Spacing.s)
                Image(systemName: revealed.contains(variable.id) ? "eye.slash" : "eye")
                    .foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityHint(Text(revealed.contains(variable.id) ? "Hides the value" : "Shows the value"))
        .contextMenu {
            Button {
                store.copy(variable.key)
            } label: {
                Label("Copy Name", systemImage: "doc.on.doc")
            }
            if variable.scope == .dev {
                Button {
                    copyValue(variable)
                } label: {
                    Label("Copy Value", systemImage: "doc.on.clipboard")
                }
            }
            if variable.canEdit {
                Divider()
                Button {
                    edit(variable)
                } label: {
                    Label("Edit…", systemImage: "pencil")
                }
                Button(role: .destructive) {
                    pendingDelete = variable
                } label: {
                    Label("Delete…", systemImage: "trash")
                }
            }
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            if variable.canEdit {
                Button(role: .destructive) {
                    pendingDelete = variable
                } label: {
                    Label("Delete", systemImage: "trash")
                }
                Button {
                    edit(variable)
                } label: {
                    Label("Edit", systemImage: "pencil")
                }
                .tint(.accentColor)
            }
        }
    }

    // MARK: - Actions

    private func toggleReveal(_ variable: ProjectEnvVar) {
        if revealed.contains(variable.id) {
            revealed.remove(variable.id)
            return
        }
        revealed.insert(variable.id)
        if variable.scope == .dev, variable.isMasked, plainValues[variable.id] == nil {
            Task { await loadPlainValues() }
        }
    }

    /// Development values in clear text. Fetched once, when the first value is revealed.
    private func loadPlainValues() async {
        guard plainValues.isEmpty else { return }
        do {
            let list = try await store.service.envVars(projectId: store.project.id, scope: .dev, showValues: true)
            plainValues = Dictionary(list.filter { !$0.isMasked }.map { ($0.id, $0.value) }, uniquingKeysWith: { _, last in last })
        } catch {
            store.report(error)
        }
    }

    private func copyValue(_ variable: ProjectEnvVar) {
        Task {
            if variable.isMasked { await loadPlainValues() }
            if let value = variable.isMasked ? plainValues[variable.id] : variable.value {
                store.copy(value)
            }
        }
    }

    private func edit(_ variable: ProjectEnvVar) {
        Task {
            if variable.scope == .dev, variable.isMasked { await loadPlainValues() }
            editor = EditorTarget(scope: variable.scope, variable: variable, knownValue: variable.isMasked ? plainValues[variable.id] : variable.value)
        }
    }

    private func delete(_ variable: ProjectEnvVar) {
        Task {
            do {
                try await store.service.deleteEnvVar(projectId: store.project.id, scope: variable.scope, id: variable.id)
                store.variables(variable.scope).update { $0.removeAll { $0.id == variable.id } }
                store.toast = String(localized: "Deleted")
            } catch {
                store.report(error)
            }
        }
    }

    private func reload() async {
        plainValues = [:]
        await store.loadVariables(force: true)
    }

    private func export() {
        isWorking = true
        Task {
            defer { isWorking = false }
            do {
                exported = try await store.service.exportEnvVars(projectId: store.project.id)
            } catch {
                store.report(error)
            }
        }
    }

    private func sync() {
        isWorking = true
        Task {
            defer { isWorking = false }
            do {
                let result = try await store.service.syncEnvVarsToHosting(projectId: store.project.id)
                store.toast = result.devUpToDate && result.prodUpToDate
                    ? String(localized: "Hosting is up to date")
                    : String(localized: "Sync started")
            } catch {
                store.report(error)
            }
        }
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItemGroup(placement: .primaryAction) {
            Button {
                editor = EditorTarget(scope: .dev)
            } label: {
                Label("Add Variable", systemImage: "plus")
            }
            .keyboardShortcut("n", modifiers: [.command, .shift])
            Menu {
                Button {
                    showImport = true
                } label: {
                    Label("Import .env…", systemImage: "square.and.arrow.down")
                }
                Button(action: export) {
                    Label("Export Development .env…", systemImage: "square.and.arrow.up")
                }
                Divider()
                Button(action: sync) {
                    Label("Sync to Hosting", systemImage: "arrow.triangle.2.circlepath")
                }
            } label: {
                if isWorking {
                    ProgressView()
                } else {
                    Label("More", systemImage: "ellipsis.circle")
                }
            }
            .disabled(isWorking)
        }
    }
}

extension EnvExport: Identifiable {
    public var id: String { filename + String(content.count) }
}

// MARK: - Editor

/// Adds a variable, or changes the value, description and sensitivity of an existing one.
struct EnvVarEditor: View {
    let store: ProjectDetailStore
    let variable: ProjectEnvVar?
    let knownValue: String?
    let onSaved: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var scope: EnvScope
    @State private var key: String
    @State private var value: String
    @State private var summary: String
    @State private var isSensitive: Bool
    @State private var isSaving = false
    @State private var errorMessage: String?
    @FocusState private var focus: Field?

    private enum Field { case key, value }

    init(store: ProjectDetailStore, scope: EnvScope, variable: ProjectEnvVar?, knownValue: String?, onSaved: @escaping () -> Void) {
        self.store = store
        self.variable = variable
        self.knownValue = knownValue
        self.onSaved = onSaved
        _scope = State(initialValue: scope)
        _key = State(initialValue: variable?.key ?? "")
        _value = State(initialValue: knownValue ?? "")
        _summary = State(initialValue: variable?.summary ?? "")
        _isSensitive = State(initialValue: variable?.isSensitive ?? true)
    }

    private var isNew: Bool { variable == nil }

    private var valueHint: LocalizedStringKey {
        isNew || knownValue != nil ? "Value" : "Leave empty to keep the current value"
    }

    var body: some View {
        NavigationStack {
            Form {
                if isNew {
                    Section {
                        Picker("Environment", selection: $scope) {
                            ForEach(EnvScope.allCases) { Text($0.title).tag($0) }
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                    } footer: {
                        Text(scope == .dev
                             ? "Used by the cloud workspace and preview deployments."
                             : "Used by your live site. Only the project owner can change these.")
                    }
                }
                Section {
                    TextField("API_KEY", text: $key, prompt: Text("API_KEY"))
                        .titleAsPlaceholder()
                        .font(.body.monospaced())
                        .autocorrectionDisabled()
                        #if os(iOS)
                        .textInputAutocapitalization(.characters)
                        #endif
                        .focused($focus, equals: .key)
                        .disabled(!isNew)
                        .onChange(of: key) { _, new in
                            let cleaned = new.uppercased().replacingOccurrences(of: " ", with: "_")
                            if cleaned != new { key = cleaned }
                        }
                        .accessibilityLabel(Text("Name"))
                } header: {
                    Text("Name")
                } footer: {
                    if isNew, !key.isEmpty, !DotEnv.isValidKey(key) {
                        Text("Use letters, digits, underscores and hyphens, and don't start with a digit.")
                            .foregroundStyle(.red)
                    }
                }
                Section {
                    TextField(valueHint, text: $value, prompt: Text(valueHint), axis: .vertical)
                        .titleAsPlaceholder()
                        .font(.body.monospaced())
                        .lineLimit(1...8)
                        .autocorrectionDisabled()
                        #if os(iOS)
                        .textInputAutocapitalization(.never)
                        #endif
                        .focused($focus, equals: .value)
                        .accessibilityLabel(Text("Value"))
                } header: {
                    Text("Value")
                }
                Section {
                    TextField("What this is for (optional)", text: $summary, prompt: Text("What this is for (optional)"))
                        .titleAsPlaceholder()
                        .accessibilityLabel(Text("Description"))
                    Toggle("Sensitive", isOn: $isSensitive)
                } footer: {
                    Text("Sensitive values are masked in lists and logs.")
                }
                if let errorMessage {
                    Section {
                        InlineBanner(verbatim: errorMessage)
                            .listRowInsets(EdgeInsets())
                            .listRowBackground(Color.clear)
                    }
                }
            }
            .formStyle(.grouped)
            .disabled(isSaving)
            .navigationTitle(isNew ? "New Variable" : "Edit Variable")
            .inlineNavigationTitle()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    if isSaving {
                        ProgressView()
                    } else {
                        Button("Save", action: save).disabled(!canSave)
                    }
                }
            }
            .interactiveDismissDisabled(isSaving)
            .onAppear { focus = isNew ? .key : .value }
        }
        #if os(macOS)
        .frame(minWidth: 460, idealWidth: 500, minHeight: 420)
        #endif
    }

    private var canSave: Bool {
        if isNew { return DotEnv.isValidKey(key) && !value.isEmpty }
        return true
    }

    private func save() {
        isSaving = true
        errorMessage = nil
        let description = summary.trimmingCharacters(in: .whitespacesAndNewlines)
        Task {
            defer { isSaving = false }
            do {
                let id = store.project.id
                if let variable {
                    let patch = EnvVarPatch(value: value.isEmpty ? nil : value, description: description, isSensitive: isSensitive)
                    let updated = try await store.service.updateEnvVar(projectId: id, scope: scope, id: variable.id, patch: patch)
                    store.variables(scope).update { list in
                        if let index = list.firstIndex(where: { $0.id == variable.id }) { list[index] = updated }
                    }
                } else {
                    let input = EnvVarInput(key: key, value: value, description: description.isEmpty ? nil : description, isSensitive: isSensitive)
                    let created = try await store.service.createEnvVar(projectId: id, scope: scope, input: input)
                    store.variables(scope).update { $0.append(created) }
                }
                onSaved()
                store.toast = String(localized: "Saved")
                dismiss()
            } catch {
                let apiError = error.asAPIError
                if !apiError.isCancelled { errorMessage = apiError.userMessage }
            }
        }
    }
}

// MARK: - Import and export

/// Pastes `.env` text and imports every assignment in it.
struct EnvImportSheet: View {
    let store: ProjectDetailStore
    let onImported: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var scope: EnvScope = .dev
    @State private var overwrite = false
    @State private var isImporting = false
    @State private var errorMessage: String?

    private var entries: [DotEnv.Entry] { DotEnv.parse(text) }

    var body: some View {
        let found = entries
        NavigationStack {
            Form {
                Section {
                    TextEditor(text: $text)
                        .font(.callout.monospaced())
                        .frame(minHeight: 160)
                        .autocorrectionDisabled()
                        #if os(iOS)
                        .textInputAutocapitalization(.never)
                        #endif
                        .overlay(alignment: .topLeading) {
                            if text.isEmpty {
                                Text(verbatim: "API_KEY=sk-…\nDATABASE_URL=postgres://…")
                                    .font(.callout.monospaced())
                                    .foregroundStyle(.tertiary)
                                    .padding(.top, 8)
                                    .padding(.leading, 5)
                                    .allowsHitTesting(false)
                            }
                        }
                        .accessibilityLabel(Text(".env contents"))
                    #if os(iOS)
                    PasteButton(payloadType: String.self) { strings in
                        if let pasted = strings.first { text = pasted }
                    }
                    #endif
                } header: {
                    Text("Paste the contents of a .env file")
                } footer: {
                    if !text.isEmpty {
                        Text("\(found.count) variables found")
                    }
                }
                Section {
                    Picker("Environment", selection: $scope) {
                        ForEach(EnvScope.allCases) { Text($0.title).tag($0) }
                    }
                    Toggle("Replace existing values", isOn: $overwrite)
                } footer: {
                    Text(overwrite
                         ? "Variables that already exist get the pasted value."
                         : "Variables that already exist are left as they are.")
                }
                if !found.isEmpty {
                    Section("Preview") {
                        ForEach(found.prefix(40), id: \.key) { entry in
                            LabeledContent {
                                Text(verbatim: String(repeating: "•", count: min(12, max(4, entry.value.count))))
                                    .foregroundStyle(.tertiary)
                            } label: {
                                Text(verbatim: entry.key).font(.callout.monospaced())
                            }
                        }
                    }
                }
                if let errorMessage {
                    Section {
                        InlineBanner(verbatim: errorMessage)
                            .listRowInsets(EdgeInsets())
                            .listRowBackground(Color.clear)
                    }
                }
            }
            .formStyle(.grouped)
            .disabled(isImporting)
            .navigationTitle("Import Variables")
            .inlineNavigationTitle()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    if isImporting {
                        ProgressView()
                    } else {
                        Button("Import", action: run).disabled(found.isEmpty)
                    }
                }
            }
            .interactiveDismissDisabled(isImporting)
            #if DEBUG
            .onAppear {
                if DemoMode.isEnabled, text.isEmpty {
                    text = "# Payments\nSTRIPE_SECRET_KEY=sk_demo_value\nexport RESEND_API_KEY=\"re_9xYz\"\nPUBLIC_SITE_URL=https://bloomflorist.example.com\n"
                }
            }
            #endif
        }
        #if os(macOS)
        .frame(minWidth: 500, idealWidth: 560, minHeight: 520)
        #endif
    }

    private func run() {
        isImporting = true
        errorMessage = nil
        Task {
            defer { isImporting = false }
            do {
                let result = try await store.service.importEnvVars(projectId: store.project.id, scope: scope, content: text, overwrite: overwrite)
                onImported()
                await store.loadVariables(force: true)
                store.toast = String(localized: "\(result.created) added, \(result.updated) updated, \(result.skipped) skipped")
                dismiss()
            } catch {
                let apiError = error.asAPIError
                if !apiError.isCancelled { errorMessage = apiError.userMessage }
            }
        }
    }
}

/// Shows exported `.env` text with copy and share.
struct EnvExportSheet: View {
    let export: EnvExport
    let store: ProjectDetailStore
    @Environment(\.dismiss) private var dismiss
    @State private var copied = false

    var body: some View {
        NavigationStack {
            ScrollView {
                Text(verbatim: export.content.isEmpty ? "# (empty)" : export.content)
                    .font(.callout.monospaced())
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(DS.Spacing.l)
            }
            .background(Color.groupedBackground)
            .safeAreaInset(edge: .bottom) {
                Label("This file contains secrets. Share it only with people you trust.", systemImage: "exclamationmark.shield")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .padding(DS.Spacing.m)
                    .frame(maxWidth: .infinity)
                    .background(.bar)
            }
            .navigationTitle(Text(verbatim: export.filename))
            .inlineNavigationTitle()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
                ToolbarItemGroup(placement: .primaryAction) {
                    Button {
                        Pasteboard.copy(export.content)
                        copied = true
                    } label: {
                        Label(copied ? "Copied" : "Copy", systemImage: copied ? "checkmark" : "doc.on.doc")
                    }
                    ShareLink(item: export.content) {
                        Label("Share…", systemImage: "square.and.arrow.up")
                    }
                }
            }
            .sensoryFeedback(.success, trigger: copied)
        }
        #if os(macOS)
        .frame(minWidth: 500, idealWidth: 560, minHeight: 420)
        #endif
    }
}
