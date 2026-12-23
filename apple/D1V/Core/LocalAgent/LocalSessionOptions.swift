#if os(macOS)
import Foundation

// Session options of the local workbench: the model catalogue (`models.list`), the folder's D1V
// environment (`env.status`, `env.merge`) and the pure rules the New Session page and the composer
// share (permission-mode memory, model memory, folder defaults, what blocks Send, the merge preview).
//
// Every field the daemon sends is optional or defaulted, so an older daemon still decodes. When it
// does not know a method at all it answers `method_not_found` (see `Error.isMethodNotFound`), and
// the views degrade: no worktree box, only the session's current model, environment unknown.

// MARK: - Wire types

extension LocalMethod {
    public static let modelsList = "models.list"
    public static let envStatus = "env.status"
    public static let envMerge = "env.merge"
}

/// `ModelsListParams`. With a folder, the PAI provider reflects that folder's `.env`.
public struct LocalModelsListParams: Codable, Equatable, Sendable {
    public var include_agents: Bool = true
    public var cwd: String?
    public init(cwd: String?) { self.cwd = cwd }
}

/// Where a provider's key comes from.
public enum LocalProviderKind: String, LocalWireEnum, CaseIterable {
    /// The folder's D1V PAI key (`provider` id nil).
    case pai
    /// A third-party provider profile configured in the daemon.
    case agent
    case profile
    case unknown
}

/// The wire protocol a provider speaks; informational for the app.
public enum LocalModelProtocol: String, LocalWireEnum, CaseIterable {
    case chat, responses, anthropic, unknown
}

/// One model of a provider.
public struct LocalModelInfo: Codable, Equatable, Hashable, Sendable, Identifiable {
    public var id: String
    public var name: String?
    public var supportsEffort: Bool
    /// PAI lists the model as free of charge.
    public var free: Bool

    public init(id: String, name: String? = nil, supportsEffort: Bool = false, free: Bool = false) {
        self.id = id
        self.name = name
        self.supportsEffort = supportsEffort
        self.free = free
    }

    enum CodingKeys: String, CodingKey {
        case id, name, free
        case supportsEffort = "supports_effort"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decodeIfPresent(String.self, forKey: .name)
        supportsEffort = try c.decodeIfPresent(Bool.self, forKey: .supportsEffort) ?? false
        free = try c.decodeIfPresent(Bool.self, forKey: .free) ?? false
    }

    /// The name shown in menus.
    public var displayName: String {
        let trimmed = name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? id : trimmed
    }
}

/// One provider of `models.list`.
public struct LocalModelProvider: Codable, Equatable, Sendable {
    /// Profile id; nil is the folder's PAI key.
    public var id: String?
    public var name: String
    public var kind: LocalProviderKind
    public var available: Bool
    /// Why the provider cannot be used, when it is not available.
    public var reason: String?
    public var `protocol`: LocalModelProtocol
    public var models: [LocalModelInfo]
    /// PAI only: true when the folder has no key of its own and the account's default
    /// environment supplies it. False when absent (older daemons).
    public var accountDefault: Bool
    /// Profiles only: the endpoint, for editing. nil from older daemons.
    public var baseURL: String?
    /// Profiles only: the protocol the profile asks for.
    public var requestedProtocol: LocalProfileProtocol?
    /// Profiles only: models listed by hand; empty when the endpoint's list is used.
    public var pinnedModels: [String]
    /// Profiles only: used when a folder has no D1V key.
    public var isDefault: Bool

    public init(id: String?, name: String, kind: LocalProviderKind = .profile, available: Bool = true, reason: String? = nil,
                protocol: LocalModelProtocol = .chat, accountDefault: Bool = false, models: [LocalModelInfo] = [],
                baseURL: String? = nil, requestedProtocol: LocalProfileProtocol? = nil, pinnedModels: [String] = [],
                isDefault: Bool = false) {
        self.id = id
        self.name = name
        self.kind = kind
        self.available = available
        self.reason = reason
        self.protocol = `protocol`
        self.models = models
        self.accountDefault = accountDefault
        self.baseURL = baseURL
        self.requestedProtocol = requestedProtocol
        self.pinnedModels = pinnedModels
        self.isDefault = isDefault
    }

