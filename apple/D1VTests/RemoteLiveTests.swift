#if os(macOS)
import XCTest
@testable import D1V

/// The phone's side of Cloud Computer against a real relay and a real `d1vd`. Skipped unless
/// these are set (as `TEST_RUNNER_…` for xcodebuild): `D1V_LIVE_SOCKET` (the daemon's socket),
/// `D1V_LIVE_TOKEN`, `D1V_LIVE_ACCOUNT`, `D1V_LIVE_FOLDER`. The daemon's model must answer the
/// first message with a command and the next request with text.
@MainActor
final class RemoteLiveTests: XCTestCase {
    private struct Status: Decodable {
        struct Request: Decodable { var request_id: String; var code: String }
        struct Device: Decodable { var device_id: String; var access: String; var online: Bool }
        var connection: String
        var problem: String?
        var host_id: String?
        var requests: [Request]
        var devices: [Device]
    }
    private struct Nothing: Encodable {}
    private struct Enable: Encodable { var user_token, account_id, account_label, name: String }
    private struct Respond: Encodable { var request_id: String; var allow: Bool; var access: String }
    private struct Update: Encodable { var device_id, access: String }
    private struct Remove: Encodable { var device_id: String }

    private func eventually(_ what: String, seconds: Double = 25, _ condition: () async throws -> Bool) async throws {
        let start = Date(), end = start.addingTimeInterval(seconds)
        defer { print("LIVE \(what): \(String(format: "%.2f", Date().timeIntervalSince(start))) s") }
        while try await !condition() {
            if Date() > end { XCTFail("Timed out: \(what)"); throw CancellationError() }
            try await Task.sleep(for: .milliseconds(100))
        }
    }

    func testAPhoneControlsThisMacThroughTheRelay() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let socket = env["D1V_LIVE_SOCKET"], let token = env["D1V_LIVE_TOKEN"], let account = env["D1V_LIVE_ACCOUNT"],
              let folder = env["D1V_LIVE_FOLDER"] else { throw XCTSkip("Set D1V_LIVE_* to run this against a real relay.") }
        let mac = LocalClient(connector: { try await UnixSocketTransport.connect(path: socket) })
        await mac.start()
        defer { Task { await mac.stop() } }
        func status() async throws -> Status { try await mac.call("remote.status", Nothing()) }
        try await eventually("the daemon answers") { (try? await status()) != nil }

        let _: Status = try await mac.call("remote.enable", Enable(user_token: token, account_id: account, account_label: "live", name: "Live check"))
        try await eventually("the computer is online") { try await status().connection == "online" }
        let hostId = try await XCTUnwrapAsync(status().host_id)

        let phone = RemoteComputers(relay: RemoteRelayClient(tokenBox: TokenBox(token)), account: { account },
                                    identities: RemoteIdentityStore(keychain: InMemoryKeychain()),
                                    device: RemoteDeviceInfo(name: "Live phone", platform: "ios", model: "iPhone"))
        await phone.refresh()
        XCTAssertNil(phone.error)
        let computer = try XCTUnwrap(phone.computer(hostId))
        XCTAssertTrue(computer.isOnline)
        XCTAssertFalse(computer.isAllowed)

        // Pairing: the same code on both sides.
        let pairing = phone.pair(computer)
        try await eventually("a request") { try await !status().requests.isEmpty }
        let request = try await status().requests[0]
        try await eventually("a code") { if case .waiting = pairing.state { true } else { false } }
        XCTAssertEqual(pairing.state, .waiting(code: request.code))
        let _: Status = try await mac.call("remote.respond", Respond(request_id: request.request_id, allow: true, access: "control"))
        try await eventually("approval") { pairing.state == .approved(.control) }

