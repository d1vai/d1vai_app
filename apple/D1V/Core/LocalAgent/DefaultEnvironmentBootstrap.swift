#if os(macOS)
import Foundation

/// Makes sure the local daemon has this device's default D1V project for the signed-in user:
/// the project environment whose PAI key the daemon uses for folders without a key of their
/// own and for lightweight jobs such as session titles.
///
/// The default project is per device and per user. It is named
/// "Local Workbench · <computer name> · <device tag>"; the tag at the end identifies it, so
/// signing out and in again, or reinstalling the app, finds the same project. Lookup order:
/// the project id remembered for (user, device tag) if it still exists, then a project
/// environment in the user's list whose name ends with "· <tag>", then a new one.
///
/// Runs are single-flight and idempotent. Failures are silent: the next trigger after a backoff
/// (or the retry scheduled for then) tries again. The key is never logged or stored by the app;
/// it only passes from the API response to `account.set_default_env`. Daemons without the
/// `account.*` methods are skipped until another daemon version connects.
@MainActor
final class DefaultEnvironmentBootstrap {
    /// What a run needs: who is signed in and a connected daemon.
    struct Context {
        var userId: Int
        var client: LocalClient
        var daemonVersion: String
    }

    enum Outcome: Equatable {
        /// The daemon already had this device's project.
        case alreadySet(projectId: String)
        /// The key was handed to the daemon.
        case applied(projectId: String)
        /// Not signed in, workbench unavailable or daemon not connected.
        case skipped
        /// The daemon does not know `account.*`.
        case unsupported
        /// Waiting for the backoff after a failure.
        case deferred
        /// Signed out (or switched account) while running.
        case cancelled
        /// The D1V server cannot be reached: the daemon keeps the key it has, and nothing is
        /// looked up or created. The next trigger after coming back online runs.
        case offline
        case failed
    }

    enum BootstrapError: Error {
        case missingKey
    }

    static let projectNamePrefix = "Local Workbench"
    static let separator = " · "
    static let keyVariable = "D1V_PAI_API_KEY"
    static let baseURLVariable = "D1V_PAI_BASE_URL"

    /// Called after the daemon's default environment changed (set or cleared).
    var onChange: (@MainActor () -> Void)?

    private let api: APIClient
    private let device: any DeviceIdentityProviding
    private let defaults: UserDefaults
    private let backoff: LocalBackoff
    private let context: @MainActor () -> Context?
    private let isOnline: @MainActor () -> Bool
    private let now: () -> ContinuousClock.Instant

    private var inFlight: Task<Outcome, Never>?
    private var generation = 0
    private var failures = 0
    private var notBefore: ContinuousClock.Instant?
    private var retryTask: Task<Void, Never>?
    private var pendingSignOut: Task<Void, Never>?
    /// The daemon version that answered `method_not_found`.
    private var unsupportedVersion: String?

    init(api: APIClient, device: any DeviceIdentityProviding = MacDeviceIdentity.shared, defaults: UserDefaults = .standard,
         backoff: LocalBackoff = LocalBackoff(base: .seconds(30), maximum: .seconds(1800)),
         now: @escaping () -> ContinuousClock.Instant = { ContinuousClock.now },
         isOnline: @escaping @MainActor () -> Bool = { true },
         context: @escaping @MainActor () -> Context?) {
        self.isOnline = isOnline
        self.api = api
        self.device = device
        self.defaults = defaults
        self.backoff = backoff
        self.now = now
        self.context = context
    }

    // MARK: Names and memory

    /// The project name for this device.
    static func projectName(deviceName: String, tag: String) -> String {
        projectNamePrefix + separator + deviceName + separator + tag
    }

    /// True when `project` is the default project of the device with `tag`: by the server's
    /// `device_tag` when it reports one, else by the name (older servers, older projects).
    static func matches(_ project: Project, tag: String) -> Bool {
        if let deviceTag = project.deviceTag, !deviceTag.isEmpty { return deviceTag == tag }
        guard project.kind == nil || project.isDevEnvironment else { return false }
        let name = project.name.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.hasSuffix(separator + tag) || name.hasSuffix("·" + tag)
    }

    static func rememberedKey(userId: Int, tag: String) -> String {
        "localWorkbench.defaultEnvironment.\(userId).\(tag)"
    }

    /// The project id remembered for this user on this device.
    func rememberedProjectId(userId: Int) -> String? {
        let value = defaults.string(forKey: Self.rememberedKey(userId: userId, tag: device.tag))
        return (value?.isEmpty ?? true) ? nil : value
    }

    private func remember(_ projectId: String?, userId: Int) {
        let key = Self.rememberedKey(userId: userId, tag: device.tag)
        if let projectId { defaults.set(projectId, forKey: key) } else { defaults.removeObject(forKey: key) }
    }

    // MARK: Triggers

    /// Runs in the background when a run can happen now.
    func trigger() {
        Task { await run() }
    }

    /// One run, or joins the one in flight.
    @discardableResult
    func run() async -> Outcome {
        if let clearing = pendingSignOut {
            await clearing.value
            if pendingSignOut == clearing { pendingSignOut = nil }
        }
        if let inFlight { return await inFlight.value }
        guard let context = context() else { return .skipped }
        guard isOnline() else { return .offline }
        if unsupportedVersion == context.daemonVersion { return .unsupported }
        if let notBefore, now() < notBefore { return .deferred }
        let generation = generation
        let task = Task { await self.perform(context, generation: generation) }
        inFlight = task
        let outcome = await task.value
        if inFlight == task { inFlight = nil }
        settle(outcome, generation: generation)
        return outcome
    }

