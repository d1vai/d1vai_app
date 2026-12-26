#if DEBUG
import Foundation

/// Demo computers: one online and allowed, one offline, one that needs approval (code
/// 482 193, allowed after three seconds). Sessions are `DemoLocalDaemon`'s.
/// `-demoRemoteScreen paused…` adds one the plan pauses.
@MainActor
final class DemoRemoteBackend: RemoteBackend {
    private let approvalDelay: Duration
    private var listed: [RemoteComputer]
    private var daemons: [String: DemoLocalDaemon] = ["demo-macbook": .shared]
    private var limit: RemoteHostLimit?

    init(approvalDelay: Duration = .seconds(3),
         showsPaused: Bool = UserDefaults.standard.string(forKey: "demoRemoteScreen")?.hasPrefix("paused") == true) {
        self.approvalDelay = approvalDelay
        func computer(_ id: String, _ name: String, online: Bool, access: RemoteAccess?) -> RemoteComputer {
            RemoteComputer(id: id, name: name, platform: "macos", isOnline: online,
                           lastSeenAt: Date().addingTimeInterval(online ? 0 : -86_400), access: access, publicKey: Data())
        }
        listed = [computer("demo-macbook", "MacBook Pro", online: true, access: .control),
                  computer("demo-studio", "Mac Studio", online: false, access: .control),
                  computer("demo-mini", "Mac mini", online: true, access: nil)]
        if showsPaused {
            var air = computer("demo-air", "MacBook Air", online: true, access: .control)
            air.isPaused = true
            listed.append(air)
            limit = RemoteHostLimit(plan: "build", maxComputers: 3, enforced: true)
        }
    }

    func computers() async throws -> RemoteComputerList {
        // `-demoRemoteEmpty 1`: no computer has Cloud Computer on.
        RemoteComputerList(computers: UserDefaults.standard.bool(forKey: "demoRemoteEmpty") ? [] : listed, limit: limit)
    }

    /// The chosen one takes the place of the last one the plan covered.
    func use(_ hostId: String) async throws {
        guard let chosen = listed.firstIndex(where: { $0.id == hostId }), listed[chosen].isPaused else { return }
        listed[chosen].isPaused = false
        if let other = listed.lastIndex(where: { !$0.isPaused && $0.id != hostId }) { listed[other].isPaused = true }
    }
    func register() async throws {}
    func unregister(token: String?) async throws {}

    func pair(_ computer: RemoteComputer, onCode: @escaping @Sendable (String) async -> Void) async throws -> RemoteAccess {
        guard computer.isOnline else { throw RemoteError.hostOffline }
        await onCode("482193")
        // `-demoRemoteScreen pair`: stay on the code, for screenshots.
        let holds = UserDefaults.standard.string(forKey: "demoRemoteScreen") == "pair"
        try await Task.sleep(for: holds ? .seconds(600) : approvalDelay)
        return .control
    }

    func makeStore(_ computer: RemoteComputer, onEnd: @escaping @MainActor (RemoteError) -> Void) -> LocalAgentStore {
        if computer.isPaused || !computer.isOnline {
            let refusal: RemoteError = computer.isPaused ? .paused : .computerOffline
            return .scripted {
                await onEnd(refusal)
                throw refusal
            }
        }
        let daemon = daemons[computer.id] ?? DemoLocalDaemon()
        daemons[computer.id] = daemon
        return .scripted { daemon.connect() }
    }

    func remember(_ computer: RemoteComputer, access: RemoteAccess) {
        if let index = listed.firstIndex(where: { $0.id == computer.id }) { listed[index].access = access }
    }

    func revoke(_ hostId: String, forget: Bool) {
        if let index = listed.firstIndex(where: { $0.id == hostId }) { listed[index].access = nil }
    }
}

extension RemoteComputers {
    public static func demo(approvalDelay: Duration = .seconds(3), showsPaused: Bool? = nil) -> RemoteComputers {
        RemoteComputers(backend: showsPaused.map { DemoRemoteBackend(approvalDelay: approvalDelay, showsPaused: $0) }
            ?? DemoRemoteBackend(approvalDelay: approvalDelay))
    }
}
#endif
