#if DEBUG
import Foundation

/// Demo fixtures for the project detail screens: deployments, releases, environment variables,
/// domains, database, analytics, storage, payments and repository history.
///
/// The fixtures keep state in memory, so adding, editing and deleting behave as they would
/// against the server. Extra launch arguments:
/// - `-demoDetail <section>[/<sub>]` opens a project's detail screen directly (see `DemoLaunch`).
/// - `-demoProject <index>` picks which demo project that is (default 0).
/// - `-demoWorkspaceExhausted 1` makes "Deploy Preview" fail with business code 40302.
/// - `-demoReleaseFail 1` makes the first production release attempt fail at the schema check.
public enum ProjectDetailDemo {
    private final class State: @unchecked Sendable {
        let lock = NSLock()
        var projects: [String: Project] = [:]
        var deployments: [String: [JSONValue]] = [:]
        var previewPolls: [String: Int] = [:]
        var releaseTicks = 0
        var releaseFailedOnce = false
        var releaseRequest: JSONValue?
        var envVars: [String: [JSONValue]] = ["dev": ProjectDetailDemo.devVariables, "prod": ProjectDetailDemo.prodVariables]
        var nextId = 500
        var domains: [JSONValue] = ProjectDetailDemo.seedDomains
        var rows: [String: [[String: JSONValue]]] = ProjectDetailDemo.seedRows
        var files: [JSONValue] = ProjectDetailDemo.seedFiles
        var storageEnabled: Set<String> = ["demo-1", "demo-3"]

        func locked<T>(_ body: (State) throws -> T) rethrows -> T {
            lock.lock(); defer { lock.unlock() }
            return try body(self)
        }
    }

    private static func ago(_ hours: Double) -> JSONValue {
        .string(ISO8601DateFormatter().string(from: Date().addingTimeInterval(-hours * 3600)))
    }

    private static func json<T: Encodable>(_ value: T) -> JSONValue {
        guard let data = try? JSONEncoder().encode(value),
              let json = try? JSONDecoder().decode(JSONValue.self, from: data) else { return .null }
        return json
    }

    /// Registers the fixtures and, when `-demoDetail` was passed, opens that project.
    @MainActor
    public static func install(router: AppRouter, on server: DemoServer = .shared) {
        register(on: server)
        if DemoLaunch.isRequested {
            let index = min(max(0, UserDefaults.standard.integer(forKey: "demoProject")), DemoData.projects.count - 1)
            router.open(DemoData.projects[index])
        }
    }

