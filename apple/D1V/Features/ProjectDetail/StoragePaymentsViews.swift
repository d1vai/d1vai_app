import Charts
import SwiftUI

// MARK: - Storage

/// Managed file storage: status, usage and the most recent files.
struct StorageView: View {
    let store: ProjectDetailStore

    @State private var files = Loader<[ManagedStorageFile]>()
    @State private var isActivating = false
    @State private var preview: ManagedStorageFile?
    @State private var pendingDelete: ManagedStorageFile?

    var body: some View {
        LoadStateView(state: store.storage.state, retry: { Task { await store.loadStorage(force: true) } }) { status in
            if status.isReady {
                content(status)
            } else {
                ActivationView(
                    title: "Storage Is Off",
                    systemImage: "externaldrive",
                    message: "Give your project a place for uploads such as images and documents.",
                    actionTitle: "Set Up Storage",
                    isWorking: isActivating,
                    action: activate
                )
            }
        }
        .task { await store.loadStorage() }
        .sheet(item: $preview) { file in
            StorageFilePreview(store: store, file: file)
        }
        .confirmationDialog(
            Text("Delete “\(pendingDelete?.name ?? "")”?"),
            isPresented: Binding(get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } }),
            titleVisibility: .visible,
            presenting: pendingDelete
        ) { file in
            Button("Delete File", role: .destructive) { delete(file) }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("Links to this file stop working. This can't be undone.")
        }
    }

    private func content(_ status: StorageStatus) -> some View {
        List {
            Section("Status") {
                LabeledContent("Storage") {
                    if status.writable {
                        StatusPill("Ready", systemImage: "checkmark.circle", tone: .success)
                    } else {
                        StatusPill("Read Only", systemImage: "lock", tone: .warning)
                    }
                }
                if let stored = status.storedBytes {
                    LabeledContent("Stored") { Text(verbatim: Format.bytes(stored)) }
                }
                if let downloaded = status.downloadBytes {
                    LabeledContent("Downloaded") { Text(verbatim: Format.bytes(downloaded)) }
                }
                if let writes = status.writeOps, let reads = status.readOps {
                    LabeledContent("Uploads / Reads") {
                        Text(verbatim: "\(Format.count(writes)) / \(Format.count(reads))").monospacedDigit()
                    }
                }
                ForEach(status.issues, id: \.self) { issue in
                    Label {
                        Text(verbatim: StorageView.issueText(issue))
                    } icon: {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    }
                    .font(.footnote)
                }
            }

            Section {
                switch files.state {
                case .idle, .loading:
                    ForEach(0..<3, id: \.self) { _ in
                        Label {
                            Text(verbatim: "placeholder-file-name.png")
                        } icon: {
                            Image(systemName: "doc")
                        }
                        .redacted(reason: .placeholder)
                    }
                case .failed(let error):
                    Label {
                        Text(verbatim: error.userMessage)
                    } icon: {
                        Image(systemName: "exclamationmark.triangle")
                    }
                    .foregroundStyle(.secondary)
                case .loaded(let list):
                    if list.isEmpty {
                        Label("No files yet. Files your app uploads appear here.", systemImage: "tray")
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(list) { file in
                            fileRow(file)
                        }
                    }
                }
            } header: {
                Text("Recent Files")
            } footer: {
                Text("Shows the most recent uploads.")
            }

            Section {
                WebOnlyRow(
                    title: "Manage All Files",
                    message: "Browse folders, upload and change visibility on the website.",
                    url: WebLink.projectPage(id: store.project.id, section: ProjectSection.storage.webPath)
                )
            }
        }
        .platformGroupedListStyle()
        .refreshableOnCommand {
            await store.loadStorage(force: true)
            await loadFiles(force: true)
        }
        .task { await loadFiles(force: false) }
    }

    private func fileRow(_ file: ManagedStorageFile) -> some View {
        Button {
            preview = file
        } label: {
            HStack(spacing: DS.Spacing.m) {
                Image(systemName: file.systemImage)
                    .font(.title3)
                    .foregroundStyle(Color.accentColor)
                    .frame(width: 28)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: file.name)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    HStack(spacing: DS.Spacing.s) {
                        if let size = file.size {
                            Text(verbatim: Format.bytes(Double(size)))
                        }
                        if let when = Format.relative(DateParsing.parse(file.createdAt)) {
                            Text(verbatim: when)
                        }
                        if file.visibility == "public" {
                            IconText("Public", systemImage: "globe")
                        }
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button {
                preview = file
            } label: {
                Label("Preview", systemImage: "eye")
            }
            Button {
                store.copy(file.name)
            } label: {
                Label("Copy Name", systemImage: "doc.on.doc")
            }
            Divider()
            Button(role: .destructive) {
                pendingDelete = file
            } label: {
                Label("Delete…", systemImage: "trash")
            }
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            Button(role: .destructive) {
                pendingDelete = file
            } label: {
                Label("Delete", systemImage: "trash")
            }
        }
    }

    static func issueText(_ code: String) -> String {
        switch code {
        case "provider_disabled": return String(localized: "Storage is switched off for this project.")
        case "provider_unavailable": return String(localized: "The storage service can't be reached right now.")
        case "usage_unavailable": return String(localized: "Usage figures aren't available right now.")
        case "missing_binding", "missing_runtime_key": return String(localized: "Storage isn't fully connected to this project yet.")
        case "owner_wallet_empty": return String(localized: "Your balance is empty. Add credit to keep uploading.")
        case "project_budget_exhausted": return String(localized: "This project's storage budget is used up.")
        case "wallet_not_mirrored": return String(localized: "Billing for storage is still being set up.")
        default: return code.replacingOccurrences(of: "_", with: " ").capitalized
        }
    }

    private func loadFiles(force: Bool) async {
        await files.load(force: force) { [service = store.service, id = store.project.id] in
            try await service.storageFiles(projectId: id)
        }
    }

    private func activate() {
        isActivating = true
        Task {
            defer { isActivating = false }
            do {
                try await store.service.enableStorage(projectId: store.project.id)
                await store.loadStorage(force: true)
            } catch {
                store.report(error)
            }
        }
    }

    private func delete(_ file: ManagedStorageFile) {
        Task {
            do {
                try await store.service.deleteStorageFile(projectId: store.project.id, fileId: file.id)
                files.update { $0.removeAll { $0.id == file.id } }
                store.toast = String(localized: "Deleted")
            } catch {
                store.report(error)
            }
        }
    }
}

