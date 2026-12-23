#if os(macOS)
import XCTest
@testable import D1V

/// The side panel's tabs: opening, selecting, closing, slash-command requests, and keeping them
/// per session across launches.
@MainActor
final class InspectorTabModelTests: XCTestCase {
    private var suiteName: String!
    private var defaults: UserDefaults!

    override func setUp() {
        suiteName = "InspectorTabModelTests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suiteName)
    }

    func testSimulatorPreviewTargetsOnlyTheCommandDevice() {
        let id = UUID().uuidString
        let command = "xcrun simctl launch " + id + " app.demo"
        XCTAssertTrue(SimulatorPreview.isSimulatorCommand(command))
        XCTAssertEqual(SimulatorPreview.targetID(command), id)
        XCTAssertNil(SimulatorPreview.targetID(command + " " + UUID().uuidString))
        XCTAssertTrue(SimulatorPreview.isSimulatorCommand("xcodebuild -destination 'platform=iOS Simulator'"))
        XCTAssertFalse(SimulatorPreview.isSimulatorCommand("xcodebuild -destination 'platform=macOS'"))
        var tabs = InspectorTabs.initial
        tabs.open(.sideChat)
        tabs.open(.simulator)
        tabs.open(.simulator)
        XCTAssertEqual(tabs.selected, .simulator)
        XCTAssertEqual(tabs.tabs.filter { $0 == .simulator }.count, 1)
        XCTAssertTrue(tabs.tabs.contains(.sideChat))
    }

    func testSimulatorPanelOpensForAppsAndStartsADeviceOnlyWhenNothingElseWill() {
        let phone = SimulatorBridge.Device(udid: UUID().uuidString, name: "iPhone 17 Pro", state: "Shutdown")
        let other = SimulatorBridge.Device(udid: UUID().uuidString, name: "iPhone 17 Pro Max", state: "Shutdown")
        let devices = [phone, other]
        let build = "xcodebuild -scheme Demo -sdk iphonesimulator build"
        XCTAssertTrue(SimulatorPreview.showsApp(build))
        XCTAssertFalse(SimulatorPreview.showsApp("xcrun simctl list devices"))
        XCTAssertTrue(SimulatorPreview.showsApp("flutter run -d \"iPhone 17 Pro\""))
        XCTAssertFalse(SimulatorPreview.showsApp("flutter run -d chrome"))
        XCTAssertEqual(SimulatorPreview.deviceToBoot(build, devices: devices), phone)
        XCTAssertEqual(SimulatorPreview.deviceToBoot("xcodebuild -destination 'platform=iOS Simulator,name=iPhone 17 Pro Max' build",
                                                      devices: devices), other)
        XCTAssertNil(SimulatorPreview.deviceToBoot("npx expo run:ios", devices: devices))
        let running = SimulatorBridge.Device(udid: UUID().uuidString, name: "iPhone 16", state: "Booted")
        XCTAssertNil(SimulatorPreview.deviceToBoot(build, devices: devices + [running]))
    }

    func testSimulatorMapsTouchesToPointsInsideTheSelectedDisplay() {
        let center = CGPoint(x: 0.5, y: 0.5)
        XCTAssertEqual(SimulatorBridge.gesture(from: center, to: center, swipe: false, rotation: 3),
                       "tap 3 0.5 0.5")
        XCTAssertEqual(SimulatorBridge.gesture(from: center, to: CGPoint(x: 1.1, y: -0.1), swipe: true, rotation: 0),
                       "swipe 0 0.5 0.5 1.0 0.0")
    }

    func testMinimizeAndRestore() {
        let store = InspectorTabStore(defaults: defaults)
        store.show(.expanded, in: "a")
        store.minimize(in: "a")
        XCTAssertEqual(store.tabs(for: "a").mode, .split)
        XCTAssertEqual(store.tabs(for: "a").selected, .terminal)
        store.minimize(in: "a")
        let restored = InspectorTabStore(defaults: defaults)
        XCTAssertEqual(restored.tabs(for: "a").mode, .hidden)
        XCTAssertEqual(restored.tabs(for: "a").minimized, [.changes, .terminal])
        XCTAssertEqual(restored.tabs(for: "b"), .initial)
        restored.restore(.changes, in: "a", expanded: true)
        XCTAssertEqual(restored.tabs(for: "a").mode, .expanded)
        XCTAssertEqual(restored.tabs(for: "a").minimized, [.terminal])
        restored.close(.terminal, in: "a")
        restored.close(.changes, in: "a")
        XCTAssertEqual(restored.tabs(for: "a").mode, .split)
        XCTAssertTrue(restored.tabs(for: "a").minimized.isEmpty)
    }