    enum CodingKeys: String, CodingKey {
        case id, name, kind, available, reason, `protocol`, models
        case accountDefault = "account_default"
        case baseURL = "base_url"
        case requestedProtocol = "requested_protocol"
        case pinnedModels = "pinned_models"
        case isDefault = "is_default"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(String.self, forKey: .id)
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? id ?? "D1V PAI"
        kind = try c.decodeIfPresent(LocalProviderKind.self, forKey: .kind) ?? (id == nil ? .pai : .profile)
        available = try c.decodeIfPresent(Bool.self, forKey: .available) ?? true
        reason = try c.decodeIfPresent(String.self, forKey: .reason)
        `protocol` = try c.decodeIfPresent(LocalModelProtocol.self, forKey: .protocol) ?? .chat
        models = try c.decodeIfPresent([LocalModelInfo].self, forKey: .models) ?? []
        accountDefault = (try? c.decodeIfPresent(Bool.self, forKey: .accountDefault)) ?? false
        baseURL = try? c.decodeIfPresent(String.self, forKey: .baseURL)
        requestedProtocol = try? c.decodeIfPresent(LocalProfileProtocol.self, forKey: .requestedProtocol)
        pinnedModels = (try? c.decodeIfPresent([String].self, forKey: .pinnedModels)) ?? []
        isDefault = (try? c.decodeIfPresent(Bool.self, forKey: .isDefault)) ?? false
    }

    /// True when PAI works through the account's default environment rather than the folder's key.
    public var usesAccountDefault: Bool { isPAI && available && accountDefault }

    /// Stable key for memory and menus: the profile id, or "" for PAI.
    public var key: String { id ?? "" }
    public var isPAI: Bool { id == nil }

    public func model(_ id: String) -> LocalModelInfo? { models.first { $0.id == id } }
}

/// The daemon's default choice for a folder.
public struct LocalModelDefault: Codable, Equatable, Sendable {
    public var provider: String?
    public var model: String

    public init(provider: String?, model: String) {
        self.provider = provider
        self.model = model
    }
}

/// `ModelsListResult`.
public struct LocalModelsListResult: Codable, Equatable, Sendable {
    public var providers: [LocalModelProvider]
    public var `default`: LocalModelDefault?

    public init(providers: [LocalModelProvider], default: LocalModelDefault?) {
        self.providers = providers
        self.default = `default`
    }

    enum CodingKeys: String, CodingKey { case providers, `default` }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        providers = try c.decodeIfPresent([LocalModelProvider].self, forKey: .providers) ?? []
        `default` = try c.decodeIfPresent(LocalModelDefault.self, forKey: .default)
    }

    public func provider(_ id: String?) -> LocalModelProvider? { providers.first { $0.id == id } }

    /// PAI is usable but its catalogue holds at most the default model: the daemon could not
    /// read PAI's model list (offline at launch, an endpoint that did not answer in time). The
    /// daemon does not cache a failed read, so asking again soon recovers the full list.
    public var isPAIDefaultOnly: Bool {
        guard let pai = providers.first(where: { $0.kind == .pai }), pai.available else { return false }
        return pai.models.count <= 1
    }
}

/// `EnvStatusParams`.
public struct LocalEnvStatusParams: Codable, Equatable, Sendable {
    public var cwd: String
    public init(cwd: String) { self.cwd = cwd }
}

/// `EnvStatusResult`: what a folder's `.env` holds. Key names only, never values.
public struct LocalEnvStatus: Codable, Equatable, Sendable {
    public var envFile: Bool
    public var projectId: String?
    public var hasPaiKey: Bool
    public var keys: [String]

    public init(envFile: Bool, projectId: String? = nil, hasPaiKey: Bool = false, keys: [String] = []) {
        self.envFile = envFile
        self.projectId = projectId
        self.hasPaiKey = hasPaiKey
        self.keys = keys
    }

    enum CodingKeys: String, CodingKey {
        case keys
        case envFile = "env_file"
        case projectId = "project_id"
        case hasPaiKey = "has_pai_key"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        envFile = try c.decodeIfPresent(Bool.self, forKey: .envFile) ?? false
        projectId = try c.decodeIfPresent(String.self, forKey: .projectId)
        hasPaiKey = try c.decodeIfPresent(Bool.self, forKey: .hasPaiKey) ?? false
        keys = try c.decodeIfPresent([String].self, forKey: .keys) ?? []
    }

