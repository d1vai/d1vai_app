import SwiftUI

/// Deployment history, with preview deploys and production releases started from the toolbar.
struct DeploymentsView: View {
    let store: ProjectDetailStore

    enum Filter: String, CaseIterable, Identifiable {
        case all, preview, production
        var id: String { rawValue }

        var title: LocalizedStringKey {
            switch self {
            case .all: return "All Environments"
            case .preview: return "Preview"
            case .production: return "Production"
            }
        }
    }

    @Environment(AppRouter.self) private var router
    @Environment(\.openURL) private var openURL
    @State private var width: CGFloat = 0
    @State private var filter: Filter = .all
    @State private var selection: ProjectDeployment.ID?
    @State private var showRelease = false

    /// The five columns open at their ideal widths (about 700 points with padding); anything
    /// narrower would cut off the last column, so it gets the list instead.
    private var usesTable: Bool { width >= 700 }

    var body: some View {
        LoadStateView(state: store.deployments.state, retry: { Task { await store.loadDeployments(force: true) } }) { all in
            let visible = filtered(all)
            Group {
                if all.isEmpty {
                    ContentUnavailableView {
                        Label("No Deployments Yet", systemImage: "paperplane")
                    } description: {
                        Text("Deploy a preview to see your project live, then release it to production.")
                    } actions: {
                        Button("Deploy Preview") { store.deployPreview() }
                            .buttonStyle(.borderedProminent)
                            .disabled(store.previewDeploy.isRunning)
                    }
                } else if visible.isEmpty {
                    ContentUnavailableView("No Matching Deployments", systemImage: "line.3.horizontal.decrease.circle")
                } else if usesTable {
                    table(visible)
                } else {
                    list(visible)
                }
            }
            .refreshableOnCommand { await store.loadDeployments(force: true) }
        }
        .safeAreaInset(edge: .top, spacing: 0) { banners }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .toolbar { toolbar }
        .task {
            await store.loadDeployments()
            #if DEBUG
            if DemoLaunch.take("release") { showRelease = true }
            if DemoLaunch.take("log"), let first = store.deployments.value?.first(where: \.hasLogs) { open(first) }
            if DemoLaunch.take("preview") { store.deployPreview() }
            #endif
        }
        .sheet(isPresented: $showRelease) {
            ReleaseSheet(store: store)
        }
    }

    private func filtered(_ all: [ProjectDeployment]) -> [ProjectDeployment] {
        switch filter {
        case .all: return all
        case .preview: return all.filter { !$0.isProduction }
        case .production: return all.filter(\.isProduction)
        }
    }

    private func open(_ deployment: ProjectDeployment) {
        router.projectsPath.append(ProjectDetailRoute.deploymentLog(deployment))
    }

    // MARK: - Layouts

    private func list(_ deployments: [ProjectDeployment]) -> some View {
        List(deployments) { deployment in
            Group {
                if deployment.hasLogs {
                    NavigationLink(value: ProjectDetailRoute.deploymentLog(deployment)) {
                        DeploymentRow(deployment: deployment)
                    }
                } else {
                    DeploymentRow(deployment: deployment)
                }
            }
            .contextMenu { menu(for: deployment) }
            .swipeActions(edge: .trailing) {
                if let url = deployment.primaryURL {
                    Button {
                        openURL(url)
                    } label: {
                        Label("Open", systemImage: "safari")
                    }
                    .tint(.accentColor)
                }
            }
        }
        .platformGroupedListStyle()
    }

