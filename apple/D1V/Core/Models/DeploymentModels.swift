import Foundation

// MARK: - Deployments

/// One entry of `GET /api/deployment/{projectId}/deployments`.
public struct ProjectDeployment: Decodable, Hashable, Identifiable, Sendable {
    public enum Status: Equatable, Sendable {
        case pending, building, deploying, success, failed, cancelled
        case other(String)

        public init(raw: String) {
            switch raw.lowercased() {
            case "pending", "queued": self = .pending
            case "building", "initializing": self = .building
            case "deploying": self = .deploying
            case "success", "ready", "succeeded": self = .success
            case "failed", "error": self = .failed
            case "cancelled", "canceled": self = .cancelled
            default: self = .other(raw)
            }
        }

        public var isInProgress: Bool {
            switch self {
            case .pending, .building, .deploying: return true
            default: return false
            }
        }
    }

    public var id: String
    public var url: String?
    public var rawStatus: String
    public var environment: String
    public var createdAt: String?
    public var startedAt: String?
    public var completedAt: String?
    public var commitHash: String?
    public var vercelDeploymentId: String?
    public var vercelDeploymentUrl: String?
    public var vercelDomain: String?
    public var gitBranch: String?
    public var gitCommitSha: String?
    public var gitCommitMessage: String?
    public var gitCommitAuthor: String?
    public var deployedBy: String?
    public var durationSeconds: Int?
    public var errorMessage: String?

    private enum CodingKeys: String, CodingKey {
        case id, url, status, environment
        case createdAt = "created_at"
        case startedAt = "started_at"
        case completedAt = "completed_at"
        case commitHash = "commit_hash"
        case vercelDeploymentId = "vercel_deployment_id"
        case vercelDeploymentUrl = "vercel_deployment_url"
        case vercelDomain = "vercel_domain"
        case gitBranch = "git_branch"
        case gitCommitSha = "git_commit_sha"
        case gitCommitMessage = "git_commit_message"
        case gitCommitAuthor = "git_commit_author"
        case deployedBy = "deployed_by"
        case durationSeconds = "deployment_duration_seconds"
        case errorMessage = "error_message"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = c.lenientString(.id) ?? ""
        url = c.lenientString(.url)
        rawStatus = c.lenientString(.status) ?? ""
        environment = c.lenientString(.environment) ?? ""
        createdAt = c.lenientString(.createdAt)
        startedAt = c.lenientString(.startedAt)
        completedAt = c.lenientString(.completedAt)
        commitHash = c.lenientString(.commitHash)
        vercelDeploymentId = c.lenientString(.vercelDeploymentId)
        vercelDeploymentUrl = c.lenientString(.vercelDeploymentUrl)
        vercelDomain = c.lenientString(.vercelDomain)
        gitBranch = c.lenientString(.gitBranch)
        gitCommitSha = c.lenientString(.gitCommitSha)
        gitCommitMessage = c.lenientString(.gitCommitMessage)
        gitCommitAuthor = c.lenientString(.gitCommitAuthor)
        deployedBy = c.lenientString(.deployedBy)
        durationSeconds = c.lenientInt(.durationSeconds)
        errorMessage = c.lenientString(.errorMessage)
    }

    public var status: Status { Status(raw: rawStatus) }

    public var isProduction: Bool {
        ["prod", "production"].contains(environment.lowercased())
    }

    public var date: Date? { DateParsing.parse(createdAt ?? startedAt) }

    public var commitSha: String? {
        [gitCommitSha, commitHash].compactMap { $0?.trimmingCharacters(in: .whitespaces) }.first { !$0.isEmpty }
    }

    public var shortSha: String? { commitSha.map { String($0.prefix(7)) } }

    /// First line of the commit message.
    public var commitTitle: String? {
        let line = (gitCommitMessage ?? "").split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
        return line.trimmingCharacters(in: .whitespaces).isEmpty ? nil : line
    }

    public var primaryURL: URL? {
        [vercelDeploymentUrl, url, vercelDomain]
            .compactMap { $0?.trimmingCharacters(in: .whitespaces) }
            .first { !$0.isEmpty }
            .flatMap(WebLink.url)
    }

    public var hasLogs: Bool { !(vercelDeploymentId ?? "").isEmpty }
}

/// Response of the deployments list. Tolerates the wrapped and the bare-array shapes.
public struct ProjectDeploymentList: Decodable, Sendable {
    public var deployments: [ProjectDeployment]

    private enum CodingKeys: String, CodingKey { case deployments, items }

