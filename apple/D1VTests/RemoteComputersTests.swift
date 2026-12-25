import XCTest
@testable import D1V

@MainActor
final class RemoteComputersTests: XCTestCase {
    private let relay = FakeRelay()
    private var computer: FakeComputer { relay.computer }
    private let keychain = InMemoryKeychain()

    private func make(grace: Duration = .milliseconds(20)) -> RemoteComputers {
        RemoteComputers(relay: relay, account: { "42" }, identities: RemoteIdentityStore(keychain: keychain),
                        device: RemoteDeviceInfo(name: "iPhone", platform: "ios", model: "iPhone 17"),
                        backgroundGrace: grace)
    }

    private func paired(_ computers: RemoteComputers) async throws -> RemoteComputerSession {
        await computers.refresh()
        let listed = try XCTUnwrap(computers.computers.first)
        let attempt = computers.pair(listed)
        await remoteEventually("approved") { attempt.state == .approved(self.computer.access) }
        let session = computers.session(for: try XCTUnwrap(computers.computer(listed.id)))
        await remoteEventually("connected") { session.isConnected }
        return session
    }

    func testPairingThenASessionWithTheLevelFromTheComputer() async throws {
        let computers = make()
        await computers.refresh()
        XCTAssertEqual(computers.computers.map(\.name), ["Test Mac"])
        XCTAssertFalse(computers.computers[0].isAllowed)

        let session = try await paired(computers)
        XCTAssertEqual(computers.computers[0].access, .control)
        XCTAssertEqual(session.access, .control)
        XCTAssertEqual(relay.connectCount, 1, "the session uses the pairing's socket")
        XCTAssertTrue(session.may(.send))
        XCTAssertFalse(session.may(.alwaysAllow))
        XCTAssertTrue(session.may(use: .acceptEdits))
        XCTAssertFalse(session.may(use: .fullAccess))
        XCTAssertNotNil(session.reason(forUsing: .fullAccess))

        // Remembered for the next launch.
        let again = make()
        await again.refresh()
        XCTAssertEqual(again.computers[0].access, .control)

        computer.push(#"{"jsonrpc":"2.0","method":"remote.access_changed","params":{"access":"view","name":"Test Mac","platform":"macos"}}"#)
        await remoteEventually("view only") { session.access == .view }
        XCTAssertFalse(session.may(.send))
        XCTAssertNotNil(session.reason(for: .send))
        XCTAssertTrue(session.may(.read))
        await remoteEventually("list too") { computers.computers[0].access == .view }
        computers.close()
    }

    func testDeclinedAndExpired() async throws {
        let computers = make()
        await computers.refresh()
        for (reason, expected) in [("declined", RemotePairingState.declined), ("expired", .expired)] {
            computer.refusal = reason
            let attempt = computers.pair(computers.computers[0])
            await remoteEventually(reason) { attempt.state == expected }
        }
        XCTAssertFalse(computers.computers[0].isAllowed)
    }

    func testOfflineThenBack() async throws {
        let computers = make()
        let session = try await paired(computers)
        computer.online = false
        computer.drop(.computerOffline)
        await remoteEventually("offline") { session.state == .computerOffline }
        XCTAssertNotNil(session.state.message)
        XCTAssertFalse(session.may(.send))
        computer.online = true
        await remoteEventually("back", timeout: 20) { session.isConnected }
        computers.close()
    }

    func testRemovedByTheComputer() async throws {
        let computers = make()
        let session = try await paired(computers)
        computer.forget()
        computer.drop(.removed) // 4403
        await remoteEventually("removed") { session.state == .accessRemoved }
        XCTAssertFalse(computers.computers[0].isAllowed)
        let connects = relay.connectCount
        try await Task.sleep(for: .milliseconds(1200))
        XCTAssertEqual(relay.connectCount, connects, "it stops trying")

        // Pairing again brings the same session back.
        let attempt = computers.pair(computers.computers[0])
        await remoteEventually("approved") { attempt.state == .approved(.control) }
        await remoteEventually("connected") { session.isConnected }
        computers.close()
    }

    func testBackgroundClosesAfterTheGraceAndForegroundReconnects() async throws {
        let computers = make()
        let session = try await paired(computers)
        computers.enterBackground()
        await remoteEventually("closed") { self.computer.connections.isEmpty }
        XCTAssertEqual(session.state, .suspended)
        computers.enterForeground()
        await remoteEventually("connected") { session.isConnected }
        computers.close()
    }

    func testRegisterAndSignOut() async throws {
        let computers = make()
        await computers.register()
        await computers.signOut(token: "old-token")
        XCTAssertTrue(relay.calls.first?.hasPrefix("put ") == true)
        XCTAssertEqual(relay.calls.last, "delete old-token")
    }

    func testDemoComputers() async throws {
        let computers = RemoteComputers.demo(approvalDelay: .milliseconds(50))
        await computers.refresh()
        XCTAssertEqual(computers.computers.map(\.isOnline), [true, true, false])
        let pending = try XCTUnwrap(computers.computers.first { !$0.isAllowed })
        let attempt = computers.pair(pending)
        await remoteEventually("code") { attempt.state == .waiting(code: "482193") }
        await remoteEventually("allowed") { attempt.state == .approved(.control) }
        XCTAssertTrue(computers.computer(pending.id)?.isAllowed == true)

        let session = computers.session(for: try XCTUnwrap(computers.computers.first { $0.name == "MacBook Pro" }))
        await remoteEventually("sessions") { session.isConnected && !session.store.sessions.isEmpty }
        XCTAssertEqual(session.access, .control)
        XCTAssertFalse(session.projectFolders.isEmpty)

        let offline = computers.session(for: try XCTUnwrap(computers.computers.first { !$0.isOnline }))
        await remoteEventually("offline") { offline.state == .computerOffline }
        computers.close()
    }
}