    public static func register(on server: DemoServer = .shared) {
        let state = State()
        for var project in DemoData.projects {
            project.repositoryFullName = "d1v-apps/" + project.name.lowercased().replacingOccurrences(of: " ", with: "-")
            project.repositoryDefaultBranch = "main"
            project.workspaceCurrentBranch = "dev"
            if project.id == "demo-1" || project.id == "demo-3" { project.analyticsId = "site-\(project.id)" }
            state.projects[project.id] = project
        }

        @Sendable func project(_ request: DemoRequest) throws -> Project {
            let id = request.params["id"] ?? request.params["pid"] ?? ""
            guard let project = state.projects[id] else {
                throw APIError.business(code: 40400, message: "Project not found")
            }
            return project
        }

        // MARK: Project

        server.register(.get, "/api/projects/{id}") { request in
            try state.locked { _ in json(try project(request)) }
        }
        server.register(.put, "/api/projects/{id}") { request in
            try state.locked { state in
                var updated = try project(request)
                if let name = request.body?["project_name"]?.stringValue { updated.name = name }
                if let summary = request.body?["project_description"]?.stringValue { updated.summary = summary }
                if let emoji = request.body?["emoji"]?.stringValue { updated.emoji = emoji.isEmpty ? nil : emoji }
                updated.updatedAt = ISO8601DateFormatter().string(from: Date())
                state.projects[updated.id] = updated
                return json(updated)
            }
        }
        server.register(.post, "/api/projects/{id}/transfer") { request in
            let email = request.body?["target_email"]?.stringValue ?? ""
            if email.lowercased() == DemoData.user.email?.lowercased() {
                throw APIError.business(code: 400, message: "You already own this project.")
            }
            return ["transfer_request": ["status": "pending", "target_email": .string(email)]]
        }

        // MARK: Deployments

        @Sendable func deployments(_ state: State, _ id: String) -> [JSONValue] {
            if let existing = state.deployments[id] { return existing }
            let seeded = (state.projects[id]?.preferredPreviewURL == nil && state.projects[id]?.productionURL == nil) ? [] : seedDeployments
            state.deployments[id] = seeded
            return seeded
        }

        server.register(.get, "/api/deployment/{pid}/deployments") { request in
            state.locked { state in
                let list = deployments(state, request.params["pid"] ?? "")
                return ["deployments": .array(list), "total": .number(Double(list.count))]
            }
        }
        server.register(.get, "/api/deployment/logs/{id}") { request in
            let id = request.params["id"] ?? ""
            let failed = id.hasSuffix("failed")
            return ["build_log": .string(failed ? failedLog : buildLog), "from_cache": false, "build_duration_seconds": failed ? 21 : 47]
        }
        server.register(.post, "/api/deployment/{pid}/preview") { request in
            if UserDefaults.standard.bool(forKey: "demoWorkspaceExhausted") {
                throw APIError.workspaceHoursExhausted(message: "Cloud workspace hours for this month are used up.")
            }
            return state.locked { state in
                let id = request.params["pid"] ?? ""
                state.previewPolls[id] = 0
                state.nextId += 1
                var list = deployments(state, id)
                list.insert([
                    "id": .string("dep-\(state.nextId)"), "status": "building", "environment": "preview",
                    "created_at": ago(0), "git_branch": "dev", "git_commit_sha": "9f3c2ab41d7e",
                    "git_commit_message": "Add gift message field to checkout",
                    "vercel_deployment_id": .string("dpl_new\(state.nextId)"),
                ], at: 0)
                state.deployments[id] = list
                return ["success": true, "message": "Preview deployment accepted"]
            }
        }
        server.register(.get, "/api/deployment/{pid}/preview/status") { request in
            state.locked { state in
                let id = request.params["pid"] ?? ""
                let polls = (state.previewPolls[id] ?? 99) + 1
                state.previewPolls[id] = polls
                switch polls {
                case 1: return ["success": false, "message": "deployment state: QUEUED"]
                case 2...4: return ["success": false, "message": "deployment state: BUILDING"]
                default:
                    if var list = state.deployments[id], case .object(var first)? = list.first, first["status"] == "building" {
                        first["status"] = "success"
                        first["vercel_deployment_url"] = "https://bloom-preview.d1v.app"
                        list[0] = .object(first)
                        state.deployments[id] = list
                    }
                    return ["success": true, "message": "deployment state: READY", "production_url": "https://bloom-preview.d1v.app"]
                }
            }
        }
        server.register(.get, "/api/deployment/{pid}/release-preflight") { request in
            let live = state.locked { $0.projects[request.params["pid"] ?? ""]?.isLive ?? false }
            return [
                "first_release": .bool(!live), "mode": "isolated",
                "database": [
                    "dev_status": "ready", "prod_status": live ? "ready" : "not_created",
                    "prod_project_name": "bloom-florist-prod", "copies_data": false, "can_copy_development_data": .bool(!live),
                ],
                "variables": [
                    ["key": "STRIPE_SECRET_KEY", "description": "Stripe API key for checkout", "is_sensitive": true, "source": "user",
                     "value_preview": "sk_***Nabc", "prod_configured": .bool(live), "recommended_action": "set_prod"],
                    ["key": "RESEND_API_KEY", "description": "Order confirmation emails", "is_sensitive": true, "source": "platform",
                     "value_preview": "re_***9xYz", "prod_configured": false, "recommended_action": "reuse_dev"],
                    ["key": "PUBLIC_SITE_URL", "description": nil, "is_sensitive": false, "source": "user",
                     "value_preview": "htt***app", "prod_configured": false, "recommended_action": "set_prod"],
                ],
            ]
        }

        @Sendable func releaseState(_ state: State) -> JSONValue {
            let copies = state.releaseRequest?["copy_development_data"]?.boolValue ?? false
            let phases = ["preflight", "provisioning_database", "validating_schema", "copying_development_data",
                          "merging_code", "syncing_environment", "deploying", "verifying", "completed"]
                .filter { copies || $0 != "copying_development_data" }
            let failAt = phases.firstIndex(of: "validating_schema") ?? 2
            let shouldFail = UserDefaults.standard.bool(forKey: "demoReleaseFail") && !state.releaseFailedOnce
            var base: [String: JSONValue] = [
                "release_id": "rel-demo", "first_release": true, "copy_development_data": .bool(copies), "commit_sha": "9f3c2ab41d7e",
            ]
            if shouldFail, state.releaseTicks >= failAt {
                base["status"] = "failed"
                base["phase"] = "validating_schema"
                base["error_code"] = "schema_migration_required"
                base["error_message"] = "schema_migration_required: production schema is behind"
            } else if state.releaseTicks >= phases.count - 1 {
                base["status"] = "succeeded"
                base["phase"] = "completed"
                base["production_url"] = "https://bloomflorist.example.com"
            } else {
                base["status"] = "running"
                base["phase"] = .string(phases[state.releaseTicks])
            }
            return .object(base)
        }

        server.register(.post, "/api/deployment/{pid}/releases") { request in
            state.locked { state in
                state.releaseTicks = 0
                state.releaseRequest = request.body
                return releaseState(state)
            }
        }
        server.register(.get, "/api/deployment/{pid}/releases/{rid}") { request in
            state.locked { state in
                state.releaseTicks += 1
                let current = releaseState(state)
                if current["status"] == "succeeded", var project = state.projects[request.params["pid"] ?? ""], !project.isLive {
                    project.vercelProdDomain = "bloomflorist.example.com"
                    state.projects[project.id] = project
                }
                return current
            }
        }
        server.register(.post, "/api/deployment/{pid}/releases/{rid}/retry") { _ in
            state.locked { state in
                state.releaseFailedOnce = true
                return releaseState(state)
            }
        }

        // MARK: Environment variables

        @Sendable func scope(_ request: DemoRequest) -> String { request.query["environment"] == "prod" ? "prod" : "dev" }

        @Sendable func masked(_ variable: JSONValue) -> JSONValue {
            guard case .object(var fields) = variable else { return variable }
            let value = fields["value"]?.stringValue ?? ""
            fields["value_preview"] = .string(value.count > 6 ? "\(value.prefix(3))***\(value.suffix(3))" : "***")
            fields["value"] = "***"
            return .object(fields)
        }

        server.register(.get, "/api/projects/{pid}/env-vars") { request in
            state.locked { state in
                let key = scope(request)
                let list = state.envVars[key] ?? []
                let showValues = request.query["show_values"] == "true" && key == "dev"
                return .array(showValues ? list.map { variable in
                    guard case .object(var fields) = variable else { return variable }
                    fields["value_preview"] = masked(variable)["value_preview"] ?? "***"
                    return .object(fields)
                } : list.map(masked))
            }
        }
        server.register(.post, "/api/projects/{pid}/env-vars") { request in
            try state.locked { state in
                let key = scope(request)
                let name = (request.body?["key"]?.stringValue ?? "").uppercased()
                if (state.envVars[key] ?? []).contains(where: { $0["key"]?.stringValue == name }) {
                    throw APIError.business(code: 400, message: "A variable named \(name) already exists.")
                }
                state.nextId += 1
                let created: JSONValue = [
                    "id": .number(Double(state.nextId)), "key": .string(name), "value": request.body?["value"] ?? "",
                    "description": request.body?["description"] ?? .null, "is_sensitive": request.body?["is_sensitive"] ?? true,
                    "environment": .string(key), "source": "user", "is_locked": false, "updated_at": ago(0),
                ]
                state.envVars[key, default: []].append(created)
                return masked(created)
            }
        }
        server.register(.patch, "/api/projects/{pid}/env-vars/{vid}") { request in
            try state.locked { state in
                let key = scope(request)
                let id = Int(request.params["vid"] ?? "")
                guard let index = (state.envVars[key] ?? []).firstIndex(where: { $0["id"]?.intValue == id }),
                      case .object(var fields) = state.envVars[key]![index] else {
                    throw APIError.business(code: 404, message: "Variable not found")
                }
                if fields["is_locked"] == true { throw APIError.business(code: 409, message: "This variable is managed by D1V.") }
                for name in ["value", "description", "is_sensitive"] {
                    if let value = request.body?[name], value != .null { fields[name] = value }
                }
                fields["updated_at"] = ago(0)
                state.envVars[key]![index] = .object(fields)
                return masked(.object(fields))
            }
        }
        server.register(.delete, "/api/projects/{pid}/env-vars/{vid}") { request in
            state.locked { state in
                let id = Int(request.params["vid"] ?? "")
                state.envVars[scope(request)]?.removeAll { $0["id"]?.intValue == id }
                return ["message": "deleted"]
            }
        }
        server.register(.get, "/api/projects/{pid}/env-vars/export") { request in
            state.locked { state in
                let text = (state.envVars["dev"] ?? [])
                    .map { "\($0["key"]?.stringValue ?? "")=\($0["value"]?.stringValue ?? "")" }
                    .joined(separator: "\n")
                return ["content": .string(text + "\n"), "filename": .string("\(request.params["pid"] ?? "project").env")]
            }
        }
        server.register(.post, "/api/projects/{pid}/env-vars/batch-import") { request in
            state.locked { state in
                let key = scope(request)
                let overwrite = request.body?["overwrite"]?.boolValue ?? false
                var created = 0, updated = 0, skipped = 0
                let entries = DotEnv.parse(request.body?["env_content"]?.stringValue ?? "")
                for entry in entries {
                    if let index = (state.envVars[key] ?? []).firstIndex(where: { $0["key"]?.stringValue == entry.key }) {
                        guard overwrite, case .object(var fields) = state.envVars[key]![index] else { skipped += 1; continue }
                        fields["value"] = .string(entry.value)
                        state.envVars[key]![index] = .object(fields)
                        updated += 1
                    } else {
                        state.nextId += 1
                        state.envVars[key, default: []].append([
                            "id": .number(Double(state.nextId)), "key": .string(entry.key), "value": .string(entry.value),
                            "is_sensitive": true, "environment": .string(key), "source": "user", "is_locked": false,
                        ])
                        created += 1
                    }
                }
                return ["message": "ok", "created": .number(Double(created)), "updated": .number(Double(updated)),
                        "skipped": .number(Double(skipped)), "total": .number(Double(entries.count))]
            }
        }
        server.register(.post, "/api/projects/{pid}/env-vars/sync-vercel") { _ in
            ["message": "synced", "dev_local_env_count": 5, "prod_local_env_count": 2, "dev_up_to_date": true, "prod_up_to_date": true]
        }

        // MARK: Domains

        server.register(.get, "/api/deployment/{pid}/domains") { request in
            state.locked { state in
                let live = state.projects[request.params["pid"] ?? ""]?.isLive ?? false
                return ["platform_domain": "bloom-florist.d1v.app", "domains": .array(live ? state.domains : [])]
            }
        }
        server.register(.post, "/api/deployment/{pid}/domains") { request in
            try state.locked { state in
                let name = request.body?["domain"]?.stringValue ?? ""
                if state.domains.contains(where: { $0["domain"]?.stringValue == name }) {
                    throw APIError.business(code: 409, message: "This domain is already linked to a project.")
                }
                state.nextId += 1
                let created: JSONValue = [
                    "id": .number(Double(state.nextId)), "domain": .string(name), "status": "pending_dns", "is_primary": false,
                    "created_at": ago(0),
                    "verification": [["type": "CNAME", "domain": .string(name), "value": "cname.d1v-dns.com", "purpose": "routing"]],
                ]
                state.domains.append(created)
                return created
            }
        }
        server.register(.post, "/api/deployment/{pid}/domains/{did}/verify") { request in
            try state.locked { state in
                let id = Int(request.params["did"] ?? "")
                guard let index = state.domains.firstIndex(where: { $0["id"]?.intValue == id }),
                      case .object(var fields) = state.domains[index] else {
                    throw APIError.business(code: 404, message: "Domain not found")
                }
                fields["status"] = "verified"
                fields["verified_at"] = ago(0)
                fields["error_message"] = nil
                state.domains[index] = .object(fields)
                return .object(fields)
            }
        }
        server.register(.delete, "/api/deployment/{pid}/domains/{did}") { request in
            state.locked { state in
                let id = Int(request.params["did"] ?? "")
                state.domains.removeAll { $0["id"]?.intValue == id }
                return nil
            }
        }

        // MARK: Database

        server.register(.post, "/api/projects/{pid}/integrations/activate-database") { request in
            try state.locked { state in
                var updated = try project(request)
                updated.databaseId = "77"
                state.projects[updated.id] = updated
                return ["project": json(updated), "message": "Database activated successfully"]
            }
        }
        server.register(.get, "/api/projects/{pid}/db/schema") { _ in
            state.locked { state in
                func table(_ name: String, _ columns: JSONValue) -> JSONValue {
                    ["schema": "public", "name": .string(name), "kind": "BASE TABLE", "columns": columns, "primary_key": ["id"],
                     "foreign_keys": [], "row_count": .number(Double(state.rows[name]?.count ?? 0))]
                }
                return ["default_schema": "public", "tables": [
                    table("customers", customerColumns), table("orders", orderColumns), table("products", productColumns),
                ]]
            }
        }
        server.register(.get, "/api/projects/{pid}/db/tables/{schema}/{table}/rows") { request in
            state.locked { state in
                let all = state.rows[request.params["table"] ?? ""] ?? []
                let offset = Int(request.query["offset"] ?? "") ?? 0
                let limit = Int(request.query["limit"] ?? "") ?? 50
                return .array(all.dropFirst(offset).prefix(limit).map(JSONValue.object))
            }
        }

        @Sendable func matches(_ row: [String: JSONValue], _ conditions: JSONValue?) -> Bool {
            guard case .object(let conditions)? = conditions, !conditions.isEmpty else { return false }
            return conditions.allSatisfy { row[$0.key] == $0.value }
        }

        server.register(.post, "/api/projects/{pid}/db/tables/{schema}/{table}/rows") { request in
            state.locked { state in
                let name = request.params["table"] ?? ""
                guard case .object(var values)? = request.body?["values"] else { return ["affected": 0] }
                if values["id"] == nil {
                    let top = (state.rows[name] ?? []).compactMap { $0["id"]?.intValue }.max() ?? 0
                    values["id"] = .number(Double(top + 1))
                }
                for column in ["created_at", "placed_at"] where values[column] == nil && state.rows[name]?.first?[column] != nil {
                    values[column] = ago(0)
                }
                state.rows[name, default: []].insert(values, at: 0)
                return ["affected": 1]
            }
        }
        server.register(.patch, "/api/projects/{pid}/db/tables/{schema}/{table}/rows") { request in
            state.locked { state in
                let name = request.params["table"] ?? ""
                guard case .object(let values)? = request.body?["values"] else { return ["affected": 0] }
                var affected = 0
                for index in (state.rows[name] ?? []).indices where matches(state.rows[name]![index], request.body?["where"]) {
                    state.rows[name]![index].merge(values) { _, new in new }
                    affected += 1
                }
                return ["affected": .number(Double(affected))]
            }
        }
        server.register(.post, "/api/projects/{pid}/db/tables/{schema}/{table}/rows/delete") { request in
            state.locked { state in
                let name = request.params["table"] ?? ""
                let before = state.rows[name]?.count ?? 0
                state.rows[name]?.removeAll { matches($0, request.body?["where"]) }
                return ["affected": .number(Double(before - (state.rows[name]?.count ?? 0)))]
            }
        }
        server.register(.get, "/api/projects/{pid}/db/branches") { request in
            request.query["environment"] == "prod"
                ? [["id": "br-prod-main", "name": "main", "parent_id": nil, "primary": true]]
                : [["id": "br-main", "name": "main", "parent_id": nil, "primary": true],
                   ["id": "br-dev", "name": "dev", "parent_id": "br-main", "primary": false]]
        }
        server.register(.get, "/api/projects/db/neon-usage") { _ in
            ["granularity": "daily", "projects": .array(DemoData.projects.map { project in
                ["project_id": .string(project.id), "status": "active",
                 "totals": ["compute_unit_seconds": 15_480, "public_network_transfer_bytes": 268_435_456, "private_network_transfer_bytes": 0]]
            })]
        }

        // MARK: Analytics

        server.register(.post, "/api/analytics/{pid}/init") { request in
            try state.locked { state in
                var updated = try project(request)
                updated.analyticsId = "site-\(updated.id)"
                state.projects[updated.id] = updated
                return ["analytics_id": .string(updated.analyticsId ?? ""), "message": "ok"]
            }
        }
        server.register(.get, "/api/analytics/data/{pid}/website/active") { _ in
            ["visitors": .number(Double(7 + Int(Date().timeIntervalSince1970 / 15) % 5))]
        }
        server.register(.get, "/api/analytics/data/{pid}/pageviews") { request in
            let start = (Double(request.query["startAt"] ?? "") ?? 0) / 1000
            let end = (Double(request.query["endAt"] ?? "") ?? 0) / 1000
            let hourly = request.query["unit"] == "hour"
            let step: Double = hourly ? 3600 : 86_400
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.timeZone = TimeZone(identifier: request.query["timezone"] ?? "UTC") ?? .current
            formatter.dateFormat = hourly ? "yyyy-MM-dd HH:00:00" : "yyyy-MM-dd 00:00:00"
            var views: [JSONValue] = []
            var sessions: [JSONValue] = []
            var index = 0
            var time = start + step
            while time <= end + 1 {
                let x = JSONValue.string(formatter.string(from: Date(timeIntervalSince1970: time)))
                // A weekly rhythm with a gentle upward trend; the same input always gives the same curve.
                let wave = 1 + 0.45 * sin(Double(index) * (hourly ? 0.55 : 0.9)) + 0.25 * cos(Double(index) * 0.37)
                let base = (hourly ? 34.0 : 410.0) * wave * (1 + Double(index) * (hourly ? 0.01 : 0.012))
                views.append(["x": x, "y": .number(max(3, base.rounded()))])
                sessions.append(["x": x, "y": .number(max(1, (base * 0.38).rounded()))])
                index += 1
                time += step
            }
            return ["pageviews": .array(views), "sessions": .array(sessions)]
        }
        server.register(.get, "/api/analytics/data/{pid}/metrics") { request in
            let scale = max(1, ((Double(request.query["endAt"] ?? "") ?? 0) - (Double(request.query["startAt"] ?? "") ?? 0)) / 86_400_000)
            let data: [(String, Double)]
            switch request.query["type"] {
            case "referrer":
                data = [("google.com", 118), ("instagram.com", 76), ("", 61), ("pinterest.com", 33), ("maps.apple.com", 21), ("chatgpt.com", 12)]
            case "country":
                data = [("US", 164), ("GB", 58), ("DE", 41), ("CN", 37), ("JP", 22), ("BR", 14)]
            default:
                data = [("/", 182), ("/bouquets", 131), ("/bouquets/spring-mix", 74), ("/delivery", 52), ("/checkout", 39), ("/about", 18)]
            }
            return .array(data.map { ["x": .string($0.0), "y": .number(($0.1 * scale / 7).rounded(.up))] })
        }

        // MARK: Storage

        server.register(.get, "/api/projects/{pid}/integrations/storage-status") { request in
            state.locked { state in
                let enabled = state.storageEnabled.contains(request.params["pid"] ?? "")
                let usage: JSONValue = ["storedBytes": 48_234_112, "downloadBytes": 312_475_648, "writeOps": 214, "readOps": 9_840]
                return [
                    "enabled": .bool(enabled), "provisioned": .bool(enabled), "writable": .bool(enabled),
                    "usage": enabled ? usage : .null,
                    "issues": [],
                ]
            }
        }
        server.register(.get, "/api/projects/{pid}/integrations/storage-files") { request in
            state.locked { state in
                ["files": .array(state.storageEnabled.contains(request.params["pid"] ?? "") ? state.files : [])]
            }
        }
        server.register(.post, "/api/projects/{pid}/integrations/ensure") { request in
            state.locked { state in
                if request.body?["storage"] == true { state.storageEnabled.insert(request.params["pid"] ?? "") }
                return ["errors": []]
            }
        }
        server.register(.delete, "/api/projects/{pid}/integrations/storage-files/{fid}") { request in
            state.locked { state in
                state.files.removeAll { $0["id"]?.stringValue == request.params["fid"] }
                return ["deleted": true]
            }
        }
        server.register(.get, "/api/projects/{pid}/integrations/storage-files/{fid}") { _ in "demo file contents" }

        // MARK: Payments

        server.register(.post, "/api/projects/{pid}/integrations/activate-pay") { request in
            try state.locked { state in
                var updated = try project(request)
                updated.payId = "pay_\(updated.id)"
                state.projects[updated.id] = updated
                return ["project": json(updated), "message": "ok"]
            }
        }
        server.register(.get, "/api/projects/{pid}/pay/products") { _ in
            [
                ["id": "prod_1", "name": "Spring Mix Bouquet", "description": "Seasonal stems, hand tied.", "active": true,
                 "prices": [["amount": "48.00", "currency": "usd", "interval": nil, "active": true]]],
                ["id": "prod_2", "name": "Weekly Flower Subscription", "description": "A fresh bouquet every Friday.", "active": true,
                 "prices": [["amount": "39.00", "currency": "usd", "interval": "week", "active": true]]],
                ["id": "prod_3", "name": "Wedding Consultation", "description": nil, "active": false,
                 "prices": [["amount": "120.00", "currency": "usd", "interval": nil, "active": true]]],
            ]
        }
        server.register(.get, "/api/projects/{pid}/pay/transactions") { _ in
            let entries: [(String, String, String, String, Double)] = [
                ("48.00", "succeeded", "mia.chen@example.com", "Spring Mix Bouquet", 2),
                ("39.00", "succeeded", "oliver.b@example.com", "Weekly Flower Subscription", 9),
                ("48.00", "pending", "sam@example.com", "Spring Mix Bouquet", 20),
                ("120.00", "failed", "priya.k@example.com", "Wedding Consultation", 31),
                ("39.00", "succeeded", "lena@example.com", "Weekly Flower Subscription", 54),
            ]
            return .array(entries.enumerated().map { index, entry in
                ["id": .string("txn_\(index)"), "amount": .string(entry.0), "currency": "usd", "status": .string(entry.1),
                 "customerEmail": .string(entry.2), "product": ["name": .string(entry.3)], "createdAt": ago(entry.4)]
            })
        }
        server.register(.get, "/api/projects/{pid}/pay/dashboard/metrics") { _ in
            ["totalRevenue": .number(1846.5), "activeUsers": 37, "totalProducts": 3, "pendingWithdrawals": 420]
        }
        server.register(.get, "/api/projects/{pid}/pay/dashboard/revenue") { _ in
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.timeZone = TimeZone(identifier: "UTC")
            formatter.dateFormat = "yyyy-MM-dd"
            return .array((0..<30).map { day in
                let date = Date().addingTimeInterval(Double(day - 29) * 86_400)
                let revenue = max(0, 62 + 48 * sin(Double(day) * 0.8) + Double(day % 7 == 5 ? 90 : 0))
                return ["date": .string(formatter.string(from: date)), "revenue": .number(revenue.rounded())]
            })
        }

        // MARK: Repository

        server.register(.get, "/api/github-ops/{pid}/branches") { _ in
            [["name": "main", "protected": true, "commit": ["sha": "4b1d9e07aa21"]],
             ["name": "dev", "protected": false, "commit": ["sha": "9f3c2ab41d7e"]]]
        }
        server.register(.get, "/api/github-ops/{pid}/commits") { request in
            let onMain = request.query["branch"] == "main"
            let entries: [(String, String, String, Double)] = [
                ("9f3c2ab41d7e", "Add gift message field to checkout\n\nCustomers can attach a short note to their order. The note is printed on the delivery card.", "D1V", 0.4),
                ("c71e55d0b3f2", "Show same-day delivery slots on product page", "D1V", 5),
                ("4b1d9e07aa21", "Fix total rounding for mixed bouquets", "Avery", 26),
                ("0a9e3f1c77d4", "Add order confirmation email", "D1V", 49),
                ("e2d4c6a8b0f1", "Initial storefront from template", "D1V", 900),
            ]
            return .array(entries.dropFirst(onMain ? 2 : 0).map { entry in
                ["sha": .string(entry.0), "message": .string(entry.1), "author": ["name": .string(entry.2), "date": ago(entry.3)],
                 "url": .string("https://github.com/d1v-apps/bloom-florist/commit/\(entry.0)"), "stats": nil]
            })
        }
        server.register(.get, "/api/github-ops/{pid}/commits/{sha}/diff") { request in
            [
                "sha": .string(request.params["sha"] ?? ""), "message": "Add gift message field to checkout",
                "stats": ["additions": 23, "deletions": 4, "total": 27],
                "files": [
                    ["filename": "app/routes/checkout.tsx", "status": "modified", "additions": 14, "deletions": 3, "patch": .string(checkoutPatch)],
                    ["filename": "app/db/schema.ts", "status": "modified", "additions": 1, "deletions": 0, "patch": .string(schemaPatch)],
                    ["filename": "app/components/GiftNote.tsx", "status": "added", "additions": 8, "deletions": 1, "patch": .string(giftNotePatch)],
                    ["filename": "public/images/card.png", "status": "added", "additions": 0, "deletions": 0],
                ],
            ]
        }
    }

