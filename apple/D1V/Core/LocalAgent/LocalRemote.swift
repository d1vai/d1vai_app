import Foundation
import Observation

// "Cloud Computer": phones and tablets signed in to the same D1V account use this Mac's local
// sessions through the relay. The daemon does the work; this app only turns it on, lets devices
// in and says what each may do. Contract: d1v-cli/docs/local-daemon/remote-control.md (4 to 6).

extension LocalMethod {
    public static let remoteStatus = "remote.status"
    public static let remoteEnable = "remote.enable"
    public static let remoteDisable = "remote.disable"
    public static let remoteSet = "remote.set"
    public static let remoteRespond = "remote.respond"
    public static let remoteUpdateDevice = "remote.update_device"
    public static let remoteRemoveDevice = "remote.remove_device"
}

extension LocalNotificationMethod {
    public static let remoteChanged = "remote.changed"
}

/// The link between the daemon and the relay.
public enum LocalRemoteConnection: String, LocalWireEnum, CaseIterable {
    case off, connecting, online, offline, rejected, unknown
}

/// What a device may do.
public enum LocalRemoteAccess: String, LocalWireEnum, CaseIterable {
    case view, control, full, unknown

    /// The levels that can be chosen.
    public static let levels: [LocalRemoteAccess] = [.view, .control, .full]
}

/// A device that was let in.
public struct LocalRemoteDevice: Codable, Equatable, Identifiable, Sendable {
    public var deviceId: String
    public var name: String
    public var platform: String
    public var model: String
    public var access: LocalRemoteAccess
    public var online: Bool
    public var addedAt: Int64
    public var lastSeenAt: Int64

    public var id: String { deviceId }

    public init(deviceId: String, name: String, platform: String, model: String = "", access: LocalRemoteAccess = .control,
                online: Bool = false, addedAt: Int64 = 0, lastSeenAt: Int64 = 0) {
        self.deviceId = deviceId
        self.name = name
        self.platform = platform
        self.model = model
        self.access = access
        self.online = online
        self.addedAt = addedAt
        self.lastSeenAt = lastSeenAt
    }

    enum CodingKeys: String, CodingKey {
        case deviceId = "device_id"
        case name, platform, model, access, online
        case addedAt = "added_at"
        case lastSeenAt = "last_seen_at"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        deviceId = try c.decode(String.self, forKey: .deviceId)
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        platform = try c.decodeIfPresent(String.self, forKey: .platform) ?? ""
        model = try c.decodeIfPresent(String.self, forKey: .model) ?? ""
        access = try c.decodeIfPresent(LocalRemoteAccess.self, forKey: .access) ?? .unknown
        online = try c.decodeIfPresent(Bool.self, forKey: .online) ?? false
        addedAt = try c.decodeIfPresent(Int64.self, forKey: .addedAt) ?? 0
        lastSeenAt = try c.decodeIfPresent(Int64.self, forKey: .lastSeenAt) ?? 0
    }
}

/// A device asking to be let in.
public struct LocalRemoteRequest: Codable, Equatable, Identifiable, Sendable {
    public var requestId: String
    public var deviceId: String
    public var name: String
    public var platform: String
    public var model: String
    public var code: String
    /// Unix ms; 0 when the daemon gives none.
    public var expiresAt: Int64

    public var id: String { requestId }

    public init(requestId: String, deviceId: String, name: String, platform: String, model: String = "", code: String,
                expiresAt: Int64 = 0) {
        self.requestId = requestId
        self.deviceId = deviceId
        self.name = name
        self.platform = platform
        self.model = model
        self.code = code
        self.expiresAt = expiresAt
    }

    enum CodingKeys: String, CodingKey {
        case requestId = "request_id"
        case deviceId = "device_id"
        case name, platform, model, code
        case expiresAt = "expires_at"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        requestId = try c.decode(String.self, forKey: .requestId)
        deviceId = try c.decodeIfPresent(String.self, forKey: .deviceId) ?? ""
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        platform = try c.decodeIfPresent(String.self, forKey: .platform) ?? ""
        model = try c.decodeIfPresent(String.self, forKey: .model) ?? ""
        code = try c.decodeIfPresent(String.self, forKey: .code) ?? ""
        expiresAt = try c.decodeIfPresent(Int64.self, forKey: .expiresAt) ?? 0
    }

