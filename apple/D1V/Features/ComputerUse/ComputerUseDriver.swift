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
actor ComputerUseDriver {
    struct AppTarget: Sendable {
        let pid: pid_t
        let name: String
        let bundleId: String?
    }

    struct WindowInfo: Sendable {
        let title: String
        let frame: CGRect
        /// The CoreGraphics window number, once known (for events and the overlay).
        var windowID: CGWindowID?
    }

    /// Refs of the latest snapshots, per app: "e12" → element.
    private var refs: [pid_t: [String: AXUIElement]] = [:]
    private var nextRef = 1
    private var contentCache: (at: ContinuousClock.Instant, content: SCShareableContent)?

    private static let timeBudget: Duration = .milliseconds(2_500)
    private let source = CGEventSource(stateID: .privateState)

    // MARK: Permissions

    nonisolated static var hasAccessibility: Bool { AXIsProcessTrusted() }
    nonisolated static var hasScreenRecording: Bool { CGPreflightScreenCaptureAccess() }

    static let accessibilityMissing = """
        D1V does not have Accessibility permission, which computer use needs. Ask the user to turn on D1V in \
        System Settings › Privacy & Security › Accessibility (D1V Settings › Local Workbench › Computer Use has a \
        button for it), then try again.
        """
    static let screenRecordingMissing = """
        D1V does not have Screen Recording permission, so it cannot take pictures of windows. Use computer_snapshot \
        (the outline does not need it), or ask the user to turn on D1V in System Settings › Privacy & Security › \
        Screen & System Audio Recording.
        """

    // MARK: Apps

    struct AppListing: Sendable {
        let target: AppTarget
        let windows: [String]
        let isHidden: Bool
        let isActive: Bool
    }

    func runningApps() -> [AppListing] {
        NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular && !$0.isTerminated }
            .map { app in
                let target = AppTarget(pid: app.processIdentifier, name: app.localizedName ?? app.bundleIdentifier ?? "App", bundleId: app.bundleIdentifier)
                let windows = Self.hasAccessibility ? axWindows(of: app.processIdentifier).map { title(of: $0) } : []
                return AppListing(target: target, windows: windows, isHidden: app.isHidden, isActive: app.isActive)
            }
    }

    /// A running app by name or bundle id.
    nonisolated static func running(_ name: String) -> AppTarget? {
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
    nonisolated static func installed(_ name: String) -> (name: String, bundleId: String?, url: URL)? {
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

    func launch(_ name: String) async throws -> AppTarget {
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

    func windowInfo(_ target: AppTarget, window selector: String?) async throws -> WindowInfo {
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

    func snapshot(_ target: AppTarget, window selector: String?, query: String?) throws -> (text: String, window: String, frame: CGRect) {
        try requireAccessibility()
        let window = try self.window(of: target.pid, named: selector)
        let windowTitle = title(of: window)
        let frame = frame(of: window) ?? .zero
        var table: [String: AXUIElement] = [:]
        var nodes: [ComputerNode] = []
        var truncated = false
        let deadline = ContinuousClock.now + Self.timeBudget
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
                let ref = "e\(nextRef)"
                nextRef += 1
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
        // The newest snapshot's refs replace the older ones of this app.
        refs[target.pid] = table
        let text = ComputerOutline.format(app: target.name, window: windowTitle, size: frame.size, nodes: nodes, query: query, truncatedAtNodes: truncated)
        return (text, windowTitle, frame)
    }

    private func element(_ ref: String, pid: pid_t) throws -> AXUIElement {
        guard let element = refs[pid]?[ref] else {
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
        return candidates.min { distance($0) < distance($1) }
    }

    /// A JPEG of the window at most `maxImageSide` pixels long, and how it maps to the screen.
    func capture(_ target: AppTarget, window selector: String?, quality: CGFloat = 0.72,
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

    /// Runs one action; returns a line for the model and the name of the element acted on.
    func perform(_ action: ComputerAction, on target: AppTarget, window selector: String?) async throws -> (output: String, targetName: String?) {
        try requireAccessibility()
        switch action.kind {
        case .launch:
            let app = try await launch(target.bundleId ?? target.name)
            return ("\(app.name) is running.", nil)
        case .wait:
            try await Task.sleep(for: .milliseconds(action.milliseconds))
            return ("Waited \(action.milliseconds) ms.", nil)
        case .menu:
            return (try chooseMenu(action.menu, pid: target.pid), action.menu.last)
        case .press:
            guard let chord = action.keys else { throw ComputerUseError.invalid("press needs `keys`.") }
            try refuseSecureFocus(pid: target.pid)
            // Select All goes to the first responder, which an app in the background does not
            // route to; select the focused text through Accessibility instead.
            if chord.character == "a", chord.flags.intersection([.maskCommand, .maskShift, .maskAlternate, .maskControl]) == .maskCommand,
               let focused: AXUIElement = attribute(appElement(target.pid), kAXFocusedUIElementAttribute),
               let text: String = attribute(focused, kAXValueAttribute) {
                var range = CFRange(location: 0, length: (text as NSString).length)
                if let value = AXValueCreate(.cfRange, &range),
                   AXUIElementSetAttributeValue(focused, kAXSelectedTextRangeAttribute as CFString, value) == .success {
                    return ("Selected all the text of the focused \(describe(focused).roleName).", nil)
                }
            }
            // An app in the background does not route shortcuts to its menus; press the menu
            // item that has the shortcut instead, when there is one.
            if chord.flags.contains(.maskCommand), let item = menuItem(for: chord, pid: target.pid) {
                if perform(kAXPressAction, on: item.element) { return ("Pressed \(chord.display) (\(item.path)).", item.path) }
            }
            postKey(chord.keyCode, flags: chord.flags, pid: target.pid)
            return ("Pressed \(chord.display).", nil)
        case .type:
            return try await type(action.text ?? "", ref: action.ref, pid: target.pid)
        case .setValue:
            let element = try element(action.ref ?? "", pid: target.pid)
            let node = describe(element)
            if node.isSecure { throw ComputerUseError.refused("That is a password field; the user types passwords themselves.") }
            let text = action.text ?? ""
            let value: CFTypeRef = Double(text).map { NSNumber(value: $0) } ?? text as CFString
            let result = AXUIElementSetAttributeValue(element, kAXValueAttribute as CFString, value)
            guard result == .success else { throw ComputerUseError.failed("The app did not accept the value (\(result.rawValue)).") }
            return ("Set \(node.roleName) \(node.name.map { "“\($0)” " } ?? "")to “\(ComputerAction.preview(text, limit: 60))”.", node.name)
        case .click, .doubleClick, .rightClick:
            return try await click(action, pid: target.pid, window: selector, appName: target.name)
        case .scroll:
            return try await scroll(action, pid: target.pid, window: selector)
        }
    }

    private func click(_ action: ComputerAction, pid: pid_t, window selector: String?, appName: String) async throws -> (output: String, targetName: String?) {
        if let ref = action.ref {
            let element = try element(ref, pid: pid)
            let node = describe(element)
            let label = "\(node.roleName)\(node.name.map { " “\($0)”" } ?? "")"
            switch action.kind {
            case .click:
                if perform(kAXPressAction, on: element) { return ("Pressed \(label).", node.name) }
                if ["AXRow", "AXCell", "AXOutlineRow"].contains(node.role),
                   AXUIElementSetAttributeValue(element, kAXSelectedAttribute as CFString, kCFBooleanTrue) == .success {
                    return ("Selected \(label).", node.name)
                }
            case .rightClick:
                if perform(kAXShowMenuAction, on: element) { return ("Opened the menu of \(label).", node.name) }
            case .doubleClick:
                if perform("AXOpen", on: element) { return ("Opened \(label).", node.name) }
            default:
                break
            }
            // No accessibility action: an event at the element's center.
            guard let frame = frame(of: element), frame.width > 0 else {
                throw ComputerUseError.failed("\(label) cannot be clicked: it has no action and no position.")
            }
            let windowID = try? await windowInfo(AppTarget(pid: pid, name: appName, bundleId: nil), window: selector).windowID
            postClick(action.kind, at: CGPoint(x: frame.midX, y: frame.midY), pid: pid, windowID: windowID)
            return ("Clicked \(label) at its center.", node.name)
        }
        guard let point = action.point else { throw ComputerUseError.invalid("click needs `ref` or `x`,`y`.") }
        let info = try await windowInfo(AppTarget(pid: pid, name: appName, bundleId: nil), window: selector)
        let geometry = ComputerImageGeometry(windowFrame: info.frame)
        guard let screen = geometry.screenPoint(forImagePoint: point) else {
            throw ComputerUseError.invalid("\(Int(point.x)),\(Int(point.y)) is outside the window (\(Int(geometry.imageSize.width))×\(Int(geometry.imageSize.height)) in screenshot pixels).")
        }
        // An inactive window spends a real click on activating itself, so most controls ignore
        // it. Act on the element under the point through Accessibility when it has an action.
        if let hit = actionableElement(at: screen, pid: pid) {
            let node = describe(hit)
            let label = "\(node.roleName)\(node.name.map { " “\($0)”" } ?? "")"
            let done: Bool
            switch action.kind {
            case .rightClick: done = perform(kAXShowMenuAction, on: hit)
            case .doubleClick: done = perform("AXOpen", on: hit)
            default: done = perform(kAXPressAction, on: hit)
            }
            if done { return ("Pressed \(label) at \(Int(point.x)),\(Int(point.y)).", node.name) }
        }
        postClick(action.kind, at: screen, pid: pid, windowID: info.windowID)
        return ("Clicked at \(Int(point.x)),\(Int(point.y)).", nil)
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

    private func scroll(_ action: ComputerAction, pid: pid_t, window selector: String?) async throws -> (output: String, targetName: String?) {
        let info = try await windowInfo(AppTarget(pid: pid, name: "", bundleId: nil), window: selector)
        var point = CGPoint(x: info.frame.midX, y: info.frame.midY)
        if let ref = action.ref, let frame = frame(of: try element(ref, pid: pid)) {
            point = CGPoint(x: frame.midX, y: frame.midY)
        } else if let image = action.point, let screen = ComputerImageGeometry(windowFrame: info.frame).screenPoint(forImagePoint: image) {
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
        if let windowID = info.windowID { address(event, to: windowID) }
        event.postToPid(pid)
        return ("Scrolled \(action.direction?.rawValue ?? "down") \(action.amount) lines.", nil)
    }

    private func type(_ text: String, ref: String?, pid: pid_t) async throws -> (output: String, targetName: String?) {
        if let ref {
            let element = try element(ref, pid: pid)
            let node = describe(element)
            if node.isSecure { throw ComputerUseError.refused("That is a password field; the user types passwords themselves.") }
            let before: String? = attribute(element, kAXValueAttribute)
            _ = AXUIElementSetAttributeValue(element, kAXFocusedAttribute as CFString, kCFBooleanTrue)
            // Inserting at the caret through Accessibility works while the app is in the background.
            if AXUIElementSetAttributeValue(element, kAXSelectedTextAttribute as CFString, text as CFString) == .success {
                let after: String? = attribute(element, kAXValueAttribute)
                if before == nil || after != before {
                    return ("Typed “\(ComputerAction.preview(text, limit: 60))” into \(node.roleName)\(node.name.map { " “\($0)”" } ?? "").", node.name)
                }
            }
            // Some apps ignore it: type the characters, now that the element has focus.
        }
        try refuseSecureFocus(pid: pid)
        postText(text, pid: pid)
        return ("Typed “\(ComputerAction.preview(text, limit: 60))”.", nil)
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

    private func postClick(_ kind: ComputerAction.Kind, at point: CGPoint, pid: pid_t, windowID: CGWindowID?) {
        let right = kind == .rightClick
        let button: CGMouseButton = right ? .right : .left
        let (down, up): (CGEventType, CGEventType) = right ? (.rightMouseDown, .rightMouseUp) : (.leftMouseDown, .leftMouseUp)
        let clicks = kind == .doubleClick ? 2 : 1
        for state in 1...clicks {
            for type in [down, up] {
                guard let event = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: point, mouseButton: button) else { continue }
                event.setIntegerValueField(.mouseEventClickState, value: Int64(state))
                if let windowID { address(event, to: windowID) }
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
