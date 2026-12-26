#if os(macOS)
import Foundation
import Observation

/// Where a new session runs.
enum NewSessionPlace: Equatable {
    case thisMac
    /// A D1V cloud project: the text goes to that project's chat.
    case cloud(Project)
}

/// What a folder's session uses for its D1V environment.
enum NewSessionEnvironmentChoice: Equatable {
    /// The folder's own `.env` (bound to a project, or holding a PAI key).
    case folder
    /// A new project environment for the folder, created when the session starts (or from the
    /// menu). The suggested default for a folder without an environment of its own.
    case createNew
    /// An existing cloud project, picked for a folder without an environment and not bound yet:
    /// it is bound when the user keeps it or starts the session.
    case existing(Project)
    /// No environment: the account's default environment or a provider profile stands in.
    case withoutEnvironment
}

/// What has to happen to the folder's environment before the session starts.
enum NewSessionEnvironmentStep: Equatable {
    case create
    case bind(Project)
}

/// The pure rules of the environment option.
enum NewSessionEnvironment {
    /// True when the folder's `.env` is a D1V environment: bound to a project or holding a PAI key.
    static func hasOwnEnvironment(_ env: LocalEnvStatus) -> Bool {
        env.envFile && (env.isBound || env.hasPaiKey)
    }

    /// A folder with its own environment keeps using it; any other folder is offered a new one,
    /// so projects do not share databases, storage and keys.
    static func defaultChoice(for env: LocalEnvStatus) -> NewSessionEnvironmentChoice {
        hasOwnEnvironment(env) ? .folder : .createNew
    }

    /// The default when the cloud may be unavailable: offline (or without an account) a folder
    /// without an environment starts with none, since a new one cannot be created.
    static func defaultChoice(for env: LocalEnvStatus, cloudAvailable: Bool) -> NewSessionEnvironmentChoice {
        let choice = defaultChoice(for: env)
        return !cloudAvailable && choice == .createNew ? .withoutEnvironment : choice
    }

    /// The projects a folder can be bound to, filtered by `query` (name or summary, every word,
    /// case and diacritics ignored). Device default projects belong to the device's local agent,
    /// not to folders, so they are left out.
    static func projects(_ projects: [Project], matching query: String) -> [Project] {
        let words = query.split(whereSeparator: \.isWhitespace)
        return projects.filter { project in
            guard !project.isDeviceDefault else { return false }
            let haystack = "\(project.name) \(project.summary)"
            return words.allSatisfy { haystack.range(of: $0, options: [.caseInsensitive, .diacriticInsensitive]) != nil }
        }
    }
}

/// Cloud variables waiting for the user to choose how they go into a folder's existing `.env`.
/// Lives in memory only until merged or cancelled; its values are never shown.
struct PendingEnvMerge: Identifiable {
    let id = UUID()
    let folder: String
    let projectId: String
    let projectName: String
    let variables: [LocalEnvMergeVariable]
    let existingKeys: [String]

    func preview(_ mode: LocalEnvMergeMode) -> EnvMergePreview {
        EnvMergePreview.make(existing: existingKeys, incoming: variables.map(\.key), mode: mode)
    }
}

/// State of the New Session page: the text and every option, the folder's environment and model
/// catalogue, and the work of binding an environment and starting the session.
@MainActor
@Observable
final class NewSessionModel {
    var place: NewSessionPlace = .thisMac
    private(set) var folder: String?
    private(set) var recents: [String] = []
    /// The first message as plain text (mentions as `@path`); the page's composer keeps it up to date.
    var text = ""
    /// How many attachments the first message has.
    private(set) var attachmentCount = 0
    /// The page's composer, once the page has shown it: its draft is the first message.
    @ObservationIgnored weak var composer: ComposerSessionState?
    /// Bumped when Return in the composer asks the page to start the session.
    private(set) var submitRequest = 0
    /// Bumped when `/mode` picked Bypass Permissions, which the page confirms first.
    private(set) var bypassRequest = 0
    var worktree = false
    private(set) var preset: LocalPermissionPreset
    /// The session starts by planning; for this one only.
    var composerPlan = false
    private(set) var choice: LocalModelChoice?