    public func isExpired(now: Date = Date()) -> Bool {
        expiresAt > 0 && Double(expiresAt) / 1_000 <= now.timeIntervalSince1970
    }
}

/// `RemoteStatus`.
public struct LocalRemoteStatus: Codable, Equatable, Sendable {
    public var enabled: Bool
    public var connection: LocalRemoteConnection
    public var problem: String?
    public var name: String
    public var hostId: String
    public var accountId: String?
    public var accountLabel: String?
    public var keepAwake: Bool
    public var devices: [LocalRemoteDevice]
    public var requests: [LocalRemoteRequest]
    /// Devices of the account that are not in `devices`.
    public var signedIn: [LocalRemoteDevice]
    /// The relay's last word on the plan; an older daemon or relay says nothing.
    public var paused: Bool
    public var plan: String?
    public var maxComputers: Int?

    public init(enabled: Bool = false, connection: LocalRemoteConnection = .off, problem: String? = nil, name: String = "",
                hostId: String = "", accountId: String? = nil, accountLabel: String? = nil, keepAwake: Bool = true,
                devices: [LocalRemoteDevice] = [], requests: [LocalRemoteRequest] = [], signedIn: [LocalRemoteDevice] = [],
                paused: Bool = false, plan: String? = nil, maxComputers: Int? = nil) {
        self.enabled = enabled
        self.connection = connection
        self.problem = problem
        self.name = name
        self.hostId = hostId
        self.accountId = accountId
        self.accountLabel = accountLabel
        self.keepAwake = keepAwake
        self.devices = devices
        self.requests = requests
        self.signedIn = signedIn
        self.paused = paused
        self.plan = plan
        self.maxComputers = maxComputers
    }

    enum CodingKeys: String, CodingKey {
        case enabled, connection, problem, name, devices, requests, paused, plan
        case maxComputers = "max_computers"
        case hostId = "host_id"
        case accountId = "account_id"
        case accountLabel = "account_label"
        case keepAwake = "keep_awake"
        case signedIn = "signed_in"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try c.decode(Bool.self, forKey: .enabled)
        connection = try c.decodeIfPresent(LocalRemoteConnection.self, forKey: .connection) ?? .unknown
        problem = try c.decodeIfPresent(String.self, forKey: .problem)
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        hostId = try c.decodeIfPresent(String.self, forKey: .hostId) ?? ""
        accountId = try c.decodeIfPresent(String.self, forKey: .accountId).flatMap { $0.isEmpty ? nil : $0 }
        accountLabel = try c.decodeIfPresent(String.self, forKey: .accountLabel)
        keepAwake = try c.decodeIfPresent(Bool.self, forKey: .keepAwake) ?? true
        devices = try c.decodeIfPresent([LocalRemoteDevice].self, forKey: .devices) ?? []
        requests = try c.decodeIfPresent([LocalRemoteRequest].self, forKey: .requests) ?? []
        signedIn = try c.decodeIfPresent([LocalRemoteDevice].self, forKey: .signedIn) ?? []
        paused = c.lenientBool(.paused) ?? false
        plan = c.lenientString(.plan)
        maxComputers = c.lenientInt(.maxComputers)
    }
}

/// `remote.enable` params. The user token is a secret: `description` never shows it.
public struct LocalRemoteEnableParams: Codable, Equatable, Sendable, CustomStringConvertible, CustomDebugStringConvertible {
    public var userToken: String
    public var accountId: String
    public var accountLabel: String
    public var name: String

    public init(userToken: String, accountId: String, accountLabel: String, name: String) {
        self.userToken = userToken
        self.accountId = accountId
        self.accountLabel = accountLabel
        self.name = name
    }

    enum CodingKeys: String, CodingKey {
        case userToken = "user_token"
        case accountId = "account_id"
        case accountLabel = "account_label"
        case name
    }

    public var description: String { "LocalRemoteEnableParams(account_id: \(accountId), user_token: <redacted>)" }
    public var debugDescription: String { description }
}

struct LocalRemoteDisableParams: Codable, Sendable {
    var forget: Bool
}

struct LocalRemoteSetParams: Codable, Sendable {
    var keepAwake: Bool?
    var name: String?

    enum CodingKeys: String, CodingKey {
        case keepAwake = "keep_awake"
        case name
    }
}

