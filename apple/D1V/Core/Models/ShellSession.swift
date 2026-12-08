import Foundation

/// What a shell session is attached to.
public enum ShellTarget: Hashable, Sendable {
    /// The user's cloud workspace, outside any project.
    case workspace
    case project(id: String, name: String)

    public var projectId: String? {
        if case .project(let id, _) = self { return id }
        return nil
    }
}

/// Everything needed to open the WebSocket of a shell session. Returned when a session is
/// created and whenever its ticket is refreshed.
public struct ShellConnection: Decodable, Equatable, Sendable {
    public var sessionId: String
    public var workspaceScope: String
    public var projectId: String?
    public var cwd: String
    /// `direct` or `relay`.
    public var transport: String
    public var websocketURL: URL
    public var connectionTicket: String
    public var ticketExpiresAt: Date?

    private enum CodingKeys: String, CodingKey {
        case sessionId = "session_id"
        case workspaceScope = "workspace_scope"
        case projectId = "project_id"
        case cwd, transport
        case websocketURL = "websocket_url"
        case connectionTicket = "connection_ticket"
        case ticketExpiresAt = "ticket_expires_at"
    }

    public init(sessionId: String, workspaceScope: String = "", projectId: String? = nil, cwd: String, transport: String = "direct",
                websocketURL: URL, connectionTicket: String, ticketExpiresAt: Date?) {
        self.sessionId = sessionId
        self.workspaceScope = workspaceScope
        self.projectId = projectId
        self.cwd = cwd
        self.transport = transport
        self.websocketURL = websocketURL
        self.connectionTicket = connectionTicket
        self.ticketExpiresAt = ticketExpiresAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func required(_ key: CodingKeys) throws -> String {
            guard let value = c.lenientString(key)?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else {
                throw DecodingError.dataCorruptedError(forKey: key, in: c, debugDescription: "shell_connection_\(key.rawValue)")
            }
            return value
        }
        sessionId = try required(.sessionId)
        workspaceScope = c.lenientString(.workspaceScope) ?? ""
        let project = c.lenientString(.projectId)?.trimmingCharacters(in: .whitespaces)
        projectId = (project ?? "").isEmpty ? nil : project
        cwd = c.lenientString(.cwd) ?? ""
        transport = c.lenientString(.transport) ?? "direct"
        guard let url = URL(string: try required(.websocketURL)), url.host != nil else {
            throw DecodingError.dataCorruptedError(forKey: .websocketURL, in: c, debugDescription: "shell_connection_websocket_url")
        }
        websocketURL = url
        connectionTicket = try required(.connectionTicket)
        ticketExpiresAt = DateParsing.parse(c.lenientString(.ticketExpiresAt))
    }
}

/// Server-side state of a shell session, from `GET /api/shell-sessions/{id}`.
public struct ShellSessionMetadata: Decodable, Equatable, Sendable {
    public var sessionId: String
    public var projectId: String?
    public var cwd: String
    /// `creating`, `ready`, `detached`, `exited`, `failed` or `terminated`.
    public var status: String
    public var exitCode: Int?
    public var terminationReason: String?

    private enum CodingKeys: String, CodingKey {
        case sessionId = "session_id"
        case projectId = "project_id"
        case cwd, status
        case exitCode = "exit_code"
        case terminationReason = "termination_reason"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        sessionId = c.lenientString(.sessionId) ?? ""
        projectId = c.lenientString(.projectId)
        cwd = c.lenientString(.cwd) ?? ""
        status = c.lenientString(.status) ?? ""
        exitCode = c.lenientInt(.exitCode)
        terminationReason = c.lenientString(.terminationReason)
    }

    /// False once the shell is gone and the session can't be attached to again.
    public var isAlive: Bool { ["creating", "ready", "detached"].contains(status) }
}