    func testANewSessionStartsWithChangesAndTerminal() {
        let store = InspectorTabStore(defaults: defaults)
        XCTAssertEqual(store.tabs(for: "ses_a").tabs, [.changes, .terminal])
        XCTAssertEqual(store.tabs(for: "ses_a").selected, .changes)
    }

    func testThePanelOpensOnlyInTheSessionThatOpenedIt() {
        // An older version kept one setting for every session.
        defaults.set(true, forKey: "localWorkbench.inspectorVisible")
        let store = InspectorTabStore(defaults: defaults)
        XCTAssertEqual(store.tabs(for: "ses_a").mode, .hidden)
        store.show(.split, in: "ses_a")
        XCTAssertEqual(store.tabs(for: "ses_a").mode, .split)
        XCTAssertEqual(store.tabs(for: "ses_a").tabs, [.changes, .terminal])
        XCTAssertEqual(store.tabs(for: "ses_b").mode, .hidden, "another session's panel opened by itself")
        store.show(.hidden, in: "ses_a")
        XCTAssertEqual(InspectorTabStore(defaults: defaults).tabs(for: "ses_a").mode, .hidden)
    }

    func testOpeningAddsAfterTheSelectedTabOrSelectsAnOpenOne() {
        var tabs = InspectorTabs.initial
        tabs.open(.files)
        XCTAssertEqual(tabs.tabs, [.changes, .files, .terminal], "added after the selected tab")
        XCTAssertEqual(tabs.selected, .files)
        tabs.open(.tasks)
        XCTAssertEqual(tabs.tabs, [.changes, .files, .tasks, .terminal])
        tabs.open(.changes)
        XCTAssertEqual(tabs.tabs, [.changes, .files, .tasks, .terminal], "an open tab is only selected")
        XCTAssertEqual(tabs.selected, .changes)
        tabs.select(.sideChat)
        XCTAssertEqual(tabs.selected, .changes, "selecting a pane without a tab does nothing")
    }

    func testClosingSelectsANeighbourAndTheLastLeavesNone() {
        var tabs = InspectorTabs(tabs: [.changes, .files, .terminal], selected: .files)
        tabs.close(.files)
        XCTAssertEqual(tabs.tabs, [.changes, .terminal])
        XCTAssertEqual(tabs.selected, .terminal, "the next tab")
        tabs.close(.terminal)
        XCTAssertEqual(tabs.selected, .changes, "the previous one when it was the last")
        tabs.close(.tasks)
        XCTAssertEqual(tabs.tabs, [.changes], "closing a pane without a tab does nothing")
        tabs.open(.files)
        tabs.select(.changes)
        tabs.close(.files)
        XCTAssertEqual(tabs.selected, .changes, "closing another tab keeps the selection")
        tabs.close(.changes)
        XCTAssertEqual(tabs.tabs, [])
        XCTAssertNil(tabs.selected)
        tabs.open(.terminal)
        XCTAssertEqual(tabs.tabs, [.terminal])
        XCTAssertEqual(tabs.selected, .terminal)
    }

    func testTabsAreKeptPerSessionAcrossLaunches() {
        let store = InspectorTabStore(defaults: defaults)
        store.open(.files, in: "ses_a")
        store.close(.changes, in: "ses_a")
        store.open(.tasks, in: "ses_b")
        store.select(.changes, in: "ses_b")
        XCTAssertEqual(store.tabs(for: "ses_c"), .initial, "other sessions are untouched")

        let relaunched = InspectorTabStore(defaults: defaults)
        XCTAssertEqual(relaunched.tabs(for: "ses_a").tabs, [.files, .terminal])
        XCTAssertEqual(relaunched.tabs(for: "ses_a").selected, .files)
        XCTAssertEqual(relaunched.tabs(for: "ses_b").tabs, [.changes, .tasks, .terminal])
        XCTAssertEqual(relaunched.tabs(for: "ses_b").selected, .changes)
    }

