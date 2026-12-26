import Foundation
import Observation

/// A computer of the account with Cloud Computer on.
public struct RemoteComputer: Identifiable, Equatable, Sendable {
    /// `host_id`.
    public var id: String
    public var name: String
    /// As the computer registered: `macos`, `windows`, `linux`.
    public var platform: String
    public var isOnline: Bool
    public var lastSeenAt: Date?
    /// The level this device was last given; nil while it needs approval.
    public var access: RemoteAccess?
    var publicKey: Data
    /// The account's plan does not cover it.
    public var isPaused = false

    public var isAllowed: Bool { access != nil }
}

public enum RemotePairingState: Equatable, Sendable {
    case connecting
    /// Both screens show this (six digits; `RemoteCrypto.formatted(code:)`) until the user
    /// answers on the computer.
    case waiting(code: String)
    case approved(RemoteAccess)
    case declined
    case expired
    case failed(String)
}

/// One attempt to be let in by a computer.
@MainActor
@Observable
public final class RemotePairingSession: Identifiable {
    public nonisolated let id: String
    public private(set) var state: RemotePairingState = .connecting
    @ObservationIgnored fileprivate var task: Task<Void, Never>?

    init(computerId: String) {
        id = computerId
    }

    /// Gives up (the waiting screen was closed).
    public func cancel() {
        task?.cancel()
    }

    fileprivate func set(_ new: RemotePairingState) {
        state = new
    }
}

/// The computers and how many of them the plan covers.
struct RemoteComputerList: Equatable, Sendable {
    var computers: [RemoteComputer]
    var limit: RemoteHostLimit?
}

/// What `RemoteComputers` needs from the outside: the relay, or demo data.
@MainActor
protocol RemoteBackend: AnyObject {
    func computers() async throws -> RemoteComputerList
    func use(_ hostId: String) async throws
    func register() async throws
    func unregister(token: String?) async throws
    func pair(_ computer: RemoteComputer, onCode: @escaping @Sendable (String) async -> Void) async throws -> RemoteAccess
    func makeStore(_ computer: RemoteComputer, onEnd: @escaping @MainActor (RemoteError) -> Void) -> LocalAgentStore
    /// The computer gave this level.
    func remember(_ computer: RemoteComputer, access: RemoteAccess)
    /// The computer closed this device; `forget` when it no longer knows it at all.
    func revoke(_ hostId: String, forget: Bool)
}

/// The computers this account can use from this phone or tablet. Screens: `refresh()`,
/// `computers`, `pair(_:)`, `session(for:)`.
@MainActor
@Observable
public final class RemoteComputers {
    /// Online first, those the plan pauses after the others, then by name.
    public private(set) var computers: [RemoteComputer] = []
    /// Nil with a relay that has no limit.
    public private(set) var limit: RemoteHostLimit?
    /// `use(_:)` is running.
    public private(set) var isSwitching = false
    public private(set) var isLoading = false
    /// True after the first list that succeeded.
    public private(set) var hasLoaded = false
    /// Why the last refresh failed.
    public private(set) var error: String?
    public private(set) var sessions: [String: RemoteComputerSession] = [:]
    public private(set) var pairing: RemotePairingSession?

    @ObservationIgnored private let backend: any RemoteBackend
    @ObservationIgnored private let backgroundGrace: Duration
    @ObservationIgnored private var suspension: Task<Void, Never>?
    /// Only the latest list is taken.
    @ObservationIgnored private var listing = 0

    init(backend: any RemoteBackend, backgroundGrace: Duration = .seconds(20)) {
        self.backend = backend
        self.backgroundGrace = backgroundGrace
    }

    /// Over the relay. `account` is the signed-in user's id.
    public convenience init(relay: any RemoteRelaying, account: @escaping @MainActor () -> String?,
                            identities: RemoteIdentityStore = RemoteIdentityStore(), device: RemoteDeviceInfo? = nil,
                            backgroundGrace: Duration = .seconds(20)) {
        self.init(backend: LiveRemoteBackend(relay: relay, account: account, identities: identities, device: device ?? .current()),
                  backgroundGrace: backgroundGrace)
    }

    public func computer(_ id: String) -> RemoteComputer? { computers.first { $0.id == id } }

    public func refresh() async {
        guard !isLoading else { return }
        await load()
    }

    private func load() async {
        listing += 1
        let current = listing
        isLoading = true
        defer { if current == listing { isLoading = false } }
        do {
            let list = try await backend.computers()
            guard current == listing else { return }
            let listed = list.computers
            let wasOnline = Set(computers.filter(\.isOnline).map(\.id))
            computers = listed.sorted {
                if $0.isOnline != $1.isOnline { return $0.isOnline }
                if $0.isPaused != $1.isPaused { return $1.isPaused }
                return $0.name.localizedStandardCompare($1.name) == .orderedAscending
            }
            limit = list.limit
            hasLoaded = true
            error = nil
            for computer in listed {
                guard let session = sessions[computer.id] else { continue }
                // An upgrade, or a switch to this computer, ends the pause.
                if session.isPausedByPlan, !computer.isPaused {
                    session.retry()
                } else if computer.isOnline, !wasOnline.contains(computer.id),
                          session.state == .computerOffline || session.state == .turnedOff {
                    // A computer that came back need not wait out the backoff.
                    session.retry()
                }
            }
        } catch {
            guard current == listing else { return }
            self.error = Self.message(error)
        }
    }