    /// The folder's `.env`, when the daemon could say.
    private(set) var env: LocalEnvStatus?
    /// The environment the session will use; nil until the folder's `.env` is known.
    private(set) var environmentChoice: NewSessionEnvironmentChoice?
    private(set) var isGitRepository = false
    /// The catalogue of the folder; nil for an older daemon or before it is read.
    private(set) var catalog: LocalModelsListResult?

    private(set) var isSending = false
    /// Environment work in progress ("Binding Shop…"), shown in the environment button.
    private(set) var envProgress: String?
    /// Waiting for the user to pick Fill or Replace.
    var pendingMerge: PendingEnvMerge?
    /// False while the cloud is unavailable (offline, or no account): no new or cloud
    /// environment, no cloud place. See `setCloudAvailable(_:)`.
    private(set) var cloudAvailable = true
    /// The environment choice that going offline replaced, put back when the cloud returns.
    @ObservationIgnored private(set) var choiceBeforeOffline: NewSessionEnvironmentChoice?

    /// The last failure, shown under the composer. Nothing is cleared when something fails.
    var error: String?
    /// The last success worth a line ("Added 12 keys to .env").
    var notice: String?

    /// Start the session once the environment being created or bound is in the folder.
    @ObservationIgnored private var startAfterEnvironment = false
    @ObservationIgnored private var requestedFolder: String?
    /// A folder dropped on the composer, for the page to switch to (it has the store).
    @ObservationIgnored private(set) var requestedDrop: String?
    private(set) var dropRequest = 0
    @ObservationIgnored private var loadGeneration = 0
    @ObservationIgnored private let presets: PermissionPresetMemory
    @ObservationIgnored private let models: ModelChoiceMemory

    init(defaults: UserDefaults = .standard) {
        presets = PermissionPresetMemory(defaults: defaults)
        models = ModelChoiceMemory(defaults: defaults)
        preset = presets.defaultPreset
    }

    // MARK: Derived

    var provider: LocalModelProvider? { catalog?.provider(choice?.provider) }
    var model: LocalModelInfo? { choice.flatMap { provider?.model($0.model) } }

    func draftState(isConnected: Bool) -> NewSessionDraftState {
        NewSessionDraftState(isConnected: isConnected, isSending: isSending || composer?.isSending == true, folder: folder, text: text,
                             env: env, provider: provider, worktree: worktree, isGitRepository: isGitRepository,
                             hasAttachments: attachmentCount > 0)
    }

    // MARK: Folder

    /// Asks the page to switch to `path` the next time it appears (or now, if it is up).
    func request(folder path: String) {
        requestedFolder = path
    }

    /// Called when the page appears: picks the folder and reads its environment and models.
    func prepare(store: LocalAgentStore, isDemo: Bool) async {
        let stored = refreshRecents(store: store, isDemo: isDemo)
        let target = NewSessionFolders.initial(requested: requestedFolder, lastUsed: folder ?? stored.first,
                                               selectedSession: store.selectedSession, sessions: store.sessions)
        requestedFolder = nil
        guard let target else { return }
        await select(folder: target, store: store)
    }

    /// Re-reads the recent folders; returns the stored ones (last used first).
    @discardableResult
    func refreshRecents(store: LocalAgentStore, isDemo: Bool) -> [String] {
        let stored = RecentFolders().load().map(\.url.path)
        recents = NewSessionFolders.recents(stored: stored, sessions: store.sessions) { path in
            isDemo || FileManager.default.fileExists(atPath: path)
        }
        return stored
    }

    /// Switches to a folder and reads what the daemon knows about it.
    func select(folder path: String, store: LocalAgentStore) async {
        let path = NewSessionFolders.normalize(path)
        if path != folder {
            folder = path
            env = nil
            environmentChoice = nil
            pendingMerge = nil
            notice = nil
            error = nil
        }
        isGitRepository = NewSessionFolders.isGitRepository(path, sessions: store.sessions)
        if !isGitRepository { worktree = false }
        await reload(store: store)
    }

    /// Reads the folder's environment and model catalogue again.
    func reload(store: LocalAgentStore) async {
        guard let folder else { return }
        loadGeneration += 1
        let generation = loadGeneration
        let center = NewSessionCenter.shared
        center.noteConnection(store)
        guard store.connection.isConnected else { return }
        async let status = readEnv(folder, store: store)
        async let models = center.loadCatalog(cwd: folder, store: store, force: true)
        let (newEnv, newCatalog) = await (status, models)
        // A newer folder was picked meanwhile.
        guard generation == loadGeneration, folder == self.folder else { return }
        update(env: newEnv)
        catalog = newCatalog
        resolveChoice()
    }

