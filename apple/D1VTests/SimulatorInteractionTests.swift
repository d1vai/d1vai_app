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
