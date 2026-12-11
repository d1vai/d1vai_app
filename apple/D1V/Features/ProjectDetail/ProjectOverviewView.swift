import SwiftUI

/// Summary of a project: identity, main actions, addresses, latest deployment, repository and
/// integrations. On compact width it also lists every section.
struct ProjectOverviewView: View {
    let store: ProjectDetailStore
    /// Set when sections are switched in place; `nil` when they are pushed.
    let openSection: ((ProjectSection) -> Void)?

    @Environment(AppRouter.self) private var router
    @Environment(MembershipStore.self) private var membership
    @Environment(AppEnvironment.self) private var environment
    @Environment(\.openURL) private var openURL

    @State private var showEdit = false
    @State private var showTransfer = false
    @State private var showRelease = false
    @State private var confirmDelete = false
    @State private var isDeleting = false

    private var project: Project { store.project }

    var body: some View {
        Form {
            Section {
                header
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
            }

            Section {
                actions
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
                previewProgress
            }

            Section("Addresses") {
                if let url = project.preferredPreviewURL {
                    LinkRow(title: "Preview", systemImage: "eye", url: url, store: store)
                }
                if let url = project.productionURL {
                    LinkRow(title: "Production", systemImage: "globe", url: url, store: store)
                }
                if project.preferredPreviewURL == nil, project.productionURL == nil {
                    Label("Not deployed yet. Deploy a preview to get a link.", systemImage: "link.badge.plus")
                        .foregroundStyle(.secondary)
                }
            }

            Section("Latest Deployment") {
                sectionLink(.deployments) { latestDeployment }
            }

            Section("Repository") {
                if let repository = project.repositoryFullName, !repository.isEmpty {
                    LabeledContent("Repository") {
                        Text(verbatim: repository).textSelection(.enabled)
                    }
                }
                if let branch = store.currentBranch {
                    LabeledContent("Branch") {
                        IconText(verbatim: branch, systemImage: "arrow.triangle.branch")
                    }
                }
                sectionLink(.git) {
                    Label("Branches & Commits", systemImage: ProjectSection.git.systemImage)
                }
            }

            Section(openSection == nil ? "Manage" : "Integrations") {
                ForEach(listedSections) { section in
                    sectionLink(section) {
                        HStack {
                            Label(section.title, systemImage: section.systemImage)
                            Spacer(minLength: DS.Spacing.s)
                            status(for: section)
                        }
                    }
                }
            }

            Section("Details") {
                if let created = project.createdDate {
                    LabeledContent("Created") {
                        Text(created, format: .dateTime.year().month().day())
                    }
                }
                LabeledContent("Project ID") {
                    Text(verbatim: project.id)
                        .font(.callout.monospaced())
                        .textSelection(.enabled)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                .contextMenu {
                    Button {
                        store.copy(project.id)
                    } label: {
                        Label("Copy Project ID", systemImage: "doc.on.doc")
                    }
                }
            }

            Section {
                Button {
                    showTransfer = true
                } label: {
                    Label("Transfer Project…", systemImage: "arrow.left.arrow.right")
                }
                Button(role: .destructive) {
                    confirmDelete = true
                } label: {
                    Label("Delete Project…", systemImage: "trash")
                        .foregroundStyle(.red)
                }
                .disabled(isDeleting)
            } footer: {
                Text("Transferring sends a request the new owner has to accept. Deleting removes the project and its cloud workspace for good.")
            }
        }
        .formStyle(.grouped)
        .readableContentWidth()
        .refreshableOnCommand { await reload() }
        .toolbar { toolbar }
        .task {
            // Independent requests: start both instead of waiting for one before the other.
            async let deployments: Void = store.loadDeployments()
            async let storage: Void = store.loadStorage()
            _ = await (deployments, storage)
            #if DEBUG
            if DemoLaunch.take("edit") { showEdit = true }
            if DemoLaunch.take("transfer") { showTransfer = true }
            #endif
        }
        .sheet(isPresented: $showEdit) {
            ProjectEditSheet(store: store)
        }
        .sheet(isPresented: $showTransfer) {
            ProjectTransferSheet(store: store)
        }
        .sheet(isPresented: $showRelease) {
            ReleaseSheet(store: store)
        }
        .confirmationDialog(
            Text("Delete “\(project.name)”?"),
            isPresented: $confirmDelete,
            titleVisibility: .visible
        ) {
            Button("Delete Project", role: .destructive, action: delete)
            Button("Cancel", role: .cancel) {}
        } message: {
            ProjectDeleteMessage(project: project)
        }
    }

    // MARK: - Header and actions

    private var header: some View {
        HStack(alignment: .top, spacing: DS.Spacing.l) {
            EmojiAvatar(emoji: project.emoji, size: 64)
            VStack(alignment: .leading, spacing: DS.Spacing.xs) {
                Text(verbatim: project.name.isEmpty ? project.id : project.name)
                    .font(.title2.weight(.bold))
                    .lineLimit(2)
                if !project.summary.isEmpty {
                    Text(verbatim: project.summary)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                HStack(spacing: DS.Spacing.s) {
                    ProjectDisplayStatus(project: project).pill
                    if let updated = project.updatedDate {
                        Text("Updated \(updated, format: .relative(presentation: .named))")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                .padding(.top, 2)
            }
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private var actions: some View {
        if openSection == nil {
            #if os(macOS)
            // A narrow Mac window still gets regular push buttons when they fit; the phone-style
            // tiles are only the fallback.
            ViewThatFits(in: .horizontal) {
                buttonRow
                tileStack
            }
            #else
            tileStack
            #endif
        } else {
            buttonRow
        }
    }

    /// iPhone: one full-width primary button above three equal secondary ones.
    private var tileStack: some View {
        VStack(spacing: DS.Spacing.m) {
            // A button, not a NavigationLink: inside a form a link is drawn as a plain row.
            Button(action: openChat) {
                Label("Open Chat", systemImage: "bubble.left.and.text.bubble.right.fill")
                    .font(.headline)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, DS.Spacing.xs)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)

            HStack(spacing: DS.Spacing.m) {
                tile("Deploy Preview", systemImage: "paperplane", isBusy: store.previewDeploy.isRunning) {
                    store.deployPreview()
                }
                tile("Release", systemImage: "shippingbox.and.arrow.backward", isBusy: store.isReleasing) {
                    showRelease = true
                }
                tile("Open Preview", systemImage: "safari", isBusy: false, isDisabled: project.preferredPreviewURL == nil) {
                    if let url = project.preferredPreviewURL { openURL(url) }
                }
            }
        }
    }

    /// iPad and Mac: a row of regular buttons.
    private var buttonRow: some View {
        HStack(spacing: DS.Spacing.m) {
            Button(action: openChat) {
                Label("Open Chat", systemImage: "bubble.left.and.text.bubble.right.fill")
            }
            .buttonStyle(.borderedProminent)
            .keyboardShortcut(.return, modifiers: .command)

            Button {
                store.deployPreview()
            } label: {
                Label("Deploy Preview", systemImage: "paperplane")
            }
            .disabled(store.previewDeploy.isRunning)

            Button {
                showRelease = true
            } label: {
                Label("Release", systemImage: "shippingbox.and.arrow.backward")
            }
            .help(Text("Release to Production"))

            if let url = project.preferredPreviewURL {
                Button {
                    openURL(url)
                } label: {
                    Label("Open Preview", systemImage: "safari")
                }
            }
            Spacer(minLength: 0)
        }
        .buttonStyle(.bordered)
        .controlSize(.large)
        .lineLimit(1)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func tile(_ title: LocalizedStringKey, systemImage: String, isBusy: Bool, isDisabled: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 6) {
                ZStack {
                    Image(systemName: systemImage)
                        .font(.title3)
                        .opacity(isBusy ? 0 : 1)
                    if isBusy { ProgressView() }
                }
                .frame(height: 26)
                Text(title)
                    .font(.caption.weight(.medium))
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, DS.Spacing.m)
            .background(Color.cardBackground, in: RoundedRectangle(cornerRadius: DS.Radius.card, style: .continuous))
        }
        .buttonStyle(.plain)
        .foregroundStyle(isDisabled ? AnyShapeStyle(.tertiary) : AnyShapeStyle(Color.accentColor))
        .disabled(isBusy || isDisabled)
    }

    @ViewBuilder
    private var previewProgress: some View {
        switch store.previewDeploy {
        case .idle:
            EmptyView()
        case .running(let stage):
            HStack(spacing: DS.Spacing.m) {
                ProgressView()
                VStack(alignment: .leading, spacing: 2) {
                    Text("Deploying preview…")
                    if let stage {
                        PreviewStage.text(stage)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .accessibilityElement(children: .combine)
        case .ready(let url):
            HStack {
                Label("Preview is ready", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                Spacer()
                if let url {
                    Button("Open") { openURL(url) }
                        .buttonStyle(.bordered)
                }
                dismissPreviewButton
            }
        case .failed(let message):
            HStack(alignment: .firstTextBaseline) {
                Label {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Preview deployment failed")
                        Text(verbatim: message)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .lineLimit(4)
                    }
                } icon: {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.red)
                }
                Spacer()
                dismissPreviewButton
            }
        }
    }

    private var dismissPreviewButton: some View {
        Button {
            store.dismissPreviewResult()
        } label: {
            Image(systemName: "xmark.circle.fill")
                .foregroundStyle(.tertiary)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text("Dismiss"))
    }

    // MARK: - Rows

    @ViewBuilder
    private func sectionLink<Label: View>(_ section: ProjectSection, @ViewBuilder label: () -> Label) -> some View {
        if let openSection {
            Button {
                openSection(section)
            } label: {
                HStack {
                    label()
                    Spacer(minLength: DS.Spacing.s)
                    Image(systemName: "chevron.forward")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.tertiary)
                        .accessibilityHidden(true)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        } else {
            NavigationLink(value: ProjectDetailRoute.section(section), label: label)
        }
    }

    @ViewBuilder
    private var latestDeployment: some View {
        switch store.deployments.state {
        case .idle, .loading:
            VStack(alignment: .leading, spacing: DS.Spacing.xs) {
                Text(verbatim: "Placeholder commit message")
                Text(verbatim: "Preview · 2 hours ago").font(.footnote)
            }
            .redacted(reason: .placeholder)
        case .failed:
            Label("Couldn't load deployments", systemImage: "exclamationmark.triangle")
                .foregroundStyle(.secondary)
        case .loaded(let list):
            if let deployment = list.first {
                DeploymentRow(deployment: deployment)
            } else {
                Label("No deployments yet", systemImage: "paperplane")
                    .foregroundStyle(.secondary)
            }
        }
    }

    /// Compact width lists every section here; regular width has the section column for that.
    private var listedSections: [ProjectSection] {
        openSection == nil
            ? ProjectSection.allCases.filter { ![.overview, .git].contains($0) }
            : [.database, .payments, .analytics, .storage]
    }

    @ViewBuilder
    private func status(for section: ProjectSection) -> some View {
        switch section {
        case .database: integrationStatus(project.hasDatabase)
        case .payments: integrationStatus(project.hasPayments)
        case .analytics: integrationStatus(!(project.analyticsId ?? "").isEmpty)
        case .storage:
            if let status = store.storage.value { integrationStatus(status.isReady) }
        case .deployments:
            if let count = store.deployments.value?.count, count > 0 {
                Text(verbatim: "\(count)").foregroundStyle(.secondary).monospacedDigit()
            }
        default: EmptyView()
        }
    }

    @ViewBuilder
    private func integrationStatus(_ isOn: Bool) -> some View {
        if isOn {
            StatusPill("On", systemImage: "checkmark", tone: .success)
        } else {
            StatusPill("Not Set Up", tone: .neutral)
        }
    }

    // MARK: - Toolbar and actions

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .primaryAction) {
            Menu {
                Button {
                    showEdit = true
                } label: {
                    Label("Edit Details…", systemImage: "pencil")
                }
                .keyboardShortcut("e", modifiers: .command)
                if let url = project.productionURL ?? project.preferredPreviewURL {
                    ShareLink(item: url) {
                        Label("Share Link…", systemImage: "square.and.arrow.up")
                    }
                }
                Button {
                    openURL(WebLink.projectPage(id: project.id))
                } label: {
                    Label("Open on d1v.ai", systemImage: "safari")
                }
                Divider()
                Button {
                    Task { await reload() }
                } label: {
                    Label("Refresh", systemImage: "arrow.clockwise")
                }
                .keyboardShortcut("r", modifiers: .command)
                Divider()
                Button {
                    showTransfer = true
                } label: {
                    Label("Transfer Project…", systemImage: "arrow.left.arrow.right")
                }
                Button(role: .destructive) {
                    confirmDelete = true
                } label: {
                    Label("Delete Project…", systemImage: "trash")
                }
            } label: {
                Label("Project Actions", systemImage: "ellipsis.circle")
            }
        }
    }

    private func openChat() {
        router.projectsPath.append(ProjectDetailRoute.chat)
    }

    private func reload() async {
        async let project: Void = store.refreshProject(force: true)
        async let deployments: Void = store.loadDeployments(force: true)
        async let storage: Void = store.loadStorage(force: true)
        _ = await (project, deployments, storage)
    }

    private func delete() {
        isDeleting = true
        Task {
            defer { isDeleting = false }
            do {
                let deleted = project
                try await store.deleteProject()
                environment.projectDeleted(deleted)
                store.stop()
                await membership.refresh()
                router.projectsPath = NavigationPath()
            } catch {
                store.report(error)
            }
        }
    }
}

/// One deployment: what was deployed, where, and how it went.
struct DeploymentRow: View {
    let deployment: ProjectDeployment

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(verbatim: deployment.commitTitle ?? deployment.shortSha ?? deployment.id)
                .font(.body.weight(.medium))
                .lineLimit(2)
            HStack(spacing: DS.Spacing.s) {
                DeploymentStatusPill(status: deployment.status)
                EnvironmentPill(isProduction: deployment.isProduction)
            }
            HStack(spacing: DS.Spacing.s) {
                if let sha = deployment.shortSha {
                    // Never wrap a 7-character hash ("c71e55" / "d" at large text sizes).
                    Text(verbatim: sha).font(.caption.monospaced()).lineLimit(1).fixedSize()
                }
                if let branch = deployment.gitBranch, !branch.isEmpty {
                    IconText(verbatim: branch, systemImage: "arrow.triangle.branch")
                }
                if let when = Format.relative(deployment.date) {
                    Text(verbatim: when).lineLimit(1)
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Edit

/// Sheet for changing a project's name, description and emoji.
struct ProjectEditSheet: View {
    let store: ProjectDetailStore
    @Environment(\.dismiss) private var dismiss

    @State private var name = ""
    @State private var summary = ""
    @State private var emoji = ""
    @State private var isSaving = false
    @State private var errorMessage: String?

    private static let suggestions = ["🚀", "✨", "🛍️", "💐", "📒", "🎹", "🥾", "🥫", "🎨", "📚", "🧪", "🎮", "🏠", "🍽️", "💬", "📈", "🗺️", "🎧"]

    var body: some View {
        NavigationStack {
            Form {
                Section("Name") {
                    TextField("Project name", text: $name, prompt: Text("Project name"))
                        .titleAsPlaceholder()
                        .accessibilityLabel(Text("Project name"))
                }
                Section("Description") {
                    TextField("What this project is for", text: $summary, prompt: Text("What this project is for"), axis: .vertical)
                        .titleAsPlaceholder()
                        .lineLimit(3...8)
                        .accessibilityLabel(Text("Project description"))
                }
                Section {
                    HStack(spacing: DS.Spacing.m) {
                        EmojiAvatar(emoji: emoji, size: 44)
                        TextField("Emoji", text: $emoji)
                            .onChange(of: emoji) { _, new in
                                // One emoji: keep only the last character typed.
                                if new.count > 1, let last = new.last { emoji = String(last) }
                            }
                    }
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 40), spacing: DS.Spacing.s)], spacing: DS.Spacing.s) {
                        ForEach(ProjectEditSheet.suggestions, id: \.self) { candidate in
                            Button {
                                emoji = candidate
                            } label: {
                                Text(verbatim: candidate)
                                    .font(.title2)
                                    .frame(width: 40, height: 40)
                                    .background(
                                        emoji == candidate ? Color.accentColor.opacity(0.2) : Color.clear,
                                        in: RoundedRectangle(cornerRadius: DS.Radius.control, style: .continuous)
                                    )
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(Text(verbatim: candidate))
                            .accessibilityAddTraits(emoji == candidate ? .isSelected : [])
                        }
                    }
                } header: {
                    Text("Icon")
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
            .navigationTitle("Edit Project")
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
                            .disabled(!canSave)
                    }
                }
            }
            .interactiveDismissDisabled(isSaving)
            .onAppear {
                name = store.project.name
                summary = store.project.summary
                emoji = store.project.emoji ?? ""
            }
        }
        #if os(macOS)
        .frame(minWidth: 460, idealWidth: 500, minHeight: 460)
        #endif
    }

    private var trimmedName: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }

    private var canSave: Bool {
        !trimmedName.isEmpty
            && (trimmedName != store.project.name || summary != store.project.summary || emoji != (store.project.emoji ?? ""))
    }

    private func save() {
        isSaving = true
        errorMessage = nil
        Task {
            defer { isSaving = false }
            do {
                try await store.update(name: trimmedName, summary: summary.trimmingCharacters(in: .whitespacesAndNewlines), emoji: emoji)
                store.toast = String(localized: "Saved")
                dismiss()
            } catch {
                let apiError = error.asAPIError
                if !apiError.isCancelled { errorMessage = apiError.userMessage }
            }
        }
    }
}

// MARK: - Transfer

/// Sheet for handing a project to another account.
struct ProjectTransferSheet: View {
    let store: ProjectDetailStore
    @Environment(\.dismiss) private var dismiss

    @State private var email = ""
    @State private var isSending = false
    @State private var confirm = false
    @State private var errorMessage: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("name@example.com", text: $email, prompt: Text(verbatim: "name@example.com"))
                        .titleAsPlaceholder()
                        .textContentType(.emailAddress)
                        .autocorrectionDisabled()
                        #if os(iOS)
                        .keyboardType(.emailAddress)
                        .textInputAutocapitalization(.never)
                        #endif
                        .accessibilityLabel(Text("New owner's email"))
                } header: {
                    Text("New owner's email")
                } footer: {
                    Text("The new owner gets a request and has to accept it. Until then the project stays yours. They need a D1V account with this email.")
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
            .disabled(isSending)
            .navigationTitle("Transfer Project")
            .inlineNavigationTitle()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    if isSending {
                        ProgressView()
                    } else {
                        Button("Transfer") { confirm = true }
                            .disabled(!isValid)
                    }
                }
            }
            .interactiveDismissDisabled(isSending)
            .confirmationDialog(
                Text("Transfer “\(store.project.name)” to \(trimmedEmail)?"),
                isPresented: $confirm,
                titleVisibility: .visible
            ) {
                Button("Send Transfer Request", role: .destructive, action: send)
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Once they accept, you lose access to this project, its data and its deployments.")
            }
        }
        #if os(macOS)
        .frame(minWidth: 440, idealWidth: 480, minHeight: 260)
        #endif
    }

    private var trimmedEmail: String { email.trimmingCharacters(in: .whitespacesAndNewlines) }

    private var isValid: Bool {
        let parts = trimmedEmail.split(separator: "@")
        return parts.count == 2 && parts[1].contains(".") && !trimmedEmail.contains(" ")
    }

    private func send() {
        isSending = true
        errorMessage = nil
        Task {
            defer { isSending = false }
            do {
                try await store.service.transfer(id: store.project.id, targetEmail: trimmedEmail)
                store.toast = String(localized: "Transfer request sent")
                dismiss()
            } catch {
                let apiError = error.asAPIError
                if !apiError.isCancelled { errorMessage = apiError.userMessage }
            }
        }
    }
}
