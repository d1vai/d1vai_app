#if os(macOS)
import SwiftUI
import XCTest
@testable import D1V

@MainActor
final class SimulatorInteractionTests: XCTestCase {
    @Observable final class Presentation {
        var compact = false
    }

    private struct HandoffHost: View {
        let session: String
        let device: String
        let mode: Presentation
        var body: some View {
            if mode.compact {
                SimulatorPanel(sessionID: session, expand: {}, restore: {}, close: {}, manual: true)
            } else {
                SimulatorPanel(sessionID: session, target: device)
            }
        }
    }

    /// While iOS starts, or when the helper stops, the panel falls back to screenshots. The
    /// controls must come back without anyone pressing Retry.
    func testControlsConnectOnceTheDeviceIsReady() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let id = UUID().uuidString, session = UUID().uuidString
        let original = (SimulatorBridge.xcrun, SimulatorBridge.helper)
        defer {
            (SimulatorBridge.xcrun, SimulatorBridge.helper) = original
            UserDefaults.standard.removeObject(forKey: "simulator.device." + session)
            try? FileManager.default.removeItem(at: folder)
        }
        func script(_ name: String, _ body: String) throws -> URL {
            let url = folder.appendingPathComponent(name)
            try ("#!/bin/sh\n" + body).write(to: url, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
            return url
        }
        let device = #"{"udid":"\#(id)","name":"Phone","state":"Booted"}"#
        let list = #"{"devices":{"com.apple.CoreSimulator.SimRuntime.iOS-27-0":[\#(device)]}}"#
        // One black pixel per frame: size 9, no rotation, 1 by 1.
        let frame = #"\000\000\000\011\000\000\001\000\001\000\000\000\377"#
        // Not ready the first two times. The third stops after a moment, as after a failed tap.
        let helper = try script("helper", """
        echo try >> '\(folder.path)/tries'
        n=$(wc -l < '\(folder.path)/tries')
        [ $n -lt 3 ] && exit 6
        printf '\\000\\000\\000\\\(String(device.utf8.count, radix: 8))%s' '\(device)'
        printf '\(frame)'
        [ $n -eq 3 ] && { sleep 1; exit 5; }
        cat > /dev/null
        """)
        SimulatorBridge.xcrun = try script("xcrun", """
        [ "$2" = list ] && { printf '%s' '\(list)'; exit 0; }
        exit 1
        """).path
        SimulatorBridge.helper = helper

        let feed = SimulatorFeed(), token = UUID()
        feed.attach(token, session: session, target: id, compact: false)
        defer { feed.detach(token, background: true) }
        func wait(_ what: String, _ condition: () -> Bool) async throws {
            let deadline = ContinuousClock.now + .seconds(30)
            while !condition() {
                guard ContinuousClock.now < deadline else { return XCTFail(what) }
                try await Task.sleep(for: .milliseconds(20))
            }
        }
        try await wait("no controls after the device was ready") { feed.connection != nil }
        let first = feed.connection
        try await wait("the helper stopping went unnoticed") { feed.connection !== first }
        try await wait("no controls after the helper stopped") { feed.connection != nil }
        XCTAssertNil(feed.problem)
        XCTAssertEqual(feed.selected, id)
    }

    /// The floating preview and the side panel can both show the screen for a moment.
    func testTheScreenStaysWhileAnotherViewStillShowsIt() async throws {
        let feed = SimulatorFeed(), panel = UUID(), preview = UUID()
        let session = UUID().uuidString, id = UUID().uuidString
        defer { feed.detach(panel, background: true) }
        feed.attach(panel, session: session, target: id, compact: false)
        feed.attach(preview, session: session, target: id, compact: true)
        feed.detach(preview)
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertEqual(feed.owner, session, "the panel was left without a screen")
        feed.detach(panel)
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertNil(feed.owner)
    }

