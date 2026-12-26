#if os(macOS)
import AppKit
import Quartz
import SwiftUI
import XCTest
@testable import D1V

/// Hosts real workbench views in an off-screen window and operates them like a user: typing
/// goes through `insertText(_:replacementRange:)` (what the input system calls), keys and
/// clicks through `NSWindow.sendEvent`, paste through `paste(_:)` with a private pasteboard,
/// drops through the dragging-destination calls AppKit makes.
@MainActor
final class ComposerViewHost {
    nonisolated static let size = NSSize(width: 1000, height: 700)

    let window: NSWindow
    let hosting: NSView

    init(_ view: some View, size: NSSize = ComposerViewHost.size) {
        window = KeyWindow(contentRect: NSRect(origin: NSPoint(x: -20_000, y: -20_000), size: size),
                          styleMask: [.titled, .resizable, .closable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .darkAqua)
        let hosting = NSHostingView(rootView: view.environment(AppRouter()).preferredColorScheme(.dark))
        hosting.frame = NSRect(origin: .zero, size: size)
        window.contentView = hosting
        self.hosting = hosting
        window.orderBack(nil)
    }

    /// SwiftUI builds its accessibility elements only for an assistive client; this attribute
    /// is what such a client sets on the application.
    static func enableAccessibilityTree(_ enabled: Bool) {
        NSApp.accessibilitySetValue(enabled, forAttribute: NSAccessibility.Attribute(rawValue: "AXEnhancedUserInterface"))
    }

    func close() {
        window.orderOut(nil)
        window.contentView = nil
        window.close()
    }

    /// Lets SwiftUI apply pending updates and lay out.
    func settle() async {
        for _ in 0..<3 {
            hosting.layoutSubtreeIfNeeded()
            try? await Task.sleep(for: .milliseconds(5))
        }
        hosting.layoutSubtreeIfNeeded()
        hosting.displayIfNeeded()
    }

    // MARK: Finding views

    static func descendants(of view: NSView) -> [NSView] {
        view.subviews + view.subviews.flatMap(descendants)
    }

    func views<T: NSView>(_ type: T.Type) -> [T] {
        Self.descendants(of: hosting).compactMap { $0 as? T }
    }

    /// The composer text view editing `sessionId` (or the first one).
    func composer(_ sessionId: LocalSessionID? = nil) -> ComposerNSTextView? {
        views(ComposerNSTextView.self).first { sessionId == nil || $0.composerState?.sessionId == sessionId }
    }

    /// A text or the label of an element in the accessibility tree, and where it is (window coordinates).
    struct Element {
        let object: NSObject
        let text: String
        let frame: NSRect

        /// What VoiceOver's "press" does.
        @discardableResult
        func press() -> Bool {
            guard object.responds(to: #selector(NSAccessibilityProtocol.accessibilityPerformPress)) else { return false }
            return (object as? NSAccessibilityProtocol)?.accessibilityPerformPress() ?? false
        }
    }

    private static func attribute(_ object: NSObject, _ name: String) -> Any? {
        guard object.responds(to: Selector(name)) else { return nil }
        return object.value(forKey: name)
    }

    /// Every element of the window's accessibility tree that has a label, a value or a title.
    func elements(in root: NSView? = nil) -> [Element] {
        var result: [Element] = []
        var queue: [Any] = [root ?? hosting]
        var seen = Set<ObjectIdentifier>()
        while let next = queue.popLast() {
            guard let object = next as? NSObject, seen.insert(ObjectIdentifier(object)).inserted else { continue }
            let parts = ["accessibilityLabel", "accessibilityValue", "accessibilityTitle"].compactMap { Self.attribute(object, $0) as? String }
            let text = parts.filter { !$0.isEmpty }.joined(separator: " | ")
            if !text.isEmpty, let frame = (Self.attribute(object, "accessibilityFrame") as? NSValue)?.rectValue {
                result.append(Element(object: object, text: text, frame: (root?.window ?? window).convertFromScreen(frame)))
            }
            queue.append(contentsOf: (Self.attribute(object, "accessibilityChildren") as? [Any]) ?? [])
            // Nested hosting views (split views) are not always in their parent's tree.
            if let view = object as? NSView { queue.append(contentsOf: view.subviews) }
        }
        return result
    }

    func element(_ predicate: (String) -> Bool) -> Element? {
        elements().first { predicate($0.text) }
    }

    // MARK: Input

    func type(_ text: String, into textView: NSTextView) {
        window.makeFirstResponder(textView)
        for character in text {
            textView.insertText(String(character), replacementRange: NSRange(location: NSNotFound, length: 0))
        }
    }

    enum Key {
        case returnKey, tab, escape, up, down, backspace

        var code: UInt16 {
            switch self {
            case .returnKey: return 36
            case .tab: return 48
            case .escape: return 53
            case .up: return 126
            case .down: return 125
            case .backspace: return 51
            }
        }

        var characters: String {
            switch self {
            case .returnKey: return "\r"
            case .tab: return "\t"
            case .escape: return "\u{1b}"
            case .up: return String(Character(UnicodeScalar(NSUpArrowFunctionKey)!))
            case .down: return String(Character(UnicodeScalar(NSDownArrowFunctionKey)!))
            case .backspace: return "\u{7f}"
            }
        }
    }

    /// A key press, delivered the way AppKit delivers one: to the window, which hands it to the
    /// first responder's `keyDown(with:)` (and from there to `interpretKeyEvents`).
    func press(_ key: Key, modifiers: NSEvent.ModifierFlags = [], times: Int = 1) {
        var flags = modifiers
        if key == .up || key == .down { flags.insert([.numericPad, .function]) }
        // As the keyboard reports it: ⇧⇥ types the back-tab character.
        let characters = key == .tab && modifiers.contains(.shift) ? "\u{19}" : key.characters
        for _ in 0..<times {
            for type in [NSEvent.EventType.keyDown, .keyUp] {
                let event = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime,
                                             windowNumber: window.windowNumber, context: nil, characters: characters,
                                             charactersIgnoringModifiers: characters, isARepeat: false, keyCode: key.code)!
                window.sendEvent(event)
            }
        }
    }

    private var eventNumber = 0

    /// A left click at `point` (window coordinates), through the window as AppKit delivers it.
    /// The test host is not the active app (and must not take the focus from the user), so only
    /// controls that take the first click respond, as in an inactive window.
    func click(at point: NSPoint, in target: NSWindow? = nil) async {
        let window = target ?? window
        eventNumber += 1
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                           windowNumber: window.windowNumber, context: nil, eventNumber: eventNumber, clickCount: 1, pressure: 1)!
            window.sendEvent(event)
            try? await Task.sleep(for: .milliseconds(10))
        }
    }

    /// The pointer moves to `point` (window coordinates): hover effects follow.
    func hover(at point: NSPoint) async {
        window.acceptsMouseMovedEvents = true
        let event = NSEvent.mouseEvent(with: .mouseMoved, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                       windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 0, pressure: 0)!
        window.sendEvent(event)
        await settle()
    }

    func click(_ element: Element) async {
        await click(at: NSPoint(x: element.frame.midX, y: element.frame.midY))
    }

    // MARK: Snapshots

    /// Writes what the window shows (on the dark window background) to
    /// `$COMPOSER_SNAPSHOT_DIR/<name>`, when that is set.
    @discardableResult
    func snapshot(_ name: String) async -> URL? {
        guard let directory = ProcessInfo.processInfo.environment["COMPOSER_SNAPSHOT_DIR"], !directory.isEmpty else { return nil }
        await settle()
        let view = window.contentView!
        guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return nil }
        view.cacheDisplay(in: view.bounds, to: rep)
        guard let output = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: rep.pixelsWide, pixelsHigh: rep.pixelsHigh, bitsPerSample: 8,
                                            samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                            bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
        output.size = rep.size
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: output)
        window.appearance?.performAsCurrentDrawingAppearance {
            NSColor.windowBackgroundColor.setFill()
            NSRect(origin: .zero, size: rep.size).fill()
        }
        rep.draw(in: NSRect(origin: .zero, size: rep.size), from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        NSGraphicsContext.restoreGraphicsState()
        let url = URL(fileURLWithPath: directory).appendingPathComponent(name)
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? output.representation(using: .png, properties: [:])?.write(to: url)
        return url
    }
}

/// An off-screen window that takes events as the key window does, without activating the
/// test host (which would take the focus from whatever the user is doing).
final class KeyWindow: NSWindow {
    override var isKeyWindow: Bool { true }
    override var canBecomeKey: Bool { true }
}

/// What a drag offers a destination: a pasteboard and where the pointer is.
final class FakeDraggingInfo: NSObject, NSDraggingInfo {
    let pasteboard: NSPasteboard
    let location: NSPoint
    weak var window: NSWindow?

    init(pasteboard: NSPasteboard, location: NSPoint, window: NSWindow) {
        self.pasteboard = pasteboard
        self.location = location
        self.window = window
    }

    var draggingDestinationWindow: NSWindow? { window }
    var draggingSourceOperationMask: NSDragOperation { [.copy, .generic] }
    var draggingLocation: NSPoint { location }
    var draggedImageLocation: NSPoint { location }
    var draggedImage: NSImage? { nil }
    var draggingPasteboard: NSPasteboard { pasteboard }
    var draggingSource: Any? { nil }
    var draggingSequenceNumber: Int { 4242 }
    func slideDraggedImage(to screenPoint: NSPoint) {}
    var draggingFormation: NSDraggingFormation = .default
    var animatesToDestination = false
    var numberOfValidItemsForDrop = 1
    var springLoadingHighlight: NSSpringLoadingHighlight { .none }
    func resetSpringLoading() {}

    func enumerateDraggingItems(options enumOpts: NSDraggingItemEnumerationOptions = [], for view: NSView?, classes classArray: [AnyClass],
                                searchOptions: [NSPasteboard.ReadingOptionKey: Any] = [:],
                                using block: (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void) {
        let objects = pasteboard.readObjects(forClasses: classArray, options: searchOptions) ?? []
        let stop = UnsafeMutablePointer<ObjCBool>.allocate(capacity: 1)
        stop.initialize(to: false)
        defer { stop.deallocate() }
        for (index, object) in objects.enumerated() {
            guard let writer = object as? NSPasteboardWriting else { continue }
            let item = NSDraggingItem(pasteboardWriter: writer)
            block(item, index, stop)
            if stop.pointee.boolValue { break }
        }
    }
}

/// A session's view as the main window shows it (transcript, composer, side panel), following
/// the store's selection.
private struct SelectedSessionView: View {
    let store: LocalAgentStore

    var body: some View {
        if let session = store.selectedSession {
            WorkbenchSessionDetail(store: store, session: session)
        } else {
            Text(verbatim: "no session")
        }
    }
}

/// Test images and files.
enum ComposerFixtures {
    static func png(width: Int, height: Int, noisy: Bool = false) -> Data {
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8, samplesPerPixel: 4,
                                   hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        NSColor(calibratedRed: 0.2, green: 0.5, blue: 0.9, alpha: 1).setFill()
        NSRect(x: 0, y: 0, width: width, height: height).fill()
        NSColor.white.setFill()
        NSBezierPath(ovalIn: NSRect(x: width / 4, y: height / 4, width: width / 2, height: height / 2)).fill()
        NSGraphicsContext.restoreGraphicsState()
        if noisy, let data = rep.bitmapData {
            var seed: UInt32 = 11
            for index in stride(from: 0, to: rep.bytesPerRow * height, by: 1) where index % 4 != 3 {
                seed = seed &* 1_103_515_245 &+ 12345
                data[index] = UInt8(truncatingIfNeeded: seed >> 16)
            }
        }
        return rep.representation(using: .png, properties: [:])!
    }

