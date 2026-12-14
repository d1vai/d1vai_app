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
    @ObservationIgnored private var inFlight: Task<Void, Never>?
    @ObservationIgnored private var generation = 0

    @ObservationIgnored private let cache: OfflineCache?
    static let cacheKey = "membership"

    /// - Parameter cache: keeps the last plan so an offline launch still shows it.
    public init(api: APIClient, cache: OfflineCache? = nil) {
        self.service = UserService(api: api)
        self.cache = cache
        self.membership = cache?.load(Membership.self, key: Self.cacheKey)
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
    ///
    /// Concurrent calls share one request, and the request is not tied to the caller's task: at
    /// launch several views ask at once and a view's task may be cancelled while the request is
    /// in flight, which used to leave the plan unloaded (shown as Free) until a manual refresh.
    public func refresh() async {
        if let inFlight {
            await inFlight.value
            return
        }
        let generation = self.generation
        let request = Task { @MainActor [service] in
            isLoading = true
            defer { isLoading = false }
            do {
                let loaded = try await service.membership()
                // Signed out (or switched account) while the request was in flight.
                guard generation == self.generation else { return }
                membership = loaded
                lastError = nil
                cache?.save(loaded, key: Self.cacheKey)
            } catch {
                let apiError = error.asAPIError
                if !apiError.isCancelled { lastError = apiError }
            }
        }
        inFlight = request
        await request.value
        if inFlight == request { inFlight = nil }
    }

    public func reset() {
        generation += 1
        inFlight?.cancel()
        inFlight = nil
        membership = nil
        lastError = nil
        cache?.remove(key: Self.cacheKey)
    }
}
