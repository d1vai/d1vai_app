import Foundation

/// A user project, from `GET /api/projects` and `GET /api/projects/{id}`.
public struct Project: Codable, Hashable, Identifiable, Sendable {
    public var id: String
    public var name: String
    public var summary: String
    public var createdAt: String
    public var updatedAt: String
    public var userId: Int
    public var organizationId: Int?
    public var port: Int
    public var emoji: String?
    public var tags: [String]
    public var status: String
    public var latestDevDeploymentUrl: String?
    public var latestPreviewUrl: String?
    public var latestProdDeploymentUrl: String?
    public var vercelProdDomain: String?
    public var analyticsId: String?
    public var databaseId: String?
    public var payId: String?
    public var workspaceCurrentBranch: String?
    public var repositoryCurrentBranch: String?
    public var repositoryFullName: String?
    public var repositoryDefaultBranch: String?
    public var repositoryIsPrivate: Bool?
    public var lastAccessedAt: String?
    /// `project_kind`: "app" or "dev_environment" (a project environment). Nil from older servers.
    public var kind: String?
    /// `device_tag`: set on a device's default project (see `DefaultEnvironmentBootstrap`),
    /// which does not count toward the plan's project limit. Nil otherwise and from older servers.
    public var deviceTag: String?

    /// The `kind` of project environments.
    public static let devEnvironmentKind = "dev_environment"

    private enum CodingKeys: String, CodingKey {
        case id
        case name = "project_name"
        case summary = "project_description"
        case createdAt = "created_at"
        case updatedAt = "updated_at"
        case userId = "user_id"
        case organizationId = "organization_id"
        case port = "project_port"
        case emoji, tags, status
        case latestDevDeploymentUrl = "latest_dev_deployment_url"
        case latestPreviewUrl = "latest_preview_url"
        case latestProdDeploymentUrl = "latest_prod_deployment_url"
        case vercelProdDomain = "vercel_prod_domain"
        case analyticsId = "analytics_id"
        case databaseId = "project_database_id"
        case payId = "project_pay_id"
        case workspaceCurrentBranch = "workspace_current_branch"
        case repositoryCurrentBranch = "repository_current_branch"
        case repositoryFullName = "repository_full_name"
        case repositoryDefaultBranch = "repository_default_branch"
        case repositoryIsPrivate = "repository_is_private"
        case lastAccessedAt = "opcode_last_accessed_at"
        case kind = "project_kind"
        case deviceTag = "device_tag"
    }

    public init(id: String, name: String, summary: String = "", createdAt: String = "", updatedAt: String = "",
                userId: Int = 0, organizationId: Int? = nil, port: Int = 0, emoji: String? = nil, tags: [String] = [],
                status: String = "active", latestDevDeploymentUrl: String? = nil, latestPreviewUrl: String? = nil,
                latestProdDeploymentUrl: String? = nil, vercelProdDomain: String? = nil, analyticsId: String? = nil,
                databaseId: String? = nil, payId: String? = nil, workspaceCurrentBranch: String? = nil,
                repositoryCurrentBranch: String? = nil, repositoryFullName: String? = nil,
                repositoryDefaultBranch: String? = nil, repositoryIsPrivate: Bool? = nil, lastAccessedAt: String? = nil,
                kind: String? = nil, deviceTag: String? = nil) {
        self.id = id
        self.name = name
        self.summary = summary
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.userId = userId
        self.organizationId = organizationId
        self.port = port
        self.emoji = emoji
        self.tags = tags
        self.status = status
        self.latestDevDeploymentUrl = latestDevDeploymentUrl
        self.latestPreviewUrl = latestPreviewUrl
        self.latestProdDeploymentUrl = latestProdDeploymentUrl
        self.vercelProdDomain = vercelProdDomain
        self.analyticsId = analyticsId
        self.databaseId = databaseId
        self.payId = payId
        self.workspaceCurrentBranch = workspaceCurrentBranch
        self.repositoryCurrentBranch = repositoryCurrentBranch
        self.repositoryFullName = repositoryFullName
        self.repositoryDefaultBranch = repositoryDefaultBranch
        self.repositoryIsPrivate = repositoryIsPrivate
        self.lastAccessedAt = lastAccessedAt
        self.kind = kind
        self.deviceTag = deviceTag
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = c.lenientString(.id) ?? ""
        name = c.lenientString(.name) ?? ""
        summary = c.lenientString(.summary) ?? ""
        createdAt = c.lenientString(.createdAt) ?? ""
        updatedAt = c.lenientString(.updatedAt) ?? ""
        userId = c.lenientInt(.userId) ?? 0
        organizationId = c.lenientInt(.organizationId)
        port = c.lenientInt(.port) ?? 0
        emoji = c.lenientString(.emoji)
        tags = (try? c.decodeIfPresent([String].self, forKey: .tags)) ?? []
        status = c.lenientString(.status) ?? "active"
        latestDevDeploymentUrl = c.lenientString(.latestDevDeploymentUrl)
        latestPreviewUrl = c.lenientString(.latestPreviewUrl)
        latestProdDeploymentUrl = c.lenientString(.latestProdDeploymentUrl)
        vercelProdDomain = c.lenientString(.vercelProdDomain)
        analyticsId = c.lenientString(.analyticsId)
        databaseId = c.lenientString(.databaseId)
        payId = c.lenientString(.payId)
        workspaceCurrentBranch = c.lenientString(.workspaceCurrentBranch)
        repositoryCurrentBranch = c.lenientString(.repositoryCurrentBranch)
        repositoryFullName = c.lenientString(.repositoryFullName)
        repositoryDefaultBranch = c.lenientString(.repositoryDefaultBranch)
        repositoryIsPrivate = c.lenientBool(.repositoryIsPrivate)
        lastAccessedAt = c.lenientString(.lastAccessedAt)
        kind = c.lenientString(.kind)
        deviceTag = c.lenientString(.deviceTag)
    }