    // MARK: - Seeds

    private static let seedDeployments: [JSONValue] = [
        ["id": "dep-1", "status": "success", "environment": "preview", "created_at": ago(0.5), "git_branch": "dev",
         "git_commit_sha": "c71e55d0b3f2", "git_commit_message": "Show same-day delivery slots on product page",
         "vercel_deployment_id": "dpl_a1", "vercel_deployment_url": "https://bloom-preview.d1v.app", "deployment_duration_seconds": 47],
        ["id": "dep-2", "status": "success", "environment": "production", "created_at": ago(26), "git_branch": "main",
         "git_commit_sha": "4b1d9e07aa21", "git_commit_message": "Fix total rounding for mixed bouquets",
         "vercel_deployment_id": "dpl_b2", "vercel_deployment_url": "https://bloomflorist.example.com", "deployment_duration_seconds": 52],
        ["id": "dep-3", "status": "failed", "environment": "preview", "created_at": ago(27), "git_branch": "dev",
         "git_commit_sha": "77aa01c2d9e3", "git_commit_message": "Try new bundle splitting config",
         "vercel_deployment_id": "dpl_c3_failed", "error_message": "Build failed: Cannot find module './slots'"],
        ["id": "dep-4", "status": "success", "environment": "preview", "created_at": ago(49), "git_branch": "dev",
         "git_commit_sha": "0a9e3f1c77d4", "git_commit_message": "Add order confirmation email",
         "vercel_deployment_id": "dpl_d4", "vercel_deployment_url": "https://bloom-preview.d1v.app", "deployment_duration_seconds": 44],
        ["id": "dep-5", "status": "cancelled", "environment": "preview", "created_at": ago(120), "git_branch": "dev",
         "git_commit_sha": "5d2f8e1b6c90", "git_commit_message": "Experiment with hero video"],
        ["id": "dep-6", "status": "success", "environment": "production", "created_at": ago(300), "git_branch": "main",
         "git_commit_sha": "e2d4c6a8b0f1", "git_commit_message": "Initial storefront from template",
         "vercel_deployment_id": "dpl_e6", "vercel_deployment_url": "https://bloomflorist.example.com", "deployment_duration_seconds": 61],
    ]

