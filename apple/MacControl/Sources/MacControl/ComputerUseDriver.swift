#if os(macOS)
import AppKit
import ApplicationServices
import ScreenCaptureKit

/// The system side of computer use: reads app windows through Accessibility and acts on them
/// without taking the user's cursor or focus.
///
/// - Reading: the accessibility tree, a batch of attributes per element
///   (`AXUIElementCopyMultipleAttributeValues`), with a time and element budget.
/// - Acting: accessibility actions first (`AXPress`, setting values, inserting text at the
///   caret), which work on windows behind others; events are the fallback, posted to the app's
///   process only (`CGEvent.postToPid`) and addressed to its window, so the real cursor does not
///   move and the app is not brought forward.
/// - Pictures: ScreenCaptureKit captures one window, also when it is covered.
///
/// Only public API. Calls are serialized by the actor: Accessibility answers one request at a
/// time per app anyway, and refs from one snapshot must not race with the next.
public actor ComputerUseDriver {
    public init() {}
    public struct AppTarget: Sendable {
        public let pid: pid_t
        public let name: String
        public let bundleId: String?

        public init(pid: pid_t, name: String, bundleId: String?) {
            self.pid = pid
            self.name = name
            self.bundleId = bundleId
        }
    }

    public struct WindowInfo: Sendable {
        public let title: String
        public let frame: CGRect
        /// The CoreGraphics window number, once known (for events and the overlay).
        public var windowID: CGWindowID?
    }

    private struct Snapshot {
        let session: String
        let pid: pid_t
        let window: AXUIElement
        let refs: [String: AXUIElement]
        let outline: String?
    }
    private var snapshots: [Snapshot] = []
    private var prepared: [pid_t: Date] = [:]

    public func forget(_ session: String) {
        snapshots.removeAll { $0.session == session }
    }

    private func enableWebTree(_ pid: pid_t) -> Bool {
        guard let app = NSRunningApplication(processIdentifier: pid), let date = app.launchDate,
              prepared[pid] != date, let url = app.bundleURL else { return false }
        if prepared.count >= 64 { prepared.removeAll() }
        prepared[pid] = date
        guard FileManager.default.fileExists(atPath: url.appendingPathComponent("Contents/Frameworks/Electron Framework.framework").path) else { return false }
        let ax = appElement(pid)
        if AXUIElementSetAttributeValue(ax, "AXManualAccessibility" as CFString, kCFBooleanTrue) != .success {
            return AXUIElementSetAttributeValue(ax, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue) == .success
        }
        return true
    }

    private var nextRef = 1
    private var contentCache: (at: ContinuousClock.Instant, content: SCShareableContent)?

    private static let timeBudget: Duration = .milliseconds(2_500)
    private let source = CGEventSource(stateID: .privateState)

    // MARK: Permissions

    public nonisolated static var hasAccessibility: Bool { AXIsProcessTrusted() }
    public nonisolated static var hasScreenRecording: Bool { CGPreflightScreenCaptureAccess() }

    public static let accessibilityMissing = """
        D1V does not have Accessibility permission, which computer use needs. Ask the user to turn on D1V in \
        System Settings › Privacy & Security › Accessibility (D1V Settings › Local Workbench › Computer Use has a \
        button for it), then try again.
        """
    public static let screenRecordingMissing = """
        D1V does not have Screen Recording permission, so it cannot take pictures of windows. Use computer_snapshot \
        (the outline does not need it), or ask the user to turn on D1V in System Settings › Privacy & Security › \
        Screen & System Audio Recording.
        """

    // MARK: Apps

    public struct AppListing: Sendable {
        public let target: AppTarget
        public let windows: [String]
        public let isHidden: Bool
        public let isActive: Bool
    }

    public func runningApps() -> [AppListing] {
        NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular && !$0.isTerminated }
            .map { app in
                let target = AppTarget(pid: app.processIdentifier, name: app.localizedName ?? app.bundleIdentifier ?? "App", bundleId: app.bundleIdentifier)
                let windows = Self.hasAccessibility ? axWindows(of: app.processIdentifier).map { title(of: $0) } : []
                return AppListing(target: target, windows: windows, isHidden: app.isHidden, isActive: app.isActive)
            }
    }

    /// A running app by name or bundle id.
    public nonisolated static func running(_ name: String) -> AppTarget? {
        let wanted = name.trimmingCharacters(in: .whitespaces).lowercased()
        // Asked fresh: the workspace's list is updated on the main run loop and can lag a launch.
        let fresh = { (bundleId: String) in
            NSRunningApplication.runningApplications(withBundleIdentifier: bundleId).first { !$0.isTerminated }
        }
        if let app = fresh(name.trimmingCharacters(in: .whitespaces)) {
            return AppTarget(pid: app.processIdentifier, name: app.localizedName ?? name, bundleId: app.bundleIdentifier)
        }
        let apps = NSWorkspace.shared.runningApplications.filter { !$0.isTerminated && $0.activationPolicy != .prohibited }
        let match = apps.first { $0.bundleIdentifier?.lowercased() == wanted }
            ?? apps.first { $0.localizedName?.lowercased() == wanted }
            ?? apps.first { ($0.localizedName?.lowercased() ?? "").hasPrefix(wanted) && $0.activationPolicy == .regular }
        if let match {
            return AppTarget(pid: match.processIdentifier, name: match.localizedName ?? name, bundleId: match.bundleIdentifier)
        }
        if let bundleId = installed(name)?.bundleId, let app = fresh(bundleId) {
            return AppTarget(pid: app.processIdentifier, name: app.localizedName ?? name, bundleId: app.bundleIdentifier)
        }
        return nil
    }

    /// An installed app by name or bundle id: (display name, bundle id, url).
    public nonisolated static func installed(_ name: String) -> (name: String, bundleId: String?, url: URL)? {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: trimmed) {
            return (FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: ""), Bundle(url: url)?.bundleIdentifier, url)
        }
        let folders = ["/Applications", "/System/Applications", "/System/Applications/Utilities", "/Applications/Utilities",
                       NSHomeDirectory() + "/Applications"]
        let file = trimmed.lowercased().hasSuffix(".app") ? trimmed : trimmed + ".app"
        for folder in folders {
            let url = URL(fileURLWithPath: folder).appendingPathComponent(file)
            if FileManager.default.fileExists(atPath: url.path) {
                return (trimmed.replacingOccurrences(of: ".app", with: ""), Bundle(url: url)?.bundleIdentifier, url)
            }
        }
        return nil
    }

    public func launch(_ name: String) async throws -> AppTarget {
        if let running = Self.running(name) { return running }
        guard let app = Self.installed(name) else { throw ComputerUseError.failed("No app named “\(name)” is installed.") }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = false
        configuration.addsToRecentItems = false
        let opened = try await NSWorkspace.shared.openApplication(at: app.url, configuration: configuration)
        // Give it a moment to put up a window.
        for _ in 0..<30 where axWindows(of: opened.processIdentifier).isEmpty {
            try await Task.sleep(for: .milliseconds(100))
        }
        return AppTarget(pid: opened.processIdentifier, name: opened.localizedName ?? app.name, bundleId: opened.bundleIdentifier)
    }

    // MARK: Windows

    private func appElement(_ pid: pid_t) -> AXUIElement {
        let element = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(element, 1.5)
        return element
    }

    private func axWindows(of pid: pid_t) -> [AXUIElement] {
        (attribute(appElement(pid), kAXWindowsAttribute) as [AXUIElement]?) ?? []
    }

    private func title(of window: AXUIElement) -> String {
        (attribute(window, kAXTitleAttribute) as String?).flatMap { $0.isEmpty ? nil : $0 } ?? "Untitled"
    }

    /// The window a call means: by index, by title, else the app's main or focused window.
    private func window(of pid: pid_t, named selector: String?) throws -> AXUIElement {
        let app = appElement(pid)
        let windows = axWindows(of: pid)
        if let selector = selector?.trimmingCharacters(in: .whitespaces), !selector.isEmpty {
            if let index = Int(selector), windows.indices.contains(index) { return windows[index] }
            let lowered = selector.lowercased()
            if let match = windows.first(where: { title(of: $0).lowercased() == lowered })
                ?? windows.first(where: { title(of: $0).lowercased().contains(lowered) }) {
                return match
            }
            throw ComputerUseError.failed("No window “\(selector)”. Windows: \(windows.enumerated().map { "\($0.offset): \(title(of: $0.element))" }.joined(separator: "; ")).")
        }
        if let main: AXUIElement = attribute(app, kAXMainWindowAttribute) { return main }
        if let focused: AXUIElement = attribute(app, kAXFocusedWindowAttribute) { return focused }
        if let first = windows.first { return first }
        throw ComputerUseError.failed("The app has no open window. Use computer_act with action \"menu\" (e.g. [\"File\", \"New\"]) or \"press\" to open one.")
    }

    private func frame(of element: AXUIElement) -> CGRect? {
        guard let position: AXValue = attribute(element, kAXPositionAttribute),
              let size: AXValue = attribute(element, kAXSizeAttribute) else { return nil }
        var point = CGPoint.zero
        var extent = CGSize.zero
        guard AXValueGetValue(position, .cgPoint, &point), AXValueGetValue(size, .cgSize, &extent) else { return nil }
        return CGRect(origin: point, size: extent)
    }

    public func windowInfo(_ target: AppTarget, window selector: String?) async throws -> WindowInfo {
        try requireAccessibility()
        let window = try self.window(of: target.pid, named: selector)
        guard let frame = frame(of: window), frame.width > 1, frame.height > 1 else {
            throw ComputerUseError.failed("The window has no size (it may be minimized).")
        }
        var info = WindowInfo(title: title(of: window), frame: frame)
        info.windowID = try? await scWindow(pid: target.pid, frame: frame, title: info.title)?.windowID
        return info
    }

    // MARK: Snapshot

    private static let attributes = [
        kAXRoleAttribute, kAXSubroleAttribute, kAXTitleAttribute, kAXDescriptionAttribute, kAXValueAttribute,
        kAXPlaceholderValueAttribute, kAXEnabledAttribute, kAXFocusedAttribute, kAXSelectedAttribute, kAXChildrenAttribute,
    ] as CFArray

    public func snapshot(_ target: AppTarget, window selector: String?, query: String?, full: Bool = true) async throws -> (text: String, window: String, frame: CGRect) {
        try requireAccessibility()
        let cold = enableWebTree(target.pid)
        let deadline = ContinuousClock.now + Self.timeBudget
        var delay = 40
        while true {
            try Task.checkCancellation()
            if let result = try readTree(target, selector, query, full, deadline, cold && delay <= 320 && ContinuousClock.now < deadline) {
                return result
            }
            try await Task.sleep(for: .milliseconds(delay))
            delay *= 2
        }
    }

    private func readTree(_ target: AppTarget, _ selector: String?, _ query: String?, _ full: Bool,
                          _ deadline: ContinuousClock.Instant, _ warming: Bool) throws -> (String, String, CGRect)? {
        let window = try self.window(of: target.pid, named: selector)
        let windowTitle = title(of: window)
        let frame = frame(of: window) ?? .zero
        var table: [String: AXUIElement] = [:]
        var nodes: [ComputerNode] = []
        var truncated = false
        let session = ControlScope.session
        let index = snapshots.firstIndex { $0.pid == target.pid && $0.session == session && CFEqual($0.window, window) }
        let prior = index.map { snapshots[$0] }
        var known: [AXUIElement: String] = [:]
        for (key, value) in prior?.refs ?? [:] { known[value] = key }
        // Depth-first, children in order.
        var stack: [(AXUIElement, Int)] = [(window, 0)]
        while let (element, depth) = stack.popLast() {
            if nodes.count >= ComputerUseRules.maxNodes || ContinuousClock.now > deadline {
                truncated = true
                break
            }
            var raw: CFArray?
            guard AXUIElementCopyMultipleAttributeValues(element, Self.attributes, AXCopyMultipleAttributeOptions(rawValue: 0), &raw) == .success,
                  let values = raw as? [AnyObject], values.count == 10 else { continue }
            let role = Self.string(values[0]) ?? "AXUnknown"
            var title = Self.string(values[2]).flatMap { $0.isEmpty ? nil : $0 } ?? Self.string(values[3]).flatMap { $0.isEmpty ? nil : $0 }
            var value = Self.valueText(values[4])
            if role == "AXStaticText" || role == "AXHeading", title == nil {
                title = value
                value = nil
            }
            var node = ComputerNode(depth: depth, role: role, subrole: Self.string(values[1]), title: title, value: value,
                                    placeholder: Self.string(values[5]), enabled: Self.bool(values[6]) ?? true,
                                    focused: Self.bool(values[7]) ?? false, selected: Self.bool(values[8]) ?? false)
            if ComputerNode.actionableRoles.contains(role) || node.isSecure {
                let ref: String
                if let stable = known.removeValue(forKey: element) {
                    ref = stable
                } else {
                    ref = "e\(nextRef)"
                    nextRef += 1
                }
                node.ref = ref
                table[ref] = element
            }
            nodes.append(node)
            if let children = values[9] as? [AXUIElement] {
                // A node that adds no line does not deepen the outline.
                let childDepth = node.isShown ? depth + 1 : depth
                for child in children.reversed() { stack.append((child, childDepth)) }
            }
        }
        if warming && !truncated && !nodes.contains(where: { $0.depth > 1 && $0.isShown && $0.role != "AXWebArea" }) { return nil }
        let text = ComputerOutline.format(app: target.name, window: windowTitle, size: frame.size, nodes: nodes, query: query, truncatedAtNodes: truncated)
        if let index { snapshots.remove(at: index) }
        if snapshots.count >= 12 { snapshots.removeFirst() }
        let complete = query == nil && !truncated && !text.contains("more element(s) not shown")
        snapshots.append(Snapshot(session: session, pid: target.pid, window: window, refs: table, outline: complete ? text : nil))
        return (full || !complete ? text : BackgroundPolicy.changes(from: prior?.outline, to: text), windowTitle, frame)
    }

    private func element(_ ref: String, pid: pid_t) throws -> AXUIElement {
        guard let snapshot = snapshots.last(where: { $0.session == ControlScope.session && $0.pid == pid && $0.refs[ref] != nil }),
              let element = snapshot.refs[ref], let owner: AXUIElement = attribute(element, kAXWindowAttribute),
              CFEqual(owner, snapshot.window) else {
            throw ComputerUseError.invalid("Unknown ref \(ref); take a new computer_snapshot of this app first.")
        }
        return element
    }

    // MARK: Pictures

    private func shareableContent() async throws -> SCShareableContent {
        if let cached = contentCache, ContinuousClock.now - cached.at < .seconds(1) { return cached.content }
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
        contentCache = (.now, content)
        return content
    }

    private func scWindow(pid: pid_t, frame: CGRect, title: String) async throws -> SCWindow? {
        guard Self.hasScreenRecording else { return nil }
        let candidates = try await shareableContent().windows.filter { $0.owningApplication?.processID == pid && $0.windowLayer == 0 }
        func distance(_ window: SCWindow) -> CGFloat {
            abs(window.frame.minX - frame.minX) + abs(window.frame.minY - frame.minY)
                + abs(window.frame.width - frame.width) + abs(window.frame.height - frame.height)
                + (window.title == title ? 0 : 20)
        }
        let matches = candidates.filter { distance($0) <= ($0.title == title ? 4 : 24) }
        if matches.count == 1 { return matches.first }
        let exact = matches.filter { $0.title == title }
        return exact.count == 1 ? exact.first : nil
    }

    /// A JPEG of the window at most `maxImageSide` pixels long, and how it maps to the screen.
    public func capture(_ target: AppTarget, window selector: String?, quality: CGFloat = 0.72,
                 maxSide: CGFloat = ComputerUseRules.maxImageSide) async throws -> (jpeg: Data, geometry: ComputerImageGeometry, info: WindowInfo) {
        try requireAccessibility()
        guard Self.hasScreenRecording else { throw ComputerUseError.refused(Self.screenRecordingMissing) }
        var info = try await windowInfo(target, window: selector)
        contentCache = nil
        guard let window = try await scWindow(pid: target.pid, frame: info.frame, title: info.title) else {
            throw ComputerUseError.failed("The window cannot be captured (it may be minimized or on another desktop).")
        }
        info.windowID = window.windowID
        let geometry = ComputerImageGeometry(windowFrame: info.frame, maxSide: maxSide)
        let configuration = SCStreamConfiguration()
        configuration.width = max(1, Int(geometry.imageSize.width))
        configuration.height = max(1, Int(geometry.imageSize.height))
        configuration.showsCursor = false
        configuration.ignoreShadowsSingleWindow = true
        let image = try await SCScreenshotManager.captureImage(contentFilter: SCContentFilter(desktopIndependentWindow: window), configuration: configuration)
        guard let jpeg = NSBitmapImageRep(cgImage: image).representation(using: .jpeg, properties: [.compressionFactor: quality]) else {
            throw ComputerUseError.failed("Could not encode the picture.")
        }
        return (jpeg, geometry, info)
    }

    // MARK: Acting

    public struct Result: Sendable {
        public enum State: Sendable { case verified, accepted, unconfirmed }
        public let state: State
        public let output: String
        public let targetName: String?

        init(_ state: State, _ output: String, _ targetName: String?) {
            self.state = state
            self.output = output
            self.targetName = targetName
        }
    }

    /// Runs one action; returns a line for the model and the name of the element acted on.
    public func perform(_ action: ComputerAction, on target: AppTarget, window selector: String?) async throws -> Result {
        try requireAccessibility()
        if action.acts && action.kind != .launch {
            try BackgroundPolicy.check(target.pid)
            if action.kind == .rightClick {
                throw ComputerUseError.refused("Context menus can capture the user's keyboard. Use a menu path or set_value instead.")
            }
        }
        if [.press, .copy, .type].contains(action.kind), action.ref == nil, selector != nil {
            let requested = try window(of: target.pid, named: selector)
            guard let focused: AXUIElement = attribute(appElement(target.pid), kAXFocusedWindowAttribute),
                  CFEqual(requested, focused) else {
                throw ComputerUseError.refused("The requested window does not have this app's keyboard focus.")
            }
        }
        switch action.kind {
        case .launch:
            let app = try await launch(target.bundleId ?? target.name)
            return Result(.accepted, "\(app.name) is running.", nil)
        case .wait:
            try await Task.sleep(for: .milliseconds(action.milliseconds))
            return Result(.accepted, "Waited \(action.milliseconds) ms.", nil)
        case .menu:
            return Result(.accepted, try chooseMenu(action.menu, pid: target.pid), action.menu.last)
        case .press:
            guard let chord = action.keys else { throw ComputerUseError.invalid("press needs `keys`.") }
            try refuseSecureFocus(pid: target.pid)
            let shortcut = chord.flags.contains(.maskCommand) ? menuItem(for: chord, pid: target.pid) : nil
            if let shortcut, BackgroundPolicy.sensitive(shortcut.path) {
                try BackgroundPolicy.requireApproval(shortcut.path, pid: target.pid, context: selector ?? "")
            } else if [36, 76, 51, 117].contains(chord.keyCode) || (chord.flags.contains(.maskCommand) && chord.character == "x") {
                try BackgroundPolicy.requireApproval(chord.display, pid: target.pid, context: selector ?? "")
            }
            // An app in the background does not route keys to its first responder. Editing
            // commands go through Accessibility on the focused element, shortcuts with a menu item
            // press that item; only what has neither is sent as a key event, flagged as unsure.
            if let edited = try edit(chord, pid: target.pid, appName: target.name) { return edited }
            if let item = shortcut {
                let focused: AXUIElement? = attribute(appElement(target.pid), kAXFocusedUIElementAttribute)
                let before: String? = focused.flatMap { attribute($0, kAXValueAttribute) }
                try BackgroundPolicy.check(target.pid)
                if try dispatch(kAXPressAction, item.element) {
                    var note = ""
                    if chord.character == "z", let focused, before != nil, (attribute(focused, kAXValueAttribute) as String?) == before {
                        note = " The text did not change, so it may not have applied; check with computer_snapshot."
                    }
                    return Result(note.isEmpty ? .accepted : .unconfirmed, "Chose \(item.path) (\(chord.display)).\(note)", item.path)
                }
            }
            if ControlScope.approved == nil {
                try BackgroundPolicy.requireApproval(chord.display, pid: target.pid, context: selector ?? "")
            }
            try BackgroundPolicy.check(target.pid)
            postKey(chord.keyCode, flags: chord.flags, pid: target.pid)
            return Result(.unconfirmed, "Unconfirmed: sent \(chord.display) as a key event. The app is in the background, so a key that is not a menu "
                    + "shortcut or a text edit may not apply; check with computer_snapshot, and prefer click on a `ref`, "
                    + "set_value or menu.", nil)
        case .type:
            return try await type(action.text ?? "", ref: action.ref, pid: target.pid, window: selector)
        case .copy:
            return try copy(cut: false, pid: target.pid, appName: target.name)
        case .setValue:
            let element = try element(action.ref ?? "", pid: target.pid)
            try validate(element, in: window(of: target.pid, named: selector))
            let node = describe(element)
            if node.isSecure { throw ComputerUseError.refused("That is a password field; the user types passwords themselves.") }
            let text = action.text ?? ""
            indicate(element, typing: true)
            let value: CFTypeRef = node.role.hasPrefix("AXText") ? text as CFString : (Double(text).map { NSNumber(value: $0) } ?? text as CFString)
            try BackgroundPolicy.check(target.pid)
            let result = AXUIElementSetAttributeValue(element, kAXValueAttribute as CFString, value)
            guard result == .success else { throw ComputerUseError.failed("The app did not accept the value (\(result.rawValue)).") }
            guard try await observe(element, kAXValueAttribute, equals: text) else {
                return Result(.unconfirmed, "Unconfirmed: the app accepted the value but it could not be verified. Read the window.", node.name)
            }
            return Result(.verified, "Verified: set \(node.roleName) \(node.name.map { "“\($0)” " } ?? "")to “\(ComputerAction.preview(text, limit: 60))”.", node.name)
        case .click, .doubleClick, .rightClick:
            return try await click(action, pid: target.pid, window: selector, appName: target.name)
        case .scroll:
            return try await scroll(action, pid: target.pid, window: selector)
        }
    }

    private func validate(_ element: AXUIElement, in window: AXUIElement) throws {
        guard let owner: AXUIElement = attribute(element, kAXWindowAttribute), CFEqual(owner, window),
              (attribute(element, kAXEnabledAttribute) as Bool?) != false else {
            throw ComputerUseError.refused("Control disabled or window changed. Take a new snapshot.")
        }
    }

    private func indicate(_ element: AXUIElement, typing: Bool) {
        guard let show = ControlScope.indicate, let rect = frame(of: element) else { return }
        show(CGPoint(x: rect.midX, y: rect.midY), typing)
    }

    // A timeout may mean the app already acted. Never send a second event in that case.
    private func dispatch(_ action: String, _ element: AXUIElement) throws -> Bool {
        switch AXUIElementPerformAction(element, action as CFString) {
        case .success: return true
        case .actionUnsupported, .notImplemented: return false
        default: throw ComputerUseError.failed("Unconfirmed AX action. Check the window before retrying.")
        }
    }

    private func observe(_ element: AXUIElement, _ key: String, equals expected: String) async throws -> Bool {
        for delay in [0, 20, 50, 110, 220] {
            if delay > 0 { try await Task.sleep(for: .milliseconds(delay)) }
            let value: AnyObject? = attribute(element, key)
            if let value, Self.valueText(value) == expected { return true }
        }
        return false
    }

    private func click(_ action: ComputerAction, pid: pid_t, window selector: String?, appName: String) async throws -> Result {
        let win = try window(of: pid, named: selector)
        guard let bounds = frame(of: win) else { throw ComputerUseError.failed("Unknown window bounds.") }
        let hit: AXUIElement?
        var point: CGPoint?
        if let ref = action.ref {
            hit = try element(ref, pid: pid)
        } else {
            guard let xy = action.point, let screen = ComputerImageGeometry(windowFrame: bounds).screenPoint(forImagePoint: xy) else {
                throw ComputerUseError.invalid("Click is outside the window.")
            }
            point = screen
            hit = actionableElement(at: screen, pid: pid)
        }
        if let hit {
            try validate(hit, in: win)
            let node = describe(hit)
            guard !node.isSecure, !["AXMenuButton","AXPopUpButton","AXMenuBarItem","AXComboBox"].contains(node.role) else {
                throw ComputerUseError.refused("Protected control or pop-up. Use set_value or a direct menu path.")
            }
            let label = node.name ?? node.roleName
            if BackgroundPolicy.sensitive(label) || (node.name == nil && node.role == "AXButton") {
                try BackgroundPolicy.requireApproval(label, pid: pid, context: title(of: win) + (action.ref ?? "") + String(CFHash(hit)))
            }
            if point == nil, let rect = frame(of: hit), !rect.isEmpty { point = CGPoint(x: rect.midX, y: rect.midY) }
            if let point { ControlScope.indicate?(point, false) }
            let row = ["AXRow", "AXCell", "AXOutlineRow"].contains(node.role)
            let toggle = ["AXCheckBox","AXSwitch","AXToggle"].contains(node.role)
            let expected = toggle && (attribute(hit, kAXValueAttribute) as NSNumber?)?.boolValue == true ? "0" : "1"
            try BackgroundPolicy.check(pid)
            var sent = try dispatch(action.kind == .doubleClick ? "AXOpen" : kAXPressAction, hit)
            if !sent && row && action.kind == .click {
                let status = AXUIElementSetAttributeValue(hit, kAXSelectedAttribute as CFString, kCFBooleanTrue)
                guard status == .success else { throw ComputerUseError.failed("Row selection unconfirmed.") }
                sent = true
            }
            if sent {
                if action.kind == .click && (row || toggle || ["AXRadioButton","AXTab"].contains(node.role)) {
                    let key = row || node.role == "AXTab" ? kAXSelectedAttribute : kAXValueAttribute
                    if try await observe(hit, key, equals: expected) { return Result(.verified, "Verified: \(label).", node.name) }
                }
                return Result(.unconfirmed, "Unconfirmed: AX accepted \(label). Check the window before retrying.", node.name)
            }
        }
        guard let point, bounds.contains(point),
              let id = try await windowInfo(AppTarget(pid: pid, name: appName, bundleId: nil), window: selector).windowID,
              CFEqual(win, try window(of: pid, named: selector)), frame(of: win) == bounds else {
            throw ComputerUseError.refused("No unique live window at this position.")
        }
        try BackgroundPolicy.requireApproval("Click (\(Int(point.x)), \(Int(point.y)))", pid: pid, context: String(id))
        try BackgroundPolicy.check(pid)
        ControlScope.indicate?(point, false)
        postClick(action.kind, at: point, pid: pid, windowID: id)
        return Result(.unconfirmed, "Unconfirmed: window event sent. Check with computer_snapshot.", nil)
    }

    /// The element of the app at a screen point, or its nearest ancestor a person would click.
    private func actionableElement(at point: CGPoint, pid: pid_t) -> AXUIElement? {
        var hit: AXUIElement?
        guard AXUIElementCopyElementAtPosition(appElement(pid), Float(point.x), Float(point.y), &hit) == .success,
              var element = hit else { return nil }
        for _ in 0..<3 {
            let role: String = attribute(element, kAXRoleAttribute) ?? ""
            if ComputerNode.actionableRoles.contains(role) { return element }
            guard let parent: AXUIElement = attribute(element, kAXParentAttribute) else { return nil }
            element = parent
        }
        return nil
    }

    private func scroll(_ action: ComputerAction, pid: pid_t, window selector: String?) async throws -> Result {
        let info = try await windowInfo(AppTarget(pid: pid, name: "", bundleId: nil), window: selector)
        var point = CGPoint(x: info.frame.midX, y: info.frame.midY)
        if let ref = action.ref {
            let e = try element(ref, pid: pid)
            try validate(e, in: window(of: pid, named: selector))
            guard let rect = frame(of: e) else { throw ComputerUseError.failed("Missing scroll target.") }
            point = CGPoint(x: rect.midX, y: rect.midY)
        } else if let image = action.point {
            guard let screen = ComputerImageGeometry(windowFrame: info.frame).screenPoint(forImagePoint: image) else {
                throw ComputerUseError.invalid("Scroll is outside the window.")
            }
            point = screen
        }
        let lines = Int32(action.amount)
        let (vertical, horizontal): (Int32, Int32) = switch action.direction ?? .down {
        case .down: (-lines, 0)
        case .up: (lines, 0)
        case .left: (0, lines)
        case .right: (0, -lines)
        }
        guard let event = CGEvent(scrollWheelEvent2Source: source, units: .line, wheelCount: 2, wheel1: vertical, wheel2: horizontal, wheel3: 0) else {
            throw ComputerUseError.failed("Could not create the scroll event.")
        }
        event.location = point
        guard let id = info.windowID, info.frame.contains(point),
              frame(of: try window(of: pid, named: selector)) == info.frame else {
            throw ComputerUseError.refused("Cannot safely address this scroll.")
        }
        try BackgroundPolicy.check(pid)
        address(event, to: id)
        event.postToPid(pid)
        return Result(.unconfirmed, "Unconfirmed: requested scroll \(action.direction?.rawValue ?? "down") \(action.amount) lines.", nil)
    }

    private func type(_ text: String, ref: String?, pid: pid_t, window selector: String?) async throws -> Result {
        try refuseSecureFocus(pid: pid)
        guard let element = try ref.map({ try self.element($0, pid: pid) }) ?? focusedText(pid: pid) else {
            throw ComputerUseError.refused("No editable target. Use a text field ref.")
        }
        try validate(element, in: window(of: pid, named: selector))
        let node = describe(element)
        guard !node.isSecure else { throw ComputerUseError.refused("Password field.") }
        indicate(element, typing: true)
        let before: String? = attribute(element, kAXValueAttribute)
        let range = selection(of: element)
        try BackgroundPolicy.check(pid)
        let status = AXUIElementSetAttributeValue(element, kAXSelectedTextAttribute as CFString, text as CFString)
        if status == .success {
            if let before, let range, range.location >= 0, range.length >= 0,
               range.location <= before.utf16.count, range.length <= before.utf16.count - range.location {
                let expected = (before as NSString).replacingCharacters(in: NSRange(location: range.location, length: range.length), with: text)
                if try await observe(element, kAXValueAttribute, equals: expected) { return Result(.verified, "Verified text insertion.", node.name) }
            }
            return Result(.unconfirmed, "Unconfirmed: insertion accepted. Check the text before retrying.", node.name)
        }
        guard status == .attributeUnsupported || status == .notImplemented,
              let focused: AXUIElement = attribute(appElement(pid), kAXFocusedUIElementAttribute), CFEqual(focused, element) else {
            throw ComputerUseError.failed("Cannot verify insertion. Read the field before retrying.")
        }
        try BackgroundPolicy.check(pid)
        postText(text, pid: pid)
        return Result(.unconfirmed, "Unconfirmed: sent text to focused field.", nil)
    }

    // MARK: Editing without the keyboard or the clipboard

    /// The focused element when it holds editable text (it has a selection range).
    private func focusedText(pid: pid_t) -> AXUIElement? {
        guard let focused: AXUIElement = attribute(appElement(pid), kAXFocusedUIElementAttribute),
              selection(of: focused) != nil else { return nil }
        return focused
    }

    private func selection(of element: AXUIElement) -> CFRange? {
        guard let value: AXValue = attribute(element, kAXSelectedTextRangeAttribute) else { return nil }
        var range = CFRange()
        return AXValueGetValue(value, .cfRange, &range) ? range : nil
    }

    private func select(_ range: CFRange, in element: AXUIElement) -> Bool {
        var range = range
        guard let value = AXValueCreate(.cfRange, &range) else { return false }
        return AXUIElementSetAttributeValue(element, kAXSelectedTextRangeAttribute as CFString, value) == .success
    }

    /// Replaces the selection (or inserts at the caret); true when the value changed.
    private func insert(_ text: String, into element: AXUIElement) -> Bool {
        let before: String? = attribute(element, kAXValueAttribute)
        guard AXUIElementSetAttributeValue(element, kAXSelectedTextAttribute as CFString, text as CFString) == .success else { return false }
        let after: String? = attribute(element, kAXValueAttribute)
        return before == nil ? true : after != before
    }

    /// Copy (or cut) the selected text for the model; the user's clipboard is never touched.
    private func copy(cut: Bool, pid: pid_t, appName: String) throws -> Result {
        try refuseSecureFocus(pid: pid)
        guard let focused = focusedText(pid: pid) else {
            throw ComputerUseError.failed("No text field or text area has focus; click one first (or read values with computer_snapshot).")
        }
        let text: String = attribute(focused, kAXSelectedTextAttribute) ?? ""
        guard !text.isEmpty else { throw ComputerUseError.failed("Nothing is selected in the focused \(describe(focused).roleName).") }
        if cut, !insert("", into: focused) {
            throw ComputerUseError.failed("The app did not let the selection be removed.")
        }
        let verb = cut ? "Cut" : "Copied"
        return Result(.accepted, "\(verb) \((text as NSString).length) characters (the user's clipboard was not used; insert them with type):\n"
                + ComputerUseRules.wrap(app: appName, text: text), nil)
    }

    /// Editing keys done through Accessibility on the focused text: nil when the chord is not
    /// one of them or nothing editable has focus.
    private func edit(_ chord: KeyChord, pid: pid_t, appName: String) throws -> Result? {
        let modifiers = chord.flags.intersection([.maskCommand, .maskShift, .maskAlternate, .maskControl])
        if modifiers == .maskCommand, chord.character == "v" {
            throw ComputerUseError.invalid("D1V does not use the user's clipboard. Insert the text with type (at the caret) or set_value.")
        }
        guard let focused = focusedText(pid: pid), let range = selection(of: focused) else { return nil }
        let role = describe(focused).roleName
        let length = ((attribute(focused, kAXValueAttribute) as String?).map { ($0 as NSString).length }) ?? 0
        let plain = modifiers.isEmpty
        let command = modifiers == .maskCommand
        switch chord.character {
        case "a"? where command:
            guard select(CFRange(location: 0, length: length), in: focused) else { return nil }
            return Result(.accepted, "Selected all the text of the focused \(role).", nil)
        case "c"? where command:
            return try copy(cut: false, pid: pid, appName: appName)
        case "x"? where command:
            return try copy(cut: true, pid: pid, appName: appName)
        case nil:
            break
        default:
            return nil
        }
        switch chord.keyCode {
        case 51 where plain, 117 where plain:
            // Delete the selection, or the character before (⌫) or after (⌦) the caret.
            var target = range
            if range.length == 0 {
                let back = chord.keyCode == 51
                guard back ? range.location > 0 : range.location < length else { return Result(.accepted, "Nothing to delete there.", nil) }
                target = CFRange(location: back ? range.location - 1 : range.location, length: 1)
                guard select(target, in: focused) else { return nil }
            }
            guard insert("", into: focused) else { return nil }
            return Result(.accepted, "Deleted \(target.length) character(s) in the focused \(role).", nil)
        case 123 where plain, 124 where plain:
            // ← / →: collapse the selection, or move the caret by one.
            let left = chord.keyCode == 123
            let location = range.length > 0
                ? (left ? range.location : range.location + range.length)
                : max(0, min(length, range.location + (left ? -1 : 1)))
            guard select(CFRange(location: location, length: 0), in: focused) else { return nil }
            return Result(.accepted, "Moved the caret to \(location).", nil)
        case 126 where command, 125 where command:
            let location = chord.keyCode == 126 ? 0 : length
            guard select(CFRange(location: location, length: 0), in: focused) else { return nil }
            return Result(.accepted, "Moved the caret to the \(location == 0 ? "start" : "end") of the text.", nil)
        case 36 where plain:
            // Return: a new line in a text area; the field's own action elsewhere.
            if describe(focused).role == "AXTextArea" {
                guard insert("\n", into: focused) else { return nil }
                return Result(.accepted, "Inserted a new line.", nil)
            }
            guard perform("AXConfirm", on: focused) else { return nil }
            return Result(.accepted, "Confirmed the focused \(role).", nil)
        default:
            return nil
        }

    }

    private func chooseMenu(_ path: [String], pid: pid_t) throws -> String {
        guard let bar: AXUIElement = attribute(appElement(pid), kAXMenuBarAttribute) else {
            throw ComputerUseError.failed("The app has no menu bar.")
        }
        var container = bar
        var walked: [String] = []
        for (index, wanted) in path.enumerated() {
            let items: [AXUIElement] = attribute(container, kAXChildrenAttribute) ?? []
            let lowered = wanted.lowercased()
            let titles = items.map { (attribute($0, kAXTitleAttribute) as String?) ?? "" }
            guard let position = titles.firstIndex(where: { $0.lowercased() == lowered })
                    ?? titles.firstIndex(where: { $0.lowercased().hasPrefix(lowered) }) else {
                let available = titles.filter { !$0.isEmpty }.prefix(40).joined(separator: ", ")
                throw ComputerUseError.failed("No menu item “\(wanted)”\(walked.isEmpty ? "" : " in \(walked.joined(separator: " › "))"). Items: \(available).")
            }
            let item = items[position]
            walked.append(titles[position])
            if index == path.count - 1 {
                if (attribute(item, kAXEnabledAttribute) as Bool?) == false {
                    throw ComputerUseError.failed("\(walked.joined(separator: " › ")) is disabled right now.")
                }
                let label = walked.joined(separator: " › ")
                if BackgroundPolicy.sensitive(label) {
                    try BackgroundPolicy.requireApproval(label, pid: pid, context: title(of: item))
                }
                try BackgroundPolicy.check(pid)
                guard perform(kAXPressAction, on: item) else { throw ComputerUseError.failed("\(walked.joined(separator: " › ")) did not respond.") }
                return "Chose \(walked.joined(separator: " › "))."
            }
            // A menu bar item or submenu item holds its menu as the only child; read it without opening it.
            guard let menu = (attribute(item, kAXChildrenAttribute) as [AXUIElement]?)?.first else {
                throw ComputerUseError.failed("\(walked.joined(separator: " › ")) has no submenu.")
            }
            container = menu
        }
        throw ComputerUseError.invalid("Empty menu path.")
    }

    /// Menu items by shortcut, per app, read once in a while (menus rarely change).
    private var shortcutCache: [pid_t: (at: ContinuousClock.Instant, items: [String: (element: AXUIElement, path: String)])] = [:]

    private static let menuAttributes = [
        kAXTitleAttribute, kAXMenuItemCmdCharAttribute, kAXMenuItemCmdModifiersAttribute, kAXChildrenAttribute, kAXEnabledAttribute,
    ] as CFArray

    /// "cmd+shift+n" → key "N|1": the shortcut's character and its AX modifier mask
    /// (shift 1, option 2, control 4; 8 would mean "no command").
    private static func shortcutKey(character: String, modifiers: Int) -> String {
        "\(character.uppercased())|\(modifiers & 0b111)"
    }

    private func menuItem(for chord: KeyChord, pid: pid_t) -> (element: AXUIElement, path: String)? {
        guard let character = chord.character else { return nil }
        var mask = 0
        if chord.flags.contains(.maskShift) { mask |= 1 }
        if chord.flags.contains(.maskAlternate) { mask |= 2 }
        if chord.flags.contains(.maskControl) { mask |= 4 }
        let key = Self.shortcutKey(character: character, modifiers: mask)
        if let cached = shortcutCache[pid], ContinuousClock.now - cached.at < .seconds(20) {
            return cached.items[key]
        }
        var items: [String: (element: AXUIElement, path: String)] = [:]
        if let bar: AXUIElement = attribute(appElement(pid), kAXMenuBarAttribute) {
            collectShortcuts(in: bar, path: [], depth: 0, into: &items)
        }
        shortcutCache[pid] = (.now, items)
        return items[key]
    }

    private func collectShortcuts(in container: AXUIElement, path: [String], depth: Int,
                                  into items: inout [String: (element: AXUIElement, path: String)]) {
        guard depth < 6, let children: [AXUIElement] = attribute(container, kAXChildrenAttribute) else { return }
        for child in children {
            var raw: CFArray?
            guard AXUIElementCopyMultipleAttributeValues(child, Self.menuAttributes, AXCopyMultipleAttributeOptions(rawValue: 0), &raw) == .success,
                  let values = raw as? [AnyObject], values.count == 5 else { continue }
            let title = Self.string(values[0]) ?? ""
            let here = title.isEmpty ? path : path + [title]
            // Not filtered on "enabled": a background app's menus keep the state of their last
            // validation, which often says disabled for items that work.
            if let character = Self.string(values[1]), !character.isEmpty {
                let modifiers = (values[2] as? NSNumber)?.intValue ?? 0
                if modifiers & 8 == 0 {
                    let key = Self.shortcutKey(character: character, modifiers: modifiers)
                    if items[key] == nil { items[key] = (child, here.joined(separator: " › ")) }
                }
            }
            if let grandchildren = values[3] as? [AXUIElement], !grandchildren.isEmpty {
                // A menu bar item or a submenu item holds its menu as a child.
                collectShortcuts(in: child, path: here, depth: depth + 1, into: &items)
            }
        }
    }

    // MARK: Events

    private func address(_ event: CGEvent, to windowID: CGWindowID) {
        event.setIntegerValueField(.mouseEventWindowUnderMousePointer, value: Int64(windowID))
        event.setIntegerValueField(.mouseEventWindowUnderMousePointerThatCanHandleThisEvent, value: Int64(windowID))
    }

    private func postClick(_ kind: ComputerAction.Kind, at point: CGPoint, pid: pid_t, windowID: CGWindowID) {
        let right = kind == .rightClick
        let button: CGMouseButton = right ? .right : .left
        let (down, up): (CGEventType, CGEventType) = right ? (.rightMouseDown, .rightMouseUp) : (.leftMouseDown, .leftMouseUp)
        let clicks = kind == .doubleClick ? 2 : 1
        for state in 1...clicks {
            for type in [down, up] {
                guard let event = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: point, mouseButton: button) else { continue }
                event.setIntegerValueField(.mouseEventClickState, value: Int64(state))
                address(event, to: windowID)
                event.postToPid(pid)
            }
        }
    }

    private func postKey(_ code: CGKeyCode, flags: CGEventFlags, pid: pid_t) {
        for down in [true, false] {
            guard let event = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: down) else { continue }
            event.flags = flags
            event.postToPid(pid)
        }
    }

    private func postText(_ text: String, pid: pid_t) {
        // Unicode strings ride on key events; 16 UTF-16 units per event is the safe size.
        let units = Array(text.utf16)
        var start = 0
        while start < units.count {
            var end = min(start + 16, units.count)
            if end < units.count, UTF16.isLeadSurrogate(units[end - 1]) { end -= 1 }
            let chunk = Array(units[start..<end])
            for down in [true, false] {
                guard let event = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: down) else { continue }
                event.keyboardSetUnicodeString(stringLength: chunk.count, unicodeString: chunk)
                event.postToPid(pid)
            }
            start = end
        }
    }

    private func refuseSecureFocus(pid: pid_t) throws {
        if let focused: AXUIElement = attribute(appElement(pid), kAXFocusedUIElementAttribute), describe(focused).isSecure {
            throw ComputerUseError.refused("The focused field is a password field; the user types passwords themselves.")
        }
    }

    // MARK: Accessibility helpers

    private func requireAccessibility() throws {
        guard Self.hasAccessibility else { throw ComputerUseError.refused(Self.accessibilityMissing) }
    }

    private func perform(_ action: String, on element: AXUIElement) -> Bool {
        AXUIElementPerformAction(element, action as CFString) == .success
    }

    private func describe(_ element: AXUIElement) -> ComputerNode {
        let role: String = attribute(element, kAXRoleAttribute) ?? "AXUnknown"
        var title: String? = attribute(element, kAXTitleAttribute)
        if title?.isEmpty ?? true { title = attribute(element, kAXDescriptionAttribute) }
        return ComputerNode(depth: 0, role: role, subrole: attribute(element, kAXSubroleAttribute),
                            title: title?.isEmpty == true ? nil : title, placeholder: attribute(element, kAXPlaceholderValueAttribute))
    }

    private func attribute<T>(_ element: AXUIElement, _ name: String) -> T? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success, let value else { return nil }
        if T.self == AXUIElement.self || T.self == AXValue.self {
            return value as? T
        }
        return value as? T
    }

    private static func isError(_ value: AnyObject) -> Bool {
        CFGetTypeID(value) == AXValueGetTypeID() && AXValueGetType(value as! AXValue) == .axError
    }

    private static func string(_ value: AnyObject) -> String? {
        isError(value) ? nil : value as? String
    }

    private static func bool(_ value: AnyObject) -> Bool? {
        isError(value) ? nil : (value as? NSNumber)?.boolValue
    }

    private static func valueText(_ value: AnyObject) -> String? {
        if isError(value) { return nil }
        if let text = value as? String { return text }
        if let number = value as? NSNumber { return number.stringValue }
        if let attributed = value as? NSAttributedString { return attributed.string }
        return nil
    }
}
#endif
