import Foundation
import Observation

/// The user's project list. Shared so detail screens can update or remove entries.
@MainActor
@Observable
public final class ProjectListStore {
    public private(set) var state: LoadingState<[Project]> = .idle

    @ObservationIgnored private let service: ProjectService

    public init(api: APIClient) {
        self.service = ProjectService(api: api)
    }

    public var projects: [Project] { state.value ?? [] }

    /// Loads the list. Keeps showing existing data while a refresh is in flight.
    public func load(force: Bool = false) async {
        if !force, state.value != nil { return }
        if state.value == nil { state = .loading }
        do {
            let list = try await service.list()
            state = .loaded(ProjectListStore.sorted(list))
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
        state = .loaded(ProjectListStore.sorted(list))
    }

    public func delete(_ project: Project) async throws {
        try await service.delete(id: project.id)
        state = .loaded(projects.filter { $0.id != project.id })
    }

    public func reset() {
        state = .idle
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
