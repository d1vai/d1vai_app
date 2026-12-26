#if os(macOS)
import AppKit
import SwiftUI
import XCTest
@testable import D1V

@MainActor
final class RemoteControlTests: XCTestCase {
    private var defaults: UserDefaults!
    private let suite = "RemoteControlTests"

    override func setUp() async throws {
        defaults = UserDefaults(suiteName: suite)
        defaults.removePersistentDomain(forName: suite)
    }

    override func tearDown() async throws {
        defaults.removePersistentDomain(forName: suite)
    }

    private var me: LocalRemoteAccount { LocalRemoteAccount(id: String(DemoData.user.id), label: "me@example.com") }

    /// A connected store over `daemon`, signed in as `account`.
    private func control(_ daemon: DemoLocalDaemon, account: LocalRemoteAccount?) async throws -> (LocalClient, LocalRemoteControl) {
        let client = LocalClient(connector: { daemon.connect() })
        await client.start()
        for _ in 0..<300 {
            if await client.state.isConnected { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        let remote = LocalRemoteControl(client: client, defaults: defaults)
        remote.account = { account }
        remote.userToken = { "secret-token" }
        remote.deviceName = { "Test Mac" }
        return (client, remote)
    }

    private func daemon(_ scenario: DemoRemoteScenario = .off, supportsRemote: Bool = true) -> DemoLocalDaemon {
        DemoLocalDaemon(stepDelay: 0.01, tickInterval: nil, remote: scenario, supportsRemote: supportsRemote)
    }

    private func wait(_ condition: () -> Bool, file: StaticString = #filePath, line: UInt = #line) async throws {
        for _ in 0..<300 where !condition() { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(condition(), file: file, line: line)
    }

    // MARK: Decoding

    func testStatusDecodes() throws {
        let json = """
        {"enabled":true,"connection":"online","problem":null,"name":"Mac","host_id":"h","account_id":"42",
         "account_label":"me@example.com","keep_awake":false,
         "devices":[{"device_id":"d","name":"iPhone","platform":"ios","model":"iPhone 17","access":"control",
                     "online":true,"added_at":1,"last_seen_at":2}],
         "requests":[{"request_id":"r","device_id":"n","name":"iPad","platform":"ipados","model":"iPad",
                      "code":"123456","expires_at":3}],
         "signed_in":[{"device_id":"s","name":"Pixel","platform":"android","model":"Pixel","last_seen_at":4}]}
        """
        let status = try JSONDecoder().decode(LocalRemoteStatus.self, from: Data(json.utf8))
        XCTAssertEqual(status.connection, .online)
        XCTAssertFalse(status.keepAwake)
        XCTAssertEqual(status.devices.first?.access, .control)
        XCTAssertEqual(status.requests.first?.code, "123456")
        XCTAssertEqual(status.signedIn.first?.lastSeenAt, 4)
        XCTAssertEqual(CloudComputerDevice.code("482193"), "482 193")
    }

    func testUnknownAndMissingValuesAreTolerated() throws {
        let json = #"{"enabled":true,"connection":"teleporting","devices":[{"device_id":"d","platform":"visionos","access":"owner","new":1}]}"#
        let status = try JSONDecoder().decode(LocalRemoteStatus.self, from: Data(json.utf8))
        XCTAssertEqual(status.connection, .unknown)
        XCTAssertEqual(status.devices.first?.access, .unknown)
        XCTAssertNil(status.accountId)
        XCTAssertEqual(status.requests, [])
        XCTAssertEqual(CloudComputerDevice.symbol(platform: "visionos", model: ""), "smartphone")
        XCTAssertEqual(CloudComputerDevice.symbol(platform: "ios", model: "iPad Air"), "ipad")
    }

    func testThePlanFieldsAreOptional() throws {
        let old = try JSONDecoder().decode(LocalRemoteStatus.self, from: Data(#"{"enabled":true}"#.utf8))
        XCTAssertFalse(old.paused)
        XCTAssertNil(old.plan)
        XCTAssertNil(old.maxComputers)
        let json = #"{"enabled":true,"paused":true,"plan":"free","max_computers":1}"#
        let new = try JSONDecoder().decode(LocalRemoteStatus.self, from: Data(json.utf8))
        XCTAssertTrue(new.paused)
        XCTAssertEqual(new.plan, "free")
        XCTAssertEqual(new.maxComputers, 1)
    }

    func testWhatThePausedPageSays() {
        let one = CloudComputerPause.explanation(plan: "free", maxComputers: 1)
        let three = CloudComputerPause.explanation(plan: "build", maxComputers: 3)
        XCTAssertTrue(one.contains("Free"))
        XCTAssertTrue(three.contains("Build") && three.contains("3"))
        XCTAssertFalse(CloudComputerPause.explanation(plan: nil, maxComputers: nil).isEmpty)
    }

    func testPausedThenUseThisMacInstead() async throws {
        let daemon = daemon(.paused)
        let (client, remote) = try await control(daemon, account: me)
        defer { Task { await client.stop() } }
        let relay = FakeRelay()
        relay.computer.paused = true
        remote.relay = relay
        await remote.refreshPlan()
        XCTAssertEqual(relay.calls, [], "nothing is known to be paused yet")
        await remote.refresh()
        XCTAssertEqual(remote.state, .paused)
        await remote.refreshPlan()
        XCTAssertEqual(relay.calls, ["hosts"])

        relay.useError = .backendUnavailable
        await remote.useInstead()
        XCTAssertEqual(remote.useError, RemoteError.backendUnavailable.message)
        XCTAssertFalse(remote.isSwitchingComputer)
        XCTAssertTrue(remote.isPaused)

        relay.useError = nil
        await remote.useInstead()
        XCTAssertNil(remote.useError)
        XCTAssertFalse(remote.isPaused)
        XCTAssertEqual(remote.state, .connected(1))
        XCTAssertEqual(relay.calls.last, "use \(remote.status?.hostId ?? "")")
    }

    func testTheNotificationIsDecoded() {
        let line = #"{"jsonrpc":"2.0","method":"remote.changed","params":{"enabled":false,"connection":"off"}}"#
        guard case .remoteChanged(let status)? = LocalClient.decodeIncoming(Data(line.utf8)) else { return XCTFail("not decoded") }
        XCTAssertFalse(status.enabled)
    }

    func testTheTokenIsNeverDescribed() {
        let params = LocalRemoteEnableParams(userToken: "secret-token", accountId: "1", accountLabel: "a", name: "Mac")
        XCTAssertFalse("\(params)".contains("secret-token"))
        XCTAssertFalse(String(reflecting: params).contains("secret-token"))
    }

    // MARK: Store

    func testTurningOnGoesThroughConnectingToReady() async throws {
        let daemon = daemon()
        let (client, remote) = try await control(daemon, account: me)
        defer { Task { await client.stop() } }
        await remote.refresh()
        XCTAssertEqual(remote.state, .off)
        await remote.setEnabled(true)
        XCTAssertEqual(remote.state, .connecting)
        XCTAssertEqual(remote.turnedOnCount, 1)
        let sent = daemon.receivedParams(LocalMethod.remoteEnable, as: LocalRemoteEnableParams.self)
        XCTAssertEqual(sent.first?.userToken, "secret-token")
        XCTAssertEqual(sent.first?.accountId, me.id)
        XCTAssertEqual(sent.first?.name, "Test Mac")
        try await Task.sleep(for: .milliseconds(100))
        await remote.refresh()
        XCTAssertEqual(remote.state, .ready)
    }

    func testARefusedChangeIsPutBack() async throws {
        let daemon = daemon()
        let (client, remote) = try await control(daemon, account: me)
        defer { Task { await client.stop() } }
        await remote.refresh()
        daemon.refuseRemote("relay unreachable")
        await remote.setEnabled(true)
        XCTAssertFalse(remote.isOn)
        XCTAssertEqual(remote.state, .off)
        XCTAssertNotNil(remote.error)
        XCTAssertEqual(remote.turnedOnCount, 0)
    }

    func testARefusedAccessLevelAndRemovalArePutBack() async throws {
        let daemon = daemon(.on)
        let (client, remote) = try await control(daemon, account: me)
        defer { Task { await client.stop() } }
        await remote.refresh()
        await remote.setAccess(.full, of: "dev_ipad")
        XCTAssertEqual(remote.status?.devices.last?.access, .full)
        daemon.refuseRemote("no")
        await remote.setAccess(.view, of: "dev_ipad")
        XCTAssertEqual(remote.status?.devices.last?.access, .full)
        await remote.remove("dev_ipad")
        XCTAssertEqual(remote.status?.devices.count, 2)
        daemon.refuseRemote(nil)
        await remote.remove("dev_ipad")
        XCTAssertEqual(remote.status?.devices.map(\.id), ["dev_iphone"])
    }

    func testAnswerDismissAndExpiry() async throws {
        let daemon = daemon(.request)
        let (client, remote) = try await control(daemon, account: me)
        defer { Task { await client.stop() } }
        var announced: [String] = [], withdrawn: [String] = []
        remote.onRequest = { announced.append($0.id) }
        remote.onRequestGone = { withdrawn.append($0) }
        await remote.refresh()
        XCTAssertEqual(remote.state, .asking("iPhone"))
        XCTAssertEqual(remote.presentedRequest?.code, "482193")

        // Closed without an answer: the row keeps showing it, and can open it again.
        remote.dismiss("req_1")
        XCTAssertNil(remote.presentedRequest)
        XCTAssertEqual(remote.state, .asking("iPhone"))
        remote.show("req_1")
        XCTAssertEqual(remote.presentedRequest?.id, "req_1")

        await remote.respond(to: "req_1", allow: true, access: .view)
        XCTAssertEqual(remote.status?.devices.last?.access, .view)
        XCTAssertNil(remote.presentedRequest)
        XCTAssertEqual(remote.state, .connected(2))
        XCTAssertEqual(announced, ["req_1"])
        XCTAssertEqual(withdrawn, ["req_1"])

        // One that runs out goes away by itself.
        var status = try XCTUnwrap(remote.status)
        let soon = Int64((Date().timeIntervalSince1970 + 0.2) * 1_000)
        status.requests = [LocalRemoteRequest(requestId: "req_2", deviceId: "d", name: "iPad", platform: "ipados",
                                              code: "000111", expiresAt: soon)]
        remote.apply(status)
        XCTAssertEqual(remote.presentedRequest?.id, "req_2")
        try await wait { remote.presentedRequest == nil && withdrawn.contains("req_2") }
    }

    func testSigningOutForgetsAndRetriesWhenTheDaemonWasAway() async throws {
        let daemon = daemon(.on)
        let (client, remote) = try await control(daemon, account: me)
        defer { Task { await client.stop() } }
        await remote.refresh()
        await client.stop()
        await remote.signOut()
        XCTAssertTrue(defaults.bool(forKey: LocalRemoteControl.forgetKey))

        let (second, later) = try await control(daemon, account: nil)
        defer { Task { await second.stop() } }
        await later.refresh()
        XCTAssertEqual(daemon.receivedParams(LocalMethod.remoteDisable, as: DisableParams.self).map(\.forget), [true])
        XCTAssertFalse(defaults.bool(forKey: LocalRemoteControl.forgetKey))
        XCTAssertEqual(later.status?.enabled, false)
        XCTAssertEqual(later.status?.devices, [])
        XCTAssertEqual(later.state, .signedOut)
        XCTAssertFalse(later.canSwitch)
    }

    private struct DisableParams: Decodable { var forget: Bool }

    func testAnotherAccountTurnsTheOldOneOff() async throws {
        let daemon = daemon(.on)
        let (client, remote) = try await control(daemon, account: LocalRemoteAccount(id: "999", label: "other"))
        defer { Task { await client.stop() } }
        await remote.refresh()
        try await wait { remote.status?.enabled == false }
        XCTAssertEqual(remote.status?.devices, [])
        XCTAssertEqual(daemon.receivedParams(LocalMethod.remoteDisable, as: DisableParams.self).map(\.forget), [true])
    }

    func testAnOlderDaemonHidesIt() async throws {
        let daemon = daemon(supportsRemote: false)
        let (client, remote) = try await control(daemon, account: me)
        defer { Task { await client.stop() } }
        await remote.refresh()
        XCTAssertFalse(remote.isSupported)
        XCTAssertNil(remote.error)
    }

    func testTheStoreFollowsTheDaemon() async throws {
        let daemon = daemon()
        let store = LocalAgentStore.scripted { daemon.connect() }
        store.remote.account = { self.me }
        store.connect(launchDaemon: false)
        defer { store.disconnect() }
        try await wait { store.remote.status != nil }
        daemon.addRemoteRequest(LocalRemoteRequest(requestId: "r", deviceId: "d", name: "iPhone", platform: "ios", code: "1"))
        try await wait { store.remote.status?.requests.count == 1 }
    }

    /// The sheet goes over the window when a device asks, and away with the request.
    func testTheSheetFollowsTheRequest() async throws {
        let daemon = daemon(.request)
        let (client, remote) = try await control(daemon, account: me)
        defer { Task { await client.stop() } }
        await remote.refresh()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 700), styleMask: [.titled],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.alphaValue = 0
        let anchor = CloudComputerSheetAnchor.Anchor()
        window.contentView = anchor
        window.orderBack(nil)
        defer { anchor.end(); window.close() }
        anchor.remote = remote
        anchor.requestId = remote.presentedRequest?.id
        anchor.setNeedsPresent()
        try await wait { window.attachedSheet != nil }
        try await wait { (window.attachedSheet?.frame.height ?? 0) > 350 }
        XCTAssertEqual(window.attachedSheet?.frame.width, 380)

        await remote.respond(to: "req_1", allow: false)
        anchor.requestId = remote.presentedRequest?.id
        anchor.setNeedsPresent()
        try await wait { window.attachedSheet == nil }
        XCTAssertEqual(remote.status?.devices.count, 2)
    }

    // MARK: Words and notifications

    func testStateLines() {
        let states: [CloudComputerState] = [.signedOut, .off, .connecting, .ready, .connected(1), .connected(2),
                                            .asking("iPhone"), .offline, .paused, .rejected]
        XCTAssertEqual(Set(states.map(\.line)).count, states.count)
        XCTAssertTrue(CloudComputerState.connected(2).line.contains("2"))
        XCTAssertTrue(CloudComputerState.asking("iPhone").line.contains("iPhone"))
    }

    func testTheAvatarDot() {
        XCTAssertEqual(CloudComputerState.connected(1).dot, .green)
        XCTAssertEqual(CloudComputerState.asking("iPhone").dot, .accentColor)
        XCTAssertTrue(CloudComputerState.connected(1).dotSummary?.contains(CloudComputerState.connected(1).line) == true)
        for state in [CloudComputerState.signedOut, .off, .connecting, .ready, .offline, .paused, .rejected] {
            XCTAssertNil(state.dot)
            XCTAssertNil(state.dotSummary)
        }
    }

    func testAClickOnTheNotificationOpensTheRequest() throws {
        let request = LocalRemoteRequest(requestId: "req_9", deviceId: "d", name: "iPhone", platform: "ios", code: "1")
        let posted = SystemIntegrationCenter.notification(for: request)
        let payload = try XCTUnwrap(SystemNotificationPayload(userInfo: posted.payload.userInfo))
        XCTAssertEqual(SystemNotificationPolicy.response(actionIdentifier: SystemNotificationAction.open, payload: payload),
                       .openRemoteRequest("req_9"))
    }

    // MARK: Pictures

    /// Draws as the key window would, so switches and the default button have their colour.
    private final class KeyWindow: NSWindow {
        override var isKeyWindow: Bool { true }
        override var isMainWindow: Bool { true }
        @objc func _hasActiveAppearance() -> Bool { true }
        @objc func _hasKeyAppearance() -> Bool { true }
    }

    /// `act` runs once the view is up, for what only shows after a change.
    private static func png<V: View>(of view: V, width: CGFloat, appearance: NSAppearance.Name,
                                     act: (() async -> Void)? = nil) async throws -> Data {
        let host = NSHostingView(rootView: view)
        host.appearance = NSAppearance(named: appearance)
        let window = KeyWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: 400), styleMask: [.borderless],
                               backing: .buffered, defer: false)
        window.appearance = host.appearance
        window.contentView = host
        host.frame = NSRect(x: 0, y: 0, width: width, height: 400)
        host.layoutSubtreeIfNeeded()
        host.frame.size.height = max(host.fittingSize.height, 100)
        window.setContentSize(host.frame.size)
        if let act {
            try await Task.sleep(for: .milliseconds(200))
            await act()
            try await Task.sleep(for: .milliseconds(500))
            host.layoutSubtreeIfNeeded()
            host.frame.size.height = max(host.fittingSize.height, 100)
            window.setContentSize(host.frame.size)
        }
        // Long enough for the sheet's Allow to become the default button.
        try await Task.sleep(for: .milliseconds(1_300))
        host.layoutSubtreeIfNeeded()
        let rep = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        NSAppearance(named: appearance)?.performAsCurrentDrawingAppearance {
            host.cacheDisplay(in: host.bounds, to: rep)
        }
        return try XCTUnwrap(rep.representation(using: .png, properties: [:]))
    }

    /// The account menu, the page and the sheet as PNGs, for a person to look at. Skipped unless
    /// `REMOTE_SNAPSHOT_DIR` is set. `-testLanguage zh-Hans` gives the Chinese ones.
    func testSnapshots() async throws {
        guard let path = ProcessInfo.processInfo.environment["REMOTE_SNAPSHOT_DIR"], !path.isEmpty else {
            throw XCTSkip("REMOTE_SNAPSHOT_DIR is not set")
        }
        let directory = URL(fileURLWithPath: path, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let language = (Bundle.main.preferredLocalizations.first ?? "en").hasPrefix("zh") ? "zh" : "en"

        var clients: [LocalClient] = []
        func make(_ scenario: DemoRemoteScenario, account: LocalRemoteAccount? = nil, signedOut: Bool = false) async throws -> LocalRemoteControl {
            let demo = LocalRemoteAccount(id: String(DemoData.user.id), label: "avery@bloom.shop")
            let (client, remote) = try await control(daemon(scenario), account: signedOut ? nil : account ?? demo)
            clients.append(client)
            await remote.refresh()
            return remote
        }
        let off = try await make(.off)
        let on = try await make(.on)
        let asking = try await make(.request)
        let signedOut = try await make(.off, signedOut: true)
        let ready = try await make(.on)
        let paused = try await make(.paused)
        // Removed at the daemon: the settings page reads the status again when it appears.
        await ready.remove("dev_iphone")
        await ready.remove("dev_ipad")

        // A device with a name longer than the menu.
        let long = try await make(.request)
        var status = try XCTUnwrap(long.status)
        status.requests[0].name = "“My very long iPhone name”"
        long.apply(status)
        let environment = AppEnvironment.demo()
        await environment.auth.restore()
        for (scheme, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            func save<V: View>(_ view: V, _ name: String, width: CGFloat, act: (() async -> Void)? = nil) async throws {
                let framed = view
                    .frame(width: width)
                    .background(Color(nsColor: .windowBackgroundColor))
                    .environment(\.controlActiveState, .key)
                    .appEnvironment(environment)
                    .defaultAppStorage(defaults)
                try await Self.png(of: framed, width: width, appearance: appearance, act: act)
                    .write(to: directory.appendingPathComponent("\(name)-\(language)-\(scheme).png"))
            }
            for (name, remote) in [("off", off), ("ready", ready), ("connected", on), ("paused", paused),
                                   ("asking", asking), ("asking-long", long), ("signedout", signedOut)] {
                try await save(AccountMenuPopover(remote: remote, isPresented: .constant(true)),
                               "menu-\(name)", width: AccountMenuPopover.width)
            }
            let first = try await make(.off)
            defaults.removeObject(forKey: "remote.hintShown")
            try await save(AccountMenuPopover(remote: first, isPresented: .constant(true)),
                           "menu-hint", width: AccountMenuPopover.width) { await first.setEnabled(true) }
            try await save(VStack(spacing: 6) {
                ForEach(Array([off, on, asking].enumerated()), id: \.offset) { _, remote in
                    SidebarAccountStandIn(state: remote.state)
                }
            }.padding(.vertical, 8), "account-row", width: 230)
            for (name, remote) in [("off", off), ("on", on), ("paused", paused), ("request", asking), ("empty", ready)] {
                try await save(CloudComputerSettingsView(remote: remote).frame(height: name == "request" || name == "paused" ? 660 : 540),
                         "settings-\(name)", width: 560)
            }
            let request = try XCTUnwrap(asking.presentedRequest)
            try await save(CloudComputerRequestSheet(request: request, waiting: 1) { _, _ in } close: {}, "sheet", width: 380)
        }
        for client in clients { await client.stop() }
    }
}

/// The account row of the sidebar, as `RootView` lays it out, to judge the alignment.
private struct SidebarAccountStandIn: View {
    let state: CloudComputerState

    var body: some View {
        HStack(spacing: 12) {
            HStack(spacing: DS.Spacing.s) {
                UserAvatar(url: "", name: "Avery", size: 24)
                    .overlay(alignment: .bottomTrailing) { CloudComputerDot(state: state) }
                Text(verbatim: "Avery Chen").font(.subheadline)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, DS.Spacing.m)
            .padding(.vertical, DS.Spacing.s)
            .padding(DS.Spacing.s)
            UsageRings(values: [0.4, 0.7], tint: .blue, lineWidth: 2).frame(width: 20, height: 20).frame(width: 32, height: 32)
        }
        .padding(.horizontal, DS.Spacing.s)
    }
}
#endif
