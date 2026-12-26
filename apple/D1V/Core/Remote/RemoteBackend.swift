import Foundation

/// `RemoteBackend` over the relay.
@MainActor
final class LiveRemoteBackend: RemoteBackend {
    private let relay: any RemoteRelaying
    private let account: @MainActor () -> String?
    private let identities: RemoteIdentityStore
    private let device: RemoteDeviceInfo
    private var cachedIdentity: RemoteIdentity?
    /// The socket a pairing left open, for the session that follows.
    private var parked: [String: any RemoteSocket] = [:]
    /// How long it waits for one.
    static let parkedLifetime: Duration = .seconds(30)

    init(relay: any RemoteRelaying, account: @escaping @MainActor () -> String?, identities: RemoteIdentityStore,
         device: RemoteDeviceInfo) {
        self.relay = relay
        self.account = account
        self.identities = identities
        self.device = device
    }

    private func identity() throws -> RemoteIdentity {
        if let cachedIdentity { return cachedIdentity }
        let identity = try identities.identity(device: device)
        cachedIdentity = identity
        return identity
    }

    private func known() -> [String: RemoteKnownComputer] {
        account().map { identities.knownComputers(account: $0) } ?? [:]
    }

    private func change(_ edit: (inout [String: RemoteKnownComputer]) -> Void) {
        guard let account = account() else { return }
        var computers = identities.knownComputers(account: account)
        edit(&computers)
        identities.save(computers, account: account)
    }

    func computers() async throws -> RemoteComputerList {
        let list = try await relay.hosts()
        let known = known()
        let computers: [RemoteComputer] = list.hosts.compactMap { host in
            // A key that does not match its id is not listed at all.
            guard let key = Data(base64Encoded: host.publicKey), key.count == 32,
                  RemoteCrypto.id(ofPublicKey: key) == host.hostId else { return nil }
            let pinned = known[host.hostId]
            return RemoteComputer(id: host.hostId, name: host.name, platform: host.platform, isOnline: host.online,
                                  lastSeenAt: host.lastSeenAt.map { Date(timeIntervalSince1970: Double($0) / 1000) },
                                  access: pinned.flatMap { $0.revoked || $0.publicKey != key ? nil : $0.access },
                                  publicKey: key, isPaused: host.paused)
        }
        return RemoteComputerList(computers: computers, limit: list.limit)
    }

    func use(_ hostId: String) async throws {
        try await relay.use(hostId)
    }

    func register() async throws {
        try await relay.putDevice(try identity().deviceId, info: device)
    }

    func unregister(token: String?) async throws {
        parked.values.forEach { $0.close() }
        parked = [:]
        try await relay.deleteDevice(try identity().deviceId, token: token)
    }

    func pair(_ computer: RemoteComputer, onCode: @escaping @Sendable (String) async -> Void) async throws -> RemoteAccess {
        let identity = try identity()
        parked.removeValue(forKey: computer.id)?.close()
        // The relay only connects a device it has heard of.
        try await relay.putDevice(identity.deviceId, info: device)
        let socket = try await relay.connect(hostId: computer.id, deviceId: identity.deviceId)
        let result = try await RemotePairing.run(socket: socket, identity: identity, hostId: computer.id, onCode: onCode)
        parked[computer.id] = socket
        Task { [weak self] in
            try? await Task.sleep(for: Self.parkedLifetime)
            if let self, self.parked[computer.id] === socket { self.parked.removeValue(forKey: computer.id)?.close() }
        }
        return result.access
    }

    func makeStore(_ computer: RemoteComputer, onEnd: @escaping @MainActor (RemoteError) -> Void) -> LocalAgentStore {
        let ended: @Sendable (RemoteError) -> Void = { error in Task { @MainActor in onEnd(error) } }
        let connector: LocalClient.Connector = { [weak self] in
            do {
                guard let self else { throw RemoteError.closed }
                return try await self.connect(computer, onEnd: ended)
            } catch let error as RemoteError {
                ended(error)
                throw error
            }
        }
        return LocalAgentStore(client: LocalClient(
            connector: connector, clientName: "ios", requestTimeout: .seconds(30),
            backoff: LocalBackoff(base: .milliseconds(500), maximum: .seconds(15)), helloTimeout: .seconds(20)))
    }

    private func connect(_ computer: RemoteComputer, onEnd: @escaping @Sendable (RemoteError) -> Void) async throws -> RemoteTransport {
        let identity = try identity()
        // The pinned key; the listed one was checked against the id.
        let key = known()[computer.id]?.publicKey ?? computer.publicKey
        if let socket = parked.removeValue(forKey: computer.id) {
            do {
                return try await RemoteTransport.open(socket: socket, identity: identity, hostId: computer.id, hostKey: key, onEnd: onEnd)
            } catch RemoteError.closed, RemoteError.network {
                // It died while it waited: open a fresh one.
            }
        }
        let socket = try await relay.connect(hostId: computer.id, deviceId: identity.deviceId)
        return try await RemoteTransport.open(socket: socket, identity: identity, hostId: computer.id, hostKey: key, onEnd: onEnd)
    }

    func remember(_ computer: RemoteComputer, access: RemoteAccess) {
        change { $0[computer.id] = RemoteKnownComputer(hostId: computer.id, name: computer.name, publicKey: computer.publicKey, access: access) }
    }

    func revoke(_ hostId: String, forget: Bool) {
        change {
            if forget { $0[hostId] = nil } else { $0[hostId]?.revoked = true }
        }
    }
}
