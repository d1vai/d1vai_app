import SwiftUI

/// Database section: setup when there is none, otherwise tables, branches and usage.
struct DatabaseView: View {
    let store: ProjectDetailStore

    @Environment(AppRouter.self) private var router
    @State private var scope: EnvScope = .dev
    @State private var tables = Loader<[DatabaseTable]>()
    @State private var branches = Loader<[DatabaseBranch]>()
    @State private var usage: DatabaseUsageSummary?
    @State private var isActivating = false

    var body: some View {
        if store.project.hasDatabase {
            content
        } else {
            ActivationView(
                title: "No Database Yet",
                systemImage: "cylinder.split.1x2",
                message: "Add a Postgres database to store your project's data. D1V connects it to your code for you.",
                actionTitle: "Set Up Database",
                isWorking: isActivating,
                action: activate
            )
        }
    }

    private var content: some View {
        LoadStateView(state: tables.state, retry: { Task { await load(force: true) } }) { list in
            List {
                Section {
                    Picker("Environment", selection: $scope) {
                        ForEach(EnvScope.allCases) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets())
                }

                Section {
                    if list.isEmpty {
                        Label("No tables yet. Ask D1V in chat to create your data model.", systemImage: "tablecells")
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(list) { table in
                            NavigationLink(value: ProjectDetailRoute.table(table, scope)) {
                                tableRow(table)
                            }
                        }
                    }
                } header: {
                    Text("Tables")
                }

                if let list = branches.value, !list.isEmpty {
                    Section("Branches") {
                        ForEach(list) { branch in
                            HStack {
                                Label {
                                    Text(verbatim: branch.name)
                                } icon: {
                                    Image(systemName: "arrow.triangle.branch")
                                }
                                Spacer()
                                if branch.isPrimary {
                                    StatusPill("Primary", systemImage: "star", tone: .info)
                                }
                            }
                        }
                    }
                }

                if let usage {
                    Section("Usage This Month") {
                        LabeledContent("Compute time") {
                            Text(verbatim: Format.duration(seconds: Int(usage.computeSeconds)))
                        }
                        LabeledContent("Data transfer") {
                            Text(verbatim: Format.bytes(usage.transferBytes))
                        }
                    }
                }

                Section {
                    WebOnlyRow(
                        title: "Migrations & Promotion",
                        message: "Reviewing schema changes and promoting data to production are done on the website.",
                        url: WebLink.projectPage(id: store.project.id, section: ProjectSection.database.webPath)
                    )
                }
            }
            .platformGroupedListStyle()
            .refreshableOnCommand { await load(force: true) }
        }
        .task(id: scope) {
            await load(force: false)
            #if DEBUG
            let wantsRow = DemoLaunch.take("row")
            if wantsRow || DemoLaunch.take("table"), let first = tables.value?.first {
                DatabaseTableView.demoOpensEditor = wantsRow
                router.projectsPath.append(ProjectDetailRoute.table(first, scope))
            }
            #endif
        }
        .task {
            if usage == nil {
                usage = try? await store.service.databaseUsage(projectId: store.project.id)
            }
        }
    }

