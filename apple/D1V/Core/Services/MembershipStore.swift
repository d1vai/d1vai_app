import Foundation
import Observation

/// The signed-in user's plan, limits and usage, shared by every screen that shows or gates on them.
@MainActor
@Observable
public final class MembershipStore {
    public private(set) var membership: Membership?
    public private(set) var isLoading = false
    public private(set) var lastError: APIError?

    @ObservationIgnored private let service: UserService

    public init(api: APIClient) {
        self.service = UserService(api: api)
    }

    public var plan: Plan { membership?.plan ?? .free }

    /// False only when the server enforces limits and reports the project limit as reached.
    public var canCreateProject: Bool {
        guard let membership, membership.enforced else { return true }
        return membership.canCreateProject
    }

    /// False only when the server enforces limits and this month's workspace hours are used up.
    public var canUseCloudWorkspace: Bool {
        guard let membership, membership.enforced else { return true }
        return membership.canUseCloudWorkspace
    }

    /// Reloads from the server. Call after anything that changes usage (create/delete project, purchase).
    public func refresh() async {
        guard !isLoading else { return }
        isLoading = true
        defer { isLoading = false }
        do {
            membership = try await service.membership()
            lastError = nil
        } catch {
            let apiError = error.asAPIError
            if !apiError.isCancelled { lastError = apiError }
        }
    }

    public func reset() {
        membership = nil
        lastError = nil
    }
}