        // A new session, a command that needs approval, and the answer.
        let session = phone.session(for: try XCTUnwrap(phone.computer(hostId)))
        try await eventually("connected") { session.isConnected && session.access == .control }
        let store = session.store
        // Control may start sessions only where this Mac already has one.
        do {
            _ = try await store.client.createSession(LocalSessionsCreateParams(cwd: folder))
            XCTFail("An unknown folder must be refused")
        } catch {}
        _ = try await mac.createSession(LocalSessionsCreateParams(cwd: folder, title: "On the Mac"))
        try await eventually("the Mac's session shows on the phone") { !session.projectFolders.isEmpty }
        let info = try await store.client.createSession(LocalSessionsCreateParams(cwd: session.projectFolders[0], title: "From the phone"))
        store.selectedSessionId = info.id
        let sent = Date()
        store.send("Write the file", to: info.id)
        try await eventually("an approval") { !store.transcriptState(for: info.id).pendingApprovals.isEmpty }
        print("LIVE approval after \(Date().timeIntervalSince(sent)) s")
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder + "/out.txt"))
        let approval = store.transcriptState(for: info.id).pendingApprovals[0].approval
        // Always Allow is for Full Control.
        do {
            _ = try await store.client.respond(LocalApprovalsRespondParams(sessionId: info.id, approvalId: approval.id, decision: .allowAlways))
            XCTFail("allow_always must be refused")
        } catch {}
        store.respond(to: approval, in: info.id, with: .allowOnce)
        try await eventually("the turn ends") { store.session(info.id)?.state == .idle && FileManager.default.fileExists(atPath: folder + "/out.txt") }

        // A long answer arrives whole.
        store.send("Something big", to: info.id)
        try await eventually("a long answer") { store.transcriptItems(for: info.id).description.contains(String(repeating: "x", count: 200_000)) }

        // What Control may not do.
        XCTAssertFalse(session.may(use: .fullAccess))
        do {
            _ = try await store.client.createSession(LocalSessionsCreateParams(cwd: folder, preset: .fullAccess))
            XCTFail("Full Access must be refused")
        } catch {}

        // A change on the Mac takes effect at once, without reconnecting.
        let device = try await status().devices[0].device_id
        let _: Status = try await mac.call("remote.update_device", Update(device_id: device, access: "view"))
        try await eventually("view only") { session.access == .view }
        XCTAssertTrue(session.isConnected)
        do { _ = try await store.client.send(LocalSessionsSendParams(sessionId: info.id, text: "no")); XCTFail("View Only must not send") } catch {}

        // Coming back from the background.
        phone.enterBackground()
        session.suspend()
        phone.enterForeground()
        try await eventually("reconnected") { session.isConnected }

        let _: Status = try await mac.call("remote.remove_device", Remove(device_id: device))
        try await eventually("access removed") { session.state == .accessRemoved }
        XCTAssertEqual(phone.computer(hostId)?.isAllowed, false)

        await phone.signOut(token: token)
        let _: Status = try await mac.call("remote.disable", ["forget": true])
        try await eventually("the computer is gone") { try await !RemoteRelayClient(tokenBox: TokenBox(token)).hosts().hosts.contains { $0.hostId == hostId } }
    }

    /// The plan limit, with a stand-in backend that can change it: `D1V_PLAN_SOCKET` and
    /// `D1V_PLAN_BACKEND`, whose `/set?plan=&max=&enforced=` sets the limit of every `ok-…` token.
    func testThePlanPausesAndResumesThisMac() async throws {
        struct PlanStatus: Decodable {
            var connection: String
            var host_id: String?
            var paused: Bool
            var plan: String?
            var max_computers: Int?
        }
        let env = ProcessInfo.processInfo.environment
        guard let socket = env["D1V_PLAN_SOCKET"], let backend = env["D1V_PLAN_BACKEND"] else {
            throw XCTSkip("Set D1V_PLAN_* to run this against a local relay.")
        }
        // A fresh token each time passes the relay's cache.
        var tokens = 0
        let box = TokenBox()
        func limit(_ plan: String, _ max: Int, enforced: Bool) async throws {
            _ = try await URLSession.shared.data(from: XCTUnwrap(URL(string: "\(backend)/set?plan=\(plan)&max=\(max)&enforced=\(enforced ? 1 : 0)")))
            tokens += 1
            box.token = "ok-\(UUID().uuidString)-\(tokens)"
        }
        let mac = LocalClient(connector: { try await UnixSocketTransport.connect(path: socket) })
        await mac.start()
        defer { Task { await mac.stop() } }
        func status() async throws -> PlanStatus { try await mac.call("remote.status", Nothing()) }
        try await eventually("the daemon answers") { (try? await status()) != nil }
        try await limit("free", 1, enforced: false)

        // Another computer is there first, so this Mac is the second one.
        let relay = RemoteRelayClient(tokenBox: box)
        let other = Data((0..<32).map { _ in UInt8.random(in: 0...255) })
        let otherId = RemoteCrypto.id(ofPublicKey: other)
        var register = URLRequest(url: relay.baseURL.appendingPathComponent("v1/hosts"))
        register.httpMethod = "POST"
        register.setValue("Bearer \(box.token ?? "")", forHTTPHeaderField: "Authorization")
        register.setValue("application/json", forHTTPHeaderField: "Content-Type")
        register.httpBody = try JSONEncoder().encode(["host_id": otherId, "name": "Other Mac", "platform": "macos",
                                                      "public_key": other.base64EncodedString()])
        let (_, answer) = try await URLSession.shared.data(for: register)
        XCTAssertEqual((answer as? HTTPURLResponse)?.statusCode, 200)

        let _: Status = try await mac.call("remote.enable", Enable(user_token: box.token ?? "", account_id: "liveplan", account_label: "live", name: "Live check"))
        try await eventually("the computer is online, not paused") {
            let now = try await status()
            return now.connection == "online" && now.plan == "free" && !now.paused
        }
        let hostId = try await XCTUnwrapAsync(status().host_id)

        let phone = RemoteComputers(relay: relay, account: { "liveplan" }, identities: RemoteIdentityStore(keychain: InMemoryKeychain()),
                                    device: RemoteDeviceInfo(name: "Live phone", platform: "ios", model: "iPhone"))
        await phone.refresh()
        XCTAssertEqual(phone.limit?.enforced, false)
        let pairing = phone.pair(try XCTUnwrap(phone.computer(hostId)))
        func requests() async throws -> [Status.Request] {
            let now: Status = try await mac.call("remote.status", Nothing())
            return now.requests
        }
        try await eventually("a request") { try await !requests().isEmpty }
        let _: Status = try await mac.call("remote.respond", Respond(request_id: requests()[0].request_id, allow: true, access: "control"))
        try await eventually("approval") { pairing.state == .approved(.control) }
        let session = phone.session(for: try XCTUnwrap(phone.computer(hostId)))
        try await eventually("connected") { session.isConnected }

        // The limit starts to apply: the open connection ends, and the Mac is told.
        try await limit("free", 1, enforced: true)
        await phone.refresh()
        try await eventually("paused on the phone") { session.state == .paused }
        try await eventually("paused on the Mac") { try await status().paused }
        XCTAssertEqual(phone.computer(hostId)?.isPaused, true)
        XCTAssertEqual(phone.computer(otherId)?.isPaused, false)
        let afterPause = try await status()
        XCTAssertEqual(afterPause.connection, "online")
        // Asking again is refused before the upgrade, and the permission is kept.
        session.retry()
        try await Task.sleep(for: .seconds(1))
        XCTAssertEqual(session.state, .paused)
        XCTAssertEqual(phone.computer(hostId)?.isAllowed, true)

        // Used in place of the other one.
        let used = try await phone.use(hostId)
        XCTAssertTrue(used)
        try await eventually("connected again") { session.isConnected }
        try await eventually("the Mac is not paused") { try await !status().paused }
        XCTAssertEqual(phone.computer(otherId)?.isPaused, true)

        // An upgrade covers both.
        try await limit("build", 3, enforced: true)
        await phone.refresh()
        XCTAssertEqual(phone.computers.filter(\.isPaused).count, 0)
        try await eventually("the Mac knows the plan") { try await status().max_computers == 3 }

        await phone.signOut(token: box.token)
        try await relay.removeHost(otherId)
        let _: Status = try await mac.call("remote.disable", ["forget": true])
    }

    private func XCTUnwrapAsync<T>(_ value: T?) throws -> T { try XCTUnwrap(value) }
}
#endif