    private static let buildLog = """
    Cloning github.com/d1v-apps/bloom-florist (Branch: dev, Commit: c71e55d)
    Cloning completed: 412.000ms
    Restored build cache from previous deployment
    Running "vercel build"
    Detected Next.js version: 15.1.0
    Installing dependencies...
    added 3 packages in 2s
    Running "npm run build"
    > bloom-florist@0.1.0 build
    > next build
       ▲ Next.js 15.1.0
       Creating an optimized production build ...
     ✓ Compiled successfully
       Linting and checking validity of types ...
    warn  - ./app/routes/checkout.tsx:41:9  'unused' is assigned a value but never used.
       Collecting page data ...
       Generating static pages (0/12) ...
     ✓ Generating static pages (12/12)
       Finalizing page optimization ...
    Route (app)                              Size     First Load JS
    ┌ ○ /                                    5.2 kB         112 kB
    ├ ○ /bouquets                            3.1 kB         109 kB
    ├ ● /bouquets/[slug]                     4.4 kB         111 kB
    ├ ○ /checkout                            7.9 kB         118 kB
    └ ○ /delivery                            1.2 kB         101 kB
    Build Completed in /vercel/output [39s]
    Deploying outputs...
    Deployment completed
    Uploading build cache [84.21 MB]...
    Build cache uploaded: 1.914s
    """