    private func table(_ deployments: [ProjectDeployment]) -> some View {
        Table(deployments, selection: $selection) {
            TableColumn("Commit") { deployment in
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: deployment.commitTitle ?? deployment.id)
                        .lineLimit(1)
                    if let sha = deployment.shortSha {
                        Text(verbatim: sha)
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .width(min: 180, ideal: 220)
            TableColumn("Status") { deployment in
                DeploymentStatusPill(status: deployment.status)
            }
            .width(min: 84, ideal: 96, max: 140)
            TableColumn("Environment") { deployment in
                EnvironmentPill(isProduction: deployment.isProduction)
            }
            .width(min: 96, ideal: 108, max: 140)
            TableColumn("Branch") { deployment in
                Text(verbatim: deployment.gitBranch ?? "—")
                    .lineLimit(1)
                    .foregroundStyle(.secondary)
            }
            .width(min: 64, ideal: 84, max: 180)
            TableColumn("Deployed") { deployment in
                Text(verbatim: Format.relative(deployment.date) ?? "—")
                    .lineLimit(1)
                    .foregroundStyle(.secondary)
            }
            .width(min: 90, ideal: 100, max: 160)
        }
        .contextMenu(forSelectionType: ProjectDeployment.ID.self) { ids in
            if let deployment = deployments.first(where: { ids.contains($0.id) }) {
                menu(for: deployment)
            }
        } primaryAction: { ids in
            if let deployment = deployments.first(where: { ids.contains($0.id) }), deployment.hasLogs {
                open(deployment)
            }
        }
    }

    @ViewBuilder
    private func menu(for deployment: ProjectDeployment) -> some View {
        if deployment.hasLogs {
            Button {
                open(deployment)
            } label: {
                Label("View Build Log", systemImage: "text.alignleft")
            }
        }
        if let url = deployment.primaryURL {
            Button {
                openURL(url)
            } label: {
                Label("Open in Browser", systemImage: "safari")
            }
            Button {
                store.copy(url.absoluteString)
            } label: {
                Label("Copy Link", systemImage: "doc.on.doc")
            }
        }
        if let sha = deployment.commitSha {
            Button {
                store.copy(sha)
            } label: {
                Label("Copy Commit Hash", systemImage: "number")
            }
        }
    }

    // MARK: - Banners and toolbar

    @ViewBuilder
    private var banners: some View {
        let showsPreview = store.previewDeploy != .idle
        let showsRelease = store.release != nil
        if showsPreview || showsRelease {
            VStack(spacing: 0) {
                if showsPreview { previewBanner }
                if showsPreview, showsRelease { Divider() }
                if let release = store.release { releaseBanner(release) }
                Divider()
            }
            .background(.bar)
        }
    }

    @ViewBuilder
    private var previewBanner: some View {
        HStack(spacing: DS.Spacing.m) {
            switch store.previewDeploy {
            case .idle:
                EmptyView()
            case .running(let stage):
                ProgressView().controlSize(.small)
                Text("Deploying preview…")
                if let stage {
                    PreviewStage.text(stage).foregroundStyle(.secondary)
                }
                Spacer()
            case .ready(let url):
                Label("Preview is ready", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                Spacer()
                if let url {
                    Button("Open") { openURL(url) }
                }
                dismissButton { store.dismissPreviewResult() }
            case .failed(let message):
                Label {
                    Text("Preview deployment failed") + Text(verbatim: " — \(message)").foregroundStyle(.secondary)
                } icon: {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.red)
                }
                .lineLimit(2)
                Spacer()
                dismissButton { store.dismissPreviewResult() }
            }
        }
        .font(.subheadline)
        .padding(.horizontal, DS.Spacing.l)
        .padding(.vertical, DS.Spacing.s)
    }

    private func releaseBanner(_ release: ProductionRelease) -> some View {
        HStack(spacing: DS.Spacing.m) {
            if release.isActive {
                ProgressView().controlSize(.small)
                Text("Releasing to production…")
            } else if release.isSucceeded {
                Label("Production release finished", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
            } else {
                Label("Production release failed", systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red)
            }
            Spacer()
            Button("Details") { showRelease = true }
            if !release.isActive {
                dismissButton { store.clearRelease() }
            }
        }
        .font(.subheadline)
        .padding(.horizontal, DS.Spacing.l)
        .padding(.vertical, DS.Spacing.s)
    }

    private func dismissButton(_ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: "xmark.circle.fill").foregroundStyle(.tertiary)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text("Dismiss"))
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItemGroup(placement: .primaryAction) {
            Menu {
                Picker("Filter", selection: $filter) {
                    ForEach(Filter.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.inline)
            } label: {
                Label("Filter", systemImage: filter == .all ? "line.3.horizontal.decrease.circle" : "line.3.horizontal.decrease.circle.fill")
            }
            Menu {
                Button {
                    store.deployPreview()
                } label: {
                    Label("Deploy Preview", systemImage: "paperplane")
                }
                .disabled(store.previewDeploy.isRunning)
                .keyboardShortcut("d", modifiers: .command)
                Button {
                    showRelease = true
                } label: {
                    Label("Release to Production…", systemImage: "shippingbox.and.arrow.backward")
                }
                .keyboardShortcut("d", modifiers: [.command, .shift])
            } label: {
                Label("Deploy", systemImage: "paperplane")
            }
        }
        #if os(macOS)
        ToolbarItem {
            Button {
                Task { await store.loadDeployments(force: true) }
            } label: {
                Label("Refresh", systemImage: "arrow.clockwise")
            }
            .keyboardShortcut("r", modifiers: .command)
        }
        #endif
    }
}

// MARK: - Build log

/// Build output of one deployment: monospaced, searchable, copyable, and following new output
/// while the deployment is still running.
struct DeploymentLogView: View {
    let store: ProjectDetailStore
    let deployment: ProjectDeployment

