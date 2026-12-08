#if os(macOS)
import SwiftUI
import UniformTypeIdentifiers

/// File > Open Folder…: shows which D1V project a local folder is linked to, or imports it as a new one.
struct OpenFolderView: View {
    @Environment(AppEnvironment.self) private var environment
    @Environment(\.dismiss) private var dismiss

    private enum Phase: Equatable {
        case idle, packing, uploading
    }

    @State private var folder: URL?
    @State private var accessing = false
    @State private var binding: D1VProjectFile?
    @State private var recents: [RecentFolders.Item] = []
    @State private var showPicker = false
    @State private var isDropTarget = false

    @State private var name = ""
    @State private var summary = ""
    @State private var isPrivate = true
    @State private var phase: Phase = .idle
    @State private var preview: (files: Int, skipped: [String])?
    @State private var errorMessage: String?
    @State private var limitError: APIError?
    @State private var importTask: Task<Void, Never>?

    @State private var cliPath: URL?
    @State private var cliVersion: String?
    @State private var cliStatus: D1VCLI.WorkspaceStatus?
    @State private var cliLoading = false

    private let recentStore = RecentFolders()

    var body: some View {
        NavigationStack {
            Form {
                folderSection
                if let folder {
                    if let binding {
                        linkedSection(binding)
                    } else {
                        importSection(folder)
                    }
                    if AppDistribution.isDirect {
                        cliSection(folder)
                    }
                } else if !recents.isEmpty {
                    recentSection
                }
            }
            .formStyle(.grouped)
            .navigationTitle("Open Folder")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(phase == .idle ? "Close" : "Cancel") {
                        importTask?.cancel()
                        dismiss()
                    }
                }
                if folder != nil, binding == nil {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Import", action: startImport)
                            .disabled(!canImport)
                    }
                }
            }
        }
        .frame(minWidth: 560, idealWidth: 600, minHeight: 480, idealHeight: 560)
        .fileImporter(isPresented: $showPicker, allowedContentTypes: [.folder]) { result in
            if case .success(let url) = result { select(url) }
        }
        .planLimitAlert(error: $limitError) { dismiss() }
        .interactiveDismissDisabled(phase != .idle)
        .onAppear {
            recents = recentStore.load()
            #if DEBUG
            if folder == nil, let demo = OpenFolderView.demoFolder() { select(demo) }
            #endif
        }
        .onDisappear(perform: releaseAccess)
    }

    // MARK: - Sections

    @ViewBuilder
    private var folderSection: some View {
        Section {
            if let folder {
                HStack(spacing: DS.Spacing.m) {
                    Image(systemName: "folder.fill")
                        .font(.title)
                        .foregroundStyle(Color.accentColor)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: folder.lastPathComponent).font(.headline)
                        Text(verbatim: (folder.path as NSString).abbreviatingWithTildeInPath)
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    Spacer(minLength: DS.Spacing.s)
                    Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([folder]) }
                    Button("Change…") { showPicker = true }
                        .disabled(phase != .idle)
                }
                .accessibilityElement(children: .contain)
            } else {
                VStack(spacing: DS.Spacing.m) {
                    Image(systemName: "folder.badge.plus")
                        .font(.system(size: 38))
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                    Text("Choose a folder on this Mac, or drop one here.")
                        .foregroundStyle(.secondary)
                    Button("Choose Folder…") { showPicker = true }
                        .keyboardShortcut(.defaultAction)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, DS.Spacing.xl)
                .background {
                    RoundedRectangle(cornerRadius: DS.Radius.card, style: .continuous)
                        .strokeBorder(isDropTarget ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.quaternary), style: StrokeStyle(lineWidth: 1.5, dash: [6, 4]))
                }
                .dropDestination(for: URL.self) { urls, _ in
                    guard let url = urls.first(where: { $0.hasDirectoryPath }) else { return false }
                    select(url)
                    return true
                } isTargeted: { isDropTarget = $0 }
            }
        } footer: {
            if folder == nil {
                Text("A folder that the d1v CLI has linked opens its project. Any other folder can be imported as a new project.")
            }
        }
    }

    private var recentSection: some View {
        Section {
            ForEach(recents) { item in
                Button {
                    select(item.url)
                } label: {
                    HStack {
                        Label {
                            VStack(alignment: .leading, spacing: 1) {
                                Text(verbatim: item.name)
                                Text(verbatim: (item.url.deletingLastPathComponent().path as NSString).abbreviatingWithTildeInPath)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                            }
                        } icon: {
                            Image(systemName: "folder")
                        }
                        Spacer()
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        } header: {
            HStack {
                Text("Recent")
                Spacer()
                Button("Clear") {
                    recentStore.clear()
                    recents = []
                }
                .buttonStyle(.link)
                .font(.caption)
            }
        }
    }

    private func linkedSection(_ binding: D1VProjectFile) -> some View {
        let project = environment.projectList.projects.first { $0.id == binding.projectId }
        return Section {
            HStack(spacing: DS.Spacing.m) {
                EmojiAvatar(emoji: project?.emoji, size: 36)
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: project?.name ?? binding.projectName ?? binding.projectId).font(.headline)
                    Text(verbatim: binding.projectId)
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }
                Spacer(minLength: DS.Spacing.s)
                Button("Open Project") { openLinkedProject(binding, known: project) }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
            }
            if let branch = binding.defaultBranch {
                LabeledContent("Default Branch") { Text(verbatim: branch).font(.body.monospaced()) }
            }
            if let remote = binding.remoteURL {
                LabeledContent("Remote") {
                    Text(verbatim: remote).font(.callout.monospaced()).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                }
            }
            if let errorMessage {
                InlineBanner(verbatim: errorMessage)
            }
        } header: {
            Text("Linked Project")
        } footer: {
            Text("This folder is linked by .d1v/project.toml. Changes you push with the d1v CLI show up in this project.")
        }
    }

    private func importSection(_ folder: URL) -> some View {
        Section {
            TextField("Name", text: $name)
            TextField("Description", text: $summary, prompt: Text("Optional"), axis: .vertical)
                .lineLimit(2...4)
            Toggle("Private Repository", isOn: $isPrivate)

            if let preview {
                LabeledContent("Files to Upload") { Text("\(preview.files) files") }
                if !preview.skipped.isEmpty {
                    DisclosureGroup {
                        ForEach(preview.skipped.prefix(20), id: \.self) { path in
                            Text(verbatim: path).font(.caption.monospaced()).foregroundStyle(.secondary)
                        }
                    } label: {
                        Text("\(preview.skipped.count) files left out (secrets or larger than 20 MB)")
                    }
                }
            }

            switch phase {
            case .idle:
                EmptyView()
            case .packing:
                progressRow(Text("Compressing the folder…"))
            case .uploading:
                progressRow(Text("Uploading and setting up the project. This can take a few minutes…"))
            }
            if let errorMessage {
                InlineBanner(verbatim: errorMessage)
            }
        } header: {
            Text("Import as New Project")
        } footer: {
            Text("Dependency folders, build output, Git history and .env files are not uploaded.")
        }
        .disabled(phase != .idle)
    }

    private func progressRow(_ text: Text) -> some View {
        HStack(spacing: DS.Spacing.m) {
            ProgressView().controlSize(.small)
            text.foregroundStyle(.secondary)
        }
    }

    private func cliSection(_ folder: URL) -> some View {
        Section {
            if let cliPath {
                LabeledContent("Installed") {
                    Text(verbatim: cliVersion ?? (cliPath.path as NSString).abbreviatingWithTildeInPath)
                        .font(.callout.monospaced())
                }
                if cliLoading {
                    progressRow(Text("Checking workspace status…"))
                } else if let cliStatus {
                    cliStatusRows(cliStatus)
                }
                Button("Refresh Status") { Task { await loadCLI(for: folder) } }
                    .disabled(cliLoading)
            } else {
                Label("The d1v CLI isn't installed on this Mac.", systemImage: "terminal")
                    .foregroundStyle(.secondary)
                Link("Install the d1v CLI", destination: HelpLinks.docs)
            }
        } header: {
            Text(verbatim: "d1v CLI")
        }
    }

    @ViewBuilder
    private func cliStatusRows(_ status: D1VCLI.WorkspaceStatus) -> some View {
        switch status.code {
        case "workspace_cli_unsupported":
            Text("This version of the d1v CLI can't report workspace status. Run “d1v upgrade” in Terminal to update it.")
                .foregroundStyle(.secondary)
        case "workspace_cli_invalid_json":
            Text("The d1v CLI returned output the app couldn't read.")
                .foregroundStyle(.secondary)
        default:
            LabeledContent("Workspace") {
                StatusPill(verbatim: status.code.replacingOccurrences(of: "_", with: " ").capitalized, tone: status.ok ? .success : .warning)
            }
            if !status.message.isEmpty {
                Text(verbatim: status.message).font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
            }
            ForEach(status.details) { detail in
                LabeledContent {
                    Text(verbatim: detail.value).font(.callout.monospaced()).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                } label: {
                    Text(verbatim: detail.key)
                }
            }
        }
    }

    // MARK: - Actions

    private var canImport: Bool {
        phase == .idle && name.trimmingCharacters(in: .whitespaces).count >= 2 && (preview?.files ?? 1) > 0
    }

    private func select(_ url: URL) {
        releaseAccess()
        accessing = url.startAccessingSecurityScopedResource()
        folder = url
        errorMessage = nil
        preview = nil
        cliStatus = nil
        binding = D1VProjectFile.read(in: url)
        name = FolderArchiver.projectName(for: url)
        summary = ""
        recentStore.remember(url)
        recents = recentStore.load()
        if binding == nil {
            Task {
                let counted = await Task.detached(priority: .userInitiated) { try? FolderArchiver.collect(in: url) }.value
                if folder == url, let counted { preview = (counted.files.count, counted.skipped) }
            }
        }
        if AppDistribution.isDirect {
            Task { await loadCLI(for: url) }
        }
    }

    private func releaseAccess() {
        if accessing, let folder { folder.stopAccessingSecurityScopedResource() }
        accessing = false
    }

    private func loadCLI(for folder: URL) async {
        cliPath = D1VCLI.locate()
        guard let cliPath else { return }
        cliLoading = true
        defer { cliLoading = false }
        async let version = D1VCLI.version(cliPath)
        async let status = D1VCLI.workspaceStatus(cliPath, folder: folder)
        cliVersion = await version
        cliStatus = await status
    }

    private func openLinkedProject(_ binding: D1VProjectFile, known: Project?) {
        if let known {
            dismiss()
            environment.router.open(known)
            return
        }
        Task {
            do {
                let project = try await environment.projects.project(id: binding.projectId)
                environment.projectList.upsert(project)
                dismiss()
                environment.router.open(project)
            } catch {
                let apiError = error.asAPIError
                if !apiError.isCancelled {
                    errorMessage = String(localized: "This folder is linked to a project that isn't in your account (\(binding.projectId)).")
                }
            }
        }
    }

    private func startImport() {
        guard canImport, let folder else { return }
        if !environment.membership.canCreateProject {
            limitError = .projectLimitReached(message: "")
            return
        }
        errorMessage = nil
        phase = .packing
        let projectName = name
        let description = summary
        let makePrivate = isPrivate
        importTask = Task {
            defer { phase = .idle }
            do {
                let archive = try await Task.detached(priority: .userInitiated) { try FolderArchiver.archive(folder: folder) }.value
                try Task.checkCancellation()
                phase = .uploading
                let project = try await environment.localImport.importProject(archive: archive.data, name: projectName, isPrivate: makePrivate, summary: description)
                environment.projectList.upsert(project)
                await environment.membership.refresh()
                dismiss()
                environment.router.open(project)
            } catch let failure as FolderArchiver.Failure {
                errorMessage = OpenFolderView.message(for: failure)
            } catch is CancellationError {
                return
            } catch {
                let apiError = error.asAPIError
                if apiError.isPlanLimit {
                    limitError = apiError
                    await environment.membership.refresh()
                } else if !apiError.isCancelled {
                    errorMessage = apiError.userMessage
                }
            }
        }
    }

    #if DEBUG
    /// `-demoFolder linked|import` creates a sample folder inside the app's own temporary directory.
    static func demoFolder() -> URL? {
        guard DemoMode.isEnabled, let kind = UserDefaults.standard.string(forKey: "demoFolder"), !kind.isEmpty else { return nil }
        let linked = kind == "linked"
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("demo-folders/\(linked ? "bloom-florist" : "recipe-box")", isDirectory: true)
        var files = ["package.json": "{}", "src/index.ts": "export {}\n", "README.md": "# Demo\n", ".env": "SECRET=demo\n", "node_modules/pkg/index.js": "x"]
        if linked {
            files[".d1v/project.toml"] = "version = 1\nproject_id = \"demo-1\"\nworkspace_id = \"ws_demo\"\nproject_name = \"Bloom Florist\"\ndefault_branch = \"main\"\nremote_url = \"git@github.com:d1v-community/bloom-florist.git\"\n"
        }
        for (path, text) in files {
            let url = root.appendingPathComponent(path)
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? Data(text.utf8).write(to: url)
        }
        return root
    }
    #endif

    static func message(for failure: FolderArchiver.Failure) -> String {
        switch failure {
        case .unreadable: return String(localized: "The app couldn't read this folder. Choose it again to grant access.")
        case .empty: return String(localized: "This folder has no files to import.")
        case .tooManyFiles: return String(localized: "This folder has more than 10,000 files. Remove generated files and try again.")
        case .tooLarge: return String(localized: "This folder is too large to import (the limit is 200 MB compressed).")
        }
    }
}
#endif
