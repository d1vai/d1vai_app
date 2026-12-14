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

    @State private var choosingProject = false

    @Environment(AppEnvironment.self) private var environment
    @Environment(\.cloudAvailability) private var cloudAvailability
    private var center: NewSessionCenter { .shared }

    /// Cloud environments and cloud places: dimmed with the reason while unavailable.
    private var cloudGate: OnlineGate { OnlineGate.make(requiresCloud: true, availability: cloudAvailability) }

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
        .task(id: cloudAvailability) {
            if cloudAvailability == .available { await environment.projectList.load() }
        }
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
                if let reason = cloudGate.messageString {
                    Label(reason, systemImage: cloudGate.systemImage ?? "wifi.slash")
                } else if projects.isEmpty {
                    Text(environment.projectList.state.isLoading ? "Loading projects…" : "No cloud projects")
                }
                ForEach(projects.prefix(20)) { project in
                    Button {
                        draft.place = .cloud(project)
                    } label: {
                        Label {
                            Text(verbatim: project.name)
                        } icon: {
                            Image(systemName: draft.place == .cloud(project) ? "checkmark" : cloudGate.menuIcon("cloud"))
                        }
                    }
                    .disabled(cloudGate.isBlocked)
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

    /// The environment option: the folder's own `.env`, a new environment (the default for a
    /// folder without one), an existing project (picked in a searchable list) or none.
    private var environmentMenu: some View {
        Menu {
            if center.supportsEnv == false {
                Text("This version of the local agent cannot read environments.")
            } else {
                if draft.hasOwnEnvironment {
                    Button {
                        draft.choose(.folder)
                    } label: {
                        Label("This Folder's .env", systemImage: draft.environmentChoice == .folder ? "checkmark" : "doc.text")
                    }
                }
                Button {
                    draft.choose(.createNew)
                    creatingEnvironment = true
                } label: {
                    Label("Create New Environment…", systemImage: draft.environmentChoice == .createNew ? "checkmark" : cloudGate.menuIcon("plus.circle"))
                }
                .disabled(cloudGate.isBlocked)
                Button {
                    choosingProject = true
                } label: {
                    Label("Choose Environment…", systemImage: isExistingChoice ? "checkmark" : cloudGate.menuIcon("shippingbox"))
                }
                .disabled(cloudGate.isBlocked)
                if let reason = cloudGate.messageString {
                    Text(verbatim: reason)
                }
                if draft.env != nil, !draft.hasOwnEnvironment {
                    Button {
                        draft.choose(.withoutEnvironment)
                    } label: {
                        Label("No Environment", systemImage: draft.environmentChoice == .withoutEnvironment ? "checkmark" : "circle.slash")
                    }
                }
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
                    Image(systemName: environmentIcon)
                }
            }
        }
        .sessionOptionMenuStyle()
        .disabled(draft.folder == nil || draft.envProgress != nil)
        .help(Text(verbatim: environmentHelp))
        .accessibilityLabel(Text("Environment"))
        .accessibilityValue(Text(verbatim: environmentTitle))
        .popover(isPresented: $choosingProject, arrowEdge: .bottom) {
            EnvironmentProjectPicker(projects: projects, isLoading: environment.projectList.state.isLoading,
                                     selectedId: selectedProjectId) { project in
                choosingProject = false
                Task { await draft.choose(project, store: store, api: environment.api) }
            }
        }
    }

    private var isExistingChoice: Bool {
        if case .existing = draft.environmentChoice { return true }
        return false
    }

    /// The project shown as chosen in the list: the one picked, else the folder's own.
    private var selectedProjectId: String? {
        if case .existing(let project) = draft.environmentChoice { return project.id }
        return draft.env?.projectId
    }

    private var environmentTitle: String {
        if let progress = draft.envProgress { return progress }
        if center.supportsEnv == false { return String(localized: "Environment Unknown") }
        guard let env = draft.env else { return String(localized: "Environment…") }
        switch draft.environmentChoice {
        case .createNew:
            return String(localized: "New Environment")
        case .existing(let project):
            return project.name
        case .withoutEnvironment:
            return String(localized: "No Environment")
        case .folder, nil:
            if let projectId = env.projectId, !projectId.isEmpty {
                return projects.first { $0.id == projectId }?.name ?? String(localized: "Project \(String(projectId.prefix(8)))")
            }
            return env.envFile ? String(localized: "This Folder's .env") : String(localized: "No Environment")
        }
    }

    private var environmentIcon: String {
        switch draft.environmentChoice {
        case .createNew: return "plus.circle.fill"
        case .existing: return "exclamationmark.triangle"
        case .withoutEnvironment: return "circle.slash"
        case .folder, nil: return draft.env?.isBound == true ? "shippingbox.fill" : "shippingbox"
        }
    }

    private var environmentHelp: String {
        switch draft.environmentChoice {
        case .createNew:
            return String(localized: "A new D1V project environment is created for this folder when the session starts.")
        case .existing(let project):
            return String(localized: "\(project.name) is bound to this folder when the session starts.")
        case .withoutEnvironment:
            return String(localized: "The session starts without a project environment of its own.")
        case .folder, nil:
            return String(localized: "The D1V project environment this folder's .env is bound to")
        }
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
