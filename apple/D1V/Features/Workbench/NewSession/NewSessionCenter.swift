#if os(macOS)
import Foundation
import Observation

/// Presentation and shared state of the New Session page: whether the workbench shows it, the
/// draft it edits (kept while the user looks elsewhere), what the connected daemon supports,
/// and the model catalogues of folders, which the composers of running sessions use too.
@MainActor
@Observable
final class NewSessionCenter {
    static let shared = NewSessionCenter()

    /// True while the workbench detail shows the New Session page instead of a session.
    private(set) var isPresented = false
    /// Bumped on every presentation, so the page puts the focus back in its composer.
    private(set) var focusRequest = 0
    /// The page's draft.
    let draft = NewSessionModel()
    /// Text a new session's first message failed to send with; its composer picks it up.
    var composerDrafts: [LocalSessionID: String] = [:]

    /// Whether the daemon answers `models.list` (and so knows effort and worktrees). Nil until known.
    private(set) var supportsOptions: Bool?
    /// Whether the daemon answers `env.status` / `env.merge`. Nil until known.
    private(set) var supportsEnv: Bool?
    /// Model catalogues by folder ("" when asked without one).
    private(set) var catalogs: [String: LocalModelsListResult] = [:]

    @ObservationIgnored private var loading: Set<String> = []
    @ObservationIgnored private var daemonVersion: String?

    private init() {}

    /// Shows the page; with `folder`, the page switches to that folder.
    func present(folder: URL? = nil) {
        if let folder { draft.request(folder: folder.path) }
        isPresented = true
        focusRequest += 1
    }

    func dismiss() {
        isPresented = false
    }

    /// Session > Cycle Permission Mode (and ⇧⇥ in a composer): the page's mode when it is
    /// shown, else the selected session's.
    func cyclePermission(store: LocalAgentStore) {
        let allowed = PermissionPresetMemory().bypassAccepted
        if isPresented {
            draft.pick(draft.preset.next(bypassAllowed: allowed))
        } else if let session = store.selectedSession {
            store.setPreset(session.preset.next(bypassAllowed: allowed), for: session.id)
        }
    }

    // MARK: Daemon capabilities

    /// Forgets what the daemon supports when another daemon version is connected.
    func noteConnection(_ state: LocalConnectionState) {
        guard case .connected(let version) = state, version != daemonVersion else { return }
        daemonVersion = version
        supportsOptions = nil
        supportsEnv = nil
        catalogs = [:]
    }

    func noteOptions(supported: Bool) {
        if supportsOptions != supported { supportsOptions = supported }
    }

    func noteEnv(supported: Bool) {
        if supportsEnv != supported { supportsEnv = supported }
    }

    // MARK: Catalogues

    /// Forgets every catalogue, so they are read again (the account's default environment changed).
    func invalidateCatalogs() {
        catalogs = [:]
    }

    func catalog(for cwd: String?) -> LocalModelsListResult? {
        catalogs[cwd ?? ""]
    }

    /// Reads the model catalogue of a folder (once, unless `force`). Returns it, or nil when the
    /// daemon does not list models or the call failed.
    @discardableResult
    func loadCatalog(cwd: String?, store: LocalAgentStore, force: Bool = false) async -> LocalModelsListResult? {
        noteConnection(store.connection)
        let key = cwd ?? ""
        if !force, let cached = catalogs[key] { return cached }
        guard supportsOptions != false, store.connection.isConnected, !loading.contains(key) else { return catalogs[key] }
        loading.insert(key)
        defer { loading.remove(key) }
        do {
            let catalog = try await store.listModels(cwd: cwd)
            noteOptions(supported: true)
            catalogs[key] = catalog
            return catalog
        } catch {
            if error.isMethodNotFound { noteOptions(supported: false) }
            return nil
        }
    }
}
#endif
