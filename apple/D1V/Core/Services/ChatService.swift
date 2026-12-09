import Foundation

/// Chat sessions, history and model selection for a project.
public struct ChatService: Sendable {
    public static let historyPageSize = 60

    private let api: APIClient

    public init(api: APIClient) {
        self.api = api
    }

    /// Starts a run. Throws `APIError.workspaceHoursExhausted` when the plan has no workspace time left.
    public func execute(projectId: String, request: ExecuteSessionRequest) async throws -> ExecuteSessionResponse {
        try await api.post("/api/projects/\(projectId)/sessions/execute", body: request, timeout: 120)
    }

    /// Stops a running session.
    public func cancel(sessionId: String) async throws {
        try await api.send(.post, "/api/projects/sessions/\(sessionId)/cancel", body: [String: String]())
    }

    /// The running session of a project, or `nil`.
    public func activeSession(projectId: String) async throws -> ActiveSession? {
        let session: ActiveSession? = try await api.get("/api/projects/\(projectId)/sessions/active")
        return session
    }

    /// One page of history, oldest first. Pass the oldest loaded entry as `before` to page back.
    ///
    /// The cursor is the entry's timestamp exactly as the server sent it (a zone-less UTC time; the
    /// server rejects a zoned one) plus its id, which keeps rows written in the same second from
    /// being skipped.
    public func history(projectId: String, before cursor: ChatHistoryEntry? = nil, limit: Int = ChatService.historyPageSize) async throws -> [ChatHistoryEntry] {
        let page: ChatHistoryPage = try await api.get("/api/projects/\(projectId)/history", query: ChatService.historyQuery(before: cursor, limit: limit))
        return page.entries.sorted(by: ChatHistoryEntry.isOrderedBefore)
    }

    static func historyQuery(before cursor: ChatHistoryEntry?, limit: Int) -> [String: String?] {
        let timestamp = cursor?.createdAtRaw.trimmingCharacters(in: .whitespaces).nonEmptyOrNil
        return [
            "limit": String(limit),
            "message_type": "all",
            "include_payload": "true",
            "before_ts": timestamp,
            "before_id": timestamp == nil ? nil : cursor?.numericId.map(String.init),
        ]
    }

    public func modelConfig() async throws -> ModelConfig {
        try await api.get("/api/model-config")
    }

    public func setModel(_ id: String) async throws {
        try await api.send(.put, "/api/model-config", body: ["model": id])
    }

    /// Uploads an image and returns its public URL.
    public func uploadImage(data: Data, filename: String, contentType: String) async throws -> String {
        let form = MultipartForm(files: [.init(filename: filename, contentType: contentType, data: data)])
        return try await api.upload("/api/upload/pic", form: form, timeout: 120)
    }
}

/// The user's cloud workspace: the container the agent runs in.
public struct WorkspaceService: Sendable {
    private let api: APIClient

    public init(api: APIClient) {
        self.api = api
    }

    /// Current state. Also tells the server the workspace is in use, which keeps it from idling out.
    public func status(projectId: String) async throws -> WorkspaceState {
        try await api.get("/api/workspace/status", query: ["keepalive": "1", "project_id": projectId])
    }

    /// Asks the server to start the workspace. Throws `APIError.workspaceHoursExhausted` (40302)
    /// when this month's hours are used up.
    public func discover(projectId: String) async throws -> WorkspaceState {
        try await api.post("/api/workspace/discover", query: ["project_id": projectId], body: [String: String](), timeout: 60)
    }

    /// Seconds to wait before the next status poll while starting.
    public static func pollDelay(elapsed: TimeInterval) -> TimeInterval {
        elapsed < 30 ? 3 : 5
    }
}

/// Files in a project's cloud workspace.
public struct ProjectFilesService: Sendable {
    private let api: APIClient

    public init(api: APIClient) {
        self.api = api
    }

    public func structure(projectId: String) async throws -> ProjectFileNode {
        let root: ProjectFileNode = try await api.get("/api/projects/storage/\(projectId)/structure", timeout: 60)
        return root.normalized()
    }

    public func file(projectId: String, path: String) async throws -> ProjectFileContent {
        try await api.get("/api/projects/storage/\(projectId)/files/\(ProjectFilesService.encodedPath(path))", timeout: 60)
    }

    /// Saves a file by uploading it over the existing one.
    public func save(projectId: String, path: String, data: Data) async throws {
        let parts = path.split(separator: "/").map(String.init)
        let form = MultipartForm(
            fields: ["target_dir": parts.dropLast().joined(separator: "/")],
            files: [.init(filename: parts.last ?? path, contentType: "application/octet-stream", data: data)]
        )
        let _: EmptyResponse = try await api.upload("/api/projects/storage/\(projectId)/upload", form: form, timeout: 120)
    }

    /// Percent-encodes each path segment, keeping the slashes.
    static func encodedPath(_ path: String) -> String {
        var allowed = CharacterSet.urlPathAllowed
        allowed.remove(charactersIn: "/?#%")
        return path.split(separator: "/")
            .map { $0.addingPercentEncoding(withAllowedCharacters: allowed) ?? String($0) }
            .joined(separator: "/")
    }
}