struct LocalRemoteRespondParams: Codable, Sendable {
    var requestId: String
    var allow: Bool
    var access: LocalRemoteAccess?

    enum CodingKeys: String, CodingKey {
        case requestId = "request_id"
        case allow, access
    }
}

struct LocalRemoteDeviceParams: Codable, Sendable {
    var deviceId: String
    var access: LocalRemoteAccess?

    enum CodingKeys: String, CodingKey {
        case deviceId = "device_id"
        case access
    }
}

extension LocalClient {
    private func remote<P: Encodable & Sendable>(_ method: String, _ params: P, timeout: Duration? = nil) async throws -> LocalRemoteStatus {
        try await call(method, params, as: LocalRemoteStatus.self, timeout: timeout)
    }

    func remoteStatus() async throws -> LocalRemoteStatus {
        try await remote(LocalMethod.remoteStatus, LocalEmpty())
    }

    /// The daemon registers with the relay before it answers, so this may take a while.
    func remoteEnable(_ params: LocalRemoteEnableParams) async throws -> LocalRemoteStatus {
        try await remote(LocalMethod.remoteEnable, params, timeout: .seconds(45))
    }

    func remoteDisable(forget: Bool) async throws -> LocalRemoteStatus {
        try await remote(LocalMethod.remoteDisable, LocalRemoteDisableParams(forget: forget))
    }

    func remoteSet(keepAwake: Bool) async throws -> LocalRemoteStatus {
        try await remote(LocalMethod.remoteSet, LocalRemoteSetParams(keepAwake: keepAwake))
    }

    func remoteRespond(requestId: String, allow: Bool, access: LocalRemoteAccess?) async throws -> LocalRemoteStatus {
        try await remote(LocalMethod.remoteRespond, LocalRemoteRespondParams(requestId: requestId, allow: allow, access: access))
    }

    func remoteUpdateDevice(_ deviceId: String, access: LocalRemoteAccess) async throws -> LocalRemoteStatus {
        try await remote(LocalMethod.remoteUpdateDevice, LocalRemoteDeviceParams(deviceId: deviceId, access: access))
    }

    func remoteRemoveDevice(_ deviceId: String) async throws -> LocalRemoteStatus {
        try await remote(LocalMethod.remoteRemoveDevice, LocalRemoteDeviceParams(deviceId: deviceId))
    }
}

#if os(macOS)
/// The signed-in D1V user, as the daemon is told.
struct LocalRemoteAccount: Equatable, Sendable {
    var id: String
    var label: String
}

/// What Cloud Computer is doing, in the words of the account menu.
public enum CloudComputerState: Equatable, Sendable {
    case signedOut, off, connecting, ready
    case connected(Int)
    /// A device is waiting to be allowed; its name.
    case asking(String)
    case offline
    /// The account's plan does not cover this Mac: phones are refused.
    case paused
    /// The relay no longer accepts this Mac.
    case rejected

    public var line: String {
        switch self {
        case .signedOut: String(localized: "Sign in to use it")
        case .off: String(localized: "Use it from your phone too")
        case .connecting: String(localized: "Connecting…")
        case .ready: String(localized: "Ready for your phone")
        case .connected(let count):
            count == 1 ? String(localized: "1 device connected") : String(localized: "\(count) devices connected")
        case .asking(let name): String(localized: "\(name) wants to connect")
        case .offline: String(localized: "No connection, retrying…")
        case .paused: String(localized: "Paused by your plan")
        case .rejected: String(localized: "Turn it off and on again")
        }
    }
}

/// Cloud Computer as the account menu, the settings page and the request sheet see it.
@MainActor @Observable
public final class LocalRemoteControl {
    /// Set at sign-out until the daemon has forgotten the account's devices.
    static let forgetKey = "remote.forgetPending"

    public private(set) var status: LocalRemoteStatus?
    /// False once the daemon answered `method_not_found` (an older one): the feature is hidden.
    public private(set) var isSupported = true
    public private(set) var error: String?
    /// What the switch shows while the daemon has not answered yet.
    private var switching: Bool?
    /// Requests whose sheet was closed without an answer.
    private var dismissed: Set<String> = []
    /// Requests answered here or past their time.
    private var gone: Set<String> = []
    /// Bumped each time the user turns it on here.
    public private(set) var turnedOnCount = 0
    /// `useInstead()` is running, and why it failed.
    public private(set) var isSwitchingComputer = false
    public private(set) var useError: String?