/// Downloads a stored file to show it (images) and to share or save it.
struct StorageFilePreview: View {
    let store: ProjectDetailStore
    let file: ManagedStorageFile

    @Environment(\.dismiss) private var dismiss
    @State private var loader = Loader<URL>()

    var body: some View {
        NavigationStack {
            Group {
                switch loader.state {
                case .idle, .loading:
                    ProgressView("Downloading…")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                case .failed(let error):
                    ErrorStateView(error: error) { Task { await load(force: true) } }
                case .loaded(let url):
                    loaded(url)
                }
            }
            .navigationTitle(Text(verbatim: file.name))
            .inlineNavigationTitle()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
                if let url = loader.value {
                    ToolbarItem(placement: .primaryAction) {
                        ShareLink(item: url) {
                            Label("Share…", systemImage: "square.and.arrow.up")
                        }
                    }
                }
            }
            .task { await load(force: false) }
        }
        #if os(macOS)
        .frame(minWidth: 480, idealWidth: 560, minHeight: 420, idealHeight: 520)
        #endif
    }

    @ViewBuilder
    private func loaded(_ url: URL) -> some View {
        if file.isImage, let image = StorageFilePreview.image(at: url) {
            ScrollView([.horizontal, .vertical]) {
                image
                    .resizable()
                    .scaledToFit()
                    .containerRelativeFrame([.horizontal, .vertical])
            }
            .background(Color.groupedBackground)
            .accessibilityLabel(Text(verbatim: file.name))
        } else {
            ContentUnavailableView {
                Label {
                    Text(verbatim: file.name)
                } icon: {
                    Image(systemName: file.systemImage)
                }
            } description: {
                if let size = file.size {
                    Text(verbatim: "\(file.mimeType) · \(Format.bytes(Double(size)))")
                }
            } actions: {
                ShareLink(item: url) {
                    Label("Share or Save…", systemImage: "square.and.arrow.up")
                }
                .buttonStyle(.borderedProminent)
            }
        }
    }

    private static func image(at url: URL) -> Image? {
        #if os(iOS)
        UIImage(contentsOfFile: url.path).map(Image.init(uiImage:))
        #else
        NSImage(contentsOf: url).map(Image.init(nsImage:))
        #endif
    }

    private func load(force: Bool) async {
        await loader.load(force: force) { [service = store.service, id = store.project.id] in
            let data = try await service.storageFileData(projectId: id, fileId: file.id)
            // A private folder per file keeps the original name for sharing.
            let folder = FileManager.default.temporaryDirectory
                .appendingPathComponent("d1v-storage", isDirectory: true)
                .appendingPathComponent(UUID().uuidString, isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let safeName = file.name.replacingOccurrences(of: "/", with: "_")
            let url = folder.appendingPathComponent(safeName.isEmpty ? file.id : safeName)
            try data.write(to: url, options: .atomic)
            return url
        }
    }
}

// MARK: - Payments

/// Read-only view of Project Pay: key figures, products and recent transactions.
struct PaymentsView: View {
    let store: ProjectDetailStore

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var overview = Loader<PayOverview>()
    @State private var isActivating = false

    var body: some View {
        if store.project.hasPayments {
            LoadStateView(state: overview.state, retry: { Task { await load(force: true) } }) { data in
                content(data)
            }
            .task { await load(force: false) }
        } else {
            ActivationView(
                title: "Payments Are Off",
                systemImage: "creditcard",
                message: "Sell products and subscriptions from your project. D1V sets up checkout for you.",
                actionTitle: "Set Up Payments",
                isWorking: isActivating,
                action: activate
            )
        }
    }

