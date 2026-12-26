#if DEBUG
import Foundation

/// `-demoRemote on|request|paused`: how the scripted daemon's Cloud Computer starts. Off by default.
public enum DemoRemoteScenario: String, Sendable {
    case off
    /// On, with two devices and one signed-in device.
    case on
    /// On, and a phone is asking with code 482193.
    case request
    /// On, and paused by the Free plan.
    case paused

    public static var launch: DemoRemoteScenario {
        DemoRemoteScenario(rawValue: UserDefaults.standard.string(forKey: "demoRemote") ?? "") ?? .off
    }

    func status(now: LocalMillis) -> LocalRemoteStatus {
        var status = LocalRemoteStatus(name: "Avery’s MacBook Pro", hostId: "630dcd2966c4336691125448bbb25b4f")
        guard self != .off else { return status }
        let day: LocalMillis = 86_400_000
        status.enabled = true
        status.connection = .online
        status.accountId = String(DemoData.user.id)
        status.accountLabel = DemoData.user.email
        status.devices = [
            LocalRemoteDevice(deviceId: "dev_iphone", name: "Avery’s iPhone", platform: "ios", model: "iPhone 17",
                              access: .control, online: true, addedAt: Int64(now - 9 * day), lastSeenAt: Int64(now)),
            LocalRemoteDevice(deviceId: "dev_ipad", name: "Studio iPad", platform: "ipados", model: "iPad Air",
                              access: .view, addedAt: Int64(now - 6 * day), lastSeenAt: Int64(now - day)),
        ]
        status.signedIn = [
            LocalRemoteDevice(deviceId: "dev_pixel", name: "Pixel 9", platform: "android", model: "Pixel 9",
                              lastSeenAt: Int64(now - 2 * day)),
        ]
        if self == .paused {
            status.paused = true
            status.plan = "free"
            status.maxComputers = 1
        }
        if self == .request {
            status.requests = [LocalRemoteRequest(requestId: "req_1", deviceId: "dev_new", name: "iPhone", platform: "ios",
                                                  model: "iPhone 17 Pro", code: "482193", expiresAt: Int64(now + 300_000))]
        }
        return status
    }
}

/// The relay as the scripted daemon's Mac sees it: only the plan calls do anything.
struct DemoHostRelay: RemoteRelaying {
    let daemon: DemoLocalDaemon

    func hosts() async throws -> RemoteHostList { RemoteHostList(hosts: []) }
    func use(_ hostId: String) async throws { daemon.endRemotePause() }
    func removeHost(_ hostId: String) async throws {}
    func putDevice(_ deviceId: String, info: RemoteDeviceInfo) async throws {}
    func deleteDevice(_ deviceId: String, token: String?) async throws {}
    func connect(hostId: String, deviceId: String) async throws -> any RemoteSocket { throw RemoteError.closed }
}

extension DemoLocalDaemon {
    func endRemotePause() {
        queue.async { [self] in
            remoteStatus.paused = false
            broadcast(LocalNotificationMethod.remoteChanged, remoteStatus)
        }
    }

    /// Refuses every change from now on, or accepts again with nil (tests).
    func refuseRemote(_ message: String?) { queue.sync { remoteRefusal = message } }

    /// A phone asks to be let in (tests).
    func addRemoteRequest(_ request: LocalRemoteRequest) {
        queue.sync {
            remoteStatus.requests.append(request)
            broadcast(LocalNotificationMethod.remoteChanged, remoteStatus)
        }
    }

    /// Answers `remote.*`. Runs on `queue`; nil for a method it does not know.
    func handleRemote(_ method: String, _ data: Data, id: UInt64) -> [String]? {
        func params<P: Decodable>(_ type: P.Type) -> P? { try? LocalParams<P>.decode(data) }
        func changed() -> [String] {
            broadcast(LocalNotificationMethod.remoteChanged, remoteStatus)
            return (try? LocalFrameEncoder.response(id: id, result: remoteStatus)).map { [$0] } ?? []
        }
        if method != LocalMethod.remoteStatus, let remoteRefusal {
            return (try? LocalFrameEncoder.errorResponse(id: id, error: LocalRPCError(code: .unavailable, message: remoteRefusal))).map { [$0] }
        }
        switch method {
        case LocalMethod.remoteStatus:
            return (try? LocalFrameEncoder.response(id: id, result: remoteStatus)).map { [$0] } ?? []
        case LocalMethod.remoteEnable:
            guard let enable = params(LocalRemoteEnableParams.self) else { return nil }
            if remoteStatus.accountId != enable.accountId { remoteStatus.devices = [] }
            remoteStatus.enabled = true
            remoteStatus.connection = .connecting
            remoteStatus.accountId = enable.accountId
            remoteStatus.accountLabel = enable.accountLabel
            queue.asyncAfter(deadline: .now() + stepDelay * 2) { [weak self] in
                guard let self, self.remoteStatus.enabled else { return }
                self.remoteStatus.connection = .online
                self.broadcast(LocalNotificationMethod.remoteChanged, self.remoteStatus)
            }
        case LocalMethod.remoteDisable:
            remoteStatus.enabled = false
            remoteStatus.connection = .off
            remoteStatus.requests = []
            for index in remoteStatus.devices.indices { remoteStatus.devices[index].online = false }
            if params(LocalRemoteDisableParams.self)?.forget == true {
                remoteStatus = LocalRemoteStatus(name: remoteStatus.name, hostId: remoteStatus.hostId)
            }
        case LocalMethod.remoteSet:
            if let keepAwake = params(LocalRemoteSetParams.self)?.keepAwake { remoteStatus.keepAwake = keepAwake }
        case LocalMethod.remoteRespond:
            guard let answer = params(LocalRemoteRespondParams.self),
                  let index = remoteStatus.requests.firstIndex(where: { $0.requestId == answer.requestId }) else {
                return (try? LocalFrameEncoder.errorResponse(id: id, error: LocalRPCError(code: .notFound, message: "no such request"))).map { [$0] }
            }
            let request = remoteStatus.requests.remove(at: index)
            if answer.allow {
                remoteStatus.devices.append(LocalRemoteDevice(
                    deviceId: request.deviceId, name: request.name, platform: request.platform, model: request.model,
                    access: answer.access ?? .control, online: true, addedAt: Int64(Self.now()), lastSeenAt: Int64(Self.now())))
            }
        case LocalMethod.remoteUpdateDevice:
            guard let update = params(LocalRemoteDeviceParams.self), let access = update.access,
                  let index = remoteStatus.devices.firstIndex(where: { $0.deviceId == update.deviceId }) else { return nil }
            remoteStatus.devices[index].access = access
        case LocalMethod.remoteRemoveDevice:
            guard let ref = params(LocalRemoteDeviceParams.self) else { return nil }
            remoteStatus.devices.removeAll { $0.deviceId == ref.deviceId }
        default:
            return nil
        }
        return changed()
    }
}
#endif
