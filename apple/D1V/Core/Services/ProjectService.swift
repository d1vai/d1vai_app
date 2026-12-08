import Foundation

public struct ProjectService: Sendable {
    private let api: APIClient

    public init(api: APIClient) {
        self.api = api
    }

    public func list(organizationId: Int? = nil) async throws -> [Project] {
        try await api.get("/api/projects", query: ["organization_id": organizationId.map(String.init)])
    }

    public func project(id: String) async throws -> Project {
        try await api.get("/api/projects/\(id)")
    }

    public func templates() async throws -> [ProjectTemplate] {
        try await api.get("/api/projects/templates")
    }

    /// Creates a project from a prompt. Bootstrapping can take minutes, hence the long timeout.
    /// Throws `APIError.projectLimitReached` when the plan's project limit is hit.
    public func create(_ request: CreateProjectRequest) async throws -> CreateProjectResult {
        try await api.post("/api/projects/create-with-integrations", body: request, timeout: 480)
    }

    public func delete(id: String) async throws {
        try await api.send(.delete, "/api/projects/\(id)")
    }
}
