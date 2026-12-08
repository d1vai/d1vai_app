import Foundation

/// Everything the project detail screens ask the server: project settings, deployments, releases,
/// environment variables, domains, database, analytics, storage, payments and repository history.
public struct ProjectDetailService: Sendable {
    private let api: APIClient

    public init(api: APIClient) {
        self.api = api
    }

    private struct EmptyBody: Encodable {}

    /// `APIClient` percent-encodes the path itself, so a segment only has to lose the characters
    /// that would change the shape of the endpoint.
    private func segment(_ value: String) -> String {
        value.replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "?", with: "_")
    }

    // MARK: - Project

    public func project(id: String) async throws -> Project {
        try await api.get("/api/projects/\(id)")
    }

    private struct UpdateBody: Encodable {
        var name: String
        var summary: String
        var emoji: String

        enum CodingKeys: String, CodingKey {
            case name = "project_name"
            case summary = "project_description"
            case emoji
        }
    }

    public func update(id: String, name: String, summary: String, emoji: String) async throws -> Project {
        try await api.put("/api/projects/\(id)", body: UpdateBody(name: name, summary: summary, emoji: emoji))
    }

    public func delete(id: String) async throws {
        try await api.send(.delete, "/api/projects/\(id)")
    }

    /// Sends a transfer request to another account. The recipient has to accept it.
    public func transfer(id: String, targetEmail: String) async throws {
        try await api.send(.post, "/api/projects/\(id)/transfer", body: ["target_email": targetEmail])
    }

    // MARK: - Deployments

    public func deployments(projectId: String, limit: Int = 50) async throws -> [ProjectDeployment] {
        let list: ProjectDeploymentList = try await api.get("/api/deployment/\(projectId)/deployments", query: ["limit": String(limit)])
        return list.deployments
    }

    public func deploymentLog(vercelDeploymentId: String) async throws -> DeploymentLog {
        try await api.get("/api/deployment/logs/\(segment(vercelDeploymentId))")
    }

    /// Starts a preview deployment. Throws `APIError.workspaceHoursExhausted` when the plan's
    /// cloud workspace hours are used up.
    public func deployPreview(projectId: String) async throws -> DeployResponse {
        try await api.post("/api/deployment/\(projectId)/preview", body: EmptyBody(), timeout: 120)
    }

    public func previewStatus(projectId: String) async throws -> DeployResponse {
        try await api.get("/api/deployment/\(projectId)/preview/status")
    }

    public func releasePreflight(projectId: String) async throws -> ReleasePreflight {
        try await api.get("/api/deployment/\(projectId)/release-preflight", timeout: 60)
    }

    public func createRelease(projectId: String, request: CreateReleaseRequest) async throws -> ProductionRelease {
        try await api.post("/api/deployment/\(projectId)/releases", body: request, timeout: 60)
    }

    public func release(projectId: String, releaseId: String) async throws -> ProductionRelease {
        try await api.get("/api/deployment/\(projectId)/releases/\(segment(releaseId))")
    }

    public func retryRelease(projectId: String, releaseId: String) async throws -> ProductionRelease {
        try await api.post("/api/deployment/\(projectId)/releases/\(segment(releaseId))/retry", body: EmptyBody())
    }

    // MARK: - Environment variables

    public func envVars(projectId: String, scope: EnvScope, showValues: Bool = false) async throws -> [ProjectEnvVar] {
        try await api.get("/api/projects/\(projectId)/env-vars", query: [
            "environment": scope.rawValue,
            "show_values": showValues ? "true" : nil,
        ])
    }

    public func createEnvVar(projectId: String, scope: EnvScope, input: EnvVarInput) async throws -> ProjectEnvVar {
        try await api.post("/api/projects/\(projectId)/env-vars", query: ["environment": scope.rawValue], body: input)
    }

    public func updateEnvVar(projectId: String, scope: EnvScope, id: Int, patch: EnvVarPatch) async throws -> ProjectEnvVar {
        try await api.patch("/api/projects/\(projectId)/env-vars/\(id)", query: ["environment": scope.rawValue], body: patch)
    }

    public func deleteEnvVar(projectId: String, scope: EnvScope, id: Int) async throws {
        try await api.send(.delete, "/api/projects/\(projectId)/env-vars/\(id)", query: ["environment": scope.rawValue])
    }

    /// Development variables as `.env` text. The server does not export production values.
    public func exportEnvVars(projectId: String) async throws -> EnvExport {
        try await api.get("/api/projects/\(projectId)/env-vars/export", query: ["environment": EnvScope.dev.rawValue])
    }

    public func importEnvVars(projectId: String, scope: EnvScope, content: String, overwrite: Bool) async throws -> EnvImportResult {
        try await api.post(
            "/api/projects/\(projectId)/env-vars/batch-import",
            query: ["environment": scope.rawValue],
            body: EnvImportRequest(envContent: content, overwrite: overwrite)
        )
    }

    public func syncEnvVarsToHosting(projectId: String) async throws -> EnvSyncResult {
        try await api.post("/api/projects/\(projectId)/env-vars/sync-vercel", body: EmptyBody(), timeout: 60)
    }

    // MARK: - Domains

    public func domains(projectId: String) async throws -> ProjectDomainList {
        try await api.get("/api/deployment/\(projectId)/domains")
    }

    public func addDomain(projectId: String, domain: String) async throws -> ProjectDomain {
        try await api.post("/api/deployment/\(projectId)/domains", body: ["domain": domain])
    }

    public func verifyDomain(projectId: String, id: Int) async throws -> ProjectDomain {
        try await api.post("/api/deployment/\(projectId)/domains/\(id)/verify", body: EmptyBody())
    }

    public func deleteDomain(projectId: String, id: Int) async throws {
        try await api.send(.delete, "/api/deployment/\(projectId)/domains/\(id)")
    }

    // MARK: - Database

    public func activateDatabase(projectId: String) async throws -> Project? {
        let result: IntegrationActivation = try await api.post(
            "/api/projects/\(projectId)/integrations/activate-database", body: EmptyBody(), timeout: 120
        )
        return result.project
    }

    public func databaseSchema(projectId: String, scope: EnvScope) async throws -> [DatabaseTable] {
        let schema: DatabaseSchema = try await api.get("/api/projects/\(projectId)/db/schema", query: [
            "environment": scope.rawValue,
            "with_row_counts": "true",
            "include_views": "true",
        ], timeout: 60)
        return schema.tables
    }

    private func rowsPath(_ projectId: String, _ table: DatabaseTable) -> String {
        "/api/projects/\(projectId)/db/tables/\(segment(table.schema))/\(segment(table.name))/rows"
    }

    public func databaseRows(projectId: String, table: DatabaseTable, scope: EnvScope, limit: Int, offset: Int) async throws -> [[String: JSONValue]] {
        try await api.get(rowsPath(projectId, table), query: [
            "environment": scope.rawValue,
            "limit": String(limit),
            "offset": String(offset),
        ], timeout: 60)
    }

    public func insertRow(projectId: String, table: DatabaseTable, scope: EnvScope, values: [String: JSONValue]) async throws {
        try await api.send(.post, rowsPath(projectId, table), body: RowMutationBody(where: nil, values: values, environment: scope.rawValue))
    }

    public func updateRow(projectId: String, table: DatabaseTable, scope: EnvScope, where conditions: [String: JSONValue], values: [String: JSONValue]) async throws {
        try await api.send(.patch, rowsPath(projectId, table), body: RowMutationBody(where: conditions, values: values, environment: scope.rawValue))
    }

    public func deleteRow(projectId: String, table: DatabaseTable, scope: EnvScope, where conditions: [String: JSONValue]) async throws {
        try await api.send(.post, rowsPath(projectId, table) + "/delete", body: RowMutationBody(where: conditions, values: nil, environment: scope.rawValue))
    }

    public func databaseBranches(projectId: String, scope: EnvScope) async throws -> [DatabaseBranch] {
        try await api.get("/api/projects/\(projectId)/db/branches", query: ["environment": scope.rawValue])
    }

    /// This month's usage for one project, or `nil` when the server reports none for it.
    public func databaseUsage(projectId: String) async throws -> DatabaseUsageSummary? {
        let usage: DatabaseUsage = try await api.get("/api/projects/db/neon-usage", query: ["granularity": "daily"], timeout: 60)
        return usage.projects.first { $0.projectId == projectId }.map { DatabaseUsageSummary(totals: $0.totals) }
    }

    // MARK: - Analytics

    /// Creates the analytics site for the project and returns its id.
    public func enableAnalytics(projectId: String) async throws -> String? {
        let result: AnalyticsActivation = try await api.post("/api/analytics/\(projectId)/init", body: EmptyBody(), timeout: 60)
        return result.analyticsId
    }

    public func activeVisitors(projectId: String) async throws -> Int {
        let active: ActiveVisitors = try await api.get("/api/analytics/data/\(projectId)/website/active")
        return active.visitors
    }

    public func analyticsSeries(projectId: String, range: AnalyticsRange, timeZone: TimeZone = .current, now: Date = Date()) async throws -> AnalyticsSeries {
        let bounds = range.bounds(now: now)
        return try await api.get("/api/analytics/data/\(projectId)/pageviews", query: [
            "unit": range.unit,
            "timezone": timeZone.identifier,
            "startAt": String(bounds.startAt),
            "endAt": String(bounds.endAt),
        ])
    }

    /// Top values of one dimension: `path`, `referrer`, `country`, …
    public func analyticsMetrics(projectId: String, type: String, range: AnalyticsRange, limit: Int = 8, now: Date = Date()) async throws -> [AnalyticsPoint] {
        let bounds = range.bounds(now: now)
        return try await api.get("/api/analytics/data/\(projectId)/metrics", query: [
            "type": type,
            "limit": String(limit),
            "startAt": String(bounds.startAt),
            "endAt": String(bounds.endAt),
        ])
    }

    public func analyticsSnapshot(projectId: String, range: AnalyticsRange) async throws -> AnalyticsSnapshot {
        let now = Date()
        async let series = analyticsSeries(projectId: projectId, range: range, now: now)
        async let pages = analyticsMetrics(projectId: projectId, type: "path", range: range, now: now)
        async let referrers = analyticsMetrics(projectId: projectId, type: "referrer", range: range, now: now)
        async let countries = analyticsMetrics(projectId: projectId, type: "country", range: range, now: now)
        // The series decides whether the screen loads; a failing breakdown just stays empty.
        return AnalyticsSnapshot(
            series: try await series,
            pages: (try? await pages) ?? [],
            referrers: (try? await referrers) ?? [],
            countries: (try? await countries) ?? []
        )
    }

    // MARK: - Storage

    public func storageStatus(projectId: String) async throws -> StorageStatus {
        try await api.get("/api/projects/\(projectId)/integrations/storage-status")
    }

    public func storageFiles(projectId: String) async throws -> [ManagedStorageFile] {
        let list: ManagedStorageFileList = try await api.get("/api/projects/\(projectId)/integrations/storage-files")
        return list.files
    }

    public func enableStorage(projectId: String) async throws {
        try await api.send(.post, "/api/projects/\(projectId)/integrations/ensure", body: ["storage": true], timeout: 120)
    }

    public func deleteStorageFile(projectId: String, fileId: String) async throws {
        try await api.send(.delete, "/api/projects/\(projectId)/integrations/storage-files/\(segment(fileId))")
    }

    /// The file's bytes, proxied by the server.
    public func storageFileData(projectId: String, fileId: String) async throws -> Data {
        try await api.data("/api/projects/\(projectId)/integrations/storage-files/\(segment(fileId))", timeout: 60)
    }

    // MARK: - Payments

    public func activatePayments(projectId: String) async throws -> Project? {
        let result: IntegrationActivation = try await api.post(
            "/api/projects/\(projectId)/integrations/activate-pay", body: EmptyBody(), timeout: 120
        )
        return result.project
    }

    public func payOverview(projectId: String) async throws -> PayOverview {
        async let products: [PayProduct] = api.get("/api/projects/\(projectId)/pay/products")
        async let transactions: [PayTransaction] = api.get("/api/projects/\(projectId)/pay/transactions")
        async let metrics: PayMetrics = api.get("/api/projects/\(projectId)/pay/dashboard/metrics", query: ["days": "30"])
        async let revenue: [PayRevenuePoint] = api.get("/api/projects/\(projectId)/pay/dashboard/revenue", query: ["days": "30"])
        // Products decide whether the screen loads; the rest degrade to empty.
        return PayOverview(
            metrics: try? await metrics,
            products: try await products,
            transactions: (try? await transactions) ?? [],
            revenue: (try? await revenue) ?? []
        )
    }

    // MARK: - Repository

    public func branches(projectId: String) async throws -> [RepoBranch] {
        let list: [RepoBranch] = try await api.get("/api/github-ops/\(projectId)/branches")
        var seen = Set<String>()
        return list.filter { !$0.name.isEmpty && seen.insert($0.name).inserted }
    }

    public func commits(projectId: String, branch: String, limit: Int = 50) async throws -> [RepoCommit] {
        try await api.get("/api/github-ops/\(projectId)/commits", query: [
            "branch": branch,
            "limit": String(limit),
            "include_stats": "false",
        ])
    }

    public func commitDiff(projectId: String, sha: String) async throws -> CommitDiff {
        try await api.get("/api/github-ops/\(projectId)/commits/\(segment(sha))/diff", timeout: 60)
    }
}