    /// True when the folder is bound to a D1V project environment.
    public var isBound: Bool { !(projectId ?? "").isEmpty }
}

/// One variable sent to `env.merge`. Its value is a secret: `description` never shows it.
public struct LocalEnvMergeVariable: Codable, Equatable, Sendable, CustomStringConvertible, CustomDebugStringConvertible {
    public var key: String
    public var value: String

    public init(key: String, value: String) {
        self.key = key
        self.value = value
    }

    public var description: String { "\(key)=<redacted>" }
    public var debugDescription: String { description }
}

/// How `env.merge` treats keys the folder's `.env` already has.
public enum LocalEnvMergeMode: String, LocalWireEnum, CaseIterable {
    /// Only add keys that are missing; existing values stay.
    case fill
    /// Overwrite the keys the cloud environment provides; other keys stay.
    case replace
    case unknown
}

/// `EnvMergeParams`.
public struct LocalEnvMergeParams: Codable, Equatable, Sendable {
    public var cwd: String
    public var variables: [LocalEnvMergeVariable]
    public var mode: LocalEnvMergeMode

    public init(cwd: String, variables: [LocalEnvMergeVariable], mode: LocalEnvMergeMode = .fill) {
        self.cwd = cwd
        self.variables = variables
        self.mode = mode
    }
}

/// `EnvMergeResult`: key names only.
public struct LocalEnvMergeResult: Codable, Equatable, Sendable {
    public var added: [String]
    public var replaced: [String]
    public var kept: [String]

    public init(added: [String] = [], replaced: [String] = [], kept: [String] = []) {
        self.added = added
        self.replaced = replaced
        self.kept = kept
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        added = try c.decodeIfPresent([String].self, forKey: .added) ?? []
        replaced = try c.decodeIfPresent([String].self, forKey: .replaced) ?? []
        kept = try c.decodeIfPresent([String].self, forKey: .kept) ?? []
    }
}

/// The result of `sessions.archive`: the archived `SessionInfo`, which for a worktree session
/// also says whether its worktree was kept, where, and why. Older daemons return the session
/// without these fields, or nothing.
public struct LocalArchiveResult: Decodable, Equatable, Sendable {
    public var worktreeKept: Bool
    public var path: String?
    /// Why it was kept ("it has uncommitted changes").
    public var reason: String?

    public init(worktreeKept: Bool = false, path: String? = nil, reason: String? = nil) {
        self.worktreeKept = worktreeKept
        self.path = path
        self.reason = reason
    }

    enum CodingKeys: String, CodingKey {
        case path, reason
        case worktreeKept = "worktree_kept"
    }

    /// Decodes from anything: a missing key or a different shape means nothing was kept.
    public init(from decoder: Decoder) throws {
        guard let c = try? decoder.container(keyedBy: CodingKeys.self) else {
            self.init()
            return
        }
        self.init(worktreeKept: (try? c.decodeIfPresent(Bool.self, forKey: .worktreeKept)) ?? false,
                  path: (try? c.decodeIfPresent(String.self, forKey: .path)) ?? nil,
                  reason: (try? c.decodeIfPresent(String.self, forKey: .reason)) ?? nil)
    }
}

extension LocalClient {
    public func listModels(cwd: String?) async throws -> LocalModelsListResult {
        try await call(LocalMethod.modelsList, LocalModelsListParams(cwd: cwd))
    }

    public func envStatus(cwd: String) async throws -> LocalEnvStatus {
        try await call(LocalMethod.envStatus, LocalEnvStatusParams(cwd: cwd))
    }

    /// Writes cloud variables into a folder's `.env`. The values go straight to the daemon.
    public func mergeEnv(_ params: LocalEnvMergeParams) async throws -> LocalEnvMergeResult {
        try await call(LocalMethod.envMerge, params, timeout: .seconds(30))
    }

    /// Archives a session and reports whether its worktree was kept.
    public func archiveSession(_ sessionId: LocalSessionID) async throws -> LocalArchiveResult {
        do {
            return try await call(LocalMethod.sessionsArchive, LocalSessionRef(sessionId: sessionId), as: LocalArchiveResult.self)
        } catch LocalClientError.invalidReply {
            // An older daemon answered with no result: archived, nothing kept.
            return LocalArchiveResult()
        }
    }
}