    private func readEnv(_ folder: String, store: LocalAgentStore) async -> LocalEnvStatus? {
        let center = NewSessionCenter.shared
        guard center.supportsEnv != false else { return nil }
        do {
            let status = try await store.envStatus(cwd: folder)
            center.noteEnv(supported: true)
            return status
        } catch {
            if error.isMethodNotFound { center.noteEnv(supported: false) }
            return nil
        }
    }

    // MARK: Model and permissions

    /// Keeps the current choice when the new catalogue still offers it, else picks the remembered one.
    private func resolveChoice() {
        guard let catalog else {
            choice = nil
            return
        }
        if let choice, let provider = catalog.provider(choice.provider), provider.available, let model = provider.model(choice.model) {
            self.choice = ModelChoiceMemory.withEffort(choice, model: model, remembered: nil)
            return
        }
        choice = models.initialChoice(in: catalog)
    }

    func pick(_ choice: LocalModelChoice) {
        self.choice = choice
        models.remember(choice)
    }

    /// Applies a permission mode picked on the page. Returns false when Bypass Permissions needs
    /// the user's confirmation first (then call `confirmBypass()`).
    @discardableResult
    func pick(_ preset: LocalPermissionPreset) -> Bool {
        switch presets.choose(preset, forNewSession: true) {
        case .apply(let applied):
            self.preset = applied
            return true
        case .confirmBypass:
            return false
        }
    }

    func confirmBypass() {
        presets.confirmBypass()
        preset = .fullAccess
    }

    /// The preset new sessions start in may have changed (accepted from a session's composer).
    func refreshDefaultPreset() {
        if !isSending, text.isEmpty, attachmentCount == 0 { preset = presets.defaultPreset }
    }

    // MARK: Environment

    /// Takes a newly read `.env` status. The choice falls back to the folder's default the first
    /// time, and again whenever the folder's environment itself changed (bound, created, edited).
    func update(env newEnv: LocalEnvStatus?) {
        let previous = env
        env = newEnv
        guard let newEnv else {
            environmentChoice = nil
            return
        }
        let changed = previous?.envFile != newEnv.envFile || previous?.projectId != newEnv.projectId
            || previous?.hasPaiKey != newEnv.hasPaiKey
        if environmentChoice == nil || changed {
            environmentChoice = NewSessionEnvironment.defaultChoice(for: newEnv, cloudAvailable: cloudAvailable)
            let online = NewSessionEnvironment.defaultChoice(for: newEnv)
            choiceBeforeOffline = online != environmentChoice ? online : nil
        }
    }

    /// The cloud became unavailable or available again. Offline, a cloud place goes back to
    /// This Mac and a new or existing environment that still has to be made or bound becomes
    /// No Environment (the folder's own `.env` stays); coming back restores that choice unless
    /// the user picked another meanwhile.
    func setCloudAvailable(_ available: Bool) {
        guard available != cloudAvailable else { return }
        cloudAvailable = available
        if !available {
            if case .cloud = place { place = .thisMac }
            switch environmentChoice {
            case .createNew, .existing:
                choiceBeforeOffline = environmentChoice
                environmentChoice = .withoutEnvironment
            default:
                break
            }
        } else if let previous = choiceBeforeOffline {
            choiceBeforeOffline = nil
            if environmentChoice == .withoutEnvironment { environmentChoice = previous }
        }
    }

    /// True when the folder's `.env` is a D1V environment of its own.
    var hasOwnEnvironment: Bool { env.map(NewSessionEnvironment.hasOwnEnvironment) ?? false }

    /// The existing project picked for a folder without an environment: the page recommends a
    /// new environment instead, so projects stay isolated.
    var isolationWarning: Project? {
        guard case .existing(let project) = environmentChoice, !hasOwnEnvironment else { return nil }
        return project
    }

    /// What Send does to the environment before the session starts.
    var environmentStep: NewSessionEnvironmentStep? {
        switch environmentChoice {
        case .createNew: return .create
        case .existing(let project): return .bind(project)
        default: return nil
        }
    }

