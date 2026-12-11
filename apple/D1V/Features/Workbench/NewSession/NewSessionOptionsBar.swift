#if os(macOS)
import AppKit
import SwiftUI

/// The options under the New Session composer, left to right: where, folder, environment,
/// worktree, model and effort, permission mode. Wraps onto two rows when the page is narrow.
struct NewSessionOptionsBar: View {
    let store: LocalAgentStore
    let draft: NewSessionModel
    @Binding var confirmingBypass: Bool
    @Binding var creatingEnvironment: Bool

    @Environment(AppEnvironment.self) private var environment
    private var center: NewSessionCenter { .shared }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 14) {
                leading
                trailing
                Spacer(minLength: 0)
            }
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 14) { leading; Spacer(minLength: 0) }
                HStack(spacing: 14) { trailing; Spacer(minLength: 0) }
            }
        }
        .font(WorkbenchTheme.Fonts.caption)
        .padding(.horizontal, 6)
        .task { await environment.projectList.load() }
    }

    @ViewBuilder
    private var leading: some View {
        placeMenu
        if case .thisMac = draft.place {
            folderMenu
            environmentMenu
        }
    }

    @ViewBuilder
    private var trailing: some View {
        if case .thisMac = draft.place {
            if center.supportsOptions != false { worktreeToggle }
            ModelEffortMenu(catalog: draft.catalog, choice: draft.choice,
                            fallbackModel: center.supportsOptions == false ? String(localized: "Default Model") : nil) { choice in
                draft.pick(choice)
            }
            PermissionModeMenu(preset: draft.preset) { preset in
                if !draft.pick(preset) { confirmingBypass = true }
            }
        }
    }

    private var projects: [Project] { environment.projectList.projects }

    // MARK: Where

    private var placeMenu: some View {
        Menu {
            Button {
                draft.place = .thisMac
            } label: {
                Label("This Mac", systemImage: isThisMac ? "checkmark" : "laptopcomputer")
            }
            Divider()
            Section("Cloud") {
                if projects.isEmpty {
                    Text(environment.projectList.state.isLoading ? "Loading projects…" : "No cloud projects")
                }
                ForEach(projects.prefix(20)) { project in
                    Button {
                        draft.place = .cloud(project)
                    } label: {
                        Label {
                            Text(verbatim: project.name)
                        } icon: {
                            Image(systemName: draft.place == .cloud(project) ? "checkmark" : "cloud")
                        }
                    }
                }
            }
        } label: {
            switch draft.place {
            case .thisMac:
                Label("This Mac", systemImage: "laptopcomputer")
            case .cloud(let project):
                Label {
                    Text(verbatim: project.name)
                } icon: {
                    Image(systemName: "cloud")
                }
            }
        }
        .sessionOptionMenuStyle()
        .help(Text("Where the session runs"))
        .accessibilityLabel(Text("Where"))
    }

    private var isThisMac: Bool {
        if case .thisMac = draft.place { return true }
        return false
    }

    // MARK: Folder

    private var folderMenu: some View {
        Menu {
            Section("Recent Folders") {
                if draft.recents.isEmpty { Text("No recent folders") }
                ForEach(draft.recents, id: \.self) { path in
                    Button {
                        Task { await draft.select(folder: path, store: store) }
                    } label: {
                        Label {
                            Text(verbatim: (path as NSString).lastPathComponent)
                            Text(verbatim: (path as NSString).abbreviatingWithTildeInPath)
                        } icon: {
                            Image(systemName: path == draft.folder ? "checkmark" : "folder")
                        }
                    }
                }
            }
            Divider()
            Button("Choose Folder…", action: chooseFolder)
        } label: {
            Label {
                Text(verbatim: draft.folder.map { ($0 as NSString).lastPathComponent } ?? String(localized: "Choose Folder"))
            } icon: {
                Image(systemName: "folder")
            }
        }
        .sessionOptionMenuStyle()
        .help(Text(verbatim: draft.folder.map { ($0 as NSString).abbreviatingWithTildeInPath } ?? String(localized: "Choose the folder the agent works in")))
        .accessibilityLabel(Text("Folder"))
        .accessibilityValue(Text(verbatim: draft.folder ?? ""))
        .onAppear { draft.refreshRecents(store: store, isDemo: environment.isDemo) }
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = true
        panel.prompt = String(localized: "Choose")
        panel.message = String(localized: "Choose the folder the agent works in.")
        if let folder = draft.folder { panel.directoryURL = URL(fileURLWithPath: folder, isDirectory: true) }
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            Task { @MainActor in await draft.select(folder: url.path, store: store) }
        }
    }

    // MARK: Environment

    private var environmentMenu: some View {
        Menu {
            if center.supportsEnv == false {
                Text("This version of the local agent cannot read environments.")
            } else {
                Menu("Choose Environment") {
                    if projects.isEmpty {
                        Text(environment.projectList.state.isLoading ? "Loading projects…" : "No projects yet")
                    }
                    ForEach(projects) { project in
                        Button {
                            Task { await draft.bind(project, store: store, api: environment.api) }
                        } label: {
                            Label {
                                Text(verbatim: project.name)
                            } icon: {
                                Image(systemName: draft.env?.projectId == project.id ? "checkmark" : "shippingbox")
                            }
                        }
                    }
                }
                Button("Create New Environment…") { creatingEnvironment = true }
            }
            if draft.env?.envFile == true {
                Divider()
                Button("Show .env in Finder") {
                    if let folder = draft.folder {
                        LocalSessionActions.revealInFinder((folder as NSString).appendingPathComponent(".env"))
                    }
                }
            }
        } label: {
            Label {
                Text(verbatim: environmentTitle)
            } icon: {
                if draft.envProgress != nil {
                    ProgressView().controlSize(.mini)
                } else {
                    Image(systemName: draft.env?.isBound == true ? "shippingbox.fill" : "shippingbox")
                }
            }
        }
        .sessionOptionMenuStyle()
        .disabled(draft.folder == nil || draft.envProgress != nil)
        .help(Text("The D1V project environment this folder's .env is bound to"))
        .accessibilityLabel(Text("Environment"))
        .accessibilityValue(Text(verbatim: environmentTitle))
    }

    private var environmentTitle: String {
        if let progress = draft.envProgress { return progress }
        if center.supportsEnv == false { return String(localized: "Environment Unknown") }
        guard let env = draft.env else { return String(localized: "Environment…") }
        if let projectId = env.projectId, !projectId.isEmpty {
            return projects.first { $0.id == projectId }?.name ?? String(localized: "Project \(String(projectId.prefix(8)))")
        }
        return String(localized: "No Environment")
    }

    // MARK: Worktree

    private var worktreeToggle: some View {
        @Bindable var draft = draft
        return Toggle(isOn: $draft.worktree) {
            Label("Worktree", systemImage: "arrow.triangle.branch")
        }
        .toggleStyle(.checkbox)
        .disabled(!draft.isGitRepository)
        .fixedSize()
        .help(draft.isGitRepository
              ? Text("Gives the session its own branch and working copy, so it does not touch your checkout.")
              : Text("Only available when the folder is a git repository."))
        .accessibilityHint(draft.isGitRepository
                           ? Text("Gives the session its own branch and working copy, so it does not touch your checkout.")
                           : Text("Only available when the folder is a git repository."))
    }
}
#endif
