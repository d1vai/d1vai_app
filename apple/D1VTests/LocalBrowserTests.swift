#if os(macOS)
import XCTest
@testable import D1V

@MainActor
final class LocalBrowserTests: XCTestCase {
    private var opened: [URL] = []
    private var revealed: [URL] = []

    private func connection(_ daemon: DemoLocalDaemon) async throws -> (LocalAgentStore, LocalBrowserConnection) {
        let store = LocalAgentStore.scripted { daemon.connect() }
        store.connect(launchDaemon: false)
        for _ in 0..<200 where !store.connection.isConnected { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(store.connection.isConnected)
        let browser = LocalBrowserConnection(client: store.client, open: { url, _ in self.opened.append(url) },
                                             reveal: { self.revealed.append($0) })
        return (store, browser)
    }

    func testConnectShowsTheStepsUntilTheExtensionConnects() async throws {
        let (store, browser) = try await connection(DemoLocalDaemon(tickInterval: nil))
        defer { store.disconnect() }
        await browser.refresh()
        XCTAssertEqual(browser.connected, [])

        await browser.connect("edge")
        XCTAssertTrue(browser.showsManualSteps)
        XCTAssertEqual(revealed.map(\.lastPathComponent), ["chrome-extension"])
        XCTAssertEqual(opened, [])
        XCTAssertEqual(browser.attempt, 1)

        // Returns once the asked browser is there.
        await browser.watch(every: .milliseconds(10))
        XCTAssertEqual(browser.connected, ["Microsoft Edge"])
        XCTAssertFalse(browser.showsManualSteps)
        let status = try XCTUnwrap(browser.status)
        XCTAssertEqual(status.browsers.map { status.isConnected($0) }, [false, true])
    }

    func testAnOlderDaemonShowsNothingAndNoError() async throws {
        let (store, browser) = try await connection(DemoLocalDaemon(tickInterval: nil, supportsBrowser: false))
        defer { store.disconnect() }
        await browser.watch(every: .milliseconds(10))
        XCTAssertFalse(browser.isSupported)
        await browser.connect()
        XCTAssertNil(browser.error)
        XCTAssertNil(store.lastError)
    }

    func testStatusDecodingAndTheCardMarker() throws {
        let json = #"{"browsers":[{"id":"chrome","name":"Google Chrome","installed":true,"registered":false}],"connected":["Google Chrome 2"],"store_url":null,"extension_path":"/x"}"#
        let status = try JSONDecoder().decode(LocalBrowserStatus.self, from: Data(json.utf8))
        XCTAssertNil(status.storeURL)
        XCTAssertTrue(status.isConnected(status.browsers[0]))
        XCTAssertEqual(String(decoding: try JSONEncoder().encode(LocalBrowserConnectParams(browser: nil)), as: UTF8.self),
                       #"{"browser":null}"#)

        var call = LocalToolCallEntry(callId: "1", turnId: "t", name: "connect_browser", arguments: .null)
        XCTAssertFalse(call.asksToConnectBrowser)
        call.result = .init(status: .ok, output: "", detail: .object(["connect_browser": .bool(true)]))
        XCTAssertTrue(call.asksToConnectBrowser)
        XCTAssertNil(call.stepKind)
    }
}
#endif
