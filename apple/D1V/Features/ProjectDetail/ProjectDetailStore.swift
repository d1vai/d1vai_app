import Observation
import SwiftUI

/// A value loaded on demand, kept while it is refreshed.
///
/// The fetch runs in its own task, so a screen that goes away mid-load (and cancels its `.task`)
/// does not leave the value half-loaded for the next screen that shares this loader.
@MainActor
@Observable
final class Loader<Value> {
    private(set) var state: LoadingState<Value> = .idle
    private(set) var isRefreshing = false
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var key: AnyHashable?
    @ObservationIgnored private var generation = 0

    var value: Value? { state.value }

    /// Loads once per `key`; pass `force` to reload. A failed refresh keeps the data already shown.
    /// A call that arrives while the same load is running waits for it instead of starting another.
    func load(key: AnyHashable? = nil, force: Bool = false, _ fetch: @escaping () async throws -> Value) async {
        let keyChanged = key != self.key
        if !force, !keyChanged {
            if let task {
                await task.value
                return
            }
            if state.value != nil { return }
        }
        task?.cancel()
        generation += 1
        let current = generation
        self.key = key
        if state.value == nil { state = .loading }
        isRefreshing = true
        let running = Task { [weak self] in
            let result: Result<Value, APIError>
            do {
                result = .success(try await fetch())
            } catch {
                result = .failure(error.asAPIError)
            }
            guard let self, self.generation == current else { return }
            switch result {
            case .success(let value):
                self.state = .loaded(value)
            case .failure(let error):
                if self.state.value == nil { self.state = error.isCancelled ? .idle : .failed(error) }
            }
            self.isRefreshing = false
            self.task = nil
        }
        task = running
        await running.value
    }

    func set(_ value: Value) {
        state = .loaded(value)
    }

    func update(_ transform: (inout Value) -> Void) {
        guard var value = state.value else { return }
        transform(&value)
        state = .loaded(value)
    }
}

/// The parts of a project that the detail screens can show.
enum ProjectSection: String, CaseIterable, Identifiable, Hashable {
    case overview, deployments, environment, domains, database, analytics, storage, payments, git

    var id: String { rawValue }

    var title: LocalizedStringKey {
        switch self {
        case .overview: return "Overview"
        case .deployments: return "Deployments"
        case .environment: return "Environment Variables"
        case .domains: return "Domains"
        case .database: return "Database"
        case .analytics: return "Analytics"
        case .storage: return "Storage"
        case .payments: return "Payments"
        case .git: return "Repository"
        }
    }

    var systemImage: String {
        switch self {
        case .overview: return "square.grid.2x2"
        case .deployments: return "paperplane"
        case .environment: return "key.horizontal"
        case .domains: return "globe"
        case .database: return "cylinder.split.1x2"
        case .analytics: return "chart.xyaxis.line"
        case .storage: return "externaldrive"
        case .payments: return "creditcard"
        case .git: return "arrow.triangle.branch"
        }
    }

    /// Path component of the matching page on the website.
    var webPath: String {
        switch self {
        case .overview: return "overview"
        case .deployments: return "deploy"
        case .environment: return "api"
        case .domains: return "domains"
        case .database: return "database"
        case .analytics: return "analytics"
        case .storage: return "storage"
        case .payments: return "payment"
        case .git: return "github"
        }
    }
}

/// Screens pushed from the project detail screen.
enum ProjectDetailRoute: Hashable {
    case section(ProjectSection)
    case chat
    case deploymentLog(ProjectDeployment)
    case table(DatabaseTable, EnvScope)
    case commit(RepoCommit)
}

/// Progress of the preview deployment started from this screen.
enum PreviewDeployProgress: Equatable {
    case idle
    case running(stage: String?)
    case ready(URL?)
    case failed(String)

    var isRunning: Bool {
        if case .running = self { return true }
        return false
    }
}