    func testAllTabsClosedIsKept() {
        let store = InspectorTabStore(defaults: defaults)
        store.close(.changes, in: "ses_a")
        store.close(.terminal, in: "ses_a")
        XCTAssertNil(InspectorTabStore(defaults: defaults).tabs(for: "ses_a").selected)
        XCTAssertEqual(InspectorTabStore(defaults: defaults).tabs(for: "ses_a").tabs, [])
    }

    func testUnknownPanesAndDuplicatesAreDropped() throws {
        let json = #"[{"id":"ses_a","tabs":{"tabs":["browser","files","files","terminal"],"selected":"browser"}}]"#
        defaults.set(Data(json.utf8), forKey: InspectorTabStore.defaultsKey)
        let tabs = InspectorTabStore(defaults: defaults).tabs(for: "ses_a")
        XCTAssertEqual(tabs.tabs, [.files, .terminal])
        XCTAssertEqual(tabs.selected, .files)

        defaults.set(Data("not json".utf8), forKey: InspectorTabStore.defaultsKey)
        XCTAssertEqual(InspectorTabStore(defaults: defaults).tabs(for: "ses_a"), .initial)
    }

    func testOnlyTheMostRecentSessionsAreRemembered() {
        let store = InspectorTabStore(defaults: defaults)
        for index in 0...InspectorTabStore.limit {
            store.open(.files, in: "ses_\(index)")
        }
        let relaunched = InspectorTabStore(defaults: defaults)
        XCTAssertEqual(relaunched.tabs(for: "ses_0"), .initial, "the oldest is forgotten")
        XCTAssertEqual(relaunched.tabs(for: "ses_1").selected, .files)
        XCTAssertEqual(relaunched.tabs(for: "ses_\(InspectorTabStore.limit)").selected, .files)
    }

    func testPaneRequestsOpenTheirTab() {
        let store = InspectorTabStore(defaults: defaults)
        store.apply(WorkbenchPaneRequest(sessionId: "ses_a", pane: .tasks, nonce: 1))
        XCTAssertEqual(store.tabs(for: "ses_a").tabs, [.changes, .tasks, .terminal])
        XCTAssertEqual(store.tabs(for: "ses_a").selected, .tasks)
        store.apply(WorkbenchPaneRequest(sessionId: "ses_a", pane: .sideChat, nonce: 2))
        XCTAssertEqual(store.tabs(for: "ses_a").tabs, [.changes, .tasks, .sideChat, .terminal])
        store.apply(WorkbenchPaneRequest(sessionId: "ses_a", pane: .changes, nonce: 3))
        XCTAssertEqual(store.tabs(for: "ses_a").selected, .changes)
        XCTAssertEqual(store.tabs(for: "ses_b"), .initial)
    }

    func testTabWidthsShrinkToFitTheStrip() {
        typealias L = InspectorTabStripLayout
        XCTAssertEqual(L.widths(ideals: [80, 60, 90], selected: 0, available: 400), [80, 60, 90], "room for every title")
        // Short of room: the selected tab keeps its title, the others share, the short one whole.
        XCTAssertEqual(L.widths(ideals: [90, 60, 100, 100], selected: 0, available: 280), [90, 60, 65, 65])
        // Very narrow: the others go down to their icon, the selected one to icon and ×.
        let narrow = L.widths(ideals: [90, 60, 100, 100, 95], selected: 2, available: 200)
        XCTAssertEqual(narrow[2], 200 - 4 * L.minimumWidth)
        XCTAssertEqual(narrow.filter { $0 == L.minimumWidth }.count, 4)
        XCTAssertLessThanOrEqual(narrow.reduce(0, +), 200)
        let tiny = L.widths(ideals: [90, 60, 100], selected: 1, available: 50)
        XCTAssertEqual(tiny, [L.minimumWidth, L.selectedMinimumWidth, L.minimumWidth], "never below the minimums (the strip clips)")
        XCTAssertEqual(L.widths(ideals: [90, 100], selected: nil, available: 120), [60, 60])
    }

    func testNewSideChatAsksForTheSideChatPane() {
        let center = ComposerCenter.shared
        center.composingSide.remove("ses_side_test")
        center.startSideChat(for: "ses_side_test")
        XCTAssertTrue(center.composingSide.contains("ses_side_test"))
        XCTAssertEqual(center.paneRequest?.pane, .sideChat)
        XCTAssertEqual(center.paneRequest?.sessionId, "ses_side_test")
        center.composingSide.remove("ses_side_test")
    }
}
#endif