    // MARK: - Derived values

    public var updatedDate: Date? { DateParsing.parse(updatedAt) }
    public var createdDate: Date? { DateParsing.parse(createdAt) }

    /// Dev domain first, then the generic preview, then production.
    public var preferredPreviewURL: URL? {
        [latestDevDeploymentUrl, latestPreviewUrl, latestProdDeploymentUrl]
            .compactMap { $0?.trimmingCharacters(in: .whitespaces) }
            .first { !$0.isEmpty }
            .flatMap(Project.webURL)
    }

    public var productionURL: URL? {
        [vercelProdDomain, latestProdDeploymentUrl]
            .compactMap { $0?.trimmingCharacters(in: .whitespaces) }
            .first { !$0.isEmpty }
            .flatMap(Project.webURL)
    }

    public var isDevEnvironment: Bool { kind == Project.devEnvironmentKind }

    /// A device's default project: the local agent on that Mac uses its PAI key.
    public var isDeviceDefault: Bool { !(deviceTag ?? "").isEmpty }
    public var isLive: Bool { productionURL != nil }
    public var hasDatabase: Bool { !(databaseId ?? "").isEmpty && databaseId != "0" }
    public var hasPayments: Bool { !(payId ?? "").trimmingCharacters(in: .whitespaces).isEmpty }

    private static func webURL(_ raw: String) -> URL? {
        URL(string: raw.contains("://") ? raw : "https://\(raw)")
    }
}

/// A starter template, from `GET /api/projects/templates`.
public struct ProjectTemplate: Codable, Hashable, Identifiable, Sendable {
    public var templateRepo: String
    public var name: String
    public var summary: String
    public var category: String
    public var kind: String
    public var featured: Bool
    public var rank: Int

    public var id: String { templateRepo }

    private enum CodingKeys: String, CodingKey {
        case templateRepo = "template_repo"
        case name
        case summary = "description"
        case category, kind, featured, rank
    }

    public init(templateRepo: String, name: String, summary: String = "", category: String = "foundation",
                kind: String = "foundation", featured: Bool = false, rank: Int = 9999) {
        self.templateRepo = templateRepo
        self.name = name
        self.summary = summary
        self.category = category
        self.kind = kind
        self.featured = featured
        self.rank = rank
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        templateRepo = c.lenientString(.templateRepo) ?? ""
        name = c.lenientString(.name) ?? ""
        summary = c.lenientString(.summary) ?? ""
        category = c.lenientString(.category) ?? "foundation"
        kind = c.lenientString(.kind) ?? "foundation"
        featured = c.lenientBool(.featured) ?? false
        rank = c.lenientInt(.rank) ?? 9999
    }
}

/// Body of `POST /api/projects/create-with-integrations`.
public struct CreateProjectRequest: Encodable, Sendable {
    public var prompt: String
    public var maxDescLen: Int? = 120
    public var templateRepo: String?
    public var styleId: String?
    public var autoDeployOnExecute: Bool?
    public var enablePay: Bool? = false
    public var enableDatabase: Bool? = true
    public var enableResend: Bool?
    public var organizationId: Int?

    private enum CodingKeys: String, CodingKey {
        case prompt
        case maxDescLen = "max_desc_len"
        case templateRepo = "template_repo"
        case styleId = "style_id"
        case autoDeployOnExecute = "auto_deploy_on_execute"
        case enablePay = "enable_pay"
        case enableDatabase = "enable_database"
        case enableResend = "enable_resend"
        case organizationId = "organization_id"
    }

    public init(prompt: String, templateRepo: String? = nil) {
        self.prompt = prompt
        let repo = templateRepo?.trimmingCharacters(in: .whitespaces) ?? ""
        self.templateRepo = repo.isEmpty ? nil : repo
    }
}

/// Response of `POST /api/projects/create-with-integrations`.
public struct CreateProjectResult: Decodable, Sendable {
    public var project: Project
    /// The first chat session started for the project, when the server returns one.
    public var session: JSONValue?
}