extension Error {
    /// True when the daemon does not know the method (an older daemon).
    public var isMethodNotFound: Bool {
        guard let error = self as? LocalClientError, case .rpc(let rpc) = error else { return false }
        return rpc.code == .methodNotFound
    }
}

// MARK: - Permission modes

extension LocalPermissionPreset {
    /// The modes offered in menus, in menu order.
    public static let offered: [LocalPermissionPreset] = [.readOnly, .ask, .acceptEdits, .fullAccess]
    /// The order "Cycle Permission Mode" goes through, starting from the default.
    public static let cycle: [LocalPermissionPreset] = [.ask, .acceptEdits, .fullAccess, .readOnly]

    /// The next mode in `cycle` (Ask after an unknown one). Bypass Permissions is skipped until
    /// the user has accepted it once from a menu, so cycling never turns it on unconfirmed.
    public func next(bypassAllowed: Bool) -> LocalPermissionPreset {
        let order = bypassAllowed ? Self.cycle : Self.cycle.filter { $0 != .fullAccess }
        guard let index = order.firstIndex(of: self) else { return .ask }
        return order[(index + 1) % order.count]
    }
}

/// What the app remembers about permission modes: whether the user has accepted Bypass
/// Permissions once (then it is never asked again), and the mode new sessions start in, which
/// is the last mode the user explicitly chose for a new session.
public struct PermissionPresetMemory {
    public static let bypassAcceptedKey = "localWorkbench.bypassPermissionsAccepted"
    public static let defaultPresetKey = "localWorkbench.defaultPreset"
    public static let systemAccessOfferedKey = "localWorkbench.bypassSystemAccessOffered"
    public static let systemAccessMutedKey = "localWorkbench.bypassSystemAccessMuted"
    public static let systemAccessPendingKey = "localWorkbench.bypassSystemAccessPending"
    /// Posted (on the caller's thread) each time Bypass Permissions is put into effect.
    public static let bypassChosen = Notification.Name("localWorkbench.bypassPermissionsChosen")

    /// What picking a mode leads to.
    public enum Outcome: Equatable {
        case apply(LocalPermissionPreset)
        /// Bypass Permissions picked before it was ever accepted: confirm first, then `confirmBypass()`.
        case confirmBypass
    }

    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    public var bypassAccepted: Bool { defaults.bool(forKey: Self.bypassAcceptedKey) }

    /// The mode a new session starts in.
    public var defaultPreset: LocalPermissionPreset {
        guard let raw = defaults.string(forKey: Self.defaultPresetKey),
              let preset = LocalPermissionPreset(rawValue: raw), preset != .unknown else { return .ask }
        // A stored Bypass without the acceptance (an edited plist) falls back to Ask.
        if preset == .fullAccess, !bypassAccepted { return .ask }
        return preset
    }

    /// Picking `preset` for a session. For a new session an applied pick becomes the default.
    public func choose(_ preset: LocalPermissionPreset, forNewSession: Bool) -> Outcome {
        if preset == .fullAccess, !bypassAccepted { return .confirmBypass }
        if forNewSession { defaults.set(preset.rawValue, forKey: Self.defaultPresetKey) }
        if preset == .fullAccess { NotificationCenter.default.post(name: Self.bypassChosen, object: nil) }
        return .apply(preset)
    }

    /// The guide to the system permissions Bypass Permissions works best with (Accessibility,
    /// Full Disk Access) has been shown before.
    public var systemAccessOffered: Bool {
        get { defaults.bool(forKey: Self.systemAccessOfferedKey) }
        nonmutating set { defaults.set(newValue, forKey: Self.systemAccessOfferedKey) }
    }

    /// The user asked not to see it again.
    public var systemAccessMuted: Bool {
        get { defaults.bool(forKey: Self.systemAccessMutedKey) }
        nonmutating set { defaults.set(newValue, forKey: Self.systemAccessMutedKey) }
    }

    /// The user went to System Settings from the guide and it is still open: macOS may reopen
    /// the app in between, and the guide then continues.
    public var systemAccessPending: Bool {
        get { defaults.bool(forKey: Self.systemAccessPendingKey) }
        nonmutating set { defaults.set(newValue, forKey: Self.systemAccessPendingKey) }
    }