    /// Makes `computerId` one of those the plan covers and reads the list again. True when it
    /// is no longer paused; false also while another switch is running.
    public func use(_ computerId: String) async throws -> Bool {
        guard !isSwitching else { return false }
        isSwitching = true
        defer { isSwitching = false }
        try await backend.use(computerId)
        // A list asked for before the switch would still show it paused.
        await load()
        return computer(computerId)?.isPaused == false
    }

    /// Tells the relay this device is signed in (at sign-in and app start). Best effort.
    public func register() async {
        try? await backend.register()
    }

    /// Sign-out: closes everything and removes this device from the relay. `token` is the one
    /// being signed out.
    public func signOut(token: String?) async {
        close()
        try? await backend.unregister(token: token)
    }

    /// Closes every connection and forgets the list.
    public func close() {
        pairing?.cancel()
        pairing = nil
        suspension?.cancel()
        sessions.values.forEach { $0.close() }
        sessions = [:]
        computers = []
        limit = nil
        listing += 1
        isLoading = false
        hasLoaded = false
        error = nil
    }

    /// Asks `computer` to let this device in. Observe the returned state; a new call replaces
    /// the previous attempt.
    @discardableResult
    public func pair(_ computer: RemoteComputer) -> RemotePairingSession {
        pairing?.cancel()
        let attempt = RemotePairingSession(computerId: computer.id)
        pairing = attempt
        attempt.task = Task { [weak self, backend] in
            do {
                let access = try await backend.pair(computer) { code in
                    await attempt.set(.waiting(code: code))
                }
                try Task.checkCancellation()
                self?.allowed(computer.id, access: access)
                attempt.set(.approved(access))
                self?.sessions[computer.id]?.retry()
            } catch is CancellationError {
            } catch RemoteError.declined {
                attempt.set(.declined)
            } catch RemoteError.expired {
                attempt.set(.expired)
            } catch {
                attempt.set(.failed(Self.message(error)))
            }
        }
        return attempt
    }

    /// The session of an allowed computer, connecting on first use.
    public func session(for computer: RemoteComputer) -> RemoteComputerSession {
        if let session = sessions[computer.id] { return session }
        let id = computer.id
        let store = backend.makeStore(computer) { [weak self] error in self?.sessions[id]?.ended(error) }
        let session = RemoteComputerSession(id: id, name: computer.name, access: computer.access, store: store)
        session.onAccess = { [weak self] access in self?.allowed(id, access: access) }
        session.onEnded = { [weak self] error in self?.ended(id, error: error) }
        sessions[id] = session
        session.start()
        return session
    }

    /// Leaves a computer's screens for good.
    public func closeSession(_ computerId: String) {
        sessions.removeValue(forKey: computerId)?.close()
    }

    /// Back in the foreground: reconnect.
    public func enterForeground() {
        suspension?.cancel()
        suspension = nil
        sessions.values.forEach { $0.resume() }
        if hasLoaded { Task { await refresh() } }
    }

    /// Closes the connections after a short grace, so a quick app switch keeps them.
    public func enterBackground() {
        suspension?.cancel()
        suspension = Task { [weak self, backgroundGrace] in
            let done = RemoteBackgroundTime.begin()
            defer { done() }
            do { try await Task.sleep(for: backgroundGrace) } catch { return }
            self?.sessions.values.forEach { $0.suspend() }
        }
    }

    private func allowed(_ id: String, access: RemoteAccess) {
        guard let index = computers.firstIndex(where: { $0.id == id }) else { return }
        computers[index].access = access
        backend.remember(computers[index], access: access)
    }

    private func ended(_ id: String, error: RemoteError) {
        if error == .paused, let index = computers.firstIndex(where: { $0.id == id }) { computers[index].isPaused = true }
        guard error == .removed || error == .notPaired else { return }
        backend.revoke(id, forget: error == .notPaired)
        if let index = computers.firstIndex(where: { $0.id == id }) { computers[index].access = nil }
    }

    static func message(_ error: Error) -> String {
        (error as? RemoteError)?.message ?? error.localizedDescription
    }
}

/// Keeps the app running for the background grace on iOS.
enum RemoteBackgroundTime {
    @MainActor
    static func begin() -> @MainActor () -> Void {
        #if os(iOS)
        var identifier = UIBackgroundTaskIdentifier.invalid
        let end: @MainActor () -> Void = {
            guard identifier != .invalid else { return }
            UIApplication.shared.endBackgroundTask(identifier)
            identifier = .invalid
        }
        identifier = UIApplication.shared.beginBackgroundTask(expirationHandler: { MainActor.assumeIsolated { end() } })
        return end
        #else
        return {}
        #endif
    }
}

#if os(iOS)
import UIKit
#endif