    public init(from decoder: Decoder) throws {
        if let list = try? decoder.singleValueContainer().decode([ProjectDeployment].self) {
            deployments = list
            return
        }
        let c = try decoder.container(keyedBy: CodingKeys.self)
        deployments = (try? c.decodeIfPresent([ProjectDeployment].self, forKey: .deployments))
            ?? (try? c.decodeIfPresent([ProjectDeployment].self, forKey: .items))
            ?? []
    }
}

/// `GET /api/deployment/logs/{vercelDeploymentId}`.
public struct DeploymentLog: Decodable, Sendable {
    public var buildLog: String
    public var fromCache: Bool
    public var durationSeconds: Int?

    private enum CodingKeys: String, CodingKey {
        case buildLog = "build_log"
        case fromCache = "from_cache"
        case durationSeconds = "build_duration_seconds"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        buildLog = c.lenientString(.buildLog) ?? ""
        fromCache = c.lenientBool(.fromCache) ?? false
        durationSeconds = c.lenientInt(.durationSeconds)
    }
}

/// Response of `POST …/preview` and `GET …/preview/status`.
public struct DeployResponse: Decodable, Equatable, Sendable {
    public var success: Bool
    public var message: String
    public var errorSummary: String?
    public var commitHash: String?
    public var productionUrl: String?
    public var vercelUrl: String?
    public var deploymentId: String?

    private enum CodingKeys: String, CodingKey {
        case success, message
        case errorSummary = "error_summary"
        case commitHash = "commit_hash"
        case productionUrl = "production_url"
        case vercelUrl = "vercel_url"
        case deploymentId = "deployment_id"
    }

    public init(success: Bool, message: String, errorSummary: String? = nil, productionUrl: String? = nil, vercelUrl: String? = nil) {
        self.success = success
        self.message = message
        self.errorSummary = errorSummary
        self.productionUrl = productionUrl
        self.vercelUrl = vercelUrl
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        success = c.lenientBool(.success) ?? false
        message = c.lenientString(.message) ?? ""
        errorSummary = c.lenientString(.errorSummary)
        commitHash = c.lenientString(.commitHash)
        productionUrl = c.lenientString(.productionUrl)
        vercelUrl = c.lenientString(.vercelUrl)
        deploymentId = c.lenientString(.deploymentId)
    }

    public var url: URL? {
        [productionUrl, vercelUrl]
            .compactMap { $0?.trimmingCharacters(in: .whitespaces) }
            .first { !$0.isEmpty }
            .flatMap(WebLink.url)
    }
}

/// Where a preview deployment stands, as far as the status endpoint tells.
public enum PreviewDeployState: Equatable, Sendable {
    /// Still running. `stage` is the provider's state name (for example `BUILDING`) when known.
    case building(stage: String?)
    case ready(URL?)
    case failed(String)
}

/// Turns successive `preview/status` responses into a `PreviewDeployState`.
///
/// The deploy runs in the background after `POST …/preview` is accepted, so for a short while the
/// status endpoint still describes the previous deployment. A "ready" or "failed" answer is only
/// believed once an in-progress state was seen, or once the grace period has passed.
public struct PreviewDeployTracker: Sendable {
    public static let gracePeriod: TimeInterval = 20
    public static let timeout: TimeInterval = 600

    public let startedAt: Date
    public private(set) var sawInProgress = false

    public init(startedAt: Date = Date()) {
        self.startedAt = startedAt
    }

    public mutating func interpret(_ response: DeployResponse, now: Date = Date()) -> PreviewDeployState {
        let elapsed = now.timeIntervalSince(startedAt)
        let settled = sawInProgress || elapsed >= PreviewDeployTracker.gracePeriod
        if elapsed >= PreviewDeployTracker.timeout {
            return .failed(response.errorSummary ?? response.message)
        }
        if response.success {
            return settled ? .ready(response.url) : .building(stage: nil)
        }
        let message = response.message.trimmingCharacters(in: .whitespacesAndNewlines)
        let lowered = message.lowercased()
        if lowered.hasPrefix("deployment state:") {
            let stage = message.dropFirst("deployment state:".count).trimmingCharacters(in: .whitespaces).uppercased()
            if ["ERROR", "CANCELED", "CANCELLED", "FAILED"].contains(stage) {
                return settled ? .failed(response.errorSummary ?? stage.capitalized) : .building(stage: nil)
            }
            sawInProgress = true
            return .building(stage: stage.isEmpty ? nil : stage)
        }
        if lowered == "dev project is being prepared" {
            sawInProgress = true
            return .building(stage: nil)
        }
        if lowered == "no deployment found" || lowered == "deployment status temporarily unavailable" || lowered.isEmpty {
            return .building(stage: nil)
        }
        return settled ? .failed(response.errorSummary ?? message) : .building(stage: nil)
    }
}