    static func folder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("composer-views-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }
}

/// The composer operated through its real views, over the scripted demo daemon.
@MainActor
final class ComposerViewDrivingTests: XCTestCase {
    private var daemon: DemoLocalDaemon!
    private var store: LocalAgentStore!
    private var host: ComposerViewHost?
    private var pasteboard: NSPasteboard!
    private var savedDefaults: [String: Any?] = [:]
    private var exported: [(text: String, name: String)] = []
    private var folder: URL!

    /// Settings the commands write; put back after each test so the app's own are untouched.
    static let touchedKeys = [ModelChoiceMemory.choicesKey, ModelChoiceMemory.lastProviderKey, PermissionPresetMemory.defaultPresetKey,
                              PermissionPresetMemory.bypassAcceptedKey,
                              RecentFolders.defaultsKey, InspectorTabStore.defaultsKey]

    override func setUp() async throws {
        for key in Self.touchedKeys { savedDefaults[key] = UserDefaults.standard.object(forKey: key) }
        folder = try ComposerFixtures.folder()
        ComposerOutbox.overrideDirectory = folder.appendingPathComponent("outbox", isDirectory: true)
        daemon = DemoLocalDaemon(stepDelay: 0.005, tickInterval: nil, titleDelay: 0.05)
        let daemon = daemon!
        store = LocalAgentStore.scripted { daemon.connect() }
        store.connect(launchDaemon: false)
        pasteboard = NSPasteboard(name: NSPasteboard.Name("ComposerViewDrivingTests.\(UUID().uuidString)"))
        let center = ComposerCenter.shared
        center.pasteboard = pasteboard
        center.sent = [:]
        center.sideSelection = [:]
        exported = []
        center.exportHandler = { [weak self] text, name, _ in self?.exported.append((text, name)) }
        ComposerQuickLook.shared.showsPanel = false
        ComposerViewHost.enableAccessibilityTree(true)
        await eventually("not connected") { self.store.connection.isConnected && self.store.sessions.count == 5 }
    }

    override func tearDown() async throws {
        host?.close()
        host = nil
        let center = ComposerCenter.shared
        center.pasteboard = .general
        center.exportHandler = nil
        ComposerQuickLook.shared.showsPanel = true
        ComposerViewHost.enableAccessibilityTree(false)
        ComposerOutbox.overrideDirectory = nil
        pasteboard.releaseGlobally()
        NewSessionCenter.shared.dismiss()
        try? FileManager.default.removeItem(at: folder)
        for (key, value) in savedDefaults {
            if let value { UserDefaults.standard.set(value, forKey: key) } else { UserDefaults.standard.removeObject(forKey: key) }
        }
    }

    /// Shows `sessionId` as the main window would and returns its composer, focused.
    @discardableResult
    private func open(_ sessionId: LocalSessionID) async throws -> ComposerNSTextView {
        store.selectedSessionId = sessionId
        store.open(sessionId)
        if host == nil { host = ComposerViewHost(SelectedSessionView(store: store)) }
        let host = try XCTUnwrap(host)
        await eventually("no composer") { await host.settle(); return host.composer(sessionId) != nil }
        let lastSeq = store.session(sessionId)?.lastSeq ?? 0
        await eventually("history not loaded") { self.store.transcript(for: sessionId).lastSeq >= lastSeq }
        let textView = try XCTUnwrap(host.composer(sessionId))
        host.window.makeFirstResponder(textView)
        return textView
    }

    private var view: ComposerViewHost { host! }

    private func state(_ sessionId: LocalSessionID) -> ComposerSessionState {
        ComposerCenter.shared.state(for: sessionId, store: store)
    }

    private func sends() -> [LocalSessionsSendParams] {
        daemon.receivedParams(LocalMethod.sessionsSend, as: LocalSessionsSendParams.self)
    }

    /// Moves the menu's highlight with Down until it is on `title`.
    private func highlight(_ title: String, in state: ComposerSessionState, file: StaticString = #filePath, line: UInt = #line) {
        for _ in 0...(state.menu?.items.count ?? 0) {
            if state.menu?.selectedItem?.title == title { return }
            view.press(.down)
        }
        XCTFail("no row \(title) in \(state.menu?.items.map(\.title) ?? [])", file: file, line: line)
    }

    /// Types a `/` command and accepts its row with Return.
    private func runFromMenu(_ name: String, in textView: ComposerNSTextView, state: ComposerSessionState,
                             file: StaticString = #filePath, line: UInt = #line) {
        textView.string.isEmpty ? () : XCTFail("the field is not empty: \(textView.string)", file: file, line: line)
        view.type("/" + name, into: textView)
        XCTAssertEqual(state.menu?.selectedItem?.title, "/" + name, file: file, line: line)
        view.press(.returnKey)
    }

    /// The highlighted row is inside the menu's visible area, and the menu is above the field.
    private func assertSelectedRowVisible(_ state: ComposerSessionState, file: StaticString = #filePath, line: UInt = #line) async throws {
        let title = try XCTUnwrap(state.menu?.selectedItem?.title, file: file, line: line)
        let menu = try await waitForElement(file: file, line: line) { $0.hasPrefix(String(localized: "Suggestions")) }
        let row = try await waitForElement(file: file, line: line) { $0.hasPrefix(title + ",") || $0 == title }
        XCTAssertTrue(menu.frame.insetBy(dx: -1, dy: -1).contains(row.frame), "\(title) at \(row.frame) is outside the menu \(menu.frame)",
                      file: file, line: line)
        if let field = view.composer()?.enclosingScrollView {
            let fieldFrame = field.convert(field.bounds, to: nil)
            XCTAssertGreaterThanOrEqual(menu.frame.minY, fieldFrame.maxY, "the menu sits above the field", file: file, line: line)
        }
    }

    // MARK: 1. The `/` menu and /btw

    func testSlashMenuFiltersMovesClosesAndRunsBtw() async throws {
        let textView = try await open("ses_docs")
        let state = state("ses_docs")
        view.type("/", into: textView)
        XCTAssertEqual(state.menu?.mode, .slash)
        await eventually("custom commands not listed") { state.menu?.items.contains { $0.title == "/release:notes" } == true }
        let titles = state.menu?.items.map(\.title) ?? []
        XCTAssertEqual(titles.count, 19, "17 built-ins and the two custom commands")
        XCTAssertEqual(Array(titles.prefix(17)), ComposerBuiltin.allCases.map { "/" + $0.name })
        XCTAssertEqual(Array(titles.suffix(2)), ["/review", "/release:notes"])
        await view.snapshot("01-slash-menu.png")
        // Up from the first row wraps to the last, which scrolls into view.
        view.press(.up)
        XCTAssertEqual(state.menu?.selectedItem?.title, "/release:notes")
        try await assertSelectedRowVisible(state)
        await view.snapshot("01b-slash-menu-last-row.png")
        view.press(.down)
        XCTAssertEqual(state.menu?.selection, 0)
        try await assertSelectedRowVisible(state)

        view.type("bt", into: textView)
        XCTAssertEqual(state.menu?.items.first?.title, "/btw")
        XCTAssertEqual(state.menu?.selection, 0)
        // Laying out the narrowed rows (hover events for rows under a resting pointer) keeps the best match.
        await view.settle()
        XCTAssertEqual(state.menu?.selectedItem?.title, "/btw")
        await view.snapshot("02-slash-filtered.png")
        let filtered = state.menu?.items.count ?? 0
        view.press(.down)
        XCTAssertEqual(state.menu?.selection, filtered > 1 ? 1 : 0)
        view.press(.up)
        XCTAssertEqual(state.menu?.selection, 0)

        view.press(.escape)
        XCTAssertNil(state.menu, "Esc closes the menu")
        view.type("w", into: textView)
        XCTAssertNil(state.menu, "typing more does not reopen it")
        view.press(.backspace, times: 4)
        XCTAssertEqual(textView.string, "")
        view.type("/bt", into: textView)
        XCTAssertEqual(state.menu?.selectedItem?.title, "/btw", "retyping the trigger opens it again")
        view.press(.tab)
        XCTAssertEqual(textView.string, "/btw ")
        XCTAssertNil(state.menu)

        view.type("why sqlite?", into: textView)
        view.press(.returnKey)
        XCTAssertEqual(textView.string, "", "the field is empty")
        await eventually("no side session") { !self.store.directory.sideSessions(of: "ses_docs").isEmpty }
        XCTAssertEqual(ComposerCenter.shared.paneRequest?.pane, .sideChat)
        XCTAssertEqual(ComposerCenter.shared.paneRequest?.sessionId, "ses_docs")
        let side = try XCTUnwrap(store.directory.sideSessions(of: "ses_docs").first)
        await eventually("no answer") { self.store.lastAssistantText(of: side.id) == DemoLocalDaemon.sideAnswer }
        await eventually("the pane does not show the answer") {
            await self.view.settle()
            return self.view.element { $0.contains("SQLite keeps the session log") } != nil
        }
    }

    // MARK: 2. Built-in and custom commands

    /// Waits for the next `sessions.update` to reach the daemon and for its `session.changed`
    /// echo to come back, then checks the session. The store shows a change at once (optimistic);
    /// checking only that, the echo of an earlier update still on its way could arrive after the
    /// check and put the earlier values back while the test goes on.
    private func updateConfirmed(updates: inout Int, file: StaticString = #filePath, line: UInt = #line,
                                 _ condition: @escaping (ComposerViewDrivingTests) -> Bool) async {
        updates += 1
        let expected = updates
        await eventually(file: file, line: line, "the update did not reach the daemon") {
            self.daemon.receivedParams(LocalMethod.sessionsUpdate, as: LocalSessionsUpdateParams.self).count >= expected
        }
        // A reply comes after every notification the daemon sent before it, on the same connection.
        _ = try? await store.listModels(cwd: nil)
        await eventually(file: file, line: line, "the session did not change") { condition(self) }
    }