/// State shared by every section of one project's detail screen.
@MainActor
@Observable
final class ProjectDetailStore {
    private(set) var project: Project
    let service: ProjectDetailService
    @ObservationIgnored private let projectList: ProjectListStore
    @ObservationIgnored private var lastProjectRefresh: Date?

    let deployments = Loader<[ProjectDeployment]>()
    let domains = Loader<ProjectDomainList>()
    let devVariables = Loader<[ProjectEnvVar]>()
    let prodVariables = Loader<[ProjectEnvVar]>()
    let branches = Loader<[RepoBranch]>()
    let storage = Loader<StorageStatus>()

    /// Short confirmation shown at the bottom of the screen ("Copied").
    var toast: String?
    /// Message for a plain error alert.
    var errorMessage: String?
    /// A plan-limit error (40302) waiting to be shown as an upgrade prompt.
    var limitError: APIError?

    private(set) var previewDeploy: PreviewDeployProgress = .idle
    private(set) var release: ProductionRelease?
    private(set) var releaseError: String?
    @ObservationIgnored private var previewTask: Task<Void, Never>?
    @ObservationIgnored private var releaseTask: Task<Void, Never>?

    /// Seconds between status polls. Shorter in demo mode so screenshots do not wait.
    @ObservationIgnored var pollInterval: Duration = .seconds(3)

    init(project: Project, api: APIClient, projectList: ProjectListStore) {
        self.project = project
        self.service = ProjectDetailService(api: api)
        self.projectList = projectList
    }

    /// Stops background polling. Called when the detail screen goes away.
    func stop() {
        previewTask?.cancel()
        releaseTask?.cancel()
    }

    func report(_ error: Error) {
        let apiError = error.asAPIError
        if apiError.isCancelled { return }
        if apiError.isPlanLimit {
            limitError = apiError
        } else {
            errorMessage = apiError.userMessage
        }
    }

    // MARK: - Project

    /// Replaces the project here and in the shared list.
    func adopt(_ updated: Project) {
        guard updated.id == project.id else { return }
        project = updated
        projectList.upsert(updated)
    }

    /// Fetches the project again. Without `force` at most once every 30 seconds.
    func refreshProject(force: Bool = false) async {
        if !force, let last = lastProjectRefresh, Date().timeIntervalSince(last) < 30 { return }
        lastProjectRefresh = Date()
        if let fresh = try? await service.project(id: project.id), !fresh.id.isEmpty {
            adopt(fresh)
        }
    }

    func update(name: String, summary: String, emoji: String) async throws {
        let updated = try await service.update(id: project.id, name: name, summary: summary, emoji: emoji)
        if updated.id.isEmpty {
            await refreshProject(force: true)
        } else {
            adopt(updated)
        }
    }

    func deleteProject() async throws {
        try await projectList.delete(project)
    }

    // MARK: - Deployments

    func loadDeployments(force: Bool = false) async {
        let id = project.id
        await deployments.load(force: force) { [service] in
            try await service.deployments(projectId: id)
        }
    }

    var latestDeployment: ProjectDeployment? { deployments.value?.first }

    /// Starts a preview deployment and follows it until it is ready or has failed.
    func deployPreview() {
        guard !previewDeploy.isRunning else { return }
        previewDeploy = .running(stage: nil)
        previewTask?.cancel()
        let id = project.id
        // The loop holds the store weakly so it ends when the screen is gone.
        previewTask = Task { [weak self, service, pollInterval] in
            var tracker = PreviewDeployTracker()
            do {
                _ = try await service.deployPreview(projectId: id)
                await self?.loadDeployments(force: true)
                while !Task.isCancelled {
                    try await Task.sleep(for: pollInterval)
                    let status = try await service.previewStatus(projectId: id)
                    guard let self else { return }
                    switch tracker.interpret(status) {
                    case .building(let stage):
                        self.previewDeploy = .running(stage: stage)
                    case .ready(let url):
                        self.previewDeploy = .ready(url)
                        await self.loadDeployments(force: true)
                        await self.refreshProject(force: true)
                        return
                    case .failed(let message):
                        self.previewDeploy = .failed(message)
                        await self.loadDeployments(force: true)
                        return
                    }
                }
            } catch {
                self?.previewFailed(error.asAPIError)
            }
        }
    }

