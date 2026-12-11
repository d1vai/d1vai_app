import Foundation

/// The services of a D1V project environment, as the dashboard's "Create Project Environment"
/// dialog offers them (`dashboard-dev-env-dialog.tsx`): all on by default, and "Sign in with d1v"
/// is an add-on that needs at least one other service.
public enum DevEnvironmentService: String, CaseIterable, Identifiable, Sendable {
    case pai = "newapi"
    case storage
    case payments = "pay"
    case database
    case emailLogin = "resend"
    case d1vLogin = "d1v_login"

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .pai: return String(localized: "D1V PAI")
        case .storage: return String(localized: "Storage")
        case .payments: return String(localized: "Payments")
        case .database: return String(localized: "Database")
        case .emailLogin: return String(localized: "Email Login")
        case .d1vLogin: return String(localized: "Sign in with d1v")
        }
    }

    public var detail: String {
        switch self {
        case .pai: return String(localized: "OpenAI-compatible models and a project-scoped API key")
        case .storage: return String(localized: "Project storage credentials and public file URLs")
        case .payments: return String(localized: "Checkout API access and a starter pricing product")
        case .database: return String(localized: "Dedicated Postgres database and connection credentials")
        case .emailLogin: return String(localized: "Resend API key for email sign-in and transactional email")
        case .d1vLogin: return String(localized: "OAuth client so app users can sign in with their d1v account")
        }
    }

    public var systemImage: String {
        switch self {
        case .pai: return "cpu"
        case .storage: return "externaldrive"
        case .payments: return "creditcard"
        case .database: return "cylinder.split.1x2"
        case .emailLogin: return "envelope"
        case .d1vLogin: return "key"
        }
    }

    /// True when `query` is empty or found in the title or description (case and diacritics
    /// ignored; every word of the query must match).
    public func matches(_ query: String) -> Bool {
        let words = query.split(whereSeparator: \.isWhitespace)
        guard !words.isEmpty else { return true }
        let haystack = "\(title) \(detail) \(rawValue)"
        return words.allSatisfy { haystack.range(of: $0, options: [.caseInsensitive, .diacriticInsensitive]) != nil }
    }

    /// The services the creation form shows for a search, in their usual order.
    public static func matching(_ query: String, in services: [DevEnvironmentService] = allCases) -> [DevEnvironmentService] {
        services.filter { $0.matches(query) }
    }

    /// The dashboard's defaults: every service on.
    public static let defaultSelection: Set<DevEnvironmentService> = Set(allCases)

    /// True when `selection` can be created: at least one service besides "Sign in with d1v".
    public static func isValid(_ selection: Set<DevEnvironmentService>) -> Bool {
        selection.contains { $0 != .d1vLogin }
    }

    /// Whether the toggle of `service` may be turned off: the last core service stays on.
    public static func canDeselect(_ service: DevEnvironmentService, in selection: Set<DevEnvironmentService>) -> Bool {
        guard service != .d1vLogin, selection.contains(service) else { return true }
        return selection.filter { $0 != .d1vLogin }.count > 1
    }
}

/// Body of `POST /api/projects/create-with-integrations` for a project environment, the same
/// fields the dashboard dialog and the MCP `create_dev_environment` tool send.
public struct DevEnvironmentRequest: Encodable, Equatable, Sendable {
    public static let templateRepo = "d1v-community/empty-only-env-template"

    public var projectName: String
    public var services: Set<DevEnvironmentService>
    public var organizationId: Int?
    /// Marks a device's default project (PAI only, personal): the server keeps one per device
    /// and does not count it toward the plan's project limit.
    public var deviceTag: String?

    public init(projectName: String, services: Set<DevEnvironmentService>, organizationId: Int? = nil,
                deviceTag: String? = nil) {
        self.projectName = projectName.trimmingCharacters(in: .whitespacesAndNewlines)
        self.services = services
        self.organizationId = organizationId
        self.deviceTag = deviceTag
    }

    private enum CodingKeys: String, CodingKey {
        case prompt
        case projectName = "project_name"
        case organizationId = "organization_id"
        case projectKind = "project_kind"
        case maxDescLen = "max_desc_len"
        case templateRepo = "template_repo"
        case autoDeployOnExecute = "auto_deploy_on_execute"
        case waitForIntegrations = "wait_for_integrations"
        case enableNewapi = "enable_newapi"
        case enableStorage = "enable_storage"
        case enablePay = "enable_pay"
        case enableDatabase = "enable_database"
        case enableResend = "enable_resend"
        case enableD1vLogin = "enable_d1v_login"
        case deviceTag = "device_tag"
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode("Create a minimal project environment named \"\(projectName)\" for securely managing project service credentials.", forKey: .prompt)
        try c.encode(projectName, forKey: .projectName)
        try c.encodeIfPresent(organizationId, forKey: .organizationId)
        try c.encode("dev_environment", forKey: .projectKind)
        try c.encode(120, forKey: .maxDescLen)
        try c.encode(Self.templateRepo, forKey: .templateRepo)
        try c.encode(false, forKey: .autoDeployOnExecute)
        try c.encode(true, forKey: .waitForIntegrations)
        try c.encode(services.contains(.pai), forKey: .enableNewapi)
        try c.encode(services.contains(.storage), forKey: .enableStorage)
        try c.encode(services.contains(.payments), forKey: .enablePay)
        try c.encode(services.contains(.database), forKey: .enableDatabase)
        try c.encode(services.contains(.emailLogin), forKey: .enableResend)
        try c.encode(services.contains(.d1vLogin), forKey: .enableD1vLogin)
        try c.encodeIfPresent(deviceTag, forKey: .deviceTag)
    }
}

/// Response of creating a project environment: the project and the variables provisioned for
/// it. The values are secrets; they are only passed on to the local daemon.
public struct DevEnvironmentResult: Decodable, Sendable {
    public struct Variable: Decodable, Sendable {
        public var key: String
        public var value: String
    }

    public var project: Project
    public var environmentVariables: [Variable]

    private enum CodingKeys: String, CodingKey {
        case project
        case environmentVariables = "environment_variables"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        project = try c.decode(Project.self, forKey: .project)
        environmentVariables = (try? c.decodeIfPresent([Variable].self, forKey: .environmentVariables)) ?? []
    }
}

/// Creates project environments and reads their variables.
public struct DevEnvironmentClient: Sendable {
    private let api: APIClient

    public init(api: APIClient) {
        self.api = api
    }

    /// Creates the project and waits for its services, which can take minutes.
    public func create(_ request: DevEnvironmentRequest) async throws -> DevEnvironmentResult {
        try await api.post("/api/projects/create-with-integrations", body: request, timeout: 480)
    }

    /// The development variables of a project as `.env` text.
    public func export(projectId: String) async throws -> EnvExport {
        try await ProjectDetailService(api: api).exportEnvVars(projectId: projectId)
    }
}