    private static let failedLog = """
    Cloning github.com/d1v-apps/bloom-florist (Branch: dev, Commit: 77aa01c)
    Running "vercel build"
    Installing dependencies...
    Running "npm run build"
    > next build
       Creating an optimized production build ...
    Failed to compile.
    ./app/routes/product.tsx
    Module not found: Error: Cannot find module './slots'
    > Build failed because of webpack errors
    Error: Command "npm run build" exited with 1
    """

    private static let devVariables: [JSONValue] = [
        ["id": 1, "key": "DATABASE_URL", "value": "postgres://demo:demo@db.example.com/bloom_dev", "description": "Connection string for the project database",
         "is_sensitive": true, "environment": "dev", "source": "platform", "is_locked": true, "updated_at": ago(900)],
        ["id": 2, "key": "STRIPE_SECRET_KEY", "value": "sk_demo_development_value", "description": "Stripe API key for checkout",
         "is_sensitive": true, "environment": "dev", "source": "user", "is_locked": false, "updated_at": ago(120)],
        ["id": 3, "key": "RESEND_API_KEY", "value": "re_demo_9xYz12345", "description": "Order confirmation emails",
         "is_sensitive": true, "environment": "dev", "source": "user", "is_locked": false, "updated_at": ago(49)],
        ["id": 4, "key": "PUBLIC_SITE_URL", "value": "https://bloom-preview.d1v.app", "description": nil,
         "is_sensitive": false, "environment": "dev", "source": "user", "is_locked": false, "updated_at": ago(48)],
        ["id": 5, "key": "DELIVERY_CUTOFF_HOUR", "value": "14", "description": "Last hour for same-day delivery",
         "is_sensitive": false, "environment": "dev", "source": "user", "is_locked": false, "updated_at": ago(5)],
    ]

