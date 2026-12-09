import XCTest
@testable import D1V

/// Lets only side-effect-free GETs reach the network, so these tests cannot change anything on the
/// server even if a service method is edited later.
private struct ReadOnlyTransport: HTTPTransport {
    private let inner = URLSessionTransport(session: URLSession(configuration: .ephemeral))

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let method = request.httpMethod ?? "GET"
        let path = request.url?.path ?? ""
        let query = request.url?.query ?? ""
        guard method == "GET" else {
            throw APIError.transport(message: "LiveContractTests is read-only: \(method) \(path) was not sent")
        }
        // Reading files makes the server start the project's cloud workspace.
        guard !path.hasPrefix("/api/projects/storage/") else {
            throw APIError.transport(message: "LiveContractTests: \(path) starts a workspace and was not sent")
        }
        // keepalive=1 extends the lease of a running workspace.
        guard !query.contains("keepalive=1") else {
            throw APIError.transport(message: "LiveContractTests: keepalive=1 was not sent")
        }
        return try await inner.send(request)
    }
}

/// Calls the production API with the app's own services and checks that every read-only response
/// decodes into the app's models with the fields the UI depends on.
///
/// Skipped unless `D1V_LIVE_TOKEN` holds a bearer token:
///
///     TEST_RUNNER_D1V_LIVE_TOKEN=… xcodebuild -project D1V.xcodeproj -scheme D1V \
///         -destination 'platform=macOS' test -only-testing:D1VTests/LiveContractTests
///
/// The models decode leniently (a missing field becomes a default), so "decodes without error" is
/// not enough: each test also checks that the keys a model reads are present in the raw response.
/// Nothing here writes: the transport above rejects every method but GET.
final class LiveContractTests: XCTestCase {
    private var api: APIClient!
    private static var cachedProjects: [Project]?