    func testLiveHandoff() async throws {
        guard let id = ProcessInfo.processInfo.environment["D1V_SIM_QA"] else {
            throw XCTSkip("Requires a dedicated D1V-Interaction-QA simulator")
        }
        let list = try await SimulatorBridge.devices()
        guard list.contains(where: { $0.id == id && $0.state == "Booted" && $0.name == "D1V-Interaction-QA" }) else {
            return XCTFail("Missing test device")
        }
        let feed = SimulatorFeed()
        let mode = Presentation()
        let session = UUID().uuidString
        ComposerViewHost.enableAccessibilityTree(true)
        defer {
            ComposerViewHost.enableAccessibilityTree(false)
            UserDefaults.standard.removeObject(forKey: "simulator.device." + session)
        }
        let start = ContinuousClock.now
        let host = ComposerViewHost(HandoffHost(session: session, device: id, mode: mode)
            .frame(width: 520, height: 700)
            .environment(feed).environment(\.scenePhase, .active), size: .init(width: 520, height: 700))
        func waitForScreen() async throws {
            let deadline = ContinuousClock.now + .seconds(8)
            while ContinuousClock.now < deadline {
                await host.settle()
                if host.elements().contains(where: {
                    $0.text.contains(String(localized: "iOS Simulator")) &&
                    (mode.compact ? (90...235).contains($0.frame.height) : $0.frame.height > 300)
                }) { return }
                try await Task.sleep(for: .milliseconds(10))
            }
            XCTFail("Simulator screen unavailable")
        }
        try await waitForScreen()
        print("PERF simulator first visible", start.duration(to: .now))
        let connection = try XCTUnwrap(feed.connection)
        for _ in 0..<6 {
            let change = ContinuousClock.now
            mode.compact.toggle()
            try await waitForScreen()
            print("PERF simulator handoff", mode.compact, change.duration(to: .now))
            XCTAssertTrue(feed.connection === connection)
            XCTAssertEqual(feed.selected, id)
            let deadline = ContinuousClock.now + .seconds(8)
            while (feed.image?.size.height ?? 0) != (mode.compact ? 480 : 1440), ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(5))
            }
            XCTAssertEqual(feed.image?.size.height, mode.compact ? 480 : 1440)
            print("PERF simulator new pixels", change.duration(to: .now))
        }
        host.close()
        try await Task.sleep(for: .seconds(1))
        XCTAssertNil(feed.connection)
        XCTAssertNil(feed.image)
        XCTAssertFalse(connection.process.isRunning)
    }

    func testDeviceGestures() async throws {
        guard let id = ProcessInfo.processInfo.environment["D1V_SIM_QA"] else {
            throw XCTSkip("Requires a dedicated D1V-Interaction-QA simulator")
        }
        let list = try await SimulatorBridge.devices()
        guard list.contains(where: { $0.id == id && $0.state == "Booted" && $0.name == "D1V-Interaction-QA" }) else {
            return XCTFail("Missing test device")
        }
        let path = try await SimulatorBridge.run(["simctl", "get_app_container", id, "dev.d1v.simqa", "data"])
        let report = URL(fileURLWithPath: String(decoding: path, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines))
            .appendingPathComponent("Documents/events.txt")
        let session = UUID().uuidString
        _ = try await SimulatorBridge.run(["simctl", "launch", "--terminate-running-process", id, "dev.d1v.simqa", session])
        ComposerViewHost.enableAccessibilityTree(true)
        let host = ComposerViewHost(SimulatorPanel(sessionID: session, target: id).environment(\.scenePhase, .active), size: .init(width: 520, height: 700))
        defer {
            host.close()
            ComposerViewHost.enableAccessibilityTree(false)
            UserDefaults.standard.removeObject(forKey: "simulator.device." + session)
        }
        func expect(_ value: String, timeout: Duration = .seconds(16)) async throws {
            let deadline = ContinuousClock.now + timeout
            while ContinuousClock.now < deadline {
                await host.settle()
                if (try? String(contentsOf: report, encoding: .utf8))?.contains(value) == true { return }
                try await Task.sleep(for: .milliseconds(60))
            }
            let state = try String(contentsOf: report, encoding: .utf8)
            XCTFail("Missing \(value) in \(state)")
        }
        func screen() throws -> NSRect {
            try XCTUnwrap(host.elements().first { $0.text.contains(String(localized: "iOS Simulator")) && $0.frame.height > 100 }).frame
        }
        // A busy host may still be showing the previous process during a relaunch.
        try await expect(session, timeout: .seconds(60))
        try await expect("Tap 0   Swipe 0")
        for _ in 0..<240 {
            await host.settle()
            if host.elements().contains(where: { $0.text.contains(String(localized: "iOS Simulator")) && $0.frame.height > 100 }) { break }
            try await Task.sleep(for: .milliseconds(60))
        }
        // Let SpringBoard finish the launch animation even during a concurrent build.
        try await Task.sleep(for: .seconds(3))
        await host.settle()
        for i in 1...2 {
            let rect = try screen()
            let center = NSPoint(x: rect.midX, y: rect.midY)
            print("Simulator input", rect, String(describing: host.window.contentView?.hitTest(center)))
            await host.click(at: center)
            try await expect("Tap \(i)   Swipe \(i-1)")
            try await Task.sleep(for: .milliseconds(400))
            for step in 0...12 {
                let point = NSPoint(x: center.x, y: rect.minY + rect.height * (0.2 + 0.05 * CGFloat(step)))
                let event = NSEvent.mouseEvent(with: step == 0 ? .leftMouseDown : step == 12 ? .leftMouseUp : .leftMouseDragged,
                    location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: host.window.windowNumber, context: nil, eventNumber: 30, clickCount: 1, pressure: 1)!
                host.window.sendEvent(event)
                try await Task.sleep(for: .milliseconds(3))
            }
            try await expect("Tap \(i)   Swipe \(i)")
            try await Task.sleep(for: .seconds(2))
            let rotate = try XCTUnwrap(host.element { $0.contains(String(localized: "Rotate")) })
            let turn = ContinuousClock.now
            await host.click(rotate)
            let deadline = ContinuousClock.now + .seconds(8)
            while ContinuousClock.now < deadline {
                await host.settle()
                if let next = host.elements().first(where: { $0.text.contains(String(localized: "iOS Simulator")) && $0.frame.height > 100 }),
                   (next.frame.width > next.frame.height) == (i == 1) { break }
            }
            print("PERF simulator rotation", turn.duration(to: .now))
            try await expect(i == 1 ? "956 x 440" : "440 x 956")
            try await Task.sleep(for: .seconds(2))
            let next = try screen()
            XCTAssertEqual(next.width > next.height, i == 1)
        }
    }
}
#endif