    private static let prodVariables: [JSONValue] = [
        ["id": 101, "key": "DATABASE_URL", "value": "postgres://demo:demo@db.example.com/bloom", "description": "Connection string for the production database",
         "is_sensitive": true, "environment": "prod", "source": "platform", "is_locked": true, "updated_at": ago(300)],
        ["id": 102, "key": "STRIPE_SECRET_KEY", "value": "sk_demo_production_value", "description": "Stripe API key for checkout",
         "is_sensitive": true, "environment": "prod", "source": "user", "is_locked": false, "updated_at": ago(300)],
    ]

    private static let seedDomains: [JSONValue] = [
        ["id": 11, "domain": "bloomflorist.example.com", "status": "verified", "is_primary": true, "created_at": ago(300),
         "verified_at": ago(299), "verification": [["type": "A", "domain": "bloomflorist.example.com", "value": "76.76.21.21", "purpose": "routing"]]],
        ["id": 12, "domain": "shop.bloomflorist.example.com", "status": "pending_dns", "is_primary": false, "created_at": ago(2),
         "error_message": "DNS record not found yet",
         "verification": [
            ["type": "CNAME", "domain": "shop.bloomflorist.example.com", "value": "cname.d1v-dns.com", "purpose": "routing"],
            ["type": "TXT", "domain": "_verify.bloomflorist.example.com", "value": "d1v-domain-verify=8c1f0e2a", "purpose": "ownership"],
         ]],
    ]