    /// Nil when nobody is signed in (or this daemon must not be told who is).
    @ObservationIgnored var account: () -> LocalRemoteAccount? = { nil }
    /// The login token, read only for `remote.enable`.
    @ObservationIgnored var userToken: () -> String? = { nil }
    /// The relay as the signed-in user; the daemon has no call for the plan.
    @ObservationIgnored var relay: (any RemoteRelaying)?
    @ObservationIgnored private var isAskingPlan = false
    @ObservationIgnored var deviceName: () async -> String = { await Task.detached { MacDeviceIdentity.shared.displayName }.value }
    /// A device started asking, and a request went away.
    @ObservationIgnored var onRequest: (LocalRemoteRequest) -> Void = { _ in }
    @ObservationIgnored var onRequestGone: (String) -> Void = { _ in }
    @ObservationIgnored private var announced: Set<String> = []
    @ObservationIgnored private var expiry: Task<Void, Never>?
    @ObservationIgnored private var forgettingOtherAccount = false
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let client: LocalClient

    init(client: LocalClient, defaults: UserDefaults = .standard) {
        self.client = client
        self.defaults = defaults
    }

    // MARK: Derived

    public var isOn: Bool { switching ?? status?.enabled ?? false }
    public var isSwitching: Bool { switching != nil }
    public var isSignedIn: Bool { account() != nil }
    /// Phones are refused because of the plan.
    public var isPaused: Bool { isSignedIn && isOn && status?.paused == true }
    /// The switch can be used: somebody is signed in and the daemon has answered.
    public var canSwitch: Bool { isSignedIn && status != nil && !isSwitching }

    /// Requests still waiting for an answer, in the daemon's order.
    public var requests: [LocalRemoteRequest] {
        guard isOn else { return [] }
        return (status?.requests ?? []).filter { !gone.contains($0.id) && !$0.isExpired() }
    }

    /// The request the sheet shows: the first one not closed without an answer.
    public var presentedRequest: LocalRemoteRequest? {
        requests.first { !dismissed.contains($0.id) }
    }

    public var state: CloudComputerState {
        if !isSignedIn { return .signedOut }
        guard isOn else { return .off }
        if let request = requests.first { return .asking(request.name) }
        if switching == true { return .connecting }
        switch status?.connection ?? .connecting {
        case .online:
            if status?.paused == true { return .paused }
            let count = status?.devices.filter(\.online).count ?? 0
            return count > 0 ? .connected(count) : .ready
        case .offline: return .offline
        case .rejected: return .rejected
        case .off, .connecting, .unknown: return .connecting
        }
    }

    // MARK: From the daemon

    public func refresh() async {
        do {
            if defaults.bool(forKey: Self.forgetKey) {
                apply(try await client.remoteDisable(forget: true))
                defaults.removeObject(forKey: Self.forgetKey)
            } else {
                apply(try await client.remoteStatus())
            }
            isSupported = true
        } catch {
            if error.isMethodNotFound {
                isSupported = false
                defaults.removeObject(forKey: Self.forgetKey)
            }
        }
    }

    func apply(_ next: LocalRemoteStatus) {
        // Another account's computer is never shown as this user's: forget it.
        if let account = account(), let owner = next.accountId, owner != account.id {
            status = nil
            guard !forgettingOtherAccount else { return }
            forgettingOtherAccount = true
            Task {
                defer { forgettingOtherAccount = false }
                do { apply(try await client.remoteDisable(forget: true)) } catch { fail(error) }
            }
            return
        }
        if !next.paused { useError = nil }
        if status != next { status = next }
        track(next)
    }