    /// The user confirmed Bypass Permissions: never ask again, and new sessions start in it.
    public func confirmBypass(updateDefault: Bool = true) {
        defaults.set(true, forKey: Self.bypassAcceptedKey)
        if updateDefault { defaults.set(LocalPermissionPreset.fullAccess.rawValue, forKey: Self.defaultPresetKey) }
        NotificationCenter.default.post(name: Self.bypassChosen, object: nil)
    }
}

// MARK: - Model choice

/// A provider, model and effort.
public struct LocalModelChoice: Codable, Equatable, Hashable, Sendable {
    /// Profile id; nil is the folder's PAI key.
    public var provider: String?
    public var model: String
    public var effort: LocalEffort?

    public init(provider: String?, model: String, effort: LocalEffort? = nil) {
        self.provider = provider
        self.model = model
        self.effort = effort
    }

    public var providerKey: String { provider ?? "" }
}

/// The last model and effort per provider, and the last provider used.
public struct ModelChoiceMemory {
    public static let choicesKey = "localWorkbench.modelChoices"
    public static let lastProviderKey = "localWorkbench.lastProvider"

    private struct Stored: Codable, Equatable {
        var model: String
        var effort: LocalEffort?
    }

    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    private var stored: [String: Stored] {
        guard let data = defaults.data(forKey: Self.choicesKey) else { return [:] }
        return (try? JSONDecoder().decode([String: Stored].self, from: data)) ?? [:]
    }

    /// The provider key ("" for PAI) of the last choice, if any.
    public var lastProvider: String? { defaults.string(forKey: Self.lastProviderKey) }

    public func last(forProvider key: String) -> LocalModelChoice? {
        stored[key].map { LocalModelChoice(provider: key.isEmpty ? nil : key, model: $0.model, effort: $0.effort) }
    }

    public func remember(_ choice: LocalModelChoice) {
        var all = stored
        all[choice.providerKey] = Stored(model: choice.model, effort: choice.effort)
        if let data = try? JSONEncoder().encode(all) { defaults.set(data, forKey: Self.choicesKey) }
        defaults.set(choice.providerKey, forKey: Self.lastProviderKey)
    }

    /// The choice a new session starts with: the last provider used (when it is still listed and
    /// available) with its last model, else the daemon's default, else the first available model.
    public func initialChoice(in catalog: LocalModelsListResult) -> LocalModelChoice? {
        if let key = lastProvider, let provider = catalog.providers.first(where: { $0.key == key }), provider.available,
           let choice = choice(in: provider, catalog: catalog) {
            return choice
        }
        if let fallback = catalog.default {
            if let provider = catalog.provider(fallback.provider), provider.available {
                return ModelChoiceMemory.withEffort(LocalModelChoice(provider: fallback.provider, model: fallback.model),
                                                    model: provider.model(fallback.model), remembered: last(forProvider: provider.key))
            }
        }
        if let provider = catalog.providers.first(where: { $0.available && !$0.models.isEmpty }),
           let choice = choice(in: provider, catalog: catalog) {
            return choice
        }
        // Nothing usable: keep the daemon's default so the page can say why it cannot be used.
        return catalog.default.map { LocalModelChoice(provider: $0.provider, model: $0.model) }
    }

    /// A model of `provider`: the remembered one if still listed, else the default, else the first.
    public func choice(in provider: LocalModelProvider, catalog: LocalModelsListResult) -> LocalModelChoice? {
        let remembered = last(forProvider: provider.key)
        let model = remembered.flatMap { provider.model($0.model) }
            ?? catalog.default.flatMap { $0.provider == provider.id ? provider.model($0.model) : nil }
            ?? provider.models.first
        guard let model else { return nil }
        return Self.withEffort(LocalModelChoice(provider: provider.id, model: model.id), model: model, remembered: remembered)
    }

    /// Picking `model` of `provider`: keeps the current effort when the model supports one.
    public func pick(_ model: LocalModelInfo, of provider: LocalModelProvider, current: LocalEffort?) -> LocalModelChoice {
        let choice = LocalModelChoice(provider: provider.id, model: model.id, effort: current)
        return Self.withEffort(choice, model: model, remembered: last(forProvider: provider.key))
    }