// MARK: - Production release

/// `GET /api/deployment/{projectId}/release-preflight`.
public struct ReleasePreflight: Decodable, Sendable {
    public struct Database: Decodable, Sendable {
        public var devStatus: String
        public var prodStatus: String
        public var prodProjectName: String?
        public var canCopyDevelopmentData: Bool

        private enum CodingKeys: String, CodingKey {
            case devStatus = "dev_status"
            case prodStatus = "prod_status"
            case prodProjectName = "prod_project_name"
            case canCopyDevelopmentData = "can_copy_development_data"
        }

        public init() {
            devStatus = "not_configured"
            prodStatus = "not_created"
            canCopyDevelopmentData = false
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            devStatus = c.lenientString(.devStatus) ?? "not_configured"
            prodStatus = c.lenientString(.prodStatus) ?? "not_created"
            prodProjectName = c.lenientString(.prodProjectName)
            canCopyDevelopmentData = c.lenientBool(.canCopyDevelopmentData) ?? false
        }
    }

    public var firstRelease: Bool
    public var mode: String
    public var database: Database
    public var variables: [ReleaseVariable]

    private enum CodingKeys: String, CodingKey {
        case firstRelease = "first_release"
        case mode, database, variables
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        firstRelease = c.lenientBool(.firstRelease) ?? false
        mode = c.lenientString(.mode) ?? "isolated"
        database = (try? c.decodeIfPresent(Database.self, forKey: .database)) ?? Database()
        variables = ((try? c.decodeIfPresent([ReleaseVariable].self, forKey: .variables)) ?? []).filter { !$0.key.isEmpty }
    }
}

public struct ReleaseVariable: Decodable, Hashable, Identifiable, Sendable {
    public var key: String
    public var summary: String?
    public var isSensitive: Bool
    /// `platform` (managed by D1V) or `user`.
    public var source: String
    public var valuePreview: String?
    public var prodConfigured: Bool
    public var recommendedAction: String?

    public var id: String { key }
    public var isPlatformManaged: Bool { source == "platform" }

    private enum CodingKeys: String, CodingKey {
        case key
        case summary = "description"
        case isSensitive = "is_sensitive"
        case source
        case valuePreview = "value_preview"
        case prodConfigured = "prod_configured"
        case recommendedAction = "recommended_action"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        key = c.lenientString(.key) ?? ""
        summary = c.lenientString(.summary)
        isSensitive = c.lenientBool(.isSensitive) ?? true
        source = c.lenientString(.source) ?? "user"
        valuePreview = c.lenientString(.valuePreview)
        prodConfigured = c.lenientBool(.prodConfigured) ?? false
        recommendedAction = c.lenientString(.recommendedAction)
    }
}

/// What to do with one environment variable when releasing.
public enum ReleaseEnvAction: String, CaseIterable, Identifiable, Sendable {
    case reuseDev = "reuse_dev"
    case useProdExisting = "use_prod_existing"
    case setProd = "set_prod"
    case omit

    public var id: String { rawValue }
}

/// Body of `POST /api/deployment/{projectId}/releases`.
public struct CreateReleaseRequest: Encodable, Equatable, Sendable {
    public struct Decision: Encodable, Equatable, Sendable {
        public var key: String
        public var action: String
        public var value: String?
    }

    public var idempotencyKey: String
    public var expectedDevCommitSha: String?
    public var confirmManagedReuse: Bool
    public var copyDevelopmentData: Bool
    public var environmentDecisions: [Decision]

    private enum CodingKeys: String, CodingKey {
        case idempotencyKey = "idempotency_key"
        case expectedDevCommitSha = "expected_dev_commit_sha"
        case confirmManagedReuse = "confirm_managed_reuse"
        case copyDevelopmentData = "copy_development_data"
        case environmentDecisions = "environment_decisions"
    }
}

/// The choices made in the release sheet, and the rules for when they can be submitted.
public struct ReleaseDraft: Equatable, Sendable {
    public var copyDevelopmentData = false
    public var confirmedReuse = false
    public var actions: [String: ReleaseEnvAction] = [:]
    public var values: [String: String] = [:]
    public private(set) var keys: [String] = []
    private var configuredKeys: Set<String> = []

