#if DEBUG
import Foundation

/// Demo computers: one online and allowed, one offline, one that needs approval (code
/// 482 193, allowed after three seconds). Sessions are `DemoLocalDaemon`'s.
@MainActor
final class DemoRemoteBackend: RemoteBackend {
    private let approvalDelay: Duration
    private var listed: [RemoteComputer]
    private var daemons: [String: DemoLocalDaemon] = ["demo-macbook": .shared]

    init(approvalDelay: Duration = .seconds(3)) {
        self.approvalDelay = approvalDelay
        func computer(_ id: String, _ name: String, online: Bool, access: RemoteAccess?) -> RemoteComputer {
            RemoteComputer(id: id, name: name, platform: "macos", isOnline: online,
                           lastSeenAt: Date().addingTimeInterval(online ? 0 : -86_400), access: access, publicKey: Data())
        }
        listed = [computer("demo-macbook", "MacBook Pro", online: true, access: .control),
                  computer("demo-studio", "Mac Studio", online: false, access: .control),
                  computer("demo-mini", "Mac mini", online: true, access: nil)]
    }

    func computers() async throws -> [RemoteComputer] {
        // `-demoRemoteEmpty 1`: no computer has Cloud Computer on.
        UserDefaults.standard.bool(forKey: "demoRemoteEmpty") ? [] : listed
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
        guard computer.isOnline else {
            return .scripted {
                await onEnd(.computerOffline)
                throw RemoteError.computerOffline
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
    public static func demo(approvalDelay: Duration = .seconds(3)) -> RemoteComputers {
        RemoteComputers(backend: DemoRemoteBackend(approvalDelay: approvalDelay))
    }
}
#endif