    /// Picks the folder's own environment, a new one or none.
    func choose(_ choice: NewSessionEnvironmentChoice) {
        choiceBeforeOffline = nil
        environmentChoice = choice
    }

    /// Picks an existing cloud project. A folder with its own environment (or an unknown one, on
    /// an older daemon) is bound at once, as before; a folder without one only records the
    /// choice, which the page warns about until the user keeps it or switches back.
    func choose(_ project: Project, store: LocalAgentStore, api: APIClient) async {
        if choose(project) { await bind(project, store: store, api: api) }
    }

    /// Records `project` as the choice; returns true when it has to be bound at once instead.
    @discardableResult
    func choose(_ project: Project) -> Bool {
        guard env != nil, !hasOwnEnvironment else { return true }
        environmentChoice = .existing(project)
        return false
    }

    /// Why Send is disabled, counting the environment Send creates or binds first: that step
    /// writes a PAI key into the folder, so a missing one does not block it.
    func sendBlocker(isConnected: Bool) -> NewSessionBlocker? {
        var state = draftState(isConnected: isConnected)
        if environmentStep != nil {
            state.env = LocalEnvStatus(envFile: true, hasPaiKey: true)
            if state.provider?.isPAI == true { state.provider = nil }
        }
        return state.blocker
    }

    /// Binds the folder to `project`'s environment: reads its variables, then merges them.
    /// With `thenStart`, the session starts once the variables are in `.env`.
    func bind(_ project: Project, store: LocalAgentStore, api: APIClient, thenStart: Bool = false) async {
        guard let folder, envProgress == nil else { return }
        startAfterEnvironment = thenStart
        envProgress = String(localized: "Binding \(project.name)…")
        error = nil
        notice = nil
        defer { envProgress = nil }
        do {
            let export = try await DevEnvironmentClient(api: api).export(projectId: project.id)
            let variables = CloudEnvironmentVariables.variables(fromExport: export.content, projectId: project.id)
            pendingMerge = await offer(variables, projectId: project.id, projectName: project.name, folder: folder, store: store)
        } catch {
            startAfterEnvironment = false
            self.error = String(localized: "Could not read the environment of \(project.name): \(LocalAgentStore.message(for: error))")
        }
    }

    /// Creates a project environment with `services`, then merges its variables into the folder.
    /// Returns the merge still to confirm when the folder already has a `.env` (shown once the
    /// creation sheet has closed). With `thenStart`, the session starts once `.env` is written.
    func createEnvironment(name: String, services: Set<DevEnvironmentService>, store: LocalAgentStore, api: APIClient,
                           projectList: ProjectListStore, thenStart: Bool = false) async throws -> PendingEnvMerge? {
        guard let folder else { return nil }
        environmentChoice = .createNew
        startAfterEnvironment = false
        envProgress = String(localized: "Creating \(name)…")
        error = nil
        notice = nil
        defer { envProgress = nil }
        let client = DevEnvironmentClient(api: api)
        let result = try await client.create(DevEnvironmentRequest(projectName: name, services: services))
        projectList.upsert(result.project)
        startAfterEnvironment = thenStart
        var variables = CloudEnvironmentVariables.variables(result.environmentVariables.map { LocalEnvMergeVariable(key: $0.key, value: $0.value) },
                                                            projectId: result.project.id)
        if result.environmentVariables.isEmpty, let export = try? await client.export(projectId: result.project.id) {
            variables = CloudEnvironmentVariables.variables(fromExport: export.content, projectId: result.project.id)
        }
        return await offer(variables, projectId: result.project.id, projectName: result.project.name, folder: folder, store: store)
    }

    /// Merges at once into a folder without `.env`; otherwise returns the merge to confirm.
    private func offer(_ variables: [LocalEnvMergeVariable], projectId: String, projectName: String, folder: String,
                       store: LocalAgentStore) async -> PendingEnvMerge? {
        let pending = PendingEnvMerge(folder: folder, projectId: projectId, projectName: projectName, variables: variables,
                                      existingKeys: env?.keys ?? [])
        if env?.envFile == true { return pending }
        await merge(pending, mode: .fill, store: store)
        return nil
    }

