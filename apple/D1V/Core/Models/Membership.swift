import Foundation

/// Subscription tiers.
public enum Plan: String, Codable, CaseIterable, Sendable {
    case free, build, launch

    public init(from decoder: Decoder) throws {
        let raw = (try? decoder.singleValueContainer().decode(String.self)) ?? ""
        self = Plan(rawValue: raw.lowercased()) ?? .free
    }

    /// Product name; not translated.
    public var displayName: String {
        switch self {
        case .free: return "Free"
        case .build: return "Build"
        case .launch: return "Launch"
        }
    }
}

/// Plan, limits and current usage, from `GET /api/user/membership`.
public struct Membership: Codable, Equatable, Sendable {
    public struct Limits: Codable, Equatable, Sendable {
        public var maxProjects: Int
        /// `nil` means unlimited.
        public var workspaceSecondsPerMonth: Int?
        public var workspaceProfile: String
        public var workspaceStorageGib: Int
        /// Computers usable from other devices; nil from an older server.
        public var maxCloudComputers: Int?

        private enum CodingKeys: String, CodingKey {
            case maxProjects = "max_projects"
            case workspaceSecondsPerMonth = "workspace_seconds_per_month"
            case workspaceProfile = "workspace_profile"
            case workspaceStorageGib = "workspace_storage_gib"
            case maxCloudComputers = "max_cloud_computers"
        }

        public init(maxProjects: Int, workspaceSecondsPerMonth: Int?, workspaceProfile: String = "", workspaceStorageGib: Int = 0,
                    maxCloudComputers: Int? = nil) {
            self.maxProjects = maxProjects
            self.workspaceSecondsPerMonth = workspaceSecondsPerMonth
            self.workspaceProfile = workspaceProfile
            self.workspaceStorageGib = workspaceStorageGib
            self.maxCloudComputers = maxCloudComputers
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            maxProjects = c.lenientInt(.maxProjects) ?? 0
            workspaceSecondsPerMonth = c.lenientInt(.workspaceSecondsPerMonth)
            workspaceProfile = c.lenientString(.workspaceProfile) ?? ""
            workspaceStorageGib = c.lenientInt(.workspaceStorageGib) ?? 0
            maxCloudComputers = c.lenientInt(.maxCloudComputers)
        }
    }

    public struct Usage: Codable, Equatable, Sendable {
        public var projects: Int
        public var workspaceSeconds: Int
        public var periodStart: String?
        public var periodEnd: String?

        private enum CodingKeys: String, CodingKey {
            case projects
            case workspaceSeconds = "workspace_seconds"
            case periodStart = "period_start"
            case periodEnd = "period_end"
        }

        public init(projects: Int, workspaceSeconds: Int, periodStart: String? = nil, periodEnd: String? = nil) {
            self.projects = projects
            self.workspaceSeconds = workspaceSeconds
            self.periodStart = periodStart
            self.periodEnd = periodEnd
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            projects = c.lenientInt(.projects) ?? 0
            workspaceSeconds = c.lenientInt(.workspaceSeconds) ?? 0
            periodStart = c.lenientString(.periodStart)
            periodEnd = c.lenientString(.periodEnd)
        }
    }

    public var isMember: Bool
    public var plan: Plan
    /// `free`, `subscription` or `grant`.
    public var source: String
    public var expiresAt: String?
    /// When false the server reports limits but does not block anything yet.
    public var enforced: Bool
    public var limits: Limits
    public var usage: Usage
    public var canCreateProject: Bool
    public var canUseCloudWorkspace: Bool

    private enum CodingKeys: String, CodingKey {
        case isMember = "is_member"
        case plan, source
        case expiresAt = "expires_at"
        case enforced, limits, usage
        case canCreateProject = "can_create_project"
        case canUseCloudWorkspace = "can_use_cloud_workspace"
    }

    public init(isMember: Bool, plan: Plan, source: String, expiresAt: String? = nil, enforced: Bool = true,
                limits: Limits, usage: Usage, canCreateProject: Bool = true, canUseCloudWorkspace: Bool = true) {
        self.isMember = isMember
        self.plan = plan
        self.source = source
        self.expiresAt = expiresAt
        self.enforced = enforced
        self.limits = limits
        self.usage = usage
        self.canCreateProject = canCreateProject
        self.canUseCloudWorkspace = canUseCloudWorkspace
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        isMember = c.lenientBool(.isMember) ?? false
        plan = (try? c.decodeIfPresent(Plan.self, forKey: .plan)) ?? .free
        source = c.lenientString(.source) ?? "free"
        expiresAt = c.lenientString(.expiresAt)
        enforced = c.lenientBool(.enforced) ?? false
        limits = (try? c.decodeIfPresent(Limits.self, forKey: .limits)) ?? Limits(maxProjects: 0, workspaceSecondsPerMonth: nil)
        usage = (try? c.decodeIfPresent(Usage.self, forKey: .usage)) ?? Usage(projects: 0, workspaceSeconds: 0)
        canCreateProject = c.lenientBool(.canCreateProject) ?? true
        canUseCloudWorkspace = c.lenientBool(.canUseCloudWorkspace) ?? true
    }

    // MARK: - Derived values

    public var hasUnlimitedWorkspaceHours: Bool { limits.workspaceSecondsPerMonth == nil }

    /// Projects used as a 0…1 fraction of the limit.
    public var projectsFraction: Double {
        guard limits.maxProjects > 0 else { return usage.projects > 0 ? 1 : 0 }
        return min(1, max(0, Double(usage.projects) / Double(limits.maxProjects)))
    }

    /// Workspace time used as a 0…1 fraction; `nil` when unlimited.
    public var workspaceFraction: Double? {
        guard let limit = limits.workspaceSecondsPerMonth else { return nil }
        guard limit > 0 else { return 1 }
        return min(1, max(0, Double(usage.workspaceSeconds) / Double(limit)))
    }

    public var workspaceHoursUsed: Double { Double(usage.workspaceSeconds) / 3600 }

    public var workspaceHoursLimit: Double? {
        limits.workspaceSecondsPerMonth.map { Double($0) / 3600 }
    }

    public var expirationDate: Date? { DateParsing.parse(expiresAt) }
    public var periodEndDate: Date? { DateParsing.parse(usage.periodEnd) }
}