    private func previewFailed(_ error: APIError) {
        if error.isCancelled {
            previewDeploy = .idle
        } else if error.isPlanLimit {
            previewDeploy = .idle
            limitError = error
        } else {
            previewDeploy = .failed(error.userMessage)
        }
    }

    func dismissPreviewResult() {
        if !previewDeploy.isRunning { previewDeploy = .idle }
    }

    // MARK: - Production release

    var isReleasing: Bool { release?.isActive == true }

    func startRelease(_ draft: ReleaseDraft) async {
        releaseError = nil
        do {
            let request = draft.request(projectId: project.id)
            follow(try await service.createRelease(projectId: project.id, request: request))
        } catch {
            let apiError = error.asAPIError
            if !apiError.isCancelled { releaseError = apiError.userMessage }
        }
    }

    func retryRelease() async {
        guard let current = release, current.isFailed else { return }
        releaseError = nil
        do {
            follow(try await service.retryRelease(projectId: project.id, releaseId: current.id))
        } catch {
            let apiError = error.asAPIError
            if !apiError.isCancelled { releaseError = apiError.userMessage }
        }
    }

    /// Forgets a finished release so the sheet starts from the checks again.
    func clearRelease() {
        guard release?.isActive != true else { return }
        release = nil
        releaseError = nil
    }

    private func follow(_ started: ProductionRelease) {
        release = started
        releaseTask?.cancel()
        guard started.isActive, !started.id.isEmpty else { return }
        let id = project.id
        releaseTask = Task { [weak self, service, pollInterval] in
            var failures = 0
            while !Task.isCancelled {
                try? await Task.sleep(for: pollInterval)
                if Task.isCancelled { return }
                do {
                    let current = try await service.release(projectId: id, releaseId: started.id)
                    failures = 0
                    guard let self else { return }
                    self.release = current
                    if !current.isActive {
                        await self.loadDeployments(force: true)
                        await self.refreshProject(force: true)
                        return
                    }
                } catch {
                    // A dropped poll is not a failed release; give up only after several in a row.
                    failures += 1
                    if failures >= 5 {
                        self?.releaseError = error.asAPIError.userMessage
                        return
                    }
                }
            }
        }
    }

    // MARK: - Environment variables

    func variables(_ scope: EnvScope) -> Loader<[ProjectEnvVar]> {
        scope == .dev ? devVariables : prodVariables
    }

    func loadVariables(force: Bool = false) async {
        let id = project.id
        async let dev: Void = devVariables.load(force: force) { [service] in
            try await service.envVars(projectId: id, scope: .dev)
        }
        async let prod: Void = prodVariables.load(force: force) { [service] in
            try await service.envVars(projectId: id, scope: .prod)
        }
        _ = await (dev, prod)
    }

    // MARK: - Domains

    func loadDomains(force: Bool = false) async {
        let id = project.id
        await domains.load(force: force) { [service] in
            try await service.domains(projectId: id)
        }
    }

    // MARK: - Storage

    func loadStorage(force: Bool = false) async {
        let id = project.id
        await storage.load(force: force) { [service] in
            try await service.storageStatus(projectId: id)
        }
    }

    // MARK: - Repository

    func loadBranches(force: Bool = false) async {
        let id = project.id
        await branches.load(force: force) { [service] in
            try await service.branches(projectId: id)
        }
    }

    /// The branch the workspace is on, falling back to the repository default.
    var currentBranch: String? {
        [project.workspaceCurrentBranch, project.repositoryCurrentBranch, project.repositoryDefaultBranch]
            .compactMap { $0?.trimmingCharacters(in: .whitespaces) }
            .first { !$0.isEmpty }
    }
}
