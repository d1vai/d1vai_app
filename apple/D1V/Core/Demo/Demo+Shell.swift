#if DEBUG
import Foundation

extension DemoMode {
    /// `-demoRoute <name>` opens a deep screen directly, for screenshots. See `DemoRoute`.
    public static var route: String? {
        guard isEnabled else { return nil }
        let raw = (UserDefaults.standard.string(forKey: "demoRoute") ?? "").lowercased()
        return raw.isEmpty ? nil : raw
    }

    /// `-demoQuota 1` simulates a month with no cloud workspace hours left.
    public static var workspaceHoursExhausted: Bool {
        isEnabled && UserDefaults.standard.bool(forKey: "demoQuota")
    }
}

/// Fixtures for the terminal: shell session endpoints, and the exhausted-quota membership.
public enum DemoShellFixtures {
    public static func install(on server: DemoServer = .shared) {
        let counter = Counter()

        @Sendable func connection(projectId: String?) -> JSONValue {
            let number = counter.next()
            let cwd = projectId.map { "/workspace/\($0)" } ?? "/workspace"
            return [
                "session_id": .string("demo-shell-\(number)"),
                "workspace_scope": projectId == nil ? "user" : "project",
                "project_id": projectId.map(JSONValue.string) ?? .null,
                "runtime_provider": "demo", "node_id": "demo-node",
                "cwd": .string(cwd), "transport": "direct",
                "websocket_url": "wss://terminal.demo.invalid/ws",
                "connection_ticket": "demo-ticket",
                "ticket_expires_at": .string(ISO8601DateFormatter().string(from: Date().addingTimeInterval(60))),
            ]
        }

        @Sendable func checkQuota() throws {
            if DemoMode.workspaceHoursExhausted {
                throw APIError.workspaceHoursExhausted(message: "Cloud workspace hours for this month are used up.")
            }
        }

        server.register(.post, "/api/workspace/shell-sessions") { _ in
            try checkQuota()
            return connection(projectId: nil)
        }
        server.register(.post, "/api/projects/{id}/shell-sessions") { request in
            try checkQuota()
            return connection(projectId: request.params["id"])
        }
        server.register(.post, "/api/shell-sessions/{sid}/ticket") { _ in connection(projectId: nil) }
        server.register(.delete, "/api/shell-sessions/{sid}") { _ in nil }

        server.register(.post, "/api/projects/import-from-local") { _ in
            let now = ISO8601DateFormatter().string(from: Date())
            let project = Project(id: "demo-import-\(counter.next())", name: "Imported Project", summary: "Imported from a local folder.",
                                  createdAt: now, updatedAt: now, emoji: "📁", status: "creating")
            guard let data = try? JSONEncoder().encode(project),
                  let json = try? JSONDecoder().decode(JSONValue.self, from: data) else { return .null }
            return ["project": json, "session": nil]
        }

        if DemoMode.workspaceHoursExhausted {
            server.register(.get, "/api/user/membership") { _ in
                var membership = DemoData.membership(plan: .free, projects: DemoData.projects.count)
                membership.usage.workspaceSeconds = membership.limits.workspaceSecondsPerMonth ?? 0
                membership.canUseCloudWorkspace = false
                guard let data = try? JSONEncoder().encode(membership),
                      let json = try? JSONDecoder().decode(JSONValue.self, from: data) else { return .null }
                return json
            }
        }
    }

    private final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var value = 0
        func next() -> Int {
            lock.lock(); defer { lock.unlock() }
            value += 1
            return value
        }
    }
}
#endif