    private struct Line: Identifiable {
        let id: Int
        let text: String

        var tone: Tone? {
            let lowered = text.lowercased()
            if lowered.contains("error") || lowered.contains("failed") { return .danger }
            if lowered.contains("warn") { return .warning }
            return nil
        }
    }

    @State private var loader = Loader<DeploymentLog>()
    @State private var lines: [Line] = []
    @State private var query = ""
    @State private var follows = true

    /// The deployment as the list currently knows it, so a finished build stops the polling.
    private var current: ProjectDeployment {
        store.deployments.value?.first { $0.id == deployment.id } ?? deployment
    }

    private var visibleLines: [Line] {
        let needle = query.trimmingCharacters(in: .whitespaces)
        return needle.isEmpty ? lines : lines.filter { $0.text.localizedCaseInsensitiveContains(needle) }
    }

    var body: some View {
        LoadStateView(state: loader.state, retry: { Task { await load(force: true) } }) { log in
            if lines.isEmpty {
                ContentUnavailableView {
                    Label("No Log Output Yet", systemImage: "text.alignleft")
                } description: {
                    Text(current.status.isInProgress
                         ? "The build is starting. Output appears here as it arrives."
                         : "This deployment didn't produce any build output.")
                }
            } else {
                logBody(log)
            }
        }
        .navigationTitle("Build Log")
        .inlineNavigationTitle()
        .searchable(text: $query, prompt: Text("Search log"))
        .toolbar { toolbar }
        .task {
            await load()
            // Follow a running build.
            while !Task.isCancelled, current.status.isInProgress {
                try? await Task.sleep(for: store.pollInterval * 2)
                if Task.isCancelled { break }
                await load(force: true)
                await store.loadDeployments(force: true)
            }
        }
    }