    /// Sets the effort the model allows: nil when it has none, else the given one, the
    /// remembered one, or Medium.
    static func withEffort(_ choice: LocalModelChoice, model: LocalModelInfo?, remembered: LocalModelChoice?) -> LocalModelChoice {
        var choice = choice
        if model?.supportsEffort == true {
            let effort = [choice.effort, remembered?.effort].compactMap { $0 }.first { $0 != .unknown }
            choice.effort = effort ?? .medium
        } else {
            choice.effort = nil
        }
        return choice
    }
}

extension LocalEffort {
    /// The efforts offered in menus.
    public static let offered: [LocalEffort] = [.low, .medium, .high]

    public var title: String {
        switch self {
        case .low: return String(localized: "Low")
        case .medium: return String(localized: "Medium")
        case .high: return String(localized: "High")
        case .unknown: return String(localized: "Default")
        }
    }
}

// MARK: - Folders

/// Folder rules of the New Session page.
public enum NewSessionFolders {
    /// Recent folders, most recent first and without duplicates: the stored recents, then the
    /// folders of sessions by last activity. Folders that no longer exist are left out.
    public static func recents(stored: [String], sessions: [LocalSessionInfo], limit: Int = 10,
                               exists: (String) -> Bool) -> [String] {
        let fromSessions = sessions.sorted { $0.updatedAt > $1.updatedAt }.map(\.folder)
        var seen = Set<String>()
        var result: [String] = []
        for path in stored + fromSessions {
            let normalized = normalize(path)
            guard !normalized.isEmpty, seen.insert(normalized).inserted, exists(normalized) else { continue }
            result.append(normalized)
            if result.count == limit { break }
        }
        return result
    }

    /// The folder the page starts with: the one asked for, else the last used one, else the
    /// selected session's project folder, else the most recently active session's.
    public static func initial(requested: String?, lastUsed: String?, selectedSession: LocalSessionInfo?,
                               sessions: [LocalSessionInfo]) -> String? {
        if let requested { return normalize(requested) }
        if let lastUsed { return normalize(lastUsed) }
        if let selectedSession { return normalize(selectedSession.folder) }
        return sessions.max { $0.updatedAt < $1.updatedAt }.map { normalize($0.folder) }
    }

    /// True when `path` is inside a git repository: a `.git` entry in it or a parent folder, or a
    /// session in that folder that reports a branch.
    public static func isGitRepository(_ path: String, sessions: [LocalSessionInfo] = [],
                                       fileExists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }) -> Bool {
        let folder = normalize(path)
        guard !folder.isEmpty else { return false }
        if sessions.contains(where: { normalize($0.folder) == folder && $0.branch != nil }) { return true }
        var current = folder
        while true {
            if fileExists((current as NSString).appendingPathComponent(".git")) { return true }
            let parent = (current as NSString).deletingLastPathComponent
            if parent == current || parent.isEmpty { return false }
            current = parent
        }
    }

    /// A path without a trailing slash (except the root).
    public static func normalize(_ path: String) -> String {
        var path = path.trimmingCharacters(in: .whitespacesAndNewlines)
        while path.count > 1, path.hasSuffix("/") { path.removeLast() }
        return path
    }
}

// MARK: - Send

/// Why Send is disabled on the New Session page.
public enum NewSessionBlocker: Equatable, Sendable {
    case sending
    case notConnected
    case noFolder
    /// The model needs the folder's PAI key and the folder has no D1V environment.
    case noEnvironment
    case providerUnavailable(name: String, reason: String?)
    case worktreeNeedsGit
    case emptyText

    public var message: String {
        switch self {
        case .sending: return String(localized: "Starting the session…")
        case .notConnected: return String(localized: "The local agent is not connected.")
        case .noFolder: return String(localized: "Choose a folder for the session.")
        case .noEnvironment:
            return String(localized: "This folder has no D1V environment. Choose or create an environment, or pick a provider profile in the model menu.")
        case let .providerUnavailable(name, reason):
            if let reason, !reason.isEmpty { return String(localized: "\(name) is unavailable: \(reason)") }
            return String(localized: "\(name) is unavailable. Pick another model.")
        case .worktreeNeedsGit: return String(localized: "A worktree needs a git repository.")
        case .emptyText: return String(localized: "Describe a task to start.")
        }
    }
}

/// What the page knows when it decides whether Send works.
public struct NewSessionDraftState: Equatable, Sendable {
    public var isConnected: Bool
    public var isSending: Bool
    public var folder: String?
    public var text: String
    /// Nil when the daemon cannot say (an older daemon, or not read yet).
    public var env: LocalEnvStatus?
    /// The chosen provider, when the daemon lists models.
    public var provider: LocalModelProvider?
    public var worktree: Bool
    public var isGitRepository: Bool
    /// The first message has attachments, so it may go without text.
    public var hasAttachments: Bool