    /// Announces new requests, takes back those that went away and waits for the next expiry.
    private func track(_ next: LocalRemoteStatus) {
        let waiting = next.enabled ? next.requests.filter { !$0.isExpired() } : []
        let ids = Set(waiting.map(\.id))
        for id in announced.subtracting(ids) { onRequestGone(id) }
        for request in waiting where !announced.contains(request.id) && !gone.contains(request.id) { onRequest(request) }
        announced = ids
        dismissed.formIntersection(ids)
        gone.formIntersection(ids)
        expiry?.cancel()
        expiry = nil
        guard let first = waiting.map(\.expiresAt).filter({ $0 > 0 }).min() else { return }
        let delay = max(Double(first) / 1_000 - Date().timeIntervalSince1970, 0)
        expiry = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay + 0.05))
            guard !Task.isCancelled else { return }
            self?.expire()
        }
    }

    private func expire() {
        guard let status else { return }
        gone.formUnion(status.requests.filter { $0.isExpired() }.map(\.id))
        track(status)
    }

    // MARK: Actions

    /// Turns the switch at once and puts it back when the daemon refuses.
    public func setEnabled(_ enabled: Bool) async {
        guard switching == nil else { return }
        switching = enabled
        error = nil
        defer { switching = nil }
        do {
            if enabled {
                guard let account = account(), let token = userToken(), !token.isEmpty else { return }
                defaults.removeObject(forKey: Self.forgetKey)
                let params = LocalRemoteEnableParams(userToken: token, accountId: account.id, accountLabel: account.label,
                                                     name: await deviceName())
                apply(try await client.remoteEnable(params))
                turnedOnCount += 1
            } else {
                apply(try await client.remoteDisable(forget: false))
            }
        } catch {
            fail(error)
        }
    }

    /// Signing out: closes everything and forgets the devices. When the daemon cannot be reached
    /// now, the next `refresh()` does it.
    func signOut() async {
        defaults.set(true, forKey: Self.forgetKey)
        do {
            _ = try await client.remoteDisable(forget: true)
            defaults.removeObject(forKey: Self.forgetKey)
        } catch {
            if error.isMethodNotFound { defaults.removeObject(forKey: Self.forgetKey) }
        }
        status = nil
    }

    /// While paused: asking the relay for the list makes it read the plan again, and the daemon
    /// hears of a change from the relay.
    func refreshPlan() async {
        guard isPaused, !isAskingPlan, let relay else { return }
        isAskingPlan = true
        defer { isAskingPlan = false }
        _ = try? await relay.hosts()
    }

    /// Makes this Mac one of the computers the plan covers.
    func useInstead() async {
        guard !isSwitchingComputer, let relay, let hostId = status?.hostId, !hostId.isEmpty else { return }
        isSwitchingComputer = true
        useError = nil
        defer { isSwitchingComputer = false }
        do {
            try await relay.use(hostId)
            // The daemon's own word follows.
            status?.paused = false
        } catch {
            useError = (error as? RemoteError)?.message ?? error.localizedDescription
        }
    }

    public func setKeepAwake(_ keepAwake: Bool) async {
        await change { $0.keepAwake = keepAwake } send: { try await $0.remoteSet(keepAwake: keepAwake) }
    }

    public func setAccess(_ access: LocalRemoteAccess, of deviceId: String) async {
        await change { status in
            if let index = status.devices.firstIndex(where: { $0.id == deviceId }) { status.devices[index].access = access }
        } send: {
            try await $0.remoteUpdateDevice(deviceId, access: access)
        }
    }

    public func remove(_ deviceId: String) async {
        await change { $0.devices.removeAll { $0.id == deviceId } } send: { try await $0.remoteRemoveDevice(deviceId) }
    }

    public func respond(to requestId: String, allow: Bool, access: LocalRemoteAccess = .control) async {
        gone.insert(requestId)
        error = nil
        do {
            apply(try await client.remoteRespond(requestId: requestId, allow: allow, access: allow ? access : nil))
        } catch {
            gone.remove(requestId)
            fail(error)
            // It may have expired or been answered elsewhere.
            await refresh()
        }
    }

    /// Closes the sheet without answering; the account menu keeps showing the request.
    public func dismiss(_ requestId: String) { dismissed.insert(requestId) }

    /// Shows the sheet of a waiting request again.
    public func show(_ requestId: String? = nil) {
        if let requestId { dismissed.remove(requestId) } else { dismissed.removeAll() }
    }

    /// Changes what is shown at once, sends it, and puts it back when the daemon refuses.
    private func change(_ edit: (inout LocalRemoteStatus) -> Void,
                        send: (LocalClient) async throws -> LocalRemoteStatus) async {
        guard let before = status else { return }
        error = nil
        var edited = before
        edit(&edited)
        status = edited
        do {
            apply(try await send(client))
        } catch {
            status = before
            fail(error)
        }
    }

    private func fail(_ failure: Error) {
        error = LocalAgentStore.message(for: failure)
    }
}
#endif