    public init() {}

    /// Defaults: keep the production value when one exists, otherwise follow the server's recommendation.
    public init(preflight: ReleasePreflight) {
        for variable in preflight.variables {
            keys.append(variable.key)
            if variable.prodConfigured {
                configuredKeys.insert(variable.key)
                actions[variable.key] = .useProdExisting
            } else {
                actions[variable.key] = ReleaseEnvAction(rawValue: variable.recommendedAction ?? "") ?? .omit
            }
        }
    }

    /// "Keep production value" only makes sense when production already has one.
    public func availableActions(for key: String) -> [ReleaseEnvAction] {
        ReleaseEnvAction.allCases.filter { $0 != .useProdExisting || configuredKeys.contains(key) }
    }

    public var requiresReuseConfirmation: Bool {
        actions.values.contains(.reuseDev)
    }

    /// Keys set to "enter a production value" that have no value yet.
    public var keysMissingValue: [String] {
        keys.filter { actions[$0] == .setProd && (values[$0] ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }

    public var canSubmit: Bool {
        keysMissingValue.isEmpty && (!requiresReuseConfirmation || confirmedReuse)
    }

    public func request(projectId: String, expectedDevCommitSha: String? = nil, now: Date = Date()) -> CreateReleaseRequest {
        let sha = expectedDevCommitSha?.trimmingCharacters(in: .whitespaces) ?? ""
        return CreateReleaseRequest(
            idempotencyKey: "app-\(projectId)-\(Int64(now.timeIntervalSince1970 * 1_000_000))",
            expectedDevCommitSha: sha.isEmpty ? nil : sha,
            confirmManagedReuse: requiresReuseConfirmation && confirmedReuse,
            copyDevelopmentData: copyDevelopmentData,
            environmentDecisions: keys.map { key in
                let action = actions[key] ?? .omit
                return .init(key: key, action: action.rawValue, value: action == .setProd ? values[key] : nil)
            }
        )
    }
}

/// `GET /api/deployment/{projectId}/releases/{releaseId}`.
public struct ProductionRelease: Decodable, Equatable, Sendable {
    public var id: String
    public var status: String
    public var phase: String
    public var firstRelease: Bool
    public var copyDevelopmentData: Bool
    public var commitSha: String?
    public var errorCode: String?
    public var errorMessage: String?
    public var productionUrl: String?

    private enum CodingKeys: String, CodingKey {
        case releaseId = "release_id"
        case id, status, phase, error
        case firstRelease = "first_release"
        case copyDevelopmentData = "copy_development_data"
        case commitSha = "commit_sha"
        case errorCode = "error_code"
        case errorMessage = "error_message"
        case productionUrl = "production_url"
    }

    public init(id: String, status: String, phase: String, firstRelease: Bool = false, copyDevelopmentData: Bool = false,
                errorCode: String? = nil, errorMessage: String? = nil, productionUrl: String? = nil) {
        self.id = id
        self.status = status
        self.phase = phase
        self.firstRelease = firstRelease
        self.copyDevelopmentData = copyDevelopmentData
        self.errorCode = errorCode
        self.errorMessage = errorMessage
        self.productionUrl = productionUrl
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = c.lenientString(.releaseId) ?? c.lenientString(.id) ?? ""
        status = c.lenientString(.status) ?? "pending"
        phase = c.lenientString(.phase) ?? "preflight"
        firstRelease = c.lenientBool(.firstRelease) ?? false
        copyDevelopmentData = c.lenientBool(.copyDevelopmentData) ?? false
        commitSha = c.lenientString(.commitSha)
        errorCode = c.lenientString(.errorCode)
        errorMessage = c.lenientString(.errorMessage) ?? c.lenientString(.error)
        productionUrl = c.lenientString(.productionUrl)
    }

    public var isActive: Bool { status == "pending" || status == "running" }
    public var isSucceeded: Bool { status == "succeeded" }
    public var isFailed: Bool { status == "failed" }
    public var productionURL: URL? { productionUrl.flatMap(WebLink.url) }

    /// The steps shown for this release, in order. Steps that do not apply are left out.
    public var steps: [ReleasePhase] {
        ReleasePhase.allCases.filter { phase in
            switch phase {
            case .provisioningDatabase: return firstRelease
            case .copyingDevelopmentData: return copyDevelopmentData
            case .completed: return false
            default: return true
            }
        }
    }

    public func state(of step: ReleasePhase) -> ReleasePhase.StepState {
        if isSucceeded { return .done }
        let current = ReleasePhase(rawValue: phase)?.order ?? 0
        if step.order < current { return .done }
        if step.order > current { return .pending }
        if isFailed { return .failed }
        return .active
    }
}

public enum ReleasePhase: String, CaseIterable, Identifiable, Sendable {
    case preflight
    case provisioningDatabase = "provisioning_database"
    case validatingSchema = "validating_schema"
    case copyingDevelopmentData = "copying_development_data"
    case mergingCode = "merging_code"
    case syncingEnvironment = "syncing_environment"
    case deploying
    case verifying
    case completed

    public enum StepState: Equatable, Sendable { case pending, active, done, failed }

    public var id: String { rawValue }
    public var order: Int { ReleasePhase.allCases.firstIndex(of: self) ?? 0 }
}

// MARK: - Custom domains

public struct DomainDNSRecord: Decodable, Hashable, Sendable {
    public var type: String
    public var domain: String
    public var value: String
    public var purpose: String?
    public var reason: String?

    private enum CodingKeys: String, CodingKey { case type, domain, value, purpose, reason }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        type = c.lenientString(.type) ?? ""
        domain = c.lenientString(.domain) ?? ""
        value = c.lenientString(.value) ?? ""
        purpose = c.lenientString(.purpose)
        reason = c.lenientString(.reason)
    }
}

public struct ProjectDomain: Decodable, Hashable, Identifiable, Sendable {
    public var id: Int
    public var domain: String
    public var status: String
    public var isPrimary: Bool
    public var verification: [DomainDNSRecord]
    public var errorMessage: String?
    public var verifiedAt: String?
    public var createdAt: String?

