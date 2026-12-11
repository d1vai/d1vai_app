#if os(macOS)
import ServiceManagement
import XCTest
@testable import D1V

/// The "Keep sessions running" setting's state, and the settings defaults.
final class SystemDaemonLoginItemTests: XCTestCase {
    func testStateMapping() {
        XCTAssertEqual(DaemonLoginItem.state(status: .enabled, isPackaged: false), .notPackaged)
        XCTAssertEqual(DaemonLoginItem.state(status: .enabled, isPackaged: true), .on)
        XCTAssertEqual(DaemonLoginItem.state(status: .requiresApproval, isPackaged: true), .needsApproval)
        XCTAssertEqual(DaemonLoginItem.state(status: .notRegistered, isPackaged: true), .off)
        XCTAssertEqual(DaemonLoginItem.state(status: .notFound, isPackaged: true), .off)
    }

    func testPackagingCheck() throws {
        let bundle = FileManager.default.temporaryDirectory.appendingPathComponent("D1VTest-\(UUID().uuidString).app", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: bundle) }
        let agents = bundle.appendingPathComponent("Contents/Library/LaunchAgents", isDirectory: true)
        let helpers = bundle.appendingPathComponent("Contents/Helpers", isDirectory: true)
        try FileManager.default.createDirectory(at: agents, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: helpers, withIntermediateDirectories: true)
        let fake = try XCTUnwrap(Bundle(path: bundle.path))
        XCTAssertFalse(DaemonLoginItem.isPackaged(bundle: fake))
        try Data().write(to: agents.appendingPathComponent(DaemonLoginItem.plistName))
        XCTAssertFalse(DaemonLoginItem.isPackaged(bundle: fake), "the helper is missing")
        let helper = helpers.appendingPathComponent("d1vd")
        try Data("#!/bin/sh\n".utf8).write(to: helper)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: helper.path)
        XCTAssertTrue(DaemonLoginItem.isPackaged(bundle: fake))
    }

    func testBundledLaunchAgentPlistMatches() throws {
        // The plist in the repository names the helper and label the code expects.
        let source = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("D1V/Resources/\(DaemonLoginItem.plistName)")
        let plist = try XCTUnwrap(NSDictionary(contentsOf: source) as? [String: Any])
        XCTAssertEqual(plist["Label"] as? String, "ai.d1v.d1vd")
        XCTAssertEqual(plist["BundleProgram"] as? String, DaemonLoginItem.helperPath)
    }

    func testSettingsDefaults() {
        let defaults = try! XCTUnwrap(UserDefaults(suiteName: "d1v.tests.\(UUID().uuidString)"))
        XCTAssertTrue(SystemIntegrationSettings.bool(SystemIntegrationSettings.showMenuBarExtra, in: defaults))
        XCTAssertFalse(SystemIntegrationSettings.bool(SystemIntegrationSettings.requireTouchID, in: defaults), "Touch ID is opt-in")
        XCTAssertTrue(SystemIntegrationSettings.bool(SystemIntegrationSettings.onDeviceTitles, in: defaults))
        defaults.set(true, forKey: SystemIntegrationSettings.requireTouchID)
        XCTAssertTrue(SystemIntegrationSettings.bool(SystemIntegrationSettings.requireTouchID, in: defaults))
    }
}
#endif