    override func setUpWithError() throws {
        let token = (ProcessInfo.processInfo.environment["D1V_LIVE_TOKEN"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        try XCTSkipIf(token.isEmpty, "Set TEST_RUNNER_D1V_LIVE_TOKEN to run the live contract tests")
        api = APIClient(baseURL: APIClient.defaultBaseURL, transport: ReadOnlyTransport(), tokenBox: TokenBox(token))
    }

    // MARK: - Helpers

    /// The raw payload of a GET, for checks the lenient models cannot make.
    private func raw(_ path: String, query: [String: String?] = [:]) async throws -> JSONValue {
        try await api.get(path, query: query, timeout: 60)
    }

    /// The object itself, the first element of a list, or the first element of `listKey`.
    private func sample(_ value: JSONValue, listKey: String? = nil) -> [String: JSONValue]? {
        var value = value
        if let listKey, let inner = value[listKey] { value = inner }
        if case .array(let items) = value, let first = items.first { value = first }
        if case .object(let object) = value { return object }
        return nil
    }

    /// Fails when the response lacks a key the model reads. Does nothing when there is no sample
    /// to look at (an empty list); returns whether there was one.
    @discardableResult
    private func assertKeys(_ keys: [String], in path: String, query: [String: String?] = [:], listKey: String? = nil,
                            file: StaticString = #filePath, line: UInt = #line) async throws -> Bool {
        guard let object = sample(try await raw(path, query: query), listKey: listKey) else { return false }
        let missing = keys.filter { object[$0] == nil }
        XCTAssertTrue(missing.isEmpty, "\(path) is missing \(missing)", file: file, line: line)
        return true
    }

    private func assertDate(_ raw: String?, _ what: String, required: Bool = false, file: StaticString = #filePath, line: UInt = #line) {
        let text = (raw ?? "").trimmingCharacters(in: .whitespaces)
        if text.isEmpty {
            XCTAssertFalse(required, "\(what) is empty", file: file, line: line)
        } else {
            XCTAssertNotNil(DateParsing.parse(text), "\(what) has a timestamp format DateParsing does not read", file: file, line: line)
        }
    }

    private func projects() async throws -> [Project] {
        if let cached = LiveContractTests.cachedProjects { return cached }
        let list = try await ProjectService(api: api).list()
        LiveContractTests.cachedProjects = list
        return list
    }

    /// The first project, or the first one matching `predicate` when there is one.
    private func project(where predicate: (Project) -> Bool = { _ in true }) async throws -> Project {
        let list = try await projects()
        guard let project = list.first(where: predicate) ?? list.first else {
            throw XCTSkip("The account has no projects")
        }
        return project
    }

    // MARK: - Account

    func testUserInfoAndProfile() async throws {
        let user = try await UserService(api: api).info()
        XCTAssertGreaterThan(user.id, 0)
        XCTAssertFalse((user.email ?? "").isEmpty)
        XCTAssertFalse((user.slug ?? "").isEmpty)
        XCTAssertFalse(user.inviteCode.isEmpty)
        try await assertKeys(["id", "slug", "email", "picture", "is_onboarded", "is_admin", "is_company", "company_name",
                              "company_website", "industry", "invite_code", "referral_code", "last_login_type",
                              "stripe_customer_id"], in: "/api/user/info")

        let profile = try await AccountService(api: api).profile()
        XCTAssertEqual(profile.picture, user.picture)
        XCTAssertEqual(profile.companyName, user.companyName)
    }

    func testMembership() async throws {
        let membership = try await UserService(api: api).membership()
        try await assertKeys(["is_member", "plan", "source", "expires_at", "enforced", "limits", "usage",
                              "can_create_project", "can_use_cloud_workspace"], in: "/api/user/membership")
        let payload = try await raw("/api/user/membership")
        // An unknown plan name decodes as `.free`; make sure that is not what happened.
        XCTAssertEqual(payload["plan"]?.stringValue?.lowercased(), membership.plan.rawValue)
        XCTAssertTrue(["free", "subscription", "grant"].contains(membership.source), "unexpected source \(membership.source)")
        for key in ["max_projects", "workspace_seconds_per_month", "workspace_profile", "workspace_storage_gib"] {
            XCTAssertNotNil(payload["limits"]?[key], "limits.\(key) is missing")
        }
        for key in ["projects", "workspace_seconds", "period_start", "period_end"] {
            XCTAssertNotNil(payload["usage"]?[key], "usage.\(key) is missing")
        }
        XCTAssertGreaterThan(membership.limits.maxProjects, 0)
        XCTAssertGreaterThanOrEqual(membership.usage.projects, 0)
        assertDate(membership.usage.periodStart, "usage.period_start", required: true)
        assertDate(membership.usage.periodEnd, "usage.period_end", required: true)
        assertDate(membership.expiresAt, "expires_at")
        if let end = membership.periodEndDate {
            XCTAssertGreaterThan(end, Date().addingTimeInterval(-86_400), "the usage period ended in the past")
        }
    }

    func testAccountLists() async throws {
        let account = AccountService(api: api)

        let keys = try await account.apiKeys()
        for key in keys {
            XCTAssertGreaterThan(key.id, 0)
            XCTAssertFalse(key.keyPrefix.isEmpty)
            assertDate(key.createdAt, "api key created_at", required: true)
            assertDate(key.lastUsedAt, "api key last_used_at")
        }
        try await assertKeys(["id", "name", "key_prefix", "created_at", "last_used_at", "revoked_at"], in: "/api/user/api-keys")

        _ = try await account.gitHubConnection()
        try await assertKeys(["configured", "connected", "token_valid", "github_login", "github_name", "github_avatar_url"],
                             in: "/api/github-app/status")

        let connect = try await account.gitHubConnectURL()
        XCTAssertEqual(connect.scheme, "https")

        let invitees = try await account.invitees()
        XCTAssertTrue(invitees.allSatisfy { $0.id > 0 })
        try await assertKeys(["id", "slug", "email", "picture"], in: "/api/user/invitations")
    }

    // MARK: - Billing

    func testWalletAndPackages() async throws {
        let billing = BillingService(api: api)
        let commerce = CommerceService(api: api)

        let balances = try await billing.walletBalances()
        XCTAssertGreaterThanOrEqual(balances.totalUSD, 0)
        assertDate(balances.expiringExpiresAt, "balance_expiring_expires_at")
        try await assertKeys(["balance_expiring_usd", "balance_expiring_expires_at", "balance_nonexpiring_usd", "total_balance_usd"],
                             in: "/api/wallet/balances")
        let sameBalances = try await commerce.walletBalances()
        XCTAssertEqual(sameBalances.totalUSD, balances.totalUSD, accuracy: 0.01)

        let packages = try await billing.packages()
        XCTAssertFalse(packages.isEmpty)
        for package in packages {
            XCTAssertGreaterThan(package.id, 0)
            XCTAssertFalse(package.name.isEmpty)
            XCTAssertFalse(package.currency.isEmpty)
        }
        try await assertKeys(["id", "name", "description", "quota", "duration", "price", "interval", "interval_count",
                              "stripe_currency", "credit_cents", "ios_product_id", "catalog_group", "marketing_tag",
                              "is_contact_only"], in: "/api/package_info/package_info")

        let plans = try await commerce.packages()
        XCTAssertFalse(plans.isEmpty)
        for plan in plans {
            XCTAssertGreaterThan(plan.id, 0)
            XCTAssertFalse(plan.name.isEmpty)
            XCTAssertFalse(plan.catalogGroup.isEmpty, "package \(plan.name) has no catalog group")
        }
        // The plan screen needs one package for every paid plan and billing period, each mapped
        // to one of the App Store products.
        for plan in [Plan.build, Plan.launch] {
            for period in BillingPeriod.allCases {
                let match = plans.first { $0.plan == plan && $0.period == period }
                XCTAssertNotNil(match, "the catalog has no package for \(plan.rawValue) \(period.rawValue)")
                if let match {
                    XCTAssertEqual(match.storeProductID, StoreProductID.subscription(plan: plan, period: period))
                    XCTAssertGreaterThan(match.price, 0)
                }
            }
        }
    }

    func testWalletHistoryOrdersAndUsage() async throws {
        let commerce = CommerceService(api: api)

        let issuances = try await commerce.creditIssuances()
        for item in issuances {
            XCTAssertGreaterThan(item.id, 0)
            XCTAssertTrue(["credit", "debit"].contains(item.direction), "unexpected direction \(item.direction)")
            XCTAssertFalse(item.bucket.isEmpty)
            assertDate(item.issuedAt, "credit issuance issued_at", required: true)
            assertDate(item.expiresAt, "credit issuance expires_at")
        }
        try await assertKeys(["id", "amount_usd", "direction", "bucket", "source", "issued_at", "expires_at"],
                             in: "/api/wallet/credit-issuances", query: ["limit": "50"])

        let orders = try await commerce.orders()
        for order in orders {
            XCTAssertNotEqual(order.id, 0) // top-ups are listed with negative ids
            XCTAssertFalse(order.orderType.isEmpty)
            assertDate(order.createdAt, "order created_at", required: true)
        }
        try await assertKeys(["id", "package_name", "package_price", "package_currency", "package_interval", "order_type",
                              "plan_status", "created_at", "subscription_canceled_at"],
                             in: "/api/package_order/my-orders", query: ["include_topups": "true", "limit": "50"])

        // This endpoint answers without the {code, msg, data} envelope.
        let usage = try await commerce.llmUsage(months: 3)
        XCTAssertGreaterThanOrEqual(usage.totalCostUSD, 0)
        for item in usage.projects {
            XCTAssertFalse(item.projectId.isEmpty)
            for month in item.monthly {
                XCTAssertTrue((1...12).contains(month.month))
                XCTAssertGreaterThan(month.year, 2000)
            }
        }
        if try await assertKeys(["project_id", "project_name", "archived", "monthly", "total_cost_usd", "total_input_tokens",
                                 "total_output_tokens"], in: "/api/billing/usage", query: ["months": "3"], listKey: "projects") {
            XCTAssertFalse(usage.projects.isEmpty)
        }
    }

    func testAppleAccountToken() async throws {
        let first = try await CommerceService(api: api).appleAccountToken()
        let second = try await CommerceService(api: api).appleAccountToken()
        XCTAssertEqual(first, second, "the app account token must be stable for an account")
    }

    // MARK: - Projects

    func testProjectListDetailAndTemplates() async throws {
        let list = try await projects()
        for project in list {
            XCTAssertFalse(project.id.isEmpty)
            XCTAssertFalse(project.name.isEmpty)
            XCTAssertGreaterThan(project.userId, 0)
            XCTAssertNotNil(project.createdDate, "project created_at does not parse")
            XCTAssertNotNil(project.updatedDate, "project updated_at does not parse")
        }
        let keys = ["id", "project_name", "project_description", "created_at", "updated_at", "user_id", "organization_id",
                    "project_port", "emoji", "latest_dev_deployment_url", "latest_preview_url", "latest_prod_deployment_url",
                    "vercel_prod_domain", "analytics_id", "project_database_id", "project_pay_id", "workspace_current_branch",
                    "repository_current_branch", "repository_full_name", "repository_default_branch", "repository_is_private",
                    "opcode_last_accessed_at"]
        try await assertKeys(keys, in: "/api/projects")

        let first = try await project()
        let detail = try await ProjectService(api: api).project(id: first.id)
        XCTAssertEqual(detail.id, first.id)
        XCTAssertEqual(detail.name, first.name)
        XCTAssertEqual(detail.createdAt, first.createdAt)
        let sameDetail = try await ProjectDetailService(api: api).project(id: first.id)
        XCTAssertEqual(sameDetail.id, first.id)
        try await assertKeys(keys, in: "/api/projects/\(first.id)")

        let templates = try await ProjectService(api: api).templates()
        XCTAssertFalse(templates.isEmpty)
        for template in templates {
            XCTAssertFalse(template.templateRepo.isEmpty)
            XCTAssertFalse(template.name.isEmpty)
        }
        try await assertKeys(["template_repo", "name", "description", "category", "kind", "featured", "rank"],
                             in: "/api/projects/templates")
    }

    // MARK: - Chat and workspace

    func testChatHistoryAndPaging() async throws {
        let chat = ChatService(api: api)
        var chosen: (Project, [ChatHistoryEntry])?
        for candidate in try await projects().prefix(8) {
            let entries = try await chat.history(projectId: candidate.id)
            if chosen == nil || entries.count > (chosen?.1.count ?? 0) { chosen = (candidate, entries) }
            if entries.count >= ChatService.historyPageSize { break }
        }
        guard let (project, entries) = chosen, !entries.isEmpty else { throw XCTSkip("No project has chat history") }

        for entry in entries {
            XCTAssertFalse(entry.id.isEmpty)
            XCTAssertFalse(entry.direction.isEmpty)
            XCTAssertEqual(entry.projectId, project.id)
            XCTAssertNotEqual(entry.createdAt, .distantPast, "history created_at does not parse")
        }
        XCTAssertEqual(entries.map(\.id), entries.sorted { ChatHistoryEntry.isOrderedBefore($0, $1) }.map(\.id))
        try await assertKeys(["id", "project_id", "direction", "message_type", "message_text", "payload", "created_at"],
                             in: "/api/projects/\(project.id)/history",
                             query: ["limit": "5", "message_type": "all", "include_payload": "true"])
        // The transcript builder must cope with whatever payloads are really stored.
        _ = ChatPayloadParser.prepareHistory(entries)
        _ = ChatPayloadParser.historyTail(entries)

        // Paging back from the oldest loaded row returns strictly older rows, with no overlap.
        guard entries.count >= ChatService.historyPageSize, let oldest = entries.first else { return }
        let older = try await chat.history(projectId: project.id, before: oldest)
        let loaded = Set(entries.map(\.id))
        XCTAssertTrue(older.allSatisfy { !loaded.contains($0.id) }, "the second page repeats rows of the first")
        XCTAssertTrue(older.allSatisfy { ChatHistoryEntry.isOrderedBefore($0, oldest) }, "the second page has rows newer than the cursor")

        // The page before the cursor must start exactly where the first one ended: fetching the
        // same range in one request has to give the same rows.
        let both = try await chat.history(projectId: project.id, limit: entries.count + older.count)
        XCTAssertEqual(both.map(\.id), (older + entries).map(\.id), "paging skipped or reordered rows")
    }

    func testActiveSessionModelsAndWorkspace() async throws {
        let project = try await project()
        let chat = ChatService(api: api)

        // `null` when nothing has run, otherwise the latest session; look at a few projects to meet both.
        for candidate in try await projects().prefix(5) {
            guard let active = try await chat.activeSession(projectId: candidate.id) else { continue }
            XCTAssertFalse(active.sessionId.isEmpty)
            XCTAssertFalse(active.status.isEmpty)
            try await assertKeys(["session_id", "status", "websocket_url"], in: "/api/projects/\(candidate.id)/sessions/active")
        }

        let config = try await chat.modelConfig()
        XCTAssertFalse(config.model.isEmpty)
        XCTAssertFalse(config.availableModels.isEmpty)
        XCTAssertTrue(config.availableModels.allSatisfy { !$0.id.isEmpty && !$0.name.isEmpty })
        try await assertKeys(["id", "name", "description"], in: "/api/model-config", listKey: "available_models")

        // `WorkspaceService.status` sends keepalive=1, which extends a running workspace's lease.
        // The same endpoint with keepalive=0 only reads.
        let query: [String: String?] = ["keepalive": "0", "project_id": project.id]
        let state: WorkspaceState = try await api.get("/api/workspace/status", query: query)
        XCTAssertFalse((state.status ?? "").isEmpty)
        XCTAssertNotEqual(state.phase, .unknown, "unrecognised workspace status \(state.status ?? "")")
        try await assertKeys(["status", "ip", "port", "error_code", "error_message", "workspace_ready"],
                             in: "/api/workspace/status", query: query)
    }

    // MARK: - Deployments

    func testDeployments() async throws {
        let service = ProjectDetailService(api: api)
        var project = try await project()
        var deployments = try await service.deployments(projectId: project.id)
        // Prefer a project whose history has a hosted deployment, so the log endpoint is covered too.
        if !deployments.contains(where: { !($0.vercelDeploymentId ?? "").isEmpty }) {
            for candidate in try await projects().prefix(8) where candidate.id != project.id {
                let list = try await service.deployments(projectId: candidate.id)
                if list.contains(where: { !($0.vercelDeploymentId ?? "").isEmpty }) {
                    (project, deployments) = (candidate, list)
                    break
                }
            }
        }
        for deployment in deployments {
            XCTAssertFalse(deployment.id.isEmpty)
            XCTAssertFalse(deployment.rawStatus.isEmpty)
            if case .other(let raw) = ProjectDeployment.Status(raw: deployment.rawStatus) {
                XCTFail("unrecognised deployment status \(raw)")
            }
            XCTAssertTrue(["preview", "production"].contains(deployment.environment), "unexpected environment \(deployment.environment)")
            assertDate(deployment.createdAt, "deployment created_at", required: true)
            assertDate(deployment.startedAt, "deployment started_at")
            assertDate(deployment.completedAt, "deployment completed_at")
        }
        let path = "/api/deployment/\(project.id)"
        try await assertKeys(["id", "url", "status", "environment", "created_at", "started_at", "completed_at", "commit_hash",
                              "vercel_deployment_id", "vercel_deployment_url", "vercel_domain", "git_branch",
                              "git_commit_message", "git_commit_author", "deployed_by", "deployment_duration_seconds",
                              "error_message"], in: "\(path)/deployments", query: ["limit": "50"], listKey: "deployments")

        if let hosted = deployments.first(where: { !($0.vercelDeploymentId ?? "").isEmpty })?.vercelDeploymentId {
            _ = try await service.deploymentLog(vercelDeploymentId: hosted)
            try await assertKeys(["build_log", "from_cache", "build_duration_seconds"], in: "/api/deployment/logs/\(hosted)")
        }

        _ = try await service.previewStatus(projectId: project.id)
        try await assertKeys(["success", "message", "error_summary", "commit_hash", "production_url", "vercel_url", "deployment_id"],
                             in: "\(path)/preview/status")

        let preflight = try await service.releasePreflight(projectId: project.id)
        XCTAssertFalse(preflight.mode.isEmpty)
        XCTAssertTrue(preflight.variables.allSatisfy { !$0.key.isEmpty })
        try await assertKeys(["first_release", "mode", "database", "variables"], in: "\(path)/release-preflight")
        try await assertKeys(["dev_status", "prod_status", "prod_project_name", "can_copy_development_data"],
                             in: "\(path)/release-preflight", listKey: "database")
        try await assertKeys(["key", "description", "is_sensitive", "source", "value_preview", "prod_configured", "recommended_action"],
                             in: "\(path)/release-preflight", listKey: "variables")

        let domains = try await service.domains(projectId: project.id)
        for domain in domains.domains {
            XCTAssertGreaterThan(domain.id, 0)
            XCTAssertFalse(domain.domain.isEmpty)
        }
        try await assertKeys(["domains", "platform_domain"], in: "\(path)/domains")
        try await assertKeys(["id", "domain", "status", "is_primary", "verification", "created_at"], in: "\(path)/domains", listKey: "domains")
    }

    // MARK: - Environment variables

    func testEnvironmentVariables() async throws {
        let service = ProjectDetailService(api: api)
        let project = try await project()
        for scope in EnvScope.allCases {
            let variables = try await service.envVars(projectId: project.id, scope: scope)
            for variable in variables {
                XCTAssertGreaterThan(variable.id, 0)
                XCTAssertFalse(variable.key.isEmpty)
                XCTAssertEqual(variable.environment, scope.rawValue)
                assertDate(variable.updatedAt, "env var updated_at")
            }
            try await assertKeys(["id", "key", "value", "value_preview", "description", "is_sensitive", "environment", "source",
                                  "is_locked", "updated_at"],
                                 in: "/api/projects/\(project.id)/env-vars", query: ["environment": scope.rawValue])
        }
        // The content holds secrets: check its shape only, never print it.
        let export = try await service.exportEnvVars(projectId: project.id)
        XCTAssertFalse(export.filename.isEmpty)
        XCTAssertNoThrow(DotEnv.parse(export.content))
    }

    // MARK: - Database

    func testDatabase() async throws {
        let service = ProjectDetailService(api: api)
        let project = try await project(where: \.hasDatabase)
        guard project.hasDatabase else { throw XCTSkip("No project has a database") }

        let tables = try await service.databaseSchema(projectId: project.id, scope: .dev)
        for table in tables {
            XCTAssertFalse(table.name.isEmpty)
            XCTAssertFalse(table.schema.isEmpty)
            XCTAssertFalse(table.columns.isEmpty, "table \(table.name) has no columns")
            XCTAssertTrue(table.columns.allSatisfy { !$0.name.isEmpty && !$0.dataType.isEmpty })
        }
        let base = "/api/projects/\(project.id)/db"
        let schemaQuery: [String: String?] = ["environment": "dev", "with_row_counts": "true", "include_views": "true"]
        if try await assertKeys(["schema", "name", "kind", "columns", "primary_key", "row_count"], in: "\(base)/schema",
                                query: schemaQuery, listKey: "tables") {
            XCTAssertFalse(tables.isEmpty)
        }

        if let table = tables.first(where: { ($0.rowCount ?? 0) > 0 }) ?? tables.first {
            let rows = try await service.databaseRows(projectId: project.id, table: table, scope: .dev, limit: 5, offset: 0)
            if (table.rowCount ?? 0) > 0 { XCTAssertFalse(rows.isEmpty) }
            let columns = Set(table.columns.map(\.name))
            for row in rows {
                XCTAssertTrue(Set(row.keys).isSubset(of: columns), "a row has columns the schema does not list")
            }
        }

        let branches = try await service.databaseBranches(projectId: project.id, scope: .dev)
        XCTAssertTrue(branches.allSatisfy { !$0.id.isEmpty && !$0.name.isEmpty })
        try await assertKeys(["id", "name", "primary", "parent_id"], in: "\(base)/branches", query: ["environment": "dev"])

        _ = try await service.databaseUsage(projectId: project.id)
        let usage: DatabaseUsage = try await api.get("/api/projects/db/neon-usage", query: ["granularity": "daily"], timeout: 60)
        XCTAssertTrue(usage.projects.contains { $0.projectId == project.id }, "usage does not list the project")
        try await assertKeys(["project_id", "status", "totals"], in: "/api/projects/db/neon-usage",
                             query: ["granularity": "daily"], listKey: "projects")
    }

    // MARK: - Analytics

    func testAnalytics() async throws {
        let service = ProjectDetailService(api: api)
        let project = try await project(where: { !($0.analyticsId ?? "").isEmpty })
        guard !(project.analyticsId ?? "").isEmpty else { throw XCTSkip("No project has analytics") }

        let visitors = try await service.activeVisitors(projectId: project.id)
        XCTAssertGreaterThanOrEqual(visitors, 0)
        try await assertKeys(["visitors"], in: "/api/analytics/data/\(project.id)/website/active")

        for range in AnalyticsRange.allCases {
            let series = try await service.analyticsSeries(projectId: project.id, range: range)
            for point in series.pageviews + series.sessions {
                XCTAssertFalse(point.x.isEmpty)
                XCTAssertGreaterThanOrEqual(point.y, 0)
            }
        }
        let bounds = AnalyticsRange.quarter.bounds(now: Date())
        let window: [String: String?] = ["startAt": String(bounds.startAt), "endAt": String(bounds.endAt)]
        var seriesQuery = window
        seriesQuery["unit"] = AnalyticsRange.quarter.unit
        seriesQuery["timezone"] = TimeZone.current.identifier
        try await assertKeys(["pageviews", "sessions"], in: "/api/analytics/data/\(project.id)/pageviews", query: seriesQuery)
        try await assertKeys(["x", "y"], in: "/api/analytics/data/\(project.id)/pageviews", query: seriesQuery, listKey: "pageviews")

        for type in ["path", "referrer", "country"] {
            let points = try await service.analyticsMetrics(projectId: project.id, type: type, range: .quarter)
            XCTAssertTrue(points.allSatisfy { $0.y >= 0 })
            var query = window
            query["type"] = type
            query["limit"] = "8"
            try await assertKeys(["x", "y"], in: "/api/analytics/data/\(project.id)/metrics", query: query)
        }
    }

    // MARK: - Storage

    func testManagedStorage() async throws {
        let service = ProjectDetailService(api: api)
        let project = try await project()
        let status = try await service.storageStatus(projectId: project.id)
        try await assertKeys(["enabled", "provisioned", "writable", "issues"],
                             in: "/api/projects/\(project.id)/integrations/storage-status")
        if status.enabled, status.provisioned {
            try await assertKeys(["storedBytes", "downloadBytes", "writeOps", "readOps"],
                                 in: "/api/projects/\(project.id)/integrations/storage-status", listKey: "usage")
            XCTAssertNotNil(status.storedBytes, "usage.storedBytes did not decode")
            XCTAssertNotNil(status.writeOps, "usage.writeOps did not decode")
        }
        let files = try await service.storageFiles(projectId: project.id)
        XCTAssertTrue(files.allSatisfy { !$0.id.isEmpty && !$0.name.isEmpty })
        try await assertKeys(["files"], in: "/api/projects/\(project.id)/integrations/storage-files")
    }

    // MARK: - Payments

    func testPayments() async throws {
        let project = try await project(where: \.hasPayments)
        guard project.hasPayments else { throw XCTSkip("No project has payments") }
        let base = "/api/projects/\(project.id)/pay"

        // `payOverview` swallows the errors of everything but products, so each call is made on its own.
        let products: [PayProduct] = try await api.get("\(base)/products")
        for product in products {
            XCTAssertFalse(product.id.isEmpty)
            XCTAssertFalse(product.name.isEmpty)
            XCTAssertTrue(product.prices.allSatisfy { !$0.currency.isEmpty && $0.amount >= 0 })
        }
        try await assertKeys(["id", "name", "description", "active", "prices"], in: "\(base)/products")

        let transactions: [PayTransaction] = try await api.get("\(base)/transactions")
        XCTAssertTrue(transactions.allSatisfy { !$0.id.isEmpty })
        try await assertKeys(["id", "amount", "currency", "status", "createdAt"], in: "\(base)/transactions")

        let _: PayMetrics = try await api.get("\(base)/dashboard/metrics", query: ["days": "30"])
        try await assertKeys(["totalRevenue", "activeUsers", "totalProducts", "pendingWithdrawals"],
                             in: "\(base)/dashboard/metrics", query: ["days": "30"])

        let revenue: [PayRevenuePoint] = try await api.get("\(base)/dashboard/revenue", query: ["days": "30"])
        XCTAssertTrue(revenue.allSatisfy { !$0.date.isEmpty })
        try await assertKeys(["date", "revenue"], in: "\(base)/dashboard/revenue", query: ["days": "30"])

        let overview = try await ProjectDetailService(api: api).payOverview(projectId: project.id)
        XCTAssertEqual(overview.products.count, products.count)
        XCTAssertNotNil(overview.metrics)
    }

    // MARK: - Repository

    func testRepository() async throws {
        let service = ProjectDetailService(api: api)
        let project = try await project()

        let branches = try await service.branches(projectId: project.id)
        XCTAssertFalse(branches.isEmpty)
        XCTAssertTrue(branches.allSatisfy { !($0.sha ?? "").isEmpty })
        try await assertKeys(["name", "protected", "commit"], in: "/api/github-ops/\(project.id)/branches")

        let branch = branches.first { $0.name == project.repositoryCurrentBranch } ?? branches[0]
        let commits = try await service.commits(projectId: project.id, branch: branch.name)
        for commit in commits {
            XCTAssertFalse(commit.sha.isEmpty)
            XCTAssertFalse((commit.authorName ?? "").isEmpty)
            assertDate(commit.authoredAt, "commit author date", required: true)
        }
        try await assertKeys(["sha", "message", "url", "author"], in: "/api/github-ops/\(project.id)/commits",
                             query: ["branch": branch.name, "limit": "50", "include_stats": "false"])

        if let commit = commits.first {
            let diff = try await service.commitDiff(projectId: project.id, sha: commit.sha)
            XCTAssertEqual(diff.sha, commit.sha)
            XCTAssertTrue(diff.files.allSatisfy { !$0.filename.isEmpty })
            XCTAssertEqual(diff.additions, diff.files.reduce(0) { $0 + $1.additions })
            try await assertKeys(["sha", "message", "stats", "files"], in: "/api/github-ops/\(project.id)/commits/\(commit.sha)/diff")
            try await assertKeys(["filename", "status", "additions", "deletions"],
                                 in: "/api/github-ops/\(project.id)/commits/\(commit.sha)/diff", listKey: "files")
        }
    }

    // MARK: - Community

    func testCommunityPosts() async throws {
        let community = CommunityService(api: api)
        let posts = try await community.posts()
        XCTAssertFalse(posts.isEmpty)
        for post in posts {
            XCTAssertGreaterThan(post.id, 0)
            XCTAssertFalse(post.slug.isEmpty)
            XCTAssertFalse(post.title.isEmpty)
            XCTAssertNotNil(post.author, "post author did not decode")
            XCTAssertNotNil(DateParsing.parse(post.createdAt), "post created_at does not parse")
            assertDate(post.publishedAt, "post published_at")
        }
        let keys = ["id", "slug", "title", "summary", "cover_url", "embed_url", "author", "like_count", "comment_count",
                    "is_liked", "created_at", "updated_at", "published_at", "tags", "project_id", "status", "user_id"]
        try await assertKeys(keys, in: "/api/community/posts", query: ["limit": "30", "offset": "0"])

        let second = try await community.posts(limit: 5, offset: 5)
        XCTAssertTrue(Set(second.map(\.id)).isDisjoint(with: posts.prefix(5).map(\.id)), "offset paging repeats posts")

        guard let first = posts.first else { return }
        let detail = try await community.post(slug: first.slug)
        XCTAssertEqual(detail.id, first.id)
        XCTAssertEqual(detail.title, first.title)
        try await assertKeys(keys, in: "/api/community/posts/\(first.slug)")

        // A project that was never shared answers `null`.
        for project in try await projects().prefix(3) {
            let shared = try await community.post(forProject: project.id)
            if let shared { XCTAssertEqual(shared.projectId, project.id) }
        }

        guard let slug = posts.compactMap({ $0.author?.slug }).first(where: { !$0.isEmpty }) else { return }
        let author = try await community.publicUser(slug: slug)
        XCTAssertGreaterThan(author.id, 0)
        XCTAssertEqual(author.slug, slug)
        try await assertKeys(["id", "slug", "picture", "is_company", "company_name", "company_website", "industry"],
                             in: "/api/user/public/slug/\(slug)")

        let activity = try await community.promptActivity(slug: slug)
        XCTAssertFalse(activity.counts.isEmpty)
        XCTAssertFalse(activity.startDate.isEmpty)
        XCTAssertFalse(activity.endDate.isEmpty)
        XCTAssertTrue(activity.counts.allSatisfy { $0.date.count == 10 && $0.count >= 0 })
        try await assertKeys(["start_date", "end_date", "counts"], in: "/api/user/activity/prompt-daily/slug/\(slug)", query: ["days": "182"])
    }

    func testCommunityComponentsAndSkills() async throws {
        let community = CommunityService(api: api)

        let components = try await community.components()
        XCTAssertFalse(components.isEmpty)
        for component in components {
            XCTAssertFalse(component.id.isEmpty)
            XCTAssertFalse(component.slug.isEmpty)
            XCTAssertFalse(component.title.isEmpty)
        }
        try await assertKeys(["id", "slug", "title", "description", "category", "tags", "dependencies", "preview_image_url"],
                             in: "/api/community-components", query: ["limit": "48", "offset": "0"], listKey: "items")
        // Like counts come from a second endpoint and are merged in by id.
        let ids = components.prefix(5).map(\.id).joined(separator: ",")
        let statsQuery: [String: String?] = ["content_type": "community_component", "content_ids": ids]
        try await assertKeys(["content_id", "like_count", "is_liked"], in: "/api/likes/stats", query: statsQuery)
        if case .array(let stats) = try await raw("/api/likes/stats", query: statsQuery) {
            let known = Set(components.map(\.id))
            XCTAssertTrue(stats.allSatisfy { known.contains($0["content_id"]?.stringValue ?? "") }, "like stats use ids the list does not")
        }
        let filtered = try await community.components(limit: 5, offset: 0, query: nil, category: components[0].category)
        XCTAssertTrue(filtered.allSatisfy { $0.category == components[0].category }, "the category filter is not applied")

        let skills = try await community.skills()
        XCTAssertFalse(skills.isEmpty)
        for skill in skills {
            XCTAssertGreaterThan(skill.id, 0)
            XCTAssertFalse(skill.slug.isEmpty)
            XCTAssertFalse(skill.name.isEmpty)
            XCTAssertFalse(skill.repoURL.isEmpty)
        }
        try await assertKeys(["id", "slug", "name", "description", "category", "source_tags", "repo_url", "source_path", "version",
                              "risk_level", "publisher"], in: "/api/community-skills", query: ["limit": "40", "offset": "0"])
    }
}
