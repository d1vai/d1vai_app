import Foundation

/// REST side of the terminal: create a shell session, refresh its connection ticket, close it.
public struct ShellSessionService: Sendable {
    private let api: APIClient

    public init(api: APIClient) {
        self.api = api
    }

    private struct CreateBody: Encodable {
        let target: String
        let cols: Int
        let rows: Int
        let shell = "auto"
    }

    /// Starts a shell in the project's workspace, or in the user's cloud workspace when `target` is `.workspace`.
    /// Throws `APIError.workspaceHoursExhausted` (40302) when this month's cloud workspace hours are used up.
    public func create(target: ShellTarget, columns: Int, rows: Int) async throws -> ShellConnection {
        if let projectId = target.projectId {
            return try await api.post("/api/projects/\(Self.escape(projectId))/shell-sessions",
                                      body: CreateBody(target: "project", cols: columns, rows: rows), timeout: 60)
        }
        return try await api.post("/api/workspace/shell-sessions",
                                  body: CreateBody(target: "workspace", cols: columns, rows: rows), timeout: 60)
    }

    public func session(id: String) async throws -> ShellSessionMetadata {
        try await api.get("/api/shell-sessions/\(Self.escape(id))")
    }

    /// A fresh single-use ticket for reconnecting to a session.
    public func refreshTicket(sessionId: String) async throws -> ShellConnection {
        try await api.post("/api/shell-sessions/\(Self.escape(sessionId))/ticket", body: [String: String]())
    }

    public func close(sessionId: String) async throws {
        try await api.send(.delete, "/api/shell-sessions/\(Self.escape(sessionId))")
    }

    private static func escape(_ value: String) -> String {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed.subtracting(CharacterSet(charactersIn: "/"))) ?? trimmed
    }
}