    public init(isConnected: Bool, isSending: Bool = false, folder: String?, text: String, env: LocalEnvStatus? = nil,
                provider: LocalModelProvider? = nil, worktree: Bool = false, isGitRepository: Bool = false,
                hasAttachments: Bool = false) {
        self.isConnected = isConnected
        self.isSending = isSending
        self.folder = folder
        self.text = text
        self.env = env
        self.provider = provider
        self.worktree = worktree
        self.isGitRepository = isGitRepository
        self.hasAttachments = hasAttachments
    }

    /// The first thing that keeps Send disabled, or nil when the session can start.
    public var blocker: NewSessionBlocker? {
        if isSending { return .sending }
        if !isConnected { return .notConnected }
        guard let folder, !folder.isEmpty else { return .noFolder }
        if let provider {
            // The account's default environment stands in for a folder without a key.
            if provider.isPAI, !provider.accountDefault, let env, !env.hasPaiKey { return .noEnvironment }
            if !provider.available {
                return .providerUnavailable(name: provider.name, reason: provider.reason)
            }
        } else if let env, !env.hasPaiKey {
            // No model list (older daemon): the session would use the folder's PAI key.
            return .noEnvironment
        }
        if worktree, !isGitRepository { return .worktreeNeedsGit }
        if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, !hasAttachments { return .emptyText }
        return nil
    }
}

// MARK: - Environment merge

/// Key names `env.merge` would add, replace and keep, shown before merging. Never values.
///
/// Only names are known beforehand, so this is the likely outcome: with `fill`, a key the file
/// already has stays as it is unless its value is empty (then the daemon fills it and reports it
/// as replaced); with `replace`, a key the file has is overwritten unless the value is the same
/// (then the daemon reports it as kept).
public struct EnvMergePreview: Equatable, Sendable {
    public var added: [String]
    public var replaced: [String]
    public var kept: [String]

    public init(added: [String] = [], replaced: [String] = [], kept: [String] = []) {
        self.added = added
        self.replaced = replaced
        self.kept = kept
    }

    /// `existing`: keys of the folder's `.env`; `incoming`: keys of the cloud environment.
    public static func make(existing: [String], incoming: [String], mode: LocalEnvMergeMode) -> EnvMergePreview {
        let existingSet = Set(existing)
        let incomingKeys = unique(incoming)
        let added = incomingKeys.filter { !existingSet.contains($0) }
        switch mode {
        case .replace:
            let incomingSet = Set(incomingKeys)
            return EnvMergePreview(added: added, replaced: incomingKeys.filter { existingSet.contains($0) },
                                   kept: unique(existing).filter { !incomingSet.contains($0) })
        case .fill, .unknown:
            return EnvMergePreview(added: added, replaced: [], kept: unique(existing))
        }
    }

    private static func unique(_ keys: [String]) -> [String] {
        var seen = Set<String>()
        return keys.filter { seen.insert($0).inserted }
    }
}

/// Turns a project's exported `.env` text into merge variables. Adds `D1V_PROJECT_ID` when the
/// export does not carry it, so the folder reads as bound afterwards.
public enum CloudEnvironmentVariables {
    public static let projectIdKey = "D1V_PROJECT_ID"

    public static func variables(fromExport text: String, projectId: String) -> [LocalEnvMergeVariable] {
        variables(DotEnv.parse(text).map { LocalEnvMergeVariable(key: $0.key, value: $0.value) }, projectId: projectId)
    }

    public static func variables(_ list: [LocalEnvMergeVariable], projectId: String) -> [LocalEnvMergeVariable] {
        var result: [LocalEnvMergeVariable] = []
        var index: [String: Int] = [:]
        for variable in list where !variable.key.isEmpty {
            if let existing = index[variable.key] {
                result[existing] = variable
            } else {
                index[variable.key] = result.count
                result.append(variable)
            }
        }
        if index[projectIdKey] == nil, !projectId.isEmpty {
            result.append(LocalEnvMergeVariable(key: projectIdKey, value: projectId))
        }
        return result
    }
}
#endif