    func testModeModelAndEffortLists() async throws {
        var updates = 0
        let textView = try await open("ses_docs")
        let state = state("ses_docs")
        let cwd = try XCTUnwrap(store.session("ses_docs")?.cwd)
        await eventually("no model catalogue") { NewSessionCenter.shared.catalog(for: cwd, store: self.store) != nil }

        runFromMenu("mode", in: textView, state: state)
        XCTAssertEqual(textView.string, "")
        XCTAssertEqual(state.menu?.mode, .mode)
        XCTAssertEqual(state.menu?.selectedItem?.title, PermissionPresetStyle.title(.acceptEdits), "opens on the current mode")
        await view.snapshot("03-mode-list.png")
        highlight(PermissionPresetStyle.title(.readOnly), in: state)
        view.press(.returnKey)
        XCTAssertNil(state.menu)
        await updateConfirmed(updates: &updates) { $0.store.session("ses_docs")?.preset == .readOnly }

        runFromMenu("model", in: textView, state: state)
        XCTAssertEqual(state.menu?.mode, .model)
        XCTAssertEqual(state.menu?.selectedItem?.title, "d1v-coder")
        XCTAssertFalse(state.menu?.items.first { $0.title == "Claude Sonnet 4.5" }?.isEnabled ?? true, "a provider without a key is offered disabled")
        await view.snapshot("03b-model-list.png")
        highlight("Qwen3 Coder", in: state)
        view.press(.returnKey)
        await updateConfirmed(updates: &updates) { $0.store.session("ses_docs")?.model == "qwen/qwen3-coder" }
        XCTAssertEqual(store.session("ses_docs")?.provider, "openrouter")
        XCTAssertNil(store.session("ses_docs")?.effort, "Qwen3 Coder has no effort")

        // A model without a reasoning effort has none to change.
        runFromMenu("effort", in: textView, state: state)
        XCTAssertNil(state.menu)
        XCTAssertEqual(state.error, "Qwen3 Coder has no reasoning effort to change.")
        await view.snapshot("03c-effort-unavailable.png")

        runFromMenu("model", in: textView, state: state)
        highlight("GPT-5.1", in: state)
        view.press(.returnKey)
        await updateConfirmed(updates: &updates) { $0.store.session("ses_docs")?.model == "openai/gpt-5.1" }
        XCTAssertEqual(store.session("ses_docs")?.effort, .medium, "a model with efforts starts at medium")
        runFromMenu("effort", in: textView, state: state)
        XCTAssertEqual(state.menu?.mode, .effort)
        XCTAssertEqual(state.menu?.selectedItem?.title, LocalEffort.medium.title)
        await view.snapshot("03d-effort-list.png")
        highlight(LocalEffort.high.title, in: state)
        view.press(.returnKey)
        await updateConfirmed(updates: &updates) { $0.store.session("ses_docs")?.effort == .high }
        XCTAssertEqual(store.session("ses_docs")?.model, "openai/gpt-5.1")
    }

    func testCommandsActOnTheSession() async throws {
        let textView = try await open("ses_docs")
        let state = state("ses_docs")
        let center = ComposerCenter.shared

        view.type("/rename New title", into: textView)
        XCTAssertNil(state.menu, "the menu closes once arguments start")
        view.press(.returnKey)
        XCTAssertEqual(textView.string, "")
        await eventually("not renamed") { self.store.session("ses_docs")?.title == "New title" }

        let compactedBefore = store.transcriptItems(for: "ses_docs").filter { if case .compacted = $0.kind { return true }; return false }.count
        runFromMenu("compact", in: textView, state: state)
        await eventually("not compacted") {
            self.store.transcriptItems(for: "ses_docs").filter { if case .compacted = $0.kind { return true }; return false }.count > compactedBefore
        }
        await eventually("no notice") { state.notice?.text == String(localized: "The conversation was compacted.") }

        for (name, pane) in [("tasks", WorkbenchInspector.Pane.tasks), ("changes", .changes), ("terminal", .terminal)] {
            let before = center.paneRequest?.nonce ?? 0
            runFromMenu(name, in: textView, state: state)
            XCTAssertEqual(center.paneRequest?.pane, pane, name)
            XCTAssertEqual(center.paneRequest?.sessionId, "ses_docs")
            XCTAssertGreaterThan(center.paneRequest?.nonce ?? 0, before)
        }

        runFromMenu("copy", in: textView, state: state)
        let reply = try XCTUnwrap(store.lastAssistantText(of: "ses_docs"))
        XCTAssertEqual(pasteboard.string(forType: .string), reply, "the last reply is on the (private) pasteboard")
        XCTAssertEqual(state.notice?.text, String(localized: "Copied the last reply."))

        runFromMenu("export", in: textView, state: state)
        let export = try XCTUnwrap(exported.last)
        XCTAssertEqual(export.name, "New title.md")
        XCTAssertTrue(export.text.hasPrefix("# New title\n"))
        XCTAssertTrue(export.text.contains("Fix the broken links in the docs"))

        view.type("/subtask write the changelog", into: textView)
        view.press(.returnKey)
        await eventually("no subtask") { self.store.sessions.contains { $0.reportTo == "ses_docs" } }
        let subtask = try XCTUnwrap(store.sessions.first { $0.reportTo == "ses_docs" })
        await eventually("subtask prompt not sent") { self.sends().contains { $0.sessionId == subtask.id && $0.text == "write the changelog" } }
        await eventually("no notice") { state.notice?.sessionId == subtask.id }
        XCTAssertEqual(store.selectedSessionId, "ses_docs", "a subtask does not take the selection")
        await view.snapshot("14-subtask-notice.png")

        XCTAssertFalse(NewSessionCenter.shared.isPresented)
        runFromMenu("new", in: textView, state: state)
        XCTAssertTrue(NewSessionCenter.shared.isPresented, "/new opens the New Session page")
        NewSessionCenter.shared.dismiss()

        runFromMenu("fork", in: textView, state: state)
        await eventually("no fork selected") { self.store.selectedSession?.forkedFrom == "ses_docs" }
        let fork = try XCTUnwrap(store.selectedSession)
        await eventually("the fork's composer is not shown") { await self.view.settle(); return self.view.composer(fork.id) != nil }

        // A running session: /interrupt stops its turn, /archive archives it.
        let running = try await open("ses_release")
        let runningState = self.state("ses_release")
        XCTAssertEqual(store.session("ses_release")?.state, .running)
        runFromMenu("interrupt", in: running, state: runningState)
        await eventually("not interrupted") { self.store.session("ses_release")?.state == .idle }
        XCTAssertTrue(daemon.receivedParams(LocalMethod.sessionsInterrupt, as: LocalSessionRef.self).contains { $0.sessionId == "ses_release" })
        runFromMenu("archive", in: running, state: runningState)
        await eventually("not archived") { self.store.session("ses_release")?.state == .archived || !self.store.sessions.contains { $0.id == "ses_release" } }
        XCTAssertTrue(daemon.receivedParams(LocalMethod.sessionsArchive, as: LocalSessionRef.self).contains { $0.sessionId == "ses_release" })
    }

    func testCustomCommandsExpandAndUnknownCommandsAreSentAsText() async throws {
        let textView = try await open("ses_docs")
        let state = state("ses_docs")
        view.type("/rev", into: textView)
        await eventually("custom commands not listed") { state.menu?.items.first?.title == "/review" }
        XCTAssertEqual(state.menu?.items.first?.hint, "[path]")
        view.press(.tab)
        XCTAssertEqual(textView.string, "/review ", "a command with arguments waits for them")
        view.type("src/", into: textView)
        view.press(.returnKey)
        XCTAssertEqual(textView.string, "")
        let expanded = "Review the uncommitted changes in src/. List bugs first, then style issues, with file and line."
        await eventually("not expanded and sent") { self.sends().last?.text == expanded }
        await eventually("not echoed") { self.store.userMessages(of: "ses_docs").contains(expanded) }
        // The transcript shows what was typed.
        await eventually("the typed form is not shown") { await self.view.settle(); return self.view.element { $0 == "/review src/" } != nil }
        await view.snapshot("11-custom-command-typed.png")
        // Up recalls the typed form too.
        view.press(.up)
        XCTAssertEqual(textView.string, "/review src/")
        state.setPlainText("")

        // A custom command without arguments runs from the menu.
        view.type("/release", into: textView)
        XCTAssertEqual(state.menu?.selectedItem?.title, "/release:notes")
        view.press(.returnKey)
        await eventually("not expanded") { self.sends().last?.text.hasPrefix("Draft release notes") == true }

        view.type("/foo bar", into: textView)
        XCTAssertNil(state.menu, "nothing matches")
        view.press(.returnKey)
        await eventually("not sent as text") { self.sends().last?.text == "/foo bar" }
    }

    // MARK: 3. The `@` menu

    func testMentionMenuChipsAndSend() async throws {
        let textView = try await open("ses_docs")
        let state = state("ses_docs")
        func titles(_ section: String) -> [String] { state.menu?.items.filter { $0.section == section }.map(\.title) ?? [] }
        let sessionsSection = String(localized: "Sessions")
        let filesSection = String(localized: "Files")

        view.type("hello @", into: textView)
        XCTAssertEqual(state.menu?.mode, .mention)
        await eventually("no file results") { titles(filesSection).contains("src/") && state.menu?.isSearching == false }
        let sections = state.menu?.items.map(\.section) ?? []
        XCTAssertEqual(sections.first, sessionsSection, "sessions first")
        XCTAssertEqual(sections.firstIndex(of: filesSection), sections.lastIndex(of: sessionsSection).map { $0 + 1 }, "then files")
        XCTAssertFalse(titles(sessionsSection).contains("Fix docs links"), "not the session itself")
        XCTAssertEqual(titles(filesSection), ["docs/", "src/", "tests/", "README.md", "package.json"])
        await view.snapshot("04-mention-menu.png")

        view.type("par", into: textView)
        await eventually("files not narrowed") { titles(filesSection) == ["parser.ts"] && state.menu?.isSearching == false }
        XCTAssertEqual(titles(sessionsSection), [])
        await view.snapshot("04b-mention-filtered.png")

        view.press(.backspace, times: 3)
        await eventually("top level not back") { titles(filesSection).contains("src/") }
        highlight("src/", in: state)
        view.press(.tab)
        XCTAssertEqual(textView.string, "hello @src/")
        XCTAssertEqual(state.menu?.mode, .mention, "accepting a folder keeps the menu open inside it")
        await eventually("folder entries not listed") { titles(filesSection) == ["lib/", "routes/"] }
        XCTAssertEqual(titles(sessionsSection), [], "sessions do not match a folder")
        highlight("lib/", in: state)
        view.press(.returnKey)
        await eventually("folder entries not listed") { titles(filesSection) == ["components/", "payments/"] }
        highlight("payments/", in: state)
        view.press(.tab)
        await eventually("folder entries not listed") { titles(filesSection) == ["intent.ts", "parser.ts"] }
        highlight("parser.ts", in: state)
        view.press(.returnKey)
        XCTAssertNil(state.menu)
        XCTAssertEqual(state.exported.text, "hello @src/lib/payments/parser.ts ")
        XCTAssertEqual(textView.string.filter { $0 == "\u{FFFC}" }.count, 1, "one chip character")
        await view.snapshot("05-mention-chip.png")

        // Backspace right after the chip takes the whole mention.
        view.press(.backspace)
        XCTAssertEqual(state.exported.text, "hello @src/lib/payments/parser.ts", "the space after the chip")
        view.press(.backspace)
        XCTAssertEqual(textView.string, "hello ")
        XCTAssertEqual(state.exported.mentions, [])

        view.type("@parser", into: textView)
        await eventually("no parser.ts") { titles(filesSection).first == "parser.ts" }
        highlight("parser.ts", in: state)
        view.press(.returnKey)
        view.type("check it", into: textView)
        view.press(.returnKey)
        await eventually("not sent") { self.sends().last?.text == "hello @src/lib/payments/parser.ts check it" }
        XCTAssertEqual(sends().last?.mentions, [.file(path: "src/lib/payments/parser.ts")])
        XCTAssertEqual(textView.string, "")

        // A session mention.
        view.type("ask @", into: textView)
        let session = try XCTUnwrap(state.menu?.items.first { $0.section == sessionsSection })
        guard case let .session(sessionId, title) = session.action else { return XCTFail("expected a session row") }
        highlight(session.title, in: state)
        view.press(.returnKey)
        XCTAssertNil(state.menu)
        await view.snapshot("05b-session-chip.png")
        view.press(.returnKey)
        await eventually("not sent") { self.sends().last?.text == "ask @\(title) " || self.sends().last?.text == "ask @\(title)" }
        XCTAssertEqual(sends().last?.mentions, [.session(sessionId: sessionId, title: title)])
    }

    // MARK: 4. Input methods and newlines