    private func content(_ data: PayOverview) -> some View {
        List {
            if let metrics = data.metrics {
                Section {
                    MetricGrid {
                        MetricTile(title: "Revenue (30 Days)", value: Format.money(metrics.totalRevenue, currency: currency(data)), systemImage: "banknote", tone: .success)
                        MetricTile(title: "Customers", value: Format.count(metrics.activeUsers), systemImage: "person.2")
                        MetricTile(title: "Products", value: Format.count(metrics.totalProducts), systemImage: "tag")
                        MetricTile(title: "Pending Payouts", value: Format.money(metrics.pendingWithdrawals, currency: currency(data)), systemImage: "clock")
                    }
                }
            }

            let revenue = data.revenue.compactMap { point in point.day.map { (day: $0, amount: point.revenue) } }
            if revenue.contains(where: { $0.amount > 0 }) {
                Section("Revenue") {
                    Chart(revenue, id: \.day) { point in
                        BarMark(x: .value("Day", point.day, unit: .day), y: .value("Revenue", point.amount))
                            .foregroundStyle(Color.accentColor.opacity(0.7))
                            .cornerRadius(2)
                    }
                    // Labels aligned inside the plot: the default marks let the last date run off
                    // the trailing edge and truncate ("12月…" in Chinese).
                    .chartXAxis {
                        AxisMarks(preset: .aligned, values: .automatic(desiredCount: dynamicTypeSize.isAccessibilitySize ? 2 : 4))
                    }
                    .frame(height: 160)
                    .padding(.vertical, DS.Spacing.s)
                    .accessibilityLabel(Text("Revenue per day"))
                }
            }

            Section("Products") {
                if data.products.isEmpty {
                    Label("No products yet. Ask D1V in chat to add one.", systemImage: "tag")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(data.products) { product in
                        HStack(alignment: .firstTextBaseline) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(verbatim: product.name)
                                if let summary = product.summary, !summary.isEmpty {
                                    Text(verbatim: summary)
                                        .font(.footnote)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(2)
                                }
                            }
                            Spacer(minLength: DS.Spacing.s)
                            VStack(alignment: .trailing, spacing: 2) {
                                if let price = product.primaryPrice {
                                    Text(verbatim: PaymentsView.priceText(price)).monospacedDigit()
                                }
                                if !product.active {
                                    StatusPill("Inactive", tone: .neutral)
                                }
                            }
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
            }

            Section("Recent Transactions") {
                if data.transactions.isEmpty {
                    Label("No transactions yet", systemImage: "list.bullet.rectangle")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(data.transactions.prefix(30)) { transaction in
                        HStack(alignment: .firstTextBaseline) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(verbatim: transaction.productName ?? transaction.customerEmail ?? transaction.id)
                                    .lineLimit(1)
                                HStack(spacing: DS.Spacing.s) {
                                    if transaction.productName != nil, let email = transaction.customerEmail {
                                        Text(verbatim: email).lineLimit(1).truncationMode(.middle)
                                    }
                                    if let when = Format.relative(transaction.date) {
                                        Text(verbatim: when)
                                    }
                                }
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            }
                            Spacer(minLength: DS.Spacing.s)
                            VStack(alignment: .trailing, spacing: 2) {
                                Text(verbatim: Format.money(transaction.amount, currency: transaction.currency))
                                    .monospacedDigit()
                                transactionStatus(transaction)
                            }
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
            }

            Section {
                WebOnlyRow(
                    title: "Payouts & Bank Accounts",
                    message: "Withdrawals, bank accounts and webhooks are managed on the website.",
                    url: WebLink.projectPage(id: store.project.id, section: ProjectSection.payments.webPath)
                )
            }
        }
        .platformGroupedListStyle()
        .refreshableOnCommand { await load(force: true) }
    }

    @ViewBuilder
    private func transactionStatus(_ transaction: PayTransaction) -> some View {
        switch transaction.status.lowercased() {
        case "succeeded", "success", "paid": StatusPill("Paid", tone: .success)
        case "pending": StatusPill("Pending", tone: .warning)
        case "failed": StatusPill("Failed", tone: .danger)
        case "canceled", "cancelled": StatusPill("Cancelled", tone: .neutral)
        default: StatusPill(verbatim: transaction.status.capitalized)
        }
    }

    private func currency(_ data: PayOverview) -> String {
        data.transactions.first?.currency ?? data.products.first?.primaryPrice?.currency ?? "USD"
    }

    static func priceText(_ price: PayPrice) -> String {
        let amount = Format.money(price.amount, currency: price.currency)
        switch price.interval?.lowercased() {
        case "month": return String(localized: "\(amount) / month")
        case "year": return String(localized: "\(amount) / year")
        case "week": return String(localized: "\(amount) / week")
        default: return amount
        }
    }

    private func load(force: Bool) async {
        await overview.load(force: force) { [service = store.service, id = store.project.id] in
            try await service.payOverview(projectId: id)
        }
    }

    private func activate() {
        isActivating = true
        Task {
            defer { isActivating = false }
            do {
                if let project = try await store.service.activatePayments(projectId: store.project.id) {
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