    func merge(_ pending: PendingEnvMerge, mode: LocalEnvMergeMode, store: LocalAgentStore) async {
        pendingMerge = nil
        let start = startAfterEnvironment
        startAfterEnvironment = false
        let previous = envProgress
        envProgress = String(localized: "Writing .env…")
        defer { envProgress = previous }
        do {
            let result = try await store.mergeEnv(cwd: pending.folder, variables: pending.variables, mode: mode)
            NewSessionCenter.shared.noteEnv(supported: true)
            notice = String(localized: "\(pending.projectName): \(result.added.count) keys added, \(result.replaced.count) replaced, \(result.kept.count) kept.")
            if pending.folder == folder {
                await reload(store: store)
                if start {
                    envProgress = previous
                    await send(store: store)
                }
            }
        } catch {
            if error.isMethodNotFound {
                NewSessionCenter.shared.noteEnv(supported: false)
                self.error = String(localized: "This version of the local agent cannot write .env files. Update d1v and try again.")
            } else {
                self.error = String(localized: "Could not write .env: \(LocalAgentStore.message(for: error))")
            }
        }
    }

    // MARK: Send

    /// Starts the session and sends the first message (the composer's text, attachments and
    /// mentions, a custom command expanded) in one `sessions.send`. On failure everything stays
    /// as it was.
    func send(store: LocalAgentStore) async {
        // `isSending` is set before the first suspension: a second Send (another window showing
        // the page) finds it set and starts nothing.
        guard case .thisMac = place, let folder, draftState(isConnected: store.connection.isConnected).blocker == nil else { return }
        isSending = true
        defer { isSending = false }
        let composer = composer
        var message = ComposerOutgoingMessage(text: text.trimmingCharacters(in: .whitespacesAndNewlines), attachments: [], mentions: [])
        error = nil
        if let composer {
            do {
                message = try await composer.outgoingMessage(cwd: folder)
            } catch {
                self.error = error.localizedDescription
                return
            }
        }
        let options = NewSessionCenter.shared.supportsOptions == true
        let params = LocalSessionsCreateParams(cwd: folder, preset: preset, provider: choice?.provider, model: choice?.model,
                                               effort: options ? choice?.effort : nil, worktree: options && worktree && isGitRepository)
        do {
            let session = try await store.startSession(params, text: message.text, attachments: message.attachments,
                                                       mentions: message.mentions, plan: composerPlan)
            composerPlan = false
            RecentFolders().remember(URL(fileURLWithPath: folder, isDirectory: true))
            if let choice { models.remember(choice) }
            if let composer {
                if NewSessionCenter.shared.composerDrafts.removeValue(forKey: session.id) != nil {
                    // The message was not sent: the session's composer gets the whole draft.
                    ComposerCenter.shared.state(for: session.id, store: store).adoptDraft(of: composer)
                } else {
                    composer.draftStarted(message, in: session.id)
                }
            }
            text = ""
            notice = nil
            NewSessionCenter.shared.dismiss()
        } catch {
            self.error = LocalAgentStore.message(for: error)
        }
    }

    /// Empties the first message (it went to a cloud project's chat).
    func clearMessage() {
        text = ""
        composer?.clear()
    }
}

// MARK: - The page's composer

extension NewSessionModel: ComposerDraftHost {
    var composerFolder: String? { folder }
    var composerCatalog: LocalModelsListResult? { catalog }
    var composerChoice: LocalModelChoice? { choice }
    var composerPreset: LocalPermissionPreset { preset }

    func composerPick(_ choice: LocalModelChoice) {
        pick(choice)
    }

    func composerPick(_ preset: LocalPermissionPreset) {
        if !pick(preset) { bypassRequest += 1 }
    }

    func composerCyclePreset() {
        pick(preset.next(bypassAllowed: presets.bypassAccepted))
    }

    func composerDraftChanged(_ state: ComposerSessionState) {
        let plain = state.exported.text
        if plain != text { text = plain }
        if state.attachments.count != attachmentCount { attachmentCount = state.attachments.count }
    }

    func composerSubmit() {
        submitRequest += 1
    }

    func composerDroppedFolder(_ url: URL) {
        place = .thisMac
        requestedDrop = url.path
        dropRequest += 1
    }
}
#endif