    func testReturnWhileComposingAndShiftReturnGrowsTheField() async throws {
        let textView = try await open("ses_emails")
        let state = state("ses_emails")
        let before = sends().count
        textView.setMarkedText("ni hao", selectedRange: NSRange(location: 6, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        XCTAssertTrue(textView.hasMarkedText())
        view.press(.returnKey)
        XCTAssertFalse(textView.hasMarkedText(), "Return commits the composition")
        XCTAssertEqual(textView.string, "ni hao", "without a newline")
        XCTAssertEqual(sends().count, before, "and does not send")
        try? await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(sends().count, before)

        state.setPlainText("")
        textView.setMarkedText("nihao", selectedRange: NSRange(location: 5, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        // The input method commits the candidate.
        textView.insertText("你好", replacementRange: textView.markedRange())
        XCTAssertFalse(textView.hasMarkedText())
        view.press(.returnKey)
        await eventually("not sent after the composition ended") { self.sends().last?.text == "你好" }

        let scroll = try XCTUnwrap(textView.enclosingScrollView)
        view.type("line 1", into: textView)
        await view.settle()
        let oneLine = scroll.frame.height
        let heightBefore = state.textHeight
        view.press(.returnKey, modifiers: .shift)
        view.type("line 2", into: textView)
        XCTAssertEqual(textView.string, "line 1\nline 2", "Shift+Return inserts a newline")
        await view.settle()
        XCTAssertGreaterThan(state.textHeight, heightBefore)
        XCTAssertGreaterThan(scroll.frame.height, oneLine, "the field grows")
        for index in 3...14 {
            view.press(.returnKey, modifiers: .shift)
            view.type("line \(index)", into: textView)
        }
        await view.settle()
        XCTAssertGreaterThan(state.textHeight, WorkbenchComposer.maxTextHeight)
        XCTAssertEqual(scroll.frame.height, WorkbenchComposer.maxTextHeight, accuracy: 0.5, "capped, then it scrolls")
        await view.snapshot("12-multiline-capped.png")
        view.press(.returnKey)
        await eventually("not sent") { self.sends().last?.text.hasPrefix("line 1\nline 2\nline 3") == true }
        await view.settle()
        XCTAssertEqual(scroll.frame.height, oneLine, accuracy: 0.5, "back to one line")
    }

    // MARK: 5. Paste, drop and limits

    func testPasteDropAndLimits() async throws {
        let textView = try await open("ses_docs")
        let state = state("ses_docs")
        let outbox = try XCTUnwrap(ComposerOutbox.overrideDirectory)

        // An image.
        pasteboard.clearContents()
        pasteboard.setData(ComposerFixtures.png(width: 3000, height: 1500), forType: .png)
        // Cmd+V goes through the Edit menu, which first asks whether Paste applies.
        let menuItem = NSMenuItem(title: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        XCTAssertTrue(textView.validateUserInterfaceItem(menuItem), "Paste is on with only a picture on the clipboard")
        textView.paste(nil)
        XCTAssertEqual(state.attachments.map(\.kind), [.image])
        await eventually("image not encoded") { state.attachments.first?.isReady == true }
        let image = try XCTUnwrap(state.attachments.first)
        XCTAssertEqual(image.url.deletingLastPathComponent().standardizedFileURL.path, outbox.standardizedFileURL.path)
        XCTAssertTrue(FileManager.default.fileExists(atPath: image.url.path))
        let probe = try XCTUnwrap(ComposerImageEncoder.probe(image.url))
        XCTAssertEqual(max(probe.width, probe.height), 2048)
        XCTAssertEqual(textView.string, "", "nothing pasted into the text")

        // A file.
        let csv = folder.appendingPathComponent("data.csv")
        try "a,b\n1,2\n".write(to: csv, atomically: true, encoding: .utf8)
        pasteboard.clearContents()
        pasteboard.writeObjects([csv as NSURL])
        textView.paste(nil)
        XCTAssertEqual(state.attachments.last?.kind, .file)
        XCTAssertEqual(state.attachments.last?.url, csv)

        // Text.
        pasteboard.clearContents()
        pasteboard.setString("pasted words", forType: .string)
        textView.paste(nil)
        XCTAssertEqual(textView.string, "pasted words")
        XCTAssertEqual(state.attachments.count, 2)

        // Long text becomes a file.
        pasteboard.clearContents()
        pasteboard.setString(String(repeating: "x", count: ComposerNSTextView.longPasteLimit + 1), forType: .string)
        textView.paste(nil)
        XCTAssertEqual(textView.string, "pasted words")
        let long = try XCTUnwrap(state.attachments.last)
        XCTAssertEqual(long.name, String(localized: "Pasted Text.txt"))
        XCTAssertEqual(try String(contentsOf: long.url, encoding: .utf8).count, ComposerNSTextView.longPasteLimit + 1)
        await view.snapshot("06-attachments-strip.png")

        // The chip's remove button.
        // Clicking a chip focuses it (and previews it); its remove button shows and Delete removes it.
        let chip = try await waitForElement { $0.hasPrefix(long.name) }
        await view.click(chip)
        XCTAssertEqual(ComposerQuickLook.shared.urls.last, long.url, "a click previews the file")
        XCTAssertFalse(view.window.firstResponder === textView, "the chip has the focus")
        await view.snapshot("06a-attachment-focused.png")
        // The focused chip shows its remove button on its top-right corner.
        let focusedChip = try await waitForElement { $0.hasPrefix(long.name) }
        // The round remove button, on the card's top-right corner: its right edge, outside the card.
        await view.click(at: NSPoint(x: focusedChip.frame.maxX - 3, y: focusedChip.frame.maxY - 10))
        await eventually("not removed") { state.attachments.count == 2 }
        XCTAssertFalse(state.attachments.contains { $0.id == long.id })
        await eventually("the focus did not go back to the field") { self.view.window.firstResponder === textView }

        // Dropping on the field: the border lights up while the drag hovers.
        let drag = NSPasteboard(name: NSPasteboard.Name("ComposerViewDrivingTests.drag.\(UUID().uuidString)"))
        defer { drag.releaseGlobally() }
        let notes = folder.appendingPathComponent("notes.md")
        try "# Notes".write(to: notes, atomically: true, encoding: .utf8)
        drag.clearContents()
        drag.writeObjects([notes as NSURL])
        let fieldCenter = textView.convert(NSPoint(x: textView.bounds.midX, y: textView.bounds.midY), to: nil)
        let onField = FakeDraggingInfo(pasteboard: drag, location: fieldCenter, window: view.window)
        XCTAssertEqual(textView.draggingEntered(onField), .copy)
        XCTAssertTrue(state.dropTargeted)
        await view.snapshot("07-drop-highlight.png")
        XCTAssertTrue(textView.performDragOperation(onField))
        textView.concludeDragOperation(onField)
        XCTAssertFalse(state.dropTargeted)
        XCTAssertEqual(state.attachments.last?.url, notes)
        // An image dragged out of another app: data, not a file.
        drag.clearContents()
        drag.setData(ComposerFixtures.png(width: 64, height: 64), forType: .png)
        XCTAssertEqual(textView.draggingEntered(onField), .copy)
        textView.draggingExited(onField)
        XCTAssertFalse(state.dropTargeted, "the highlight goes when the drag leaves")
        XCTAssertEqual(textView.draggingEntered(onField), .copy)
        XCTAssertTrue(textView.performDragOperation(onField))
        XCTAssertEqual(state.attachments.last?.kind, .image)
        await eventually("dropped image not encoded") { state.attachments.allSatisfy(\.isReady) }
        XCTAssertEqual(state.attachments.count, 4)

        // Dropping on the transcript: the session view's SwiftUI drop target.
        let transcriptPoint = NSPoint(x: 300, y: 450)
        // AppKit hands a drag to the view registered for its types under the pointer: SwiftUI's
        // drop destination view of the session column.
        let destination = try XCTUnwrap(ComposerViewHost.descendants(of: view.hosting).first {
            !$0.registeredDraggedTypes.isEmpty && !($0 is NSTextView) && $0.convert($0.bounds, to: nil).contains(transcriptPoint)
        }, "no drop destination over the transcript")
        drag.clearContents()
        let second = folder.appendingPathComponent("second.txt")
        try "second".write(to: second, atomically: true, encoding: .utf8)
        drag.writeObjects([second as NSURL])
        let onTranscript = FakeDraggingInfo(pasteboard: drag, location: transcriptPoint, window: view.window)
        XCTAssertNotEqual(destination.draggingEntered(onTranscript), [])
        _ = destination.draggingUpdated(onTranscript)
        await view.snapshot("07b-drop-on-transcript.png")
        XCTAssertTrue(destination.performDragOperation(onTranscript))
        destination.concludeDragOperation(onTranscript)
        await eventually("transcript drop not attached") { state.attachments.last?.url == second }

        // Limits: ten attachments, then an error.
        let extra = try (0..<6).map { index -> URL in
            let url = folder.appendingPathComponent("file\(index).txt")
            try "\(index)".write(to: url, atomically: true, encoding: .utf8)
            return url
        }
        pasteboard.clearContents()
        pasteboard.writeObjects(extra as [NSURL])
        textView.paste(nil)
        XCTAssertEqual(state.attachments.count, 10)
        XCTAssertEqual(state.error, ComposerAttachmentLimits.tooManyError, "the eleventh is refused")
        XCTAssertFalse(state.canAddAttachments)
        await view.snapshot("06b-attachment-limit.png")
        for attachment in state.attachments.suffix(5) { state.removeAttachment(attachment.id) }
        XCTAssertNil(state.error)

        // An 11 MB PDF.
        let pdf = folder.appendingPathComponent("big.pdf")
        FileManager.default.createFile(atPath: pdf.path, contents: Data(count: 11 * 1024 * 1024))
        pasteboard.clearContents()
        pasteboard.writeObjects([pdf as NSURL])
        textView.paste(nil)
        await eventually("no size error") { state.error?.contains("big.pdf") == true }
        XCTAssertTrue(state.error?.contains("10 MB") == true)
        if case .failed = state.attachments.last?.state {} else { XCTFail("the PDF is marked failed") }
        XCTAssertFalse(state.canSend, "a failed attachment blocks Send")
        await view.snapshot("06c-attachment-too-large.png")
        for attachment in state.attachments { state.removeAttachment(attachment.id) }
        state.setPlainText("")

        // Send waits for an image still being encoded, and is disabled meanwhile.
        pasteboard.clearContents()
        pasteboard.setData(ComposerFixtures.png(width: 2600, height: 2600, noisy: true), forType: .png)
        textView.paste(nil)
        XCTAssertTrue(state.hasPendingEncodes)
        view.type("with a picture", into: textView)
        view.press(.returnKey)
        XCTAssertTrue(state.isSending)
        XCTAssertFalse(state.canSend, "Send is disabled while it waits")
        await eventually("not sent once encoded") { self.sends().last?.text == "with a picture" }
        XCTAssertEqual(sends().last?.attachments.map(\.kind), [.image])
        XCTAssertEqual(sends().last?.attachments.first?.mime, "image/jpeg", "too large as PNG: JPEG, not an error")
        XCTAssertFalse(state.isSending)

        // Attachments without text.
        pasteboard.clearContents()
        pasteboard.writeObjects([csv as NSURL])
        textView.paste(nil)
        XCTAssertEqual(textView.string, "")
        XCTAssertTrue(state.canSend)
        view.press(.returnKey)
        await eventually("attachment-only message not sent") { self.sends().last?.attachments.first?.path == csv.path }
        XCTAssertEqual(sends().last?.text, "")
    }

    // MARK: 6. Quick Look

    func testQuickLookFromChipsAndTranscript() async throws {
        let textView = try await open("ses_docs")
        let state = state("ses_docs")
        pasteboard.clearContents()
        pasteboard.setData(ComposerFixtures.png(width: 800, height: 600), forType: .png)
        textView.paste(nil)
        let csv = folder.appendingPathComponent("table.csv")
        try "a,b".write(to: csv, atomically: true, encoding: .utf8)
        pasteboard.clearContents()
        pasteboard.writeObjects([csv as NSURL])
        textView.paste(nil)
        await eventually("not ready") { state.attachments.count == 2 && state.attachments.allSatisfy(\.isReady) }
        let urls = state.attachments.map(\.url)

        await view.settle()
        let imageChip = try XCTUnwrap(view.element { $0.hasPrefix(String(localized: "Pasted Image")) }, "no image chip")
        await view.click(imageChip)
        await eventually("Quick Look not asked") { ComposerQuickLook.shared.urls == urls }
        XCTAssertEqual(ComposerQuickLook.shared.selectedIndex, 0)
        let fileChip = try XCTUnwrap(view.element { $0.hasPrefix("table.csv") }, "no file chip")
        await view.click(fileChip)
        await eventually("Quick Look not on the file") { ComposerQuickLook.shared.selectedIndex == 1 }

        // The real panel, when the test host can open it.
        ComposerQuickLook.shared.showsPanel = true
        ComposerQuickLook.shared.preview(urls, selecting: 1)
        XCTAssertTrue(QLPreviewPanel.sharedPreviewPanelExists(), "the panel opened in the test host")
        if QLPreviewPanel.sharedPreviewPanelExists(), let panel = QLPreviewPanel.shared() {
            XCTAssertTrue(panel.isVisible)
            XCTAssertEqual((panel.currentPreviewItem as? NSURL) as URL?, csv)
            XCTAssertEqual(panel.currentPreviewItemIndex, 1)
            panel.orderOut(nil)
        }
        ComposerQuickLook.shared.showsPanel = false

        // Back in the field (a click on a text view of an inactive app only activates it, so the
        // focus is put there directly), Return sends.
        view.window.makeFirstResponder(textView)
        view.press(.returnKey)
        await eventually("not echoed") { self.store.transcriptItems(for: "ses_docs").last { $0.extras != nil }?.extras?.attachments.count == 2 }
        let echoed = try XCTUnwrap(store.transcriptItems(for: "ses_docs").last { $0.extras != nil }?.extras)
        let thumbnail = try await waitForElement { $0.hasPrefix("Image ") }
        await view.snapshot("10-transcript-attachments.png")
        await view.click(thumbnail)
        let imagePath = try XCTUnwrap(echoed.attachments.first { $0.kind == .image }?.path)
        await eventually("thumbnail did not open Quick Look") { ComposerQuickLook.shared.urls == [URL(fileURLWithPath: imagePath)] }
        let fileRow = try await waitForElement { $0.hasPrefix("Attachment table.csv") }
        await view.click(fileRow)
        await eventually("file chip did not open Quick Look") { ComposerQuickLook.shared.urls.first?.lastPathComponent == URL(fileURLWithPath: echoed.attachments[1].path).lastPathComponent }
    }

    /// The element once it is there and has stopped moving (the transcript scrolls with an animation).
    private func waitForElement(file: StaticString = #filePath, line: UInt = #line, _ predicate: @escaping (String) -> Bool) async throws -> ComposerViewHost.Element {
        var last: NSRect?
        await eventually(file: file, line: line, "no such element") {
            await self.view.settle()
            guard let frame = self.view.element(predicate)?.frame else { return false }
            defer { last = frame }
            if frame == last { return true }
            try? await Task.sleep(for: .milliseconds(40))
            return false
        }
        return try XCTUnwrap(view.element(predicate), file: file, line: line)
    }

    // MARK: 7. Side Chat

    func testSideChatPane() async throws {
        let textView = try await open("ses_docs")
        view.type("/btw why sqlite?", into: textView)
        view.press(.returnKey)
        await eventually("no side session") { self.store.directory.sideSessions(of: "ses_docs").count == 1 }
        let first = try XCTUnwrap(store.directory.sideSessions(of: "ses_docs").first)
        await eventually("no answer") { self.store.lastAssistantText(of: first.id) == DemoLocalDaemon.sideAnswer }
        let inspectorMinX = (textView.enclosingScrollView?.convert(textView.enclosingScrollView!.bounds, to: nil).maxX ?? 700) + 20
        func inPane(_ text: String) -> Bool {
            view.elements().contains { $0.frame.minX >= inspectorMinX && $0.text.contains(text) }
        }
        await eventually("the answer is not in the pane") { await self.view.settle(); return inPane("SQLite keeps the session log") }
        XCTAssertTrue(inPane("why sqlite?"), "the question shows")
        XCTAssertFalse(inPane("Set up the docs site"), "the copied history is hidden")
        XCTAssertFalse(inPane("This is a side question"), "and so is the note for the model")
        await view.snapshot("08-side-chat.png")

        // A follow-up in the pane's own field.
        let field = try await waitForElement { $0.contains(String(localized: "Follow-up question")) || $0.contains(String(localized: "Ask a follow-up…")) }
        await view.click(field)
        let editor = try XCTUnwrap(view.window.firstResponder as? NSTextView, "the follow-up field did not take the focus")
        XCTAssertFalse(editor is ComposerNSTextView)
        view.type("and postgres?", into: editor)
        view.press(.returnKey)
        await eventually("follow-up not sent") { self.sends().contains { $0.sessionId == first.id && $0.text == "and postgres?" } }
        await eventually("no answer to the follow-up") {
            self.store.transcriptItems(for: first.id).filter { if case .assistant = $0.kind { return true }; return false }.count >= 2
        }
        await eventually("the follow-up is not in the pane") { await self.view.settle(); return inPane("and postgres?") }
        await view.snapshot("09-side-chat-followup.png")

        // A second side chat, then switching and closing.
        let composer = try XCTUnwrap(view.composer("ses_docs"))
        view.type("/btw what about the cache?", into: composer)
        view.press(.returnKey)
        await eventually("no second side session") { self.store.directory.sideSessions(of: "ses_docs").count == 2 }
        let second = try XCTUnwrap(store.directory.sideSessions(of: "ses_docs").last)
        await eventually("the second is not selected") { ComposerCenter.shared.sideSelection["ses_docs"] == second.id }
        await eventually("no second answer") { self.store.lastAssistantText(of: second.id) == DemoLocalDaemon.sideAnswer }
        await view.snapshot("09b-side-chat-two.png")
        let firstTab = try await waitForElement { $0 == "why sqlite?" }
        await view.click(firstTab)
        await eventually("did not switch") { ComposerCenter.shared.sideSelection["ses_docs"] == first.id }
        await eventually("the first chat is not shown") { await self.view.settle(); return inPane("and postgres?") }
        let close = try await waitForElement { $0 == "Close why sqlite?" }
        await view.click(close)
        await eventually("not closed") { self.store.directory.sideSessions(of: "ses_docs").map(\.id) == [second.id] }
        await eventually("not archived") { self.daemon.receivedParams(LocalMethod.sessionsArchive, as: LocalSessionRef.self).contains { $0.sessionId == first.id } }
        await view.snapshot("09c-side-chat-closed.png")
    }

    func testSideChatShowsApprovalForReadOnlyShellAndAnswers() async throws {
        let textView = try await open("ses_docs")
        view.type("/btw check status?", into: textView)
        view.press(.returnKey)
        await eventually("no side session") { self.store.directory.sideSessions(of: "ses_docs").count == 1 }
        let side = try XCTUnwrap(store.directory.sideSessions(of: "ses_docs").first)
        let card = try await waitForElement { $0.contains("Run: Check repository status") }
        let inspectorMinX = (textView.enclosingScrollView?.convert(textView.enclosingScrollView!.bounds, to: nil).maxX ?? 700) + 20
        XCTAssertGreaterThanOrEqual(card.frame.minX, inspectorMinX, "the approval card is in the Side Chat pane")
        XCTAssertTrue(store.transcript(for: side.id).pendingApprovals.contains { $0.approval.id == "ap_side_\(side.id)" })
        let allow = try await waitForElement { $0 == "Allow Once" }
        await view.click(allow)
        await eventually("no approval response") {
            self.daemon.receivedParams(LocalMethod.approvalsRespond, as: LocalApprovalsRespondParams.self)
                .contains { $0.sessionId == side.id && $0.approvalId == "ap_side_\(side.id)" && $0.decision == .allowOnce }
        }
        await eventually("no answer") { self.store.lastAssistantText(of: side.id) == DemoLocalDaemon.sideAnswer }
        await eventually("the answer is not in the pane") {
            await self.view.settle()
            return self.view.element { $0.contains("SQLite keeps the session log") } != nil
        }
    }

    // MARK: 7b. Side panel tabs

    /// A key with modifiers, as the keyboard reports it, through the window (where SwiftUI's
    /// keyboard shortcuts are matched).
    private func pressShortcut(_ character: String, keyCode: UInt16, modifiers: NSEvent.ModifierFlags) {
        // SwiftUI matches the unshifted character.
        let shown = character
        for type in [NSEvent.EventType.keyDown, .keyUp] {
            let event = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: modifiers, timestamp: ProcessInfo.processInfo.systemUptime,
                                         windowNumber: view.window.windowNumber, context: nil, characters: shown,
                                         charactersIgnoringModifiers: shown, isARepeat: false, keyCode: keyCode)!
            if type == .keyDown, view.window.performKeyEquivalent(with: event) { continue }
            view.window.sendEvent(event)
        }
    }

    func testPanelExpansionMinimizeAndRestore() async throws {
        let tabs = InspectorTabStore.shared
        let id = "ses_emails"
        tabs.forget(id)
        defer { tabs.forget(id) }
        tabs.show(.split, in: id)
        _ = try await open(id)
        await view.click(try await waitForElement { $0 == String(localized: "Expand") })
        await eventually("Inspector did not expand") { tabs.tabs(for: id).mode == .expanded }
        await view.click(try await waitForElement { $0.contains(String(localized: "Show Session")) })
        await eventually("Split did not return") { tabs.tabs(for: id).mode == .split }
        tabs.close(.terminal, in: id)
        await view.click(try await waitForElement { $0 == String(localized: "Minimize") })
        await eventually("Inspector was not minimized") { tabs.tabs(for: id).minimized == [.changes] }
        XCTAssertEqual(tabs.tabs(for: id).mode, .hidden)
        let preview = try await waitForElement { $0 == String(localized: "Changes") }
        await view.click(preview)
        await eventually("Preview did not restore") { tabs.tabs(for: id).selected == .changes }
        XCTAssertEqual(tabs.tabs(for: id).mode, .split)
        XCTAssertTrue(tabs.tabs(for: id).minimized.isEmpty)
    }

    func testSidePanelTabs() async throws {
        let tabStore = InspectorTabStore.shared
        tabStore.forget("ses_emails")
        tabStore.show(.split, in: "ses_emails")
        ComposerCenter.shared.composingSide.remove("ses_emails")
        let textView = try await open("ses_emails")
        let inspectorMinX = (textView.enclosingScrollView?.convert(textView.enclosingScrollView!.bounds, to: nil).maxX ?? 700) + 20
        func tabs() -> InspectorTabs { tabStore.tabs(for: "ses_emails") }
        _ = try await waitForElement { $0 == String(localized: "Add Tab") }
        let changesTab = try await waitForElement { $0.hasPrefix(String(localized: "Changes")) }
        XCTAssertGreaterThanOrEqual(changesTab.frame.minX, inspectorMinX)
        XCTAssertNotNil(view.element { $0 == String(localized: "Close \(String(localized: "Changes"))") }, "the selected tab shows ×")
        XCTAssertNil(view.element { $0 == String(localized: "Close \(String(localized: "Terminal"))") }, "the others only on hover")

        // ⇧⌘F opens Files after the selected tab.
        pressShortcut("f", keyCode: 3, modifiers: [.command, .shift])
        await eventually("⇧⌘F did not open Files") { tabs().selected == .files }
        XCTAssertEqual(tabs().tabs, [.changes, .files, .terminal])
        _ = try await waitForElement { $0.contains(String(localized: "Filter Files")) }
        await view.snapshot("10-side-panel-files.png")

        // Terminal's × shows on hover only (which cannot be produced off screen): closed through
        // the store, unselected, so no shell starts here. Then Files' own ×.
        tabStore.close(.terminal, in: "ses_emails")
        await view.click(try await waitForElement { $0 == String(localized: "Close \(String(localized: "Files"))") })
        await eventually("Files not closed") { tabs().tabs == [.changes] }
        XCTAssertEqual(tabs().selected, .changes, "the neighbour is selected")

        // A slash command's pane request opens its tab.
        ComposerCenter.shared.showPane(.tasks, for: "ses_emails")
        await eventually("/tasks did not open Tasks") { tabs().selected == .tasks }
        XCTAssertEqual(tabs().tabs, [.changes, .tasks])

        // Clicking a tab selects it.
        await view.click(try await waitForElement { $0.hasPrefix(String(localized: "Changes")) })
        await eventually("Changes not selected") { tabs().selected == .changes }

        // Closing every tab leaves the panel's own menu.
        await view.click(try await waitForElement { $0 == String(localized: "Close \(String(localized: "Changes"))") })
        await eventually("Changes not closed") { tabs().tabs == [.tasks] && tabs().selected == .tasks }
        await view.click(try await waitForElement { $0 == String(localized: "Close \(String(localized: "Background Tasks"))") })
        await eventually("not empty") { tabs().tabs.isEmpty }
        _ = try await waitForElement { $0.contains(String(localized: "Open a Tab")) }
        await view.snapshot("11-side-panel-no-tabs.png")

        // New Side Chat from the empty panel: the Side Chat tab with a field for the question.
        await view.click(try await waitForElement { $0 == String(localized: "New Side Chat") })
        await eventually("no Side Chat tab") { tabs().tabs == [.sideChat] && tabs().selected == .sideChat }
        XCTAssertTrue(ComposerCenter.shared.composingSide.contains("ses_emails"))
        let field = try await waitForElement { $0.contains(String(localized: "Side question")) || $0.contains(String(localized: "Ask a side question…")) }
        await view.click(field)
        let editor = try XCTUnwrap(view.window.firstResponder as? NSTextView, "the question field did not take the focus")
        XCTAssertFalse(editor is ComposerNSTextView)
        view.type("why sqlite?", into: editor)
        view.press(.returnKey)
        await eventually("no side session") { self.store.directory.sideSessions(of: "ses_emails").count == 1 }
        XCTAssertFalse(ComposerCenter.shared.composingSide.contains("ses_emails"))
        await eventually("the answer is not in the pane") {
            await self.view.settle()
            return self.view.elements().contains { $0.frame.minX >= inspectorMinX && $0.text.contains("SQLite keeps the session log") }
        }

        // ⇧⌘D opens Changes after Side Chat.
        pressShortcut("d", keyCode: 2, modifiers: [.command, .shift])
        await eventually("⇧⌘D did not open Changes") { tabs().tabs == [.sideChat, .changes] && tabs().selected == .changes }
        tabStore.forget("ses_emails")
    }

    // MARK: 8. Prompt history and drafts

    func testPromptHistoryAndDraftsPerSession() async throws {
        let textView = try await open("ses_docs")
        let state = state("ses_docs")
        view.type("first message", into: textView)
        view.press(.returnKey)
        await eventually("not echoed") { self.store.userMessages(of: "ses_docs").last == "first message" }
        view.type("second message", into: textView)
        view.press(.returnKey)
        await eventually("not echoed") { self.store.userMessages(of: "ses_docs").last == "second message" }
        XCTAssertEqual(textView.string, "")
        view.press(.up)
        XCTAssertEqual(textView.string, "second message")
        view.press(.up)
        XCTAssertEqual(textView.string, "first message")
        view.press(.down)
        XCTAssertEqual(textView.string, "second message")
        view.press(.down)
        XCTAssertEqual(textView.string, "", "back to the (empty) draft")

        view.type("draft text", into: textView)
        let csv = folder.appendingPathComponent("draft.csv")
        try "a".write(to: csv, atomically: true, encoding: .utf8)
        pasteboard.clearContents()
        pasteboard.writeObjects([csv as NSURL])
        textView.paste(nil)
        XCTAssertEqual(state.attachments.count, 1)

        let other = try await open("ses_emails")
        XCTAssertNil(view.composer("ses_docs"), "one composer at a time")
        XCTAssertEqual(other.string, "")
        view.type("other draft", into: other)
        let back = try await open("ses_docs")
        XCTAssertFalse(back === other)
        XCTAssertEqual(back.string, "draft text", "the draft survives switching")
        XCTAssertEqual(state.attachments.map(\.url), [csv], "and so do its attachments")
        XCTAssertEqual(self.state("ses_emails").exported.text, "other draft")
        await view.snapshot("13-draft-restored.png")
    }

    // MARK: Cards, command tokens, the menu's highlight

    func testAttachmentCardsCommandTokensAndMenuHighlight() async throws {
        let textView = try await open("ses_docs")
        let state = state("ses_docs")

        // A paste of up to 1,000 characters on up to 20 lines goes into the field.
        let short = String(repeating: "y", count: ComposerNSTextView.longPasteLimit)
        pasteboard.clearContents()
        pasteboard.setString(short, forType: .string)
        textView.paste(nil)
        XCTAssertEqual(textView.string, short)
        XCTAssertTrue(state.attachments.isEmpty)
        state.setPlainText("")
        // More lines than that becomes a pasted-text card, though it is short.
        let lines = (1...30).map { "line \($0): let value = compute(\($0))" }.joined(separator: "\n")
        XCTAssertLessThan(lines.count, ComposerNSTextView.longPasteLimit)
        pasteboard.clearContents()
        pasteboard.setString(lines, forType: .string)
        textView.paste(nil)
        XCTAssertEqual(textView.string, "")
        let pasted = try XCTUnwrap(state.attachments.first)
        XCTAssertEqual(pasted.pastedText, lines)
        XCTAssertEqual(try String(contentsOf: pasted.url, encoding: .utf8), lines)
        await view.snapshot("30-paste-card.png")

        // Its pencil opens the text in a sheet; Save writes the file that is sent.
        let card = try await waitForElement { $0.hasPrefix(pasted.name) }
        let side = ComposerAttachmentCard.side
        await view.click(at: NSPoint(x: card.frame.minX + side - 17, y: card.frame.minY + 17))
        await eventually("no editor") { self.view.window.attachedSheet != nil }
        let sheet = try XCTUnwrap(view.window.attachedSheet)
        let editor = try XCTUnwrap(ComposerViewHost.descendants(of: try XCTUnwrap(sheet.contentView)).compactMap { $0 as? NSTextView }.first)
        XCTAssertEqual(editor.string, lines)
        sheet.makeFirstResponder(editor)
        editor.selectAll(nil)
        editor.insertText("edited text", replacementRange: editor.selectedRange())
        let save = try XCTUnwrap(view.elements(in: sheet.contentView).first { $0.text == String(localized: "Save") })
        await view.click(at: NSPoint(x: save.frame.midX, y: save.frame.midY), in: sheet)
        await eventually("not saved") { state.attachments.first?.pastedText == "edited text" }
        XCTAssertEqual(try String(contentsOf: pasted.url, encoding: .utf8), "edited text")
        await eventually("the sheet did not close") { self.view.window.attachedSheet == nil }

        // An image fills its card.
        pasteboard.clearContents()
        pasteboard.setData(ComposerFixtures.png(width: 1200, height: 800), forType: .png)
        textView.paste(nil)
        let csv = folder.appendingPathComponent("report.csv")
        try String(repeating: "a,b\n", count: 3000).write(to: csv, atomically: true, encoding: .utf8)
        pasteboard.clearContents()
        pasteboard.writeObjects([csv as NSURL])
        textView.paste(nil)
        XCTAssertEqual(state.attachments.map(\.kind), [.file, .image, .file])
        XCTAssertEqual(state.attachments.last?.bytes, 12_000, "a file card shows its size")
        await eventually("image not ready") { state.attachments.allSatisfy(\.isReady) }
        await view.snapshot("31-image-card.png")

        // The remove button: shown on hover or with the card focused (hover cannot be produced
        // in a test host that is not the active app; a click focuses the card instead).
        let image = try XCTUnwrap(state.attachments.first { $0.kind == .image })
        let imageCard = try await waitForElement { $0.hasPrefix(image.name) }
        await view.click(imageCard)
        XCTAssertEqual(ComposerQuickLook.shared.urls.dropFirst(ComposerQuickLook.shared.selectedIndex).first, image.url,
                       "a click on the card previews it")
        await view.snapshot("32-card-hover-delete.png")
        let focusedCard = try await waitForElement { $0.hasPrefix(image.name) }
        await view.click(at: NSPoint(x: focusedCard.frame.maxX - 10, y: focusedCard.frame.maxY - 10))
        await eventually("not removed") { !state.attachments.contains { $0.id == image.id } }
        state.clear()

        // A command accepted from the menu is a blue token, removed by one Backspace.
        view.window.makeFirstResponder(textView)
        view.type("/bt", into: textView)
        view.press(.tab)
        XCTAssertEqual(textView.string, "/btw ")
        XCTAssertEqual(ComposerCommandToken.names(in: state.textStorage), ["btw"])
        let color = state.textStorage.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor
        XCTAssertEqual(color, ComposerCommandToken.color)
        view.type("why", into: textView)
        XCTAssertEqual(ComposerCommandToken.names(in: state.textStorage), ["btw"], "text after it stays plain")
        XCTAssertEqual(state.textStorage.attribute(.foregroundColor, at: 6, effectiveRange: nil) as? NSColor, NSColor.labelColor)
        await view.snapshot("33-command-token-blue.png")
        view.press(.backspace, times: 4)
        XCTAssertEqual(textView.string, "/btw")
        view.press(.backspace)
        XCTAssertEqual(textView.string, "", "the token goes as a whole")
        // Typed, not accepted: plain.
        view.type("/foo bar", into: textView)
        view.press(.escape)
        XCTAssertEqual(ComposerCommandToken.names(in: state.textStorage), [])
        view.press(.backspace, times: 5)
        XCTAssertEqual(textView.string, "/fo", "plain text goes a character at a time")
        view.press(.backspace, times: 3)
        XCTAssertEqual(textView.string, "")

        // The highlighted menu row is filled with the same blue.
        view.type("/", into: textView)
        await eventually("custom commands not listed") { state.menu?.items.contains { $0.title == "/review" } == true }
        view.press(.down, times: 2)
        await view.snapshot("34-menu-selected-accent.png")
        view.press(.escape)
    }

    // MARK: /plan

    func testPlanIsProposedApprovedAndCarriedOut() async throws {
        let textView = try await open("ses_docs")
        let state = state("ses_docs")
        let preset = try XCTUnwrap(store.session("ses_docs")?.preset)
        view.type("/plan Let customers save a card", into: textView)
        if state.menu != nil { view.press(.escape) }
        view.press(.returnKey)
        await eventually("no plan") {
            self.store.transcriptItems(for: "ses_docs").openPlanSeq != nil && self.store.session("ses_docs")?.state == .idle
        }
        XCTAssertEqual(sends().last?.text.trimmingCharacters(in: .whitespaces), "Let customers save a card")
        XCTAssertEqual(store.session("ses_docs")?.plan, true)
        XCTAssertEqual(store.session("ses_docs")?.preset, preset, "planning leaves the permission mode alone")
        XCTAssertEqual(textView.string, "")
        await view.settle()
        await view.snapshot("30-proposed-plan.png")

        await store.carryOutPlan(in: "ses_docs")
        XCTAssertEqual(store.session("ses_docs")?.plan, false)
        XCTAssertEqual(store.session("ses_docs")?.preset, preset)
        XCTAssertEqual(sends().last?.text, String(localized: "Carry out the plan."))
        await eventually("still open") { self.store.transcriptItems(for: "ses_docs").openPlanSeq == nil }

        // Alone, it turns planning on and off.
        await eventually("still running") { !state.isTurnRunning }
        runFromMenu("plan", in: textView, state: state)
        if !textView.string.isEmpty { view.press(.returnKey) }
        await eventually("not planning") { self.store.session("ses_docs")?.plan == true }
        await view.snapshot("31-planning-chip.png")
    }

    func testANewSessionStartsByPlanning() async throws {
        let textView = try await openNewSession()
        view.type("/plan Let customers save a card", into: textView)
        if draftState().menu != nil { view.press(.escape) }
        view.press(.returnKey)
        await eventually("no plan") {
            guard let session = self.store.sessions.first(where: { $0.plan }) else { return false }
            return self.sends().last?.sessionId == session.id
        }
        XCTAssertEqual(sends().last?.text.trimmingCharacters(in: .whitespaces), "Let customers save a card")
        XCTAssertFalse(NewSessionCenter.shared.draft.composerPlan)
    }

    // MARK: Part 2. The New Session page

    private static let shop = "/Users/avery/code/bloom-shop"

    /// Shows the New Session page on `folder` and returns its composer, focused.
    private func openNewSession(folder: String = ComposerViewDrivingTests.shop) async throws -> ComposerNSTextView {
        let center = NewSessionCenter.shared
        center.draft.clearMessage()
        center.draft.place = .thisMac
        // Not `present(folder:)`: the test host's own window would show the page too.
        center.draft.request(folder: folder)
        // A signed-in environment over the demo server: nothing leaves the machine.
        let api = APIClient(baseURL: APIClient.defaultBaseURL, transport: DemoServer.shared)
        let environment = AppEnvironment(api: api, auth: AuthStore(api: api, signedInAs: DemoData.user, token: DemoData.token), isDemo: true)
        // One page at a time: each one starts the session on Return.
        host?.close()
        host = ComposerViewHost(NewSessionPage(store: store).environment(environment))
        let draft = center.draft
        await eventually("no composer") { await self.view.settle(); return self.view.composer(ComposerCenter.newSessionDraftId) != nil }
        // The page's draft outlives the page: read the folder with this test's daemon.
        await draft.select(folder: folder, store: store)
        await eventually("folder not read") { draft.folder == folder && draft.catalog != nil && draft.environmentChoice != nil }
        await eventually("the page's composer is not the draft's") { draft.composer === self.draftState() }
        let textView = try XCTUnwrap(view.composer(ComposerCenter.newSessionDraftId))
        XCTAssertTrue(textView.composerState?.isDraft == true)
        await eventually("not focused") { await self.view.settle(); return self.view.window.firstResponder === textView }
        return textView
    }

    private func draftState() -> ComposerSessionState {
        ComposerCenter.shared.draftState(store: store, host: NewSessionCenter.shared.draft)
    }

    func testNewSessionComposerOptionsMentionsAndAttachments() async throws {
        let textView = try await openNewSession()
        let draft = NewSessionCenter.shared.draft
        let state = draftState()

        // `/` lists the session's options and the folder's custom commands, nothing else.
        view.type("/", into: textView)
        await eventually("custom commands not listed") { state.menu?.items.contains { $0.title == "/review" } == true }
        XCTAssertEqual(state.menu?.items.map(\.title), ["/plan", "/model", "/effort", "/mode", "/review", "/release:notes"])
        view.press(.escape)
        view.press(.backspace)

        // /model, /effort and /mode change the page's options.
        runFromMenu("model", in: textView, state: state)
        XCTAssertEqual(state.menu?.mode, .model)
        highlight("GPT-5.1", in: state)
        view.press(.returnKey)
        XCTAssertNil(state.menu)
        XCTAssertEqual(draft.choice?.model, "openai/gpt-5.1")
        XCTAssertEqual(draft.choice?.provider, "openrouter")
        runFromMenu("effort", in: textView, state: state)
        XCTAssertEqual(state.menu?.mode, .effort)
        highlight(LocalEffort.high.title, in: state)
        view.press(.returnKey)
        XCTAssertEqual(draft.choice?.effort, .high)
        view.type("/mode", into: textView)
        highlight("/mode", in: state)
        view.press(.returnKey)
        XCTAssertEqual(state.menu?.mode, .mode)
        highlight(PermissionPresetStyle.title(.readOnly), in: state)
        view.press(.returnKey)
        XCTAssertEqual(draft.preset, .readOnly)
        // ⇧⇥ cycles it, as on the page before.
        view.press(.tab, modifiers: .shift)
        XCTAssertEqual(draft.preset, LocalPermissionPreset.readOnly.next(bypassAllowed: PermissionPresetMemory().bypassAccepted))
        XCTAssertEqual(textView.string, "")

        // `@` lists sessions, then the folder's files; the menu opens below the field.
        view.type("Fix @", into: textView)
        await eventually("no mention menu") { state.menu?.mode == .mention && state.menu?.isSearching == false }
        let sections = state.menu?.items.map(\.section) ?? []
        XCTAssertEqual(sections.first, String(localized: "Sessions"))
        XCTAssertEqual(sections.last, String(localized: "Files"))
        XCTAssertEqual(daemon.receivedParams(LocalMethod.filesSearch, as: LocalFilesSearchParams.self).last?.cwd, Self.shop)
        let menu = try await waitForElement { $0.hasPrefix(String(localized: "Suggestions")) }
        let field = try XCTUnwrap(textView.enclosingScrollView)
        XCTAssertLessThanOrEqual(menu.frame.maxY, field.convert(field.bounds, to: nil).minY, "the menu is under the field")
        XCTAssertGreaterThanOrEqual(menu.frame.minY, 0, "the menu fits in the window")
        await view.snapshot("20-new-session-mention.png")
        view.type("par", into: textView)
        await eventually("files not narrowed") { state.menu?.items.first?.title == "parser.ts" && state.menu?.isSearching == false }
        view.press(.returnKey)
        XCTAssertEqual(state.exported.mentions, [.file(path: "src/lib/payments/parser.ts")])
        view.type("please", into: textView)
        XCTAssertEqual(draft.text, "Fix @src/lib/payments/parser.ts please")

        // Attachments: an image and a file, pasted.
        pasteboard.clearContents()
        pasteboard.setData(ComposerFixtures.png(width: 1200, height: 800), forType: .png)
        textView.paste(nil)
        let csv = folder.appendingPathComponent("data.csv")
        try "a,b\n1,2\n".write(to: csv, atomically: true, encoding: .utf8)
        pasteboard.clearContents()
        pasteboard.writeObjects([csv as NSURL])
        textView.paste(nil)
        XCTAssertEqual(state.attachments.map(\.kind), [.image, .file])
        XCTAssertEqual(draft.attachmentCount, 2)
        await eventually("image not ready") { state.attachments.allSatisfy(\.isReady) }
        await view.snapshot("21-new-session-attachments.png")

        // Return starts the session: one sessions.create, then one sessions.send with everything.
        let before = sends().count
        view.press(.returnKey)
        await eventually("not started") { self.sends().count == before + 1 }
        let create = try XCTUnwrap(daemon.receivedParams(LocalMethod.sessionsCreate, as: LocalSessionsCreateParams.self).last)
        XCTAssertEqual(create.cwd, Self.shop)
        XCTAssertEqual(create.model, "openai/gpt-5.1")
        XCTAssertEqual(create.effort, .high)
        let send = try XCTUnwrap(sends().last)
        XCTAssertEqual(send.sessionId, store.selectedSessionId)
        XCTAssertEqual(send.text, "Fix @src/lib/payments/parser.ts please")
        XCTAssertEqual(send.mentions, [.file(path: "src/lib/payments/parser.ts")])
        XCTAssertEqual(send.attachments.map(\.kind), [.image, .file])
        XCTAssertEqual(send.attachments.last?.path, csv.path)
        XCTAssertTrue(state.isEmpty)
        XCTAssertTrue(state.attachments.isEmpty)
        XCTAssertEqual(draft.text, "")
    }

    func testNewSessionStartsWithACustomCommandAndAttachmentsOnly() async throws {
        let textView = try await openNewSession()
        let state = draftState()
        let draft = NewSessionCenter.shared.draft

        // Nothing to send yet.
        XCTAssertEqual(draft.sendBlocker(isConnected: true), .emptyText)
        // An attachment alone is a message.
        pasteboard.clearContents()
        pasteboard.setData(ComposerFixtures.png(width: 64, height: 64), forType: .png)
        textView.paste(nil)
        XCTAssertNil(draft.sendBlocker(isConnected: true))
        await eventually("image not ready") { state.attachments.first?.isReady == true }
        let before = sends().count
        view.press(.returnKey)
        await eventually("not started") { self.sends().count == before + 1 }
        XCTAssertEqual(sends().last?.text, "")
        XCTAssertEqual(sends().last?.attachments.map(\.kind), [.image])

        // A custom command is expanded; the session's transcript shows what was typed.
        let second = try await openNewSession()
        view.type("/rev", into: second)
        await eventually("custom commands not listed") { state.menu?.items.first?.title == "/review" }
        view.press(.tab)
        XCTAssertEqual(second.string, "/review ", "the command waits for Send")
        view.type("src/", into: second)
        view.press(.returnKey)
        let expanded = "Review the uncommitted changes in src/. List bugs first, then style issues, with file and line."
        await eventually("not expanded and sent") { self.sends().last?.text == expanded }
        let sessionId = try XCTUnwrap(store.selectedSessionId)
        XCTAssertEqual(sends().last?.sessionId, sessionId)
        XCTAssertEqual(ComposerCenter.shared.typedCommand(for: expanded, in: sessionId), "/review src/")
        // Other built-ins are not offered and go as text.
        XCTAssertFalse(state.menu?.items.contains { $0.title == "/fork" } ?? false)
    }
}

// MARK: Rewind and edit on a message, and the action captions

extension ComposerViewDrivingTests {
    /// The user messages of a session, oldest first.
    private func userMessages(_ sessionId: LocalSessionID) -> [String] {
        store.transcriptItems(for: sessionId).compactMap { item in
            if case .message(.user, let text) = item.kind { return text }
            return nil
        }
    }

    /// The action button `title` under the bubble of `message`. (The bars show without a pointer
    /// here: `TurnHoverState.alwaysVisible`, as synthetic pointer moves do not reach SwiftUI's hover.)
    private func action(_ title: String, under message: String) async throws -> ComposerViewHost.Element {
        let bubble = try await waitForElement { $0.hasPrefix(message) }
        let label = String(localized: String.LocalizationValue(title))
        _ = try await waitForElement { $0 == label }
        let below = view.elements().filter { $0.text == label && $0.frame.maxY <= bubble.frame.minY + 2 }
        return try XCTUnwrap(below.min { bubble.frame.minY - $0.frame.maxY < bubble.frame.minY - $1.frame.maxY }, "no \(title) under \(message)")
    }

    /// The caption trackers of the action buttons whose frame holds `element`.
    private func tracker(of element: ComposerViewHost.Element) throws -> ActionTooltipTrackingView {
        let center = NSPoint(x: element.frame.midX, y: element.frame.midY)
        return try XCTUnwrap(view.views(ActionTooltipTrackingView.self).first {
            $0.convert($0.bounds, to: nil).insetBy(dx: -1, dy: -1).contains(center)
        }, "no caption on \(element.text)")
    }

    /// Writes the window with `windows` drawn over it where they are on screen (the caption panel,
    /// a sheet), to `$COMPOSER_SNAPSHOT_DIR/<name>`.
    private func compositeSnapshot(_ name: String, over windows: [NSWindow]) async {
        guard let url = await view.snapshot(name), let base = NSImage(contentsOf: url) else { return }
        let image = NSImage(size: base.size)
        image.lockFocus()
        base.draw(in: NSRect(origin: .zero, size: base.size))
        let origin = view.window.contentLayoutRect.origin
        for window in windows {
            let frame = view.window.convertFromScreen(window.frame).offsetBy(dx: -origin.x, dy: -origin.y)
            // The caption panel is transparent around the bubble, which a view cache does not
            // keep: the bubble is drawn again from what the panel shows.
            if window === ActionTooltipCenter.shared.captionWindow, let shown = ActionTooltipCenter.shared.shown {
                let renderer = ImageRenderer(content: ActionTooltipBubble(title: shown.title, detail: shown.detail))
                renderer.scale = 2
                renderer.nsImage?.draw(in: frame)
                continue
            }
            guard let content = window.contentView?.superview ?? window.contentView,
                  let scale = Optional(window.backingScaleFactor),
                  let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(content.bounds.width * scale), pixelsHigh: Int(content.bounds.height * scale),
                                             bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                             bytesPerRow: 0, bitsPerPixel: 0) else { continue }
            rep.size = content.bounds.size
            content.cacheDisplay(in: content.bounds, to: rep)
            rep.draw(in: frame)
        }
        image.unlockFocus()
        if let tiff = image.tiffRepresentation, let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) {
            try? png.write(to: url)
        }
    }

    func testRewindAndEditAMessageInPlace() async throws {
        let alwaysVisible = TurnHoverState.alwaysVisible
        TurnHoverState.alwaysVisible = true
        defer { TurnHoverState.alwaysVisible = alwaysVisible }
        let id = DemoLocalDaemon.docsSession
        let composer = try await open(id)
        let original = "Fix the broken links in the docs and tell me what's left."
        XCTAssertTrue(userMessages(id).contains(original))
        let tooltips = ActionTooltipCenter.shared

        // The actions under the message, in order: fork, rewind, edit, copy.
        let rewind = try await action("Rewind", under: original)
        let edit = try await action("Edit", under: original)
        let fork = try await action("Fork from here", under: original)
        let copy = try await action("Copy", under: original)
        XCTAssertEqual(Set([fork, rewind, edit, copy].map(\.frame.midY)).count, 1, "one line")
        XCTAssertEqual([fork, rewind, edit, copy].map(\.frame.midX), [fork, rewind, edit, copy].map(\.frame.midX).sorted())

        // A caption after a short rest, at once on the next button, gone on a click.
        let rewindTracker = try tracker(of: rewind)
        rewindTracker.mouseEntered(with: NSEvent())
        XCTAssertFalse(tooltips.isShowing, "not at once")
        await eventually("no caption") { tooltips.isShowing }
        let panel = try XCTUnwrap(tooltips.captionWindow)
        XCTAssertTrue(panel.ignoresMouseEvents)
        XCTAssertGreaterThanOrEqual(panel.frame.minY, view.window.convertToScreen(rewind.frame).maxY - ActionTooltipCenter.shadowInset,
                                    "above the button")
        await compositeSnapshot("rewind/01-user-message-bar-tooltip.png", over: [panel])
        rewindTracker.mouseExited(with: NSEvent())
        XCTAssertFalse(tooltips.isShowing)
        let editTracker = try tracker(of: edit)
        editTracker.mouseEntered(with: NSEvent())
        XCTAssertTrue(tooltips.isShowing, "moving along the bar shows the next caption at once")
        await compositeSnapshot("rewind/02-edit-tooltip.png", over: [panel])
        tooltips.dismiss()
        XCTAssertFalse(tooltips.isShowing)
        editTracker.mouseExited(with: NSEvent())

        // Edit in place; Esc gives the bubble back untouched.
        let editNow = try await action("Edit", under: original)
        await view.click(editNow)
        _ = try await waitForElement { $0.hasPrefix(String(localized: "Edit message")) }
        let editor = try XCTUnwrap(view.views(NSTextView.self).first { $0 !== composer && $0.string == original })
        XCTAssertTrue(view.window.firstResponder === editor, "the field takes the focus")
        await view.snapshot("rewind/03-inline-edit.png")
        view.press(.escape)
        await eventually("still editing") { await self.view.settle(); return self.view.element { $0.hasPrefix(String(localized: "Edit message")) } == nil }
        XCTAssertTrue(userMessages(id).contains(original))
        XCTAssertTrue(daemon.receivedParams(LocalMethod.sessionsRewind, as: LocalSessionsRewindParams.self).isEmpty)

        // Edit again and save with Cmd-Return: rewound to before it, the edited text sent.
        let editAgain = try await action("Edit", under: original)
        await view.click(editAgain)
        let editor2 = try await {
            await eventually("no field") { await self.view.settle(); return self.view.views(NSTextView.self).contains { $0 !== composer && $0.string == original } }
            return try XCTUnwrap(self.view.views(NSTextView.self).first { $0 !== composer && $0.string == original })
        }()
        let edited = "Fix only the broken links in the guide."
        editor2.selectAll(nil)
        editor2.insertText(edited, replacementRange: NSRange(location: 0, length: (editor2.string as NSString).length))
        await view.settle()
        view.window.makeFirstResponder(editor2)
        let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command, timestamp: ProcessInfo.processInfo.systemUptime,
                                     windowNumber: view.window.windowNumber, context: nil, characters: "\r",
                                     charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36)!
        view.window.sendEvent(event)
        await eventually("not rewound") { !self.daemon.receivedParams(LocalMethod.sessionsRewind, as: LocalSessionsRewindParams.self).isEmpty }
        await eventually("edited text not sent") { self.sends().contains { $0.sessionId == id && $0.text == edited } }
        await eventually("transcript") { !self.userMessages(id).contains(original) && self.userMessages(id).contains(edited) }
        XCTAssertEqual(composer.string, "", "an edit does not go through the message field")
        await eventually(timeout: 10, "turn not over") { self.store.session(id)?.state == .idle && !self.store.isWorking(id) }

        // Rewind: a confirmation that says files stay, then the message is back in the field.
        await view.snapshot("rewind/04-after-edit-saved.png")
        let rewindEdited = try await action("Rewind", under: edited)
        await view.click(rewindEdited)
        await eventually("no confirmation") { self.view.window.attachedSheet != nil }
        let sheet = try XCTUnwrap(view.window.attachedSheet)
        await view.settle()
        await compositeSnapshot("rewind/05-rewind-confirmation.png", over: [sheet])
        let confirm = try XCTUnwrap(view.elements(in: sheet.contentView).first { $0.text == String(localized: "Rewind") }, "\(view.elements(in: sheet.contentView).map(\.text))")
        XCTAssertTrue(view.elements(in: sheet.contentView).contains { $0.text.contains("Files the agent changed stay as they are.") },
                      "says files are not restored: \(view.elements(in: sheet.contentView).map(\.text))")
        if !confirm.press() { await view.click(at: NSPoint(x: confirm.frame.midX, y: confirm.frame.midY), in: sheet) }
        await eventually("not rewound twice") { self.daemon.receivedParams(LocalMethod.sessionsRewind, as: LocalSessionsRewindParams.self).count == 2 }
        await eventually("message not back") { composer.string == edited }
        XCTAssertFalse(userMessages(id).contains(edited))
        await view.snapshot("rewind/06-after-rewind.png")
    }

    /// With files that can go back, the confirmation lists them and offers the three choices.
    func testRewindOffersFilesAndSaysWhatStays() async throws {
        let alwaysVisible = TurnHoverState.alwaysVisible
        TurnHoverState.alwaysVisible = true
        defer { TurnHoverState.alwaysVisible = alwaysVisible }
        let id = DemoLocalDaemon.docsSession
        let composer = try await open(id)
        let original = "Fix the broken links in the docs and tell me what's left."
        daemon.setFileRewind(LocalFileRestoreReport(
            files: [LocalFileRestore(path: "/repo/docs/guide.md", action: .restore), LocalFileRestore(path: "/repo/docs/new.md", action: .delete)],
            skipped: [LocalFileSkip(path: "/repo/docs/mine.md", reason: .changedSince)], shellCommands: 2))

        await view.click(try await action("Rewind", under: original))
        await eventually("no confirmation") { self.view.window.attachedSheet != nil }
        let sheet = try XCTUnwrap(view.window.attachedSheet)
        func texts() -> [String] { view.elements(in: sheet.contentView).map(\.text) }
        await eventually("files not listed") { await self.view.settle(); return texts().contains { $0.contains("guide.md") } }
        XCTAssertTrue(texts().contains { $0.contains(FileRestoreText.reason(LocalFileSkip(path: "", reason: .changedSince))) }, "\(texts())")
        XCTAssertTrue(texts().contains { $0.contains(FileRestoreText.unrecorded(LocalFileRestoreReport(shellCommands: 2))!) }, "\(texts())")
        await compositeSnapshot("rewind/07-files-confirmation.png", over: [sheet])

        let files = try XCTUnwrap(view.elements(in: sheet.contentView).first { $0.text.hasPrefix(RewindOptions.title(.files)) }, "\(texts())")
        if !files.press() { await view.click(at: NSPoint(x: files.frame.midX, y: files.frame.midY), in: sheet) }
        await view.settle()
        let confirm = try XCTUnwrap(view.elements(in: sheet.contentView).first { $0.text == String(localized: "Rewind") }, "\(texts())")
        if !confirm.press() { await view.click(at: NSPoint(x: confirm.frame.midX, y: confirm.frame.midY), in: sheet) }
        await eventually("not rewound") {
            self.daemon.receivedParams(LocalMethod.sessionsRewind, as: LocalSessionsRewindParams.self).map(\.restore) == [.files]
        }
        await eventually("no row") {
            self.store.transcriptItems(for: id).contains { if case .filesRestored = $0.kind { return true } else { return false } }
        }
        XCTAssertTrue(userMessages(id).contains(original), "the conversation stays")
        XCTAssertEqual(composer.string, "", "and the message is not put back")
        await view.settle()
        await view.snapshot("rewind/08-files-restored-row.png")
    }
}
#endif