    private static let customerColumns: JSONValue = [
        ["name": "id", "data_type": "integer", "is_nullable": false, "default": "nextval('customers_id_seq')", "is_primary_key": true],
        ["name": "name", "data_type": "text", "is_nullable": false, "is_primary_key": false],
        ["name": "email", "data_type": "text", "is_nullable": false, "is_primary_key": false],
        ["name": "vip", "data_type": "boolean", "is_nullable": false, "default": "false", "is_primary_key": false],
        ["name": "created_at", "data_type": "timestamp with time zone", "is_nullable": false, "default": "now()", "is_primary_key": false],
    ]

    private static let orderColumns: JSONValue = [
        ["name": "id", "data_type": "integer", "is_nullable": false, "default": "nextval('orders_id_seq')", "is_primary_key": true],
        ["name": "customer_id", "data_type": "integer", "is_nullable": false, "is_primary_key": false],
        ["name": "total", "data_type": "numeric", "is_nullable": false, "is_primary_key": false],
        ["name": "status", "data_type": "text", "is_nullable": false, "default": "'pending'", "is_primary_key": false],
        ["name": "gift_note", "data_type": "text", "is_nullable": true, "is_primary_key": false],
        ["name": "placed_at", "data_type": "timestamp with time zone", "is_nullable": false, "default": "now()", "is_primary_key": false],
    ]