    private func logBody(_ log: DeploymentLog) -> some View {
        let visible = visibleLines
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0, pinnedViews: [.sectionHeaders]) {
                    Section {
                        ForEach(visible) { line in
                            Text(verbatim: line.text.isEmpty ? " " : line.text)
                                .font(.caption.monospaced())
                                .foregroundStyle(line.tone?.color ?? Color.primary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, DS.Spacing.l)
                                .padding(.vertical, 1)
                                .id(line.id)
                        }
                    } header: {
                        summary(log, matches: query.isEmpty ? nil : visible.count)
                    }
                }
                .padding(.bottom, DS.Spacing.l)
                .textSelection(.enabled)
            }
            .onChange(of: lines.count) {
                if follows, query.isEmpty, let last = lines.last {
                    withAnimation { proxy.scrollTo(last.id, anchor: .bottom) }
                }
            }
            .onAppear {
                if follows, current.status.isInProgress, let last = lines.last {
                    proxy.scrollTo(last.id, anchor: .bottom)
                }
            }
        }
        .background(Color.groupedBackground)
    }

    private func summary(_ log: DeploymentLog, matches: Int?) -> some View {
        HStack(spacing: DS.Spacing.s) {
            DeploymentStatusPill(status: current.status)
            EnvironmentPill(isProduction: current.isProduction)
            if let seconds = log.durationSeconds ?? current.durationSeconds, seconds > 0 {
                IconText(verbatim: Format.duration(seconds: seconds), systemImage: "timer")
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            if let matches {
                Text("\(matches) matching lines")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                Text("\(lines.count) lines")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, DS.Spacing.l)
        .padding(.vertical, DS.Spacing.s)
        .background(.bar)
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItemGroup(placement: .primaryAction) {
            Toggle(isOn: $follows) {
                Label("Follow Output", systemImage: "arrow.down.to.line")
            }
            .help(Text("Scroll to new output as it arrives"))
            Menu {
                Button {
                    store.copy(loader.value?.buildLog ?? "")
                } label: {
                    Label("Copy Log", systemImage: "doc.on.doc")
                }
                .keyboardShortcut("c", modifiers: [.command, .shift])
                ShareLink(item: loader.value?.buildLog ?? "") {
                    Label("Share Log…", systemImage: "square.and.arrow.up")
                }
                Button {
                    Task { await load(force: true) }
                } label: {
                    Label("Refresh", systemImage: "arrow.clockwise")
                }
                .keyboardShortcut("r", modifiers: .command)
            } label: {
                Label("Log Actions", systemImage: "ellipsis.circle")
            }
            .disabled(lines.isEmpty)
        }
    }

    private func load(force: Bool = false) async {
        guard let id = deployment.vercelDeploymentId else { return }
        await loader.load(force: force) { [service = store.service] in
            try await service.deploymentLog(vercelDeploymentId: id)
        }
        if let text = loader.value?.buildLog {
            let split = text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
            if split.count != lines.count || text.isEmpty {
                lines = text.isEmpty ? [] : split.enumerated().map { Line(id: $0.offset, text: String($0.element)) }
            }
        }
    }
}

// MARK: - Production release

/// Runs a production release: the checks, the choices for data and environment variables,
/// then live progress with retry on failure.
struct ReleaseSheet: View {
    let store: ProjectDetailStore
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL

    @State private var preflight = Loader<ReleasePreflight>()
    @State private var draft = ReleaseDraft()
    @State private var confirm = false
    @State private var isSubmitting = false

    var body: some View {
        NavigationStack {
            Group {
                if let release = store.release {
                    progress(release)
                } else {
                    LoadStateView(state: preflight.state, retry: { Task { await loadPreflight(force: true) } }) { checks in
                        form(checks)
                    }
                }
            }
            .navigationTitle("Release to Production")
            .inlineNavigationTitle()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(store.release == nil ? "Cancel" : "Close") { dismiss() }
                }
                if store.release == nil {
                    ToolbarItem(placement: .confirmationAction) {
                        if isSubmitting {
                            ProgressView()
                        } else {
                            Button("Release") { confirm = true }
                                .disabled(preflight.value == nil || !draft.canSubmit)
                        }
                    }
                }
            }
            .confirmationDialog(Text("Release “\(store.project.name)” to production?"), isPresented: $confirm, titleVisibility: .visible) {
                Button("Release to Production", action: submit)
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Your live site is updated with the current code. Visitors see the new version as soon as it finishes.")
            }
            .task { await loadPreflight() }
        }
        #if os(macOS)
        .frame(minWidth: 520, idealWidth: 580, minHeight: 520, idealHeight: 620)
        #endif
    }

    private func loadPreflight(force: Bool = false) async {
        guard store.release == nil else { return }
        await preflight.load(force: force) { [service = store.service, id = store.project.id] in
            try await service.releasePreflight(projectId: id)
        }
        if let checks = preflight.value, draft.keys.isEmpty {
            draft = ReleaseDraft(preflight: checks)
        }
    }

    private func submit() {
        isSubmitting = true
        Task {
            await store.startRelease(draft)
            isSubmitting = false
        }
    }

    // MARK: Checks and choices

    private func form(_ checks: ReleasePreflight) -> some View {
        Form {
            Section {
                Label {
                    Text(checks.firstRelease
                         ? "This is the first release. D1V creates a separate production database for it."
                         : "This release updates your live site and keeps using its production database.")
                } icon: {
                    Image(systemName: checks.firstRelease ? "sparkles" : "arrow.triangle.2.circlepath")
                }
                LabeledContent("Development database") { databaseStatus(checks.database.devStatus) }
                LabeledContent("Production database") { databaseStatus(checks.database.prodStatus) }
                if checks.mode == "legacy_shared" {
                    Label("Preview and production share one database in this project.", systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.orange)
                }
            } header: {
                Text("Checks")
            }

            Section {
                Toggle("Copy development data", isOn: $draft.copyDevelopmentData)
                    .disabled(!(checks.firstRelease && checks.database.canCopyDevelopmentData))
            } footer: {
                Text("Only available on the first release, for demos or initial setup. It can't merge into an existing production database.")
            }

            if !checks.variables.isEmpty {
                Section {
                    ForEach(checks.variables) { variable in
                        variableRow(variable)
                    }
                } header: {
                    Text("Production variables")
                } footer: {
                    Text("Choose what each variable is in production. Values you enter here are stored for production only.")
                }
            }

            if draft.requiresReuseConfirmation {
                Section {
                    Toggle("I understand the selected development values will be used in production.", isOn: $draft.confirmedReuse)
                }
            }

            if let message = store.releaseError {
                Section {
                    InlineBanner(verbatim: message)
                        .listRowInsets(EdgeInsets())
                        .listRowBackground(Color.clear)
                }
            }
        }
        .formStyle(.grouped)
        .disabled(isSubmitting)
    }

    @ViewBuilder
    private func databaseStatus(_ raw: String) -> some View {
        switch raw {
        case "ready": StatusPill("Ready", systemImage: "checkmark.circle", tone: .success)
        case "provisioning": StatusPill("Setting Up", systemImage: "hourglass", tone: .warning)
        case "failed": StatusPill("Failed", systemImage: "exclamationmark.triangle", tone: .danger)
        case "not_created": StatusPill("Created on Release", systemImage: "plus.circle", tone: .info)
        case "not_configured": StatusPill("Not Set Up", tone: .neutral)
        case "legacy_shared": StatusPill("Shared", systemImage: "link", tone: .warning)
        default: StatusPill(verbatim: raw.replacingOccurrences(of: "_", with: " ").capitalized)
        }
    }

    private func variableRow(_ variable: ReleaseVariable) -> some View {
        let action = Binding(
            get: { draft.actions[variable.key] ?? .omit },
            set: { draft.actions[variable.key] = $0 }
        )
        let value = Binding(
            get: { draft.values[variable.key] ?? "" },
            set: { draft.values[variable.key] = $0 }
        )
        return VStack(alignment: .leading, spacing: DS.Spacing.s) {
            HStack(spacing: DS.Spacing.s) {
                Text(verbatim: variable.key)
                    .font(.callout.monospaced().weight(.medium))
                    .lineLimit(1)
                    .truncationMode(.middle)
                if variable.isPlatformManaged {
                    StatusPill("Managed", systemImage: "lock", tone: .info)
                }
                Spacer(minLength: 0)
            }
            if let summary = variable.summary, !summary.isEmpty {
                Text(verbatim: summary)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            Picker(selection: action) {
                ForEach(draft.availableActions(for: variable.key)) { option in
                    Text(ReleaseSheet.title(for: option)).tag(option)
                }
            } label: {
                if let preview = variable.valuePreview, !preview.isEmpty {
                    Text(verbatim: preview)
                        .font(.footnote.monospaced())
                        .foregroundStyle(.secondary)
                } else {
                    Text("In production")
                }
            }
            if action.wrappedValue == .setProd {
                Group {
                    if variable.isSensitive {
                        SecureField("Production value", text: value)
                    } else {
                        TextField("Production value", text: value)
                    }
                }
                .font(.callout.monospaced())
                .autocorrectionDisabled()
                #if os(iOS)
                .textInputAutocapitalization(.never)
                #endif
                .textFieldStyle(.roundedBorder)
                .accessibilityLabel(Text("Production value for \(variable.key)"))
            }
        }
        .padding(.vertical, 2)
    }

    static func title(for action: ReleaseEnvAction) -> LocalizedStringKey {
        switch action {
        case .reuseDev: return "Use development value"
        case .useProdExisting: return "Keep production value"
        case .setProd: return "Enter a production value"
        case .omit: return "Leave out"
        }
    }

    // MARK: Progress

    private func progress(_ release: ProductionRelease) -> some View {
        Form {
            Section {
                HStack(spacing: DS.Spacing.m) {
                    if release.isActive {
                        ProgressView()
                    } else {
                        Image(systemName: release.isSucceeded ? "checkmark.circle.fill" : "xmark.octagon.fill")
                            .font(.title)
                            .foregroundStyle(release.isSucceeded ? Color.green : Color.red)
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(release.isActive ? "Releasing…" : release.isSucceeded ? "Your project is live" : "The release didn't finish")
                            .font(.headline)
                        Text(release.isActive
                             ? "You can close this window. The release keeps going."
                             : release.isSucceeded ? "The new version is serving visitors." : "Check the failed step below, then try again.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, DS.Spacing.xs)
                .accessibilityElement(children: .combine)
            }

            Section("Steps") {
                ForEach(release.steps) { step in
                    stepRow(step, state: release.state(of: step))
                }
            }

            if release.isFailed {
                Section {
                    InlineBanner(verbatim: ReleaseSheet.failureText(release))
                        .listRowInsets(EdgeInsets())
                        .listRowBackground(Color.clear)
                    if release.errorCode == "schema_migration_required" {
                        WebOnlyRow(
                            title: "Review Database Changes",
                            message: "Approve the pending schema change on the website, then try again.",
                            url: WebLink.projectPage(id: store.project.id, section: ProjectSection.database.webPath)
                        )
                    }
                    Button {
                        Task { await store.retryRelease() }
                    } label: {
                        Label("Try Again", systemImage: "arrow.clockwise")
                    }
                }
            }

            if let message = store.releaseError {
                Section {
                    InlineBanner(verbatim: message)
                        .listRowInsets(EdgeInsets())
                        .listRowBackground(Color.clear)
                }
            }

            if release.isSucceeded {
                Section {
                    if let url = release.productionURL ?? store.project.productionURL {
                        Button {
                            openURL(url)
                        } label: {
                            Label {
                                Text(verbatim: url.host() ?? url.absoluteString)
                            } icon: {
                                Image(systemName: "safari")
                            }
                        }
                    }
                    Button("Done") {
                        store.clearRelease()
                        dismiss()
                    }
                }
            }
        }
        .formStyle(.grouped)
        .sensoryFeedback(trigger: release.status) { _, new in
            new == "succeeded" ? .success : new == "failed" ? .error : nil
        }
    }

    private func stepRow(_ step: ReleasePhase, state: ReleasePhase.StepState) -> some View {
        HStack(spacing: DS.Spacing.m) {
            Group {
                switch state {
                case .done: Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                case .active: ProgressView().controlSize(.small)
                case .failed: Image(systemName: "xmark.circle.fill").foregroundStyle(.red)
                case .pending: Image(systemName: "circle").foregroundStyle(.tertiary)
                }
            }
            .frame(width: 22)
            Text(ReleaseSheet.title(for: step))
                .foregroundStyle(state == .pending ? Color.secondary : Color.primary)
        }
        .accessibilityElement(children: .combine)
        .accessibilityValue(Text(ReleaseSheet.stateLabel(state)))
    }

    static func title(for phase: ReleasePhase) -> LocalizedStringKey {
        switch phase {
        case .preflight: return "Run checks"
        case .provisioningDatabase: return "Create production database"
        case .validatingSchema: return "Check database schema"
        case .copyingDevelopmentData: return "Copy development data"
        case .mergingCode: return "Merge code"
        case .syncingEnvironment: return "Sync environment variables"
        case .deploying: return "Deploy"
        case .verifying: return "Verify the live site"
        case .completed: return "Done"
        }
    }

    static func stateLabel(_ state: ReleasePhase.StepState) -> LocalizedStringKey {
        switch state {
        case .pending: return "Waiting"
        case .active: return "In progress"
        case .done: return "Done"
        case .failed: return "Failed"
        }
    }

    /// The server's messages are English only, so known failures get the app's own wording.
    static func failureText(_ release: ProductionRelease) -> String {
        switch release.errorCode {
        case "schema_migration_required":
            return String(localized: "The production database is missing a schema change this version needs.")
        case "dev_commit_changed":
            return String(localized: "The code changed while the release was running. Start the release again to include the latest changes.")
        case "vercel_deployment_timeout":
            return String(localized: "The deployment took too long to finish. Try again in a moment.")
        case "vercel_deployment_error", "vercel_deployment_canceled":
            return String(localized: "The build failed. Open the build log in Deployments to see why.")
        case "vercel_env_sync_failed":
            return String(localized: "Environment variables couldn't be synced to hosting. Try again in a moment.")
        default:
            let message = (release.errorMessage ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            return message.isEmpty ? String(localized: "Something went wrong. Please try again.") : message
        }
    }
}
