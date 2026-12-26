import Foundation
import Observation

public enum RemoteConnectionState: Equatable, Sendable {
    case connecting
    case connected
    /// Dropped; trying again. The text says why, when known.
    case reconnecting(String?)
    /// Trying again until the computer is back.
    case computerOffline
    /// The computer no longer lets this device in; pair again.
    case accessRemoved
    /// Cloud Computer is off on that computer.
    case turnedOff
    /// The account's plan does not cover the computer.
    case paused
    /// The sign-in expired.
    case signedOut
    /// Cannot go on until something is updated or fixed; the text says what.
    case failed(String)
    /// Closed while the app is in the background.
    case suspended

    /// The text of the connection bar; nil when connected.
    public var message: String? {
        switch self {
        case .connected: nil
        case .connecting, .suspended: String(localized: "Connecting…")
        case .reconnecting(let why): why ?? String(localized: "Reconnecting…")
        case .computerOffline: RemoteError.computerOffline.message
        case .accessRemoved: RemoteError.removed.message
        case .turnedOff: RemoteError.unknownHost.message
        case .paused: RemoteError.paused.message
        case .signedOut: RemoteError.unauthorized.message
        case .failed(let why): why
        }
    }
}

extension RemoteError {
    /// Trying again by itself would only fail the same way.
    var stopsRetrying: Bool {
        switch self {
        case .removed, .notPaired, .unknownHost, .paused, .unauthorized, .version, .hostKeyMismatch, .replaced: true
        default: false
        }
    }
}

/// One computer in use: a `LocalAgentStore` over the relay, what this device may do there and
/// how the connection is. Screens use `store` as the Mac workbench does (`sessions`, `open`,
/// `selectedSessionId`, `send`, `respond`, `startSession`, …) after asking `may`/`reason`.
@MainActor
@Observable
public final class RemoteComputerSession: Identifiable {
    public nonisolated let id: String
    public private(set) var name: String
    public let store: LocalAgentStore
    /// Unsent composer text per session.
    let drafts = RemoteDrafts()
    /// Sessions whose approved plan is on its way, so it is not sent twice.
    private(set) var startingPlans: Set<LocalSessionID> = []
    /// From `remote.self`, kept current by `remote.access_changed`. Before the first answer, the
    /// level last seen on this computer.
    public private(set) var access: RemoteAccess?
    private var failure: RemoteError?
    private var isSuspended = false
    /// Reports what the computer now allows, or why it stopped allowing anything.
    @ObservationIgnored var onAccess: ((RemoteAccess) -> Void)?
    @ObservationIgnored var onEnded: ((RemoteError) -> Void)?

    init(id: String, name: String, access: RemoteAccess?, store: LocalAgentStore) {
        self.id = id
        self.name = name
        self.access = access
        self.store = store
        // A phone shows the list first: do not open (and download) a session by itself.
        store.initialSessionFilter = { _ in false }
        store.onConnected = { [weak self] in self?.connected() }
        store.onRemoteAccess = { [weak self] in self?.apply($0) }
    }

    public var state: RemoteConnectionState {
        if isSuspended { return .suspended }
        if let failure, failure.stopsRetrying {
            switch failure {
            case .removed, .notPaired: return .accessRemoved
            case .unknownHost: return .turnedOff
            case .paused: return .paused
            case .unauthorized: return .signedOut
            default: return .failed(failure.message)
            }
        }
        switch store.connection {
        case .connected: return .connected
        case .incompatible: return .failed(RemoteError.version.message)
        case .idle, .stopped, .connecting, .reconnecting:
            guard let failure else { return .connecting }
            return failure == .computerOffline || failure == .hostOffline ? .computerOffline : .reconnecting(failure.message)
        }
    }

    public var isConnected: Bool { state == .connected }

    /// It stopped because of the plan, even while suspended.
    var isPausedByPlan: Bool { failure == .paused }

    /// Starts connecting; calling it again does nothing.
    public func start() {
        store.connect(launchDaemon: false)
    }

    /// Tries again now (pull to refresh, the bar's button, or the computer came back).
    public func retry() {
        failure = nil
        isSuspended = false
        store.resumeConnection()
    }

    func suspend() {
        guard !isSuspended else { return }
        isSuspended = true
        store.suspendConnection()
    }

    func resume() {
        guard isSuspended else { return }
        isSuspended = false
        if failure?.stopsRetrying != true { store.resumeConnection() }
    }

    func close() {
        store.disconnect()
    }

    func ended(_ error: RemoteError) {
        guard !isSuspended else { return }
        failure = error
        if error.stopsRetrying {
            store.suspendConnection()
            onEnded?(error)
        }
    }

    private func connected() {
        failure = nil
        let client = store.client
        Task { [weak self] in
            // A failure here means the connection dropped; the next one asks again.
            if let info = try? await client.remoteSelf() { self?.apply(info) }
        }
    }

    private func apply(_ info: RemoteSelfInfo) {
        access = info.access
        if !info.name.isEmpty { name = info.name }
        onAccess?(info.access)
    }

    // MARK: Plans

    /// The user approved the plan: planning ends and the agent is told to go ahead.
    func carryOutPlan(in sessionId: LocalSessionID) async {
        guard may(.send, in: sessionId), may(.changeSettings, in: sessionId), store.session(sessionId)?.plan == true,
              startingPlans.insert(sessionId).inserted else { return }
        defer { startingPlans.remove(sessionId) }
        await store.carryOutPlan(in: sessionId)
    }

    /// Turns planning off without sending anything.
    func endPlanning(in sessionId: LocalSessionID) async {
        guard may(.changeSettings, in: sessionId), !store.isWorking(sessionId) else { return }
        do {
            try await store.setPlanning(false, for: sessionId)
        } catch {
            store.lastError = LocalAgentStore.message(for: error)
        }
    }

    // MARK: What the screens may offer

    public func may(_ action: RemoteAction, in sessionId: LocalSessionID? = nil) -> Bool {
        reason(for: action, in: sessionId) == nil
    }

    /// Why a control is disabled; nil when it may be used.
    public func reason(for action: RemoteAction, in sessionId: LocalSessionID? = nil) -> String? {
        guard let access, action == .read || isConnected else { return String(localized: "Connect to the computer first.") }
        return access.reason(for: action, in: sessionId.flatMap { store.session($0) })
    }

    public func may(use preset: LocalPermissionPreset, in sessionId: LocalSessionID? = nil) -> Bool {
        reason(forUsing: preset, in: sessionId) == nil
    }

    public func reason(forUsing preset: LocalPermissionPreset, in sessionId: LocalSessionID? = nil) -> String? {
        if let reason = reason(for: .changeSettings, in: sessionId) { return reason }
        return access?.reason(forUsing: preset)
    }

    /// Folders a new session may start in: those the computer already has sessions in.
    public var projectFolders: [String] {
        var seen: Set<String> = []
        return store.sessions.compactMap { session in
            let folder = session.folder
            return seen.insert(folder).inserted ? folder : nil
        }
    }
}
