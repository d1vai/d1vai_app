import Foundation
import Observation

/// The user's project list. Shared so detail screens can update or remove entries.
@MainActor
@Observable
public final class ProjectListStore {
    public private(set) var state: LoadingState<[Project]> = .idle

    @ObservationIgnored private let service: ProjectService

    @ObservationIgnored private let cache: OfflineCache?
    static let cacheKey = "projects"

    /// - Parameter cache: keeps the last list so an offline launch still shows it.
    public init(api: APIClient, cache: OfflineCache? = nil) {
        self.service = ProjectService(api: api)
        self.cache = cache
        if let cached = cache?.load([Project].self, key: Self.cacheKey) {
            state = .loaded(cached)
        }
    }

    /// True once the list came from the server in this launch (not only from the cache).
    @ObservationIgnored public private(set) var isFresh = false

    public var projects: [Project] { state.value ?? [] }

    /// Loads the list. Keeps showing existing data while a refresh is in flight.
    public func load(force: Bool = false) async {
        // A cached list is shown at once but still replaced by the server's on first load.
        if !force, state.value != nil, isFresh || cache == nil { return }
        if state.value == nil { state = .loading }
        do {
            let list = try await service.list()
            setLoaded(ProjectListStore.sorted(list))
            isFresh = true
        } catch {
            let apiError = error.asAPIError
            if apiError.isCancelled {
                if state.value == nil { state = .idle }
            } else if state.value == nil {
                state = .failed(apiError)
            }
        }
    }

    /// Inserts or replaces a project (after creating or editing one).
    public func upsert(_ project: Project) {
        var list = projects.filter { $0.id != project.id }
        list.append(project)
        setLoaded(ProjectListStore.sorted(list))
    }

    public func delete(_ project: Project) async throws {
        try await service.delete(id: project.id)
        setLoaded(projects.filter { $0.id != project.id })
    }

    public func reset() {
        state = .idle
        isFresh = false
        cache?.remove(key: Self.cacheKey)
    }

    private func setLoaded(_ list: [Project]) {
        state = .loaded(list)
        cache?.save(list, key: Self.cacheKey)
    }

    public func filtered(by query: String) -> [Project] {
        let needle = query.trimmingCharacters(in: .whitespaces)
        guard !needle.isEmpty else { return projects }
        return projects.filter {
            $0.name.localizedCaseInsensitiveContains(needle)
                || $0.summary.localizedCaseInsensitiveContains(needle)
                || $0.tags.contains { $0.localizedCaseInsensitiveContains(needle) }
        }
    }

    private static func sorted(_ list: [Project]) -> [Project] {
        list.sorted { ($0.updatedDate ?? .distantPast) > ($1.updatedDate ?? .distantPast) }
    }
}