    /// Sign-out or account switch: stops a run at once, then clears the daemon's default
    /// environment. The project and the device tag are kept, so signing in again reuses the
    /// project. Runs started later wait for the clearing, so it cannot undo them.
    @discardableResult
    func signOut(client: LocalClient?) -> Task<Void, Never> {
        generation += 1
        retryTask?.cancel()
        retryTask = nil
        failures = 0
        notBefore = nil
        let running = inFlight
        running?.cancel()
        inFlight = nil
        let previous = pendingSignOut
        let task = Task { [weak self] in
            await previous?.value
            _ = await running?.value
            guard let client else { return }
            do {
                try await client.clearDefaultEnv()
                self?.onChange?()
            } catch {
                // An older daemon, or not connected: nothing this app can reach to clear.
            }
        }
        pendingSignOut = task
        return task
    }

    private func settle(_ outcome: Outcome, generation: Int) {
        guard generation == self.generation else { return }
        switch outcome {
        case .failed:
            failures += 1
            let delay = backoff.delay(forAttempt: failures)
            notBefore = now() + delay
            retryTask?.cancel()
            retryTask = Task { [weak self] in
                try? await Task.sleep(for: delay)
                guard !Task.isCancelled else { return }
                await self?.run()
            }
        case .applied, .alreadySet:
            failures = 0
            notBefore = nil
            retryTask?.cancel()
            retryTask = nil
            // Also when the daemon already had the environment: signing in or reconnecting
            // may be the moment a stale model catalogue (read while signed out or offline)
            // becomes usable.
            onChange?()
        case .skipped, .unsupported, .deferred, .cancelled, .offline:
            break
        }
    }

    // MARK: Run

    private func perform(_ context: Context, generation: Int) async -> Outcome {
        let client = context.client
        do {
            let status: LocalAccountStatus
            do {
                status = try await client.accountStatus()
            } catch where error.isMethodNotFound {
                unsupportedVersion = context.daemonVersion
                return .unsupported
            }
            let current = status.defaultEnv?.projectId
            var remembered = rememberedProjectId(userId: context.userId)
            if let id = remembered, current == id {
                // Still there? The project may have been deleted elsewhere (web, another
                // device); its key then no longer works, so make a new default project.
                // Offline or another error: keep using what the daemon has.
                do {
                    _ = try await ProjectService(api: api).project(id: id)
                    return .alreadySet(projectId: id)
                } catch let error as APIError where Self.isGone(error) {
                    remember(nil, userId: context.userId)
                    remembered = nil
                } catch {
                    return .alreadySet(projectId: id)
                }
            }

            let found = try await findOrCreate(userId: context.userId, remembered: remembered)
            guard isCurrent(generation) else { return .cancelled }
            remember(found.project.id, userId: context.userId)
            if current == found.project.id { return .alreadySet(projectId: found.project.id) }

            var variables = found.variables
            if variables[Self.keyVariable]?.isEmpty ?? true {
                let export = try await DevEnvironmentClient(api: api).export(projectId: found.project.id)
                variables = Dictionary(DotEnv.parse(export.content).map { ($0.key, $0.value) }, uniquingKeysWith: { $1 })
            }
            guard let key = variables[Self.keyVariable], !key.isEmpty else { throw BootstrapError.missingKey }
            let baseURL = variables[Self.baseURLVariable].flatMap { $0.isEmpty ? nil : $0 }
            guard isCurrent(generation) else { return .cancelled }
            do {
                try await client.setDefaultEnv(LocalSetDefaultEnvParams(projectId: found.project.id, paiApiKey: key, baseURL: baseURL))
            } catch where error.isMethodNotFound {
                unsupportedVersion = context.daemonVersion
                return .unsupported
            }
            return .applied(projectId: found.project.id)
        } catch {
            return isCurrent(generation) ? .failed : .cancelled
        }
    }

    private func isCurrent(_ generation: Int) -> Bool {
        !Task.isCancelled && generation == self.generation
    }

    /// The device's project for the user, and the variables that came with it when it was created.
    private func findOrCreate(userId: Int, remembered: String?) async throws -> (project: Project, variables: [String: String]) {
        let projects = ProjectService(api: api)
        if let remembered {
            do {
                // The remembered id wins even when the project was renamed.
                return (try await projects.project(id: remembered), [:])
            } catch let error as APIError where Self.isGone(error) {
                remember(nil, userId: userId)
            }
        }
        let tag = device.tag
        if let existing = try await projects.list().first(where: { Self.matches($0, tag: tag) }) {
            return (existing, [:])
        }
        try Task.checkCancellation()
        let device = self.device
        let deviceName = await Task.detached { device.displayName }.value
        let request = DevEnvironmentRequest(projectName: Self.projectName(deviceName: deviceName, tag: tag), services: [.pai],
                                            deviceTag: tag)
        let result = try await DevEnvironmentClient(api: api).create(request)
        // Remembered at once, so a failure later in the run does not create a second project.
        remember(result.project.id, userId: userId)
        let variables = Dictionary(result.environmentVariables.map { ($0.key, $0.value) }, uniquingKeysWith: { $1 })
        return (result.project, variables)
    }

    /// True when the server says the project no longer exists for this user.
    static func isGone(_ error: APIError) -> Bool {
        if case .http(let status, _) = error, status == 404 || status == 403 { return true }
        if let code = error.businessCode, [403, 404, 40300, 40400].contains(code) { return true }
        return false
    }
}
#endif