    private func tableRow(_ table: DatabaseTable) -> some View {
        HStack(spacing: DS.Spacing.m) {
            Image(systemName: table.isView ? "eye.square" : "tablecells")
                .foregroundStyle(Color.accentColor)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: table.schema == "public" ? table.name : table.id)
                    .font(.body.monospaced())
                    .lineLimit(1)
                HStack(spacing: DS.Spacing.s) {
                    Text("\(table.columns.count) columns")
                    if let rows = table.rowCount {
                        Text(verbatim: "·")
                        Text("\(rows) rows")
                    }
                    if table.isView {
                        Text(verbatim: "·")
                        Text("View")
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func load(force: Bool) async {
        let id = store.project.id
        let scope = scope
        async let schema: Void = tables.load(key: scope, force: force) { [service = store.service] in
            try await service.databaseSchema(projectId: id, scope: scope)
        }
        async let branchList: Void = branches.load(key: scope, force: force) { [service = store.service] in
            try await service.databaseBranches(projectId: id, scope: scope)
        }
        _ = await (schema, branchList)
    }

    private func activate() {
        isActivating = true
        Task {
            defer { isActivating = false }
            do {
                if let project = try await store.service.activateDatabase(projectId: store.project.id) {
                    store.adopt(project)
                } else {
                    await store.refreshProject(force: true)
                }
            } catch {
                store.report(error)
            }
        }
    }
}

// MARK: - Table data

/// Rows of one table, a page at a time, with add, edit and delete.
struct DatabaseTableView: View {
    let store: ProjectDetailStore
    let table: DatabaseTable
    let scope: EnvScope

    private struct EditorTarget: Identifiable {
        let id = UUID()
        var row: DatabaseRow?
    }

    static let pageSize = 50

    @State private var width: CGFloat = 0
    #if DEBUG
    @MainActor static var demoOpensEditor = false
    #endif
    @State private var loader = Loader<[DatabaseRow]>()
    @State private var offset = 0
    @State private var selection: DatabaseRow.ID?
    @State private var editor: EditorTarget?
    @State private var pendingDelete: DatabaseRow?

    private var usesTable: Bool { width >= DetailLayout.tableMinWidth }

    /// Columns from the schema, or from the first row when the schema lists none.
    private var columns: [DatabaseColumn] {
        if !table.columns.isEmpty { return table.columns }
        return (loader.value?.first?.values.keys.sorted() ?? []).map { DatabaseColumn(name: $0) }
    }

    private var canEdit: Bool { !table.isView }

    var body: some View {
        LoadStateView(state: loader.state, retry: { Task { await load(force: true) } }) { rows in
            if rows.isEmpty {
                ContentUnavailableView {
                    Label(offset == 0 ? "No Rows" : "No More Rows", systemImage: "tablecells")
                } description: {
                    Text(offset == 0 ? "This table is empty." : "You've reached the end of this table.")
                } actions: {
                    if canEdit, offset == 0 {
                        Button("Add Row") { editor = EditorTarget(row: nil) }
                            .buttonStyle(.borderedProminent)
                    }
                }
            } else {
                grid(rows)
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) { pager }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .navigationTitle(Text(verbatim: table.name))
        .inlineNavigationTitle()
        .toolbar { toolbar }
        .task(id: offset) {
            await load(force: false)
            #if DEBUG
            if Self.demoOpensEditor, let first = loader.value?.first {
                Self.demoOpensEditor = false
                editor = EditorTarget(row: first)
            }
            #endif
        }
        .sheet(item: $editor) { target in
            DatabaseRowEditor(store: store, table: table, columns: columns, scope: scope, row: target.row) {
                Task { await load(force: true) }
            }
        }
        .confirmationDialog(
            Text("Delete this row?"),
            isPresented: Binding(get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } }),
            titleVisibility: .visible,
            presenting: pendingDelete
        ) { row in
            Button("Delete Row", role: .destructive) { delete(row) }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text(scope == .prod ? "This removes the row from your production database. This can't be undone." : "This can't be undone.")
        }
    }

    @ViewBuilder
    private func grid(_ rows: [DatabaseRow]) -> some View {
        if usesTable, #available(iOS 17.4, macOS 14.4, *) {
            Table(rows, selection: $selection) {
                TableColumnForEach(columns) { column in
                    TableColumn(Text(verbatim: column.name)) { (row: DatabaseRow) in
                        cell(row.values[column.name])
                    }
                    .width(min: 80, ideal: 160)
                }
            }
            .contextMenu(forSelectionType: DatabaseRow.ID.self) { ids in
                if let row = rows.first(where: { ids.contains($0.id) }) { menu(for: row) }
            } primaryAction: { ids in
                if canEdit, let row = rows.first(where: { ids.contains($0.id) }) { editor = EditorTarget(row: row) }
            }
        } else {
            scrollGrid(rows)
        }
    }

    /// Spreadsheet-style grid that scrolls both ways, for narrow screens.
    private func scrollGrid(_ rows: [DatabaseRow]) -> some View {
        let width: CGFloat = 148
        // A two-axis scroll view centers short content, so pin it to the top leading corner.
        return GeometryReader { proxy in
          ScrollView([.horizontal, .vertical]) {
            LazyVStack(alignment: .leading, spacing: 0, pinnedViews: [.sectionHeaders]) {
                Section {
                    ForEach(rows) { row in
                        Button {
                            if canEdit { editor = EditorTarget(row: row) }
                        } label: {
                            HStack(spacing: 0) {
                                ForEach(columns) { column in
                                    cell(row.values[column.name])
                                        .frame(width: width, alignment: .leading)
                                        .padding(.horizontal, DS.Spacing.s)
                                }
                            }
                            .padding(.vertical, DS.Spacing.s)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .contextMenu { menu(for: row) }
                        Divider()
                    }
                } header: {
                    HStack(spacing: 0) {
                        ForEach(columns) { column in
                            VStack(alignment: .leading, spacing: 1) {
                                HStack(spacing: 3) {
                                    if column.isPrimaryKey || table.primaryKey.contains(column.name) {
                                        Image(systemName: "key.fill").imageScale(.small).foregroundStyle(.orange)
                                    }
                                    Text(verbatim: column.name).font(.caption.weight(.semibold))
                                }
                                Text(verbatim: column.dataType)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                            .lineLimit(1)
                            .frame(width: width, alignment: .leading)
                            .padding(.horizontal, DS.Spacing.s)
                        }
                    }
                    .padding(.vertical, 6)
                    .background(.bar)
                }
            }
            .frame(minWidth: proxy.size.width, minHeight: proxy.size.height, alignment: .topLeading)
          }
        }
    }

    @ViewBuilder
    private func cell(_ value: JSONValue?) -> some View {
        if let text = DatabaseValue.text(value) {
            Text(verbatim: text.isEmpty ? " " : text)
                .font(.callout.monospaced())
                .lineLimit(1)
                .truncationMode(.tail)
        } else {
            Text(verbatim: "NULL")
                .font(.callout.monospaced())
                .foregroundStyle(.tertiary)
        }
    }

    @ViewBuilder
    private func menu(for row: DatabaseRow) -> some View {
        if canEdit {
            Button {
                editor = EditorTarget(row: row)
            } label: {
                Label("Edit Row…", systemImage: "pencil")
            }
        }
        Button {
            store.copy(DatabaseValue.text(.object(row.values)) ?? "")
        } label: {
            Label("Copy as JSON", systemImage: "doc.on.doc")
        }
        if canEdit {
            Divider()
            Button(role: .destructive) {
                pendingDelete = row
            } label: {
                Label("Delete Row…", systemImage: "trash")
            }
        }
    }

    private var pager: some View {
        let count = loader.value?.count ?? 0
        return HStack(spacing: DS.Spacing.m) {
            Button {
                offset = max(0, offset - DatabaseTableView.pageSize)
            } label: {
                Label("Previous Page", systemImage: "chevron.backward")
                    .expandedHitArea(12)
            }
            .disabled(offset == 0 || loader.isRefreshing)
            Spacer()
            Group {
                if count > 0 {
                    Text("Rows \(offset + 1)–\(offset + count)")
                } else {
                    Text(scope.title)
                }
            }
            .font(.footnote)
            .foregroundStyle(.secondary)
            .monospacedDigit()
            Spacer()
            Button {
                offset += DatabaseTableView.pageSize
            } label: {
                Label("Next Page", systemImage: "chevron.forward")
                    .expandedHitArea(12)
            }
            .disabled(count < DatabaseTableView.pageSize || loader.isRefreshing)
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.borderless)
        .padding(.horizontal, DS.Spacing.l)
        .padding(.vertical, DS.Spacing.s)
        .background(.bar)
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItemGroup(placement: .primaryAction) {
            if canEdit {
                Button {
                    editor = EditorTarget(row: nil)
                } label: {
                    Label("Add Row", systemImage: "plus")
                }
            }
            Button {
                Task { await load(force: true) }
            } label: {
                Label("Refresh", systemImage: "arrow.clockwise")
            }
            .keyboardShortcut("r", modifiers: .command)
        }
    }

    private func load(force: Bool) async {
        let offset = offset
        await loader.load(key: offset, force: force) { [service = store.service, id = store.project.id] in
            let raw = try await service.databaseRows(projectId: id, table: table, scope: scope, limit: DatabaseTableView.pageSize, offset: offset)
            return raw.enumerated().map { DatabaseRow(id: offset + $0.offset, values: $0.element) }
        }
    }

    private func delete(_ row: DatabaseRow) {
        let conditions = DatabaseValue.whereClause(for: row, in: table)
        guard !conditions.isEmpty else {
            store.errorMessage = String(localized: "This row has no values that identify it, so it can't be changed here.")
            return
        }
        Task {
            do {
                try await store.service.deleteRow(projectId: store.project.id, table: table, scope: scope, where: conditions)
                store.toast = String(localized: "Deleted")
                await load(force: true)
            } catch {
                store.report(error)
            }
        }
    }
}

/// What was typed into the row form, and how it turns into values for the server.
struct DatabaseRowDraft: Equatable {
    struct Field: Equatable {
        var text: String
        var isNull: Bool
    }

    struct InvalidValue: Error, Equatable {
        let column: String
        let dataType: String
    }

    var fields: [String: Field] = [:]
    private var original: [String: Field] = [:]

    init(columns: [DatabaseColumn], row: DatabaseRow?) {
        for column in columns {
            let text = DatabaseValue.text(row?.values[column.name])
            let field = Field(text: text ?? "", isNull: row != nil && text == nil)
            fields[column.name] = field
            original[column.name] = field
        }
    }

    /// Values to insert: columns left empty are omitted when the database can fill them in.
    func insertValues(columns: [DatabaseColumn]) throws -> [String: JSONValue] {
        var values: [String: JSONValue] = [:]
        for column in columns {
            guard let field = fields[column.name] else { continue }
            if field.isNull {
                values[column.name] = .null
            } else if field.text.isEmpty {
                if column.hasDefault || column.isNullable { continue }
                guard column.kind == .text else {
                    throw InvalidValue(column: column.name, dataType: column.dataType)
                }
                values[column.name] = .string("")
            } else {
                values[column.name] = try parse(field.text, column)
            }
        }
        return values
    }

    /// Only the columns whose value was changed.
    func updateValues(columns: [DatabaseColumn]) throws -> [String: JSONValue] {
        var values: [String: JSONValue] = [:]
        for column in columns {
            guard let field = fields[column.name], field != original[column.name] else { continue }
            values[column.name] = field.isNull ? .null : try parse(field.text, column)
        }
        return values
    }

    private func parse(_ text: String, _ column: DatabaseColumn) throws -> JSONValue {
        guard let value = DatabaseValue.json(from: text, column: column) else {
            throw InvalidValue(column: column.name, dataType: column.dataType)
        }
        return value
    }
}

/// Form with one field per column, for adding or editing a row.
struct DatabaseRowEditor: View {
    let store: ProjectDetailStore
    let table: DatabaseTable
    let columns: [DatabaseColumn]
    let scope: EnvScope
    let row: DatabaseRow?
    let onSaved: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var draft: DatabaseRowDraft
    @State private var isSaving = false
    @State private var errorMessage: String?

    init(store: ProjectDetailStore, table: DatabaseTable, columns: [DatabaseColumn], scope: EnvScope, row: DatabaseRow?, onSaved: @escaping () -> Void) {
        self.store = store
        self.table = table
        self.columns = columns
        self.scope = scope
        self.row = row
        self.onSaved = onSaved
        _draft = State(initialValue: DatabaseRowDraft(columns: columns, row: row))
    }

    var body: some View {
        NavigationStack {
            Form {
                if scope == .prod {
                    Section {
                        Label("You're changing the production database.", systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                    }
                }
                ForEach(columns) { column in
                    Section {
                        field(column)
                    } header: {
                        HStack(spacing: DS.Spacing.xs) {
                            Text(verbatim: column.name)
                            Text(verbatim: column.dataType).foregroundStyle(.tertiary)
                        }
                        .textCase(nil)
                        .font(.footnote.monospaced())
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
            .disabled(isSaving)
            .navigationTitle(row == nil ? "New Row" : "Edit Row")
            .inlineNavigationTitle()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    if isSaving {
                        ProgressView()
                    } else {
                        Button("Save", action: save)
                    }
                }
            }
            .interactiveDismissDisabled(isSaving)
        }
        #if os(macOS)
        .frame(minWidth: 480, idealWidth: 520, minHeight: 480, idealHeight: 600)
        #endif
    }

    @ViewBuilder
    private func field(_ column: DatabaseColumn) -> some View {
        let text = Binding(
            get: { draft.fields[column.name]?.text ?? "" },
            set: { draft.fields[column.name]?.text = $0 }
        )
        let isNull = Binding(
            get: { draft.fields[column.name]?.isNull ?? false },
            set: { draft.fields[column.name]?.isNull = $0 }
        )
        if !isNull.wrappedValue {
            if column.kind == .boolean {
                Picker("Value", selection: text) {
                    if row == nil { Text("Automatic").tag("") }
                    Text(verbatim: "true").tag("true")
                    Text(verbatim: "false").tag("false")
                }
                .pickerStyle(.segmented)
                .labelsHidden()
            } else {
                TextField(row == nil && (column.hasDefault || column.isNullable) ? "Automatic" : "Value", text: text, axis: .vertical)
                    .font(.body.monospaced())
                    .lineLimit(1...6)
                    .autocorrectionDisabled()
                    #if os(iOS)
                    .textInputAutocapitalization(.never)
                    .keyboardType(column.kind == .integer || column.kind == .decimal ? .numbersAndPunctuation : .default)
                    #endif
                    .accessibilityLabel(Text(verbatim: column.name))
            }
        }
        if column.isNullable {
            Toggle("NULL", isOn: isNull)
        }
    }

    private func save() {
        errorMessage = nil
        let insert: [String: JSONValue]
        let changes: [String: JSONValue]
        do {
            insert = row == nil ? try draft.insertValues(columns: columns) : [:]
            changes = row == nil ? [:] : try draft.updateValues(columns: columns)
        } catch let invalid as DatabaseRowDraft.InvalidValue {
            errorMessage = String(localized: "The value for “\(invalid.column)” doesn't fit its type (\(invalid.dataType)).")
            return
        } catch {
            return
        }
        if row != nil, changes.isEmpty {
            dismiss()
            return
        }
        isSaving = true
        Task {
            defer { isSaving = false }
            do {
                let id = store.project.id
                if let row {
                    let conditions = DatabaseValue.whereClause(for: row, in: table)
                    guard !conditions.isEmpty else {
                        errorMessage = String(localized: "This row has no values that identify it, so it can't be changed here.")
                        return
                    }
                    try await store.service.updateRow(projectId: id, table: table, scope: scope, where: conditions, values: changes)
                } else {
                    try await store.service.insertRow(projectId: id, table: table, scope: scope, values: insert)
                }
                store.toast = String(localized: "Saved")
                onSaved()
                dismiss()
            } catch {
                let apiError = error.asAPIError
                if !apiError.isCancelled { errorMessage = apiError.userMessage }
            }
        }
    }
}
