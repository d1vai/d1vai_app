import Foundation
import Network
import Observation
import SwiftUI

/// Reports whether this device has a usable network path at all (Wi-Fi, Ethernet, cellular).
/// `NWPathMonitor` in the app; tests and demo mode inject their own.
public protocol NetworkPathSource: AnyObject, Sendable {
    /// Starts reporting. `onChange` is called on an arbitrary queue, once at start and then on
    /// every change, with true when the path is satisfied.
    func start(_ onChange: @escaping @Sendable (Bool) -> Void)
    func stop()
}

/// The system's network path, from `NWPathMonitor`.
public final class SystemNetworkPath: NetworkPathSource, @unchecked Sendable {
    private let monitor = NWPathMonitor()
    private let queue = DispatchQueue(label: "ai.d1v.connectivity")

    public init() {}

    public func start(_ onChange: @escaping @Sendable (Bool) -> Void) {
        monitor.pathUpdateHandler = { path in onChange(path.status == .satisfied) }
        monitor.start(queue: queue)
    }

    public func stop() {
        monitor.cancel()
    }
}

/// A path that never changes: always available (previews, demo screenshots), or never.
public final class FixedNetworkPath: NetworkPathSource, @unchecked Sendable {
    private let available: Bool

    public init(available: Bool) {
        self.available = available
    }

    public func start(_ onChange: @escaping @Sendable (Bool) -> Void) {
        onChange(available)
    }

    public func stop() {}
}

/// The one source of truth for "can this app reach D1V right now".
///
/// Two inputs: the device's network path, and what requests to the D1V server last said. A
/// request that fails with a network error (no connection, host not found, timed out…) flips it
/// offline even while the path looks fine (Wi-Fi without internet, a LAN-only network); any
/// later answer from the server, even an error status, flips it back. While the server is
/// marked unreachable on a usable path, `probe` is tried with a growing pause until it answers.
///
/// Views read the result as `@Environment(\.isOnline)` (see `ConnectivityEnvironment`).
@MainActor
@Observable
public final class ConnectivityMonitor {
    /// The device has a usable network path.
    public private(set) var pathAvailable = true
    /// What the D1V server last said: true when it answered, false after a network error, nil
    /// before the first request (or after the path came back, until a request says otherwise).
    public private(set) var serverReachable: Bool?

    /// Online unless there is no path, or the server was found unreachable.
    public var isOnline: Bool { pathAvailable && serverReachable != false }

    /// Asks the server whether it answers; true when it did.
    @ObservationIgnored public var probe: (@Sendable () async -> Bool)?
    /// Pauses between probes while the server is unreachable; the last one repeats.
    @ObservationIgnored public var probeDelays: [Duration] = [.seconds(3), .seconds(10), .seconds(30), .seconds(60)]
    /// Called on the main actor whenever `isOnline` changes.
    @ObservationIgnored public var onChange: ((Bool) -> Void)?

    @ObservationIgnored private let source: NetworkPathSource
    @ObservationIgnored private var probeTask: Task<Void, Never>?
    @ObservationIgnored private var started = false

    public init(source: NetworkPathSource) {
        self.source = source
    }

    /// Starts watching the network path. Safe to call more than once.
    public func start() {
        guard !started else { return }
        started = true
        source.start { [weak self] satisfied in
            Task { @MainActor in self?.pathChanged(satisfied) }
        }
    }

    public func stop() {
        source.stop()
        probeTask?.cancel()
        probeTask = nil
        started = false
    }

    // MARK: Inputs

    /// The device's network path changed.
    public func pathChanged(_ satisfied: Bool) {
        let before = isOnline
        let cameBack = satisfied && !pathAvailable
        pathAvailable = satisfied
        if !satisfied {
            probeTask?.cancel()
            probeTask = nil
        } else if cameBack, serverReachable == false {
            // A new path: assume the server is reachable until a request says otherwise, and
            // ask it right away.
            serverReachable = nil
            probeSoon()
        }
        notify(before)
    }

    /// A request to the D1V server got an answer (any status).
    public func serverAnswered() {
        let before = isOnline
        serverReachable = true
        probeTask?.cancel()
        probeTask = nil
        notify(before)
    }

    /// A request to the D1V server failed with a network error.
    public func serverUnreachable() {
        let before = isOnline
        serverReachable = false
        if pathAvailable, probeTask == nil { startProbing() }
        notify(before)
    }

    /// Feeds one request outcome: an answer, a network error, or something else (ignored).
    public func record(_ outcome: RequestOutcome) {
        switch outcome {
        case .answered: serverAnswered()
        case .networkError: serverUnreachable()
        case .other: break
        }
    }

    public enum RequestOutcome: Equatable, Sendable {
        case answered, networkError, other
    }

    // MARK: Classification

    /// True for failures that mean the server could not be reached at all.
    public nonisolated static func isNetworkError(_ error: Error) -> Bool {
        guard let url = error as? URLError else { return false }
        switch url.code {
        case .notConnectedToInternet, .networkConnectionLost, .cannotFindHost, .cannotConnectToHost,
             .dnsLookupFailed, .timedOut, .internationalRoamingOff, .dataNotAllowed, .callIsActive,
             .secureConnectionFailed, .cannotLoadFromNetwork:
            return true
        default:
            return false
        }
    }

    // MARK: Probing

    private func probeSoon() {
        probeTask?.cancel()
        probeTask = Task { [weak self] in
            guard let probe = self?.probe else { return }
            let answered = await probe()
            guard !Task.isCancelled else { return }
            await MainActor.run {
                guard let self else { return }
                self.probeTask = nil
                if answered { self.serverAnswered() } else { self.serverUnreachable() }
            }
        }
    }

    private func startProbing() {
        guard let probe else { return }
        let delays = probeDelays
        probeTask = Task { [weak self] in
            var attempt = 0
            while !Task.isCancelled {
                let delay = delays.isEmpty ? .seconds(30) : delays[min(attempt, delays.count - 1)]
                try? await Task.sleep(for: delay)
                guard !Task.isCancelled else { return }
                if await probe() {
                    await MainActor.run {
                        guard let self else { return }
                        self.probeTask = nil
                        self.serverAnswered()
                    }
                    return
                }
                attempt += 1
            }
        }
    }

    private func notify(_ before: Bool) {
        if before != isOnline { onChange?(isOnline) }
    }
}

// MARK: - Environment

/// What the cloud side of the app can do right now.
public enum CloudAvailability: Equatable, Sendable {
    case available
    /// No connection to the D1V server.
    case offline
    /// Online, but nobody is signed in (the local workbench used without an account).
    case signedOut

    public static func make(isOnline: Bool, isSignedIn: Bool) -> CloudAvailability {
        if !isOnline { return .offline }
        return isSignedIn ? .available : .signedOut
    }
}

extension EnvironmentValues {
    /// False while the D1V server cannot be reached. Set at the root from `ConnectivityMonitor`.
    @Entry public var isOnline = true
    /// Whether cloud features work: online and signed in. Set at the root.
    @Entry public var cloudAvailability = CloudAvailability.available
}

/// Publishes the monitor's state into the environment, so views re-render when it changes.
struct ConnectivityEnvironment: ViewModifier {
    let connectivity: ConnectivityMonitor
    let auth: AuthStore

    func body(content: Content) -> some View {
        content
            .environment(\.isOnline, connectivity.isOnline)
            .environment(\.cloudAvailability, CloudAvailability.make(isOnline: connectivity.isOnline, isSignedIn: auth.isSignedIn))
    }
}