    private static let productColumns: JSONValue = [
        ["name": "id", "data_type": "integer", "is_nullable": false, "default": "nextval('products_id_seq')", "is_primary_key": true],
        ["name": "name", "data_type": "text", "is_nullable": false, "is_primary_key": false],
        ["name": "price", "data_type": "numeric", "is_nullable": false, "is_primary_key": false],
        ["name": "in_stock", "data_type": "boolean", "is_nullable": false, "default": "true", "is_primary_key": false],
        ["name": "tags", "data_type": "jsonb", "is_nullable": true, "is_primary_key": false],
    ]

    private static let seedRows: [String: [[String: JSONValue]]] = {
        let names = ["Mia Chen", "Oliver Brandt", "Sam Rivera", "Priya Kapoor", "Lena Fischer", "Noah Tanaka", "Ava Rossi", "Leo Martin"]
        let customers: [[String: JSONValue]] = names.enumerated().map { index, name in
            let email = name.lowercased().replacingOccurrences(of: " ", with: ".") + "@example.com"
            var row: [String: JSONValue] = [:]
            row["id"] = .number(Double(index + 1))
            row["name"] = .string(name)
            row["email"] = .string(email)
            row["vip"] = .bool(index % 3 == 0)
            row["created_at"] = ago(Double(900 - index * 70))
            return row
        }
        let statuses = ["delivered", "delivered", "out_for_delivery", "pending", "cancelled"]
        let notes: [JSONValue] = ["Happy birthday, Mum!", nil, nil, "Congratulations on the new home", nil, "Thank you for everything"]
        let orders: [[String: JSONValue]] = (0..<120).map { index in
            let cents = 2800 + (index * 37) % 9500
            var row: [String: JSONValue] = [:]
            row["id"] = .number(Double(1120 - index))
            row["customer_id"] = .number(Double(index % names.count + 1))
            row["total"] = .number(Double(cents) / 100)
            row["status"] = .string(statuses[index % statuses.count])
            row["gift_note"] = notes[index % notes.count]
            row["placed_at"] = ago(Double(index) * 3.5 + 1)
            return row
        }
        let products: [[String: JSONValue]] = [
            ["id": 1, "name": "Spring Mix Bouquet", "price": 48, "in_stock": true, "tags": ["seasonal", "bestseller"]],
            ["id": 2, "name": "White Peony Bundle", "price": .number(64.5), "in_stock": true, "tags": ["peony"]],
            ["id": 3, "name": "Dried Lavender Wreath", "price": 39, "in_stock": false, "tags": nil],
            ["id": 4, "name": "Sunflower Dozen", "price": 32, "in_stock": true, "tags": ["summer"]],
        ]
        return ["customers": customers, "orders": orders, "products": products]
    }()

    private static let seedFiles: [JSONValue] = [
        ["id": "file_1", "name": "spring-mix-hero.jpg", "size": 1_842_113, "mimeType": "image/jpeg", "visibility": "public", "createdAt": ago(3)],
        ["id": "file_2", "name": "peony-bundle.jpg", "size": 1_204_887, "mimeType": "image/jpeg", "visibility": "public", "createdAt": ago(30)],
        ["id": "file_3", "name": "care-guide.pdf", "size": 412_004, "mimeType": "application/pdf", "visibility": "public", "createdAt": ago(75)],
        ["id": "file_4", "name": "wholesale-prices-2026.csv", "size": 18_322, "mimeType": "text/csv", "visibility": "private", "createdAt": ago(200)],
        ["id": "file_5", "name": "shop-tour.mp4", "size": 38_402_551, "mimeType": "video/mp4", "visibility": "public", "createdAt": ago(410)],
    ]

    private static let checkoutPatch = """
    @@ -38,9 +38,20 @@ export default function Checkout() {
       const [slot, setSlot] = useState<string | null>(null);
    -  const unused = 1;
    +  const [giftNote, setGiftNote] = useState("");

       return (
         <Form method="post" className="checkout">
           <DeliverySlots value={slot} onChange={setSlot} />
    +      <GiftNote
    +        value={giftNote}
    +        maxLength={140}
    +        onChange={setGiftNote}
    +      />
    +      <input type="hidden" name="giftNote" value={giftNote} />
    -      <button type="submit">Pay</button>
    +      <button type="submit" disabled={!slot}>
    +        Pay {formatMoney(total)}
    +      </button>
         </Form>
       );
    """

    private static let schemaPatch = """
    @@ -21,6 +21,7 @@ export const orders = pgTable("orders", {
       total: numeric("total").notNull(),
       status: text("status").notNull().default("pending"),
    +  giftNote: text("gift_note"),
       placedAt: timestamp("placed_at", { withTimezone: true }).notNull().defaultNow(),
     });
    """

    private static let giftNotePatch = """
    @@ -0,0 +1,8 @@
    +export function GiftNote({ value, maxLength, onChange }: Props) {
    +  return (
    +    <label className="gift-note">
    +      Add a note for the card
    +      <textarea value={value} maxLength={maxLength} onChange={(e) => onChange(e.target.value)} />
    +    </label>
    +  );
    +}
    """
}
#endif