    private enum CodingKeys: String, CodingKey {
        case id, domain, status, verification
        case isPrimary = "is_primary"
        case errorMessage = "error_message"
        case verifiedAt = "verified_at"
        case createdAt = "created_at"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = c.lenientInt(.id) ?? 0
        domain = c.lenientString(.domain) ?? ""
        status = c.lenientString(.status) ?? "pending_dns"
        isPrimary = c.lenientBool(.isPrimary) ?? false
        verification = ((try? c.decodeIfPresent([DomainDNSRecord].self, forKey: .verification)) ?? [])
            .filter { !$0.value.isEmpty }
        errorMessage = c.lenientString(.errorMessage)
        verifiedAt = c.lenientString(.verifiedAt)
        createdAt = c.lenientString(.createdAt)
    }

    public var isVerified: Bool { status.lowercased() == "verified" }
    public var url: URL? { WebLink.url(domain) }
}

public struct ProjectDomainList: Decodable, Sendable {
    public var platformDomain: String?
    public var domains: [ProjectDomain]

    private enum CodingKeys: String, CodingKey {
        case platformDomain = "platform_domain"
        case domains
    }

    public init(platformDomain: String?, domains: [ProjectDomain]) {
        self.platformDomain = platformDomain
        self.domains = domains
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        platformDomain = c.lenientString(.platformDomain)
        domains = (try? c.decodeIfPresent([ProjectDomain].self, forKey: .domains)) ?? []
    }
}

/// Checks a host name typed by the user before it is sent to the server.
public enum DomainName {
    /// Lower-cases, and strips a scheme, path and trailing dot.
    public static func normalize(_ raw: String) -> String {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if let range = text.range(of: "://") { text = String(text[range.upperBound...]) }
        if let slash = text.firstIndex(of: "/") { text = String(text[..<slash]) }
        while text.hasSuffix(".") { text.removeLast() }
        return text
    }

    public static func isValid(_ raw: String) -> Bool {
        let host = normalize(raw)
        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        guard host.count <= 253, labels.count >= 2 else { return false }
        return labels.allSatisfy { label in
            !label.isEmpty && label.count <= 63 && !label.hasPrefix("-") && !label.hasSuffix("-")
                && label.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }
        }
    }
}

/// Builds web URLs from values that may or may not carry a scheme.
public enum WebLink {
    public static func url(_ raw: String) -> URL? {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        return URL(string: text.contains("://") ? text : "https://\(text)")
    }

    /// The project's page on the website, optionally at a section such as `database`.
    public static func projectPage(id: String, section: String? = nil) -> URL {
        var url = URL(string: "https://www.d1v.ai/project")!.appendingPathComponent(id)
        if let section { url.appendPathComponent(section) }
        return url
    }
}
