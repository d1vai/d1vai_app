#if os(macOS)
import AppKit
import ApplicationServices
import AudioToolbox
import CoreAudio

/// Runs the steps of a voice command on the app in front.
///
/// Unlike agent computer use, which works in background windows, the user is at the Mac and
/// talking about what is in front of them, so keys go to the frontmost app as if typed.
/// Everything is local: key events, Accessibility, CoreAudio. A step takes a few milliseconds.
@MainActor
final class VoiceActionExecutor {
    enum Failure: Error, Equatable {
        /// The control named in "click …" was not found: worth handing to the agent.
        case notFound(String)
        case refused(String)
        case failed(String)

        var message: String {
            switch self {
            case .notFound(let label): return String(localized: "No “\(label)” in this window")
            case .refused(let reason), .failed(let reason): return reason
            }
        }
    }

    private let source = CGEventSource(stateID: .hidSystemState)

    /// Runs one step and returns the line for the HUD.
    func run(_ step: VoiceStep) async throws -> String {
        switch step {
        case .openApp(let app):
            try await open(app)
            return String(localized: "Opened \(app.name)")
        case .quitApp(let app):
            let running = NSWorkspace.shared.runningApplications.filter {
                !$0.isTerminated && (app.bundleId != nil ? $0.bundleIdentifier == app.bundleId : $0.bundleURL?.path == app.path)
            }
            guard !running.isEmpty else { return String(localized: "\(app.name) is not running") }
            running.forEach { $0.terminate() }
            return String(localized: "Quit \(app.name)")
        case .openURL(let url):
            guard NSWorkspace.shared.open(url) else { throw Failure.failed(String(localized: "Could not open \(url.absoluteString)")) }
            return String(localized: "Opened \(url.host ?? url.absoluteString)")
        case .key(let chord, let name):
            try requireAccessibility()
            guard let keys = try? KeyChord(chord) else { throw Failure.failed("Unknown key \(chord)") }
            post(keys)
            return "\(NSLocalizedString(name, comment: "")) \(keys.display)"
        case .scroll(let direction, let amount):
            try requireAccessibility()
            scroll(direction, amount: amount)
            return direction == .down || direction == .right ? String(localized: "Scrolled down") : String(localized: "Scrolled up")
        case .type(let text):
            try requireAccessibility()
            try await type(text)
            return String(localized: "Typed “\(ComputerAction.preview(text, limit: 40))”")
        case .click(let label):
            try requireAccessibility()
            let name = try await click(label)
            return String(localized: "Clicked “\(name)”")
        case .volume(let change):
            return volume(change)
        case .media(let key):
            switch key {
            case .playPause: postMediaKey(16); return String(localized: "Play/Pause")
            case .next: postMediaKey(17); return String(localized: "Next track")
            case .previous: postMediaKey(18); return String(localized: "Previous track")
            }
        case .brightness(let change):
            postMediaKey(change == .up ? 2 : 3)
            postMediaKey(change == .up ? 2 : 3)
            return change == .up ? String(localized: "Brighter") : String(localized: "Dimmer")
        case .stopAgent:
            return String(localized: "Stopped")
        }
    }

    private static var askedForAccessibility = false

    /// Whether D1V may press keys in other apps. The first time it may not, macOS shows its
    /// own request with a button to the setting (and lists D1V there, so it is one switch).
    @discardableResult
    static func accessibilityAllowed() -> Bool {
        if AXIsProcessTrusted() { return true }
        if !askedForAccessibility {
            askedForAccessibility = true
            let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
            _ = AXIsProcessTrustedWithOptions(options)
        }
        return false
    }

    private func requireAccessibility() throws {
        guard Self.accessibilityAllowed() else {
            throw Failure.refused(String(localized: "Allow D1V in System Settings › Privacy & Security › Accessibility"))
        }
    }

    // MARK: Apps

    private func open(_ app: VoiceApp) async throws {
        if let bundleId = app.bundleId,
           let running = NSRunningApplication.runningApplications(withBundleIdentifier: bundleId).first(where: { !$0.isTerminated }),
           !running.isHidden, Self.hasWindow(pid: running.processIdentifier) {
            // Already running with a window: bringing it forward is instant.
            if await bringForward(running) { return }
        }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        let opened: NSRunningApplication
        do {
            opened = try await NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: app.path), configuration: configuration)
        } catch {
            throw Failure.failed(String(localized: "Could not open \(app.name)"))
        }
        _ = await bringForward(opened)
    }

    /// Makes `app` the frontmost app. D1V is in the background when the user talks, and macOS
    /// does not let a background app activate another one by asking nicely; with the
    /// Accessibility permission the app can be told to come forward itself.
    private func bringForward(_ app: NSRunningApplication) async -> Bool {
        app.activate(options: [.activateAllWindows])
        for attempt in 0..<12 {
            if app.isActive { return true }
            if AXIsProcessTrusted() {
                let element = AXUIElementCreateApplication(app.processIdentifier)
                AXUIElementSetMessagingTimeout(element, 0.4)
                AXUIElementSetAttributeValue(element, kAXFrontmostAttribute as CFString, kCFBooleanTrue)
            } else if attempt == 0 {
                app.activate(options: [.activateAllWindows, .activateIgnoringOtherApps])
            }
            try? await Task.sleep(for: .milliseconds(40))
        }
        return app.isActive
    }

    nonisolated static func hasWindow(pid: pid_t) -> Bool {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.4)
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &value) == .success, let windows = value as? [AXUIElement] else {
            // Without Accessibility, assume it has one.
            return !AXIsProcessTrusted()
        }
        return !windows.isEmpty
    }

    // MARK: Keys

    private func post(_ chord: KeyChord) {
        for down in [true, false] {
            guard let event = CGEvent(keyboardEventSource: source, virtualKey: chord.keyCode, keyDown: down) else { continue }
            // Exactly the chord's modifiers: the talk key may still read as held.
            event.flags = chord.flags
            event.post(tap: .cghidEventTap)
        }
    }

    /// A media or brightness key (NX_KEYTYPE_*), as the keyboard's own key sends it.
    private func postMediaKey(_ key: Int) {
        for down in [true, false] {
            let flags = NSEvent.ModifierFlags(rawValue: down ? 0xA00 : 0xB00)
            let data = (key << 16) | ((down ? 0xA : 0xB) << 8)
            let event = NSEvent.otherEvent(with: .systemDefined, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0, context: nil,
                                           subtype: 8, data1: data, data2: -1)
            event?.cgEvent?.post(tap: .cghidEventTap)
        }
    }

    // MARK: Scroll

    private func scroll(_ direction: VoiceStep.Direction, amount: Int) {
        let lines = Int32(amount)
        let (vertical, horizontal): (Int32, Int32) = switch direction {
        case .down: (-lines, 0)
        case .up: (lines, 0)
        case .left: (0, lines)
        case .right: (0, -lines)
        }
        guard let event = CGEvent(scrollWheelEvent2Source: source, units: .line, wheelCount: 2, wheel1: vertical, wheel2: horizontal, wheel3: 0) else { return }
        // Scroll the window in front, wherever the pointer is.
        if let app = NSWorkspace.shared.frontmostApplication, let frame = Self.focusedWindowFrame(pid: app.processIdentifier) {
            event.location = CGPoint(x: frame.midX, y: frame.midY)
            event.postToPid(app.processIdentifier)
        } else {
            event.post(tap: .cghidEventTap)
        }
    }

    // MARK: Typing

    /// Pastes `text` where the cursor is: the text goes to the clipboard, ⌘V is pressed, and what
    /// the clipboard held before comes back. One step for the app, whatever the input method,
    /// and a single undo.
    ///
    /// With `waitsForClipboard` off it returns as soon as the key is pressed and puts the old
    /// clipboard back a moment later on its own: a dictation is done when the words are in.
    func paste(_ text: String, waitsForClipboard: Bool = true) async throws {
        try requireAccessibility()
        let system = AXUIElementCreateSystemWide()
        var focusedValue: CFTypeRef?
        AXUIElementCopyAttributeValue(system, kAXFocusedUIElementAttribute as CFString, &focusedValue)
        if let focusedValue, CFGetTypeID(focusedValue) == AXUIElementGetTypeID(),
           Self.string(focusedValue as! AXUIElement, kAXSubroleAttribute) == "AXSecureTextField" {
            throw Failure.refused(String(localized: "That is a password field; type passwords yourself"))
        }
        let pasteboard = NSPasteboard.general
        let saved: [[(NSPasteboard.PasteboardType, Data)]] = (pasteboard.pasteboardItems ?? []).map { item in
            item.types.compactMap { type in item.data(forType: type).map { (type, $0) } }
        }
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
        let mine = pasteboard.changeCount
        guard let chord = try? KeyChord("cmd+v") else { throw Failure.failed("Unknown key cmd+v") }
        post(chord)
        // The app reads the clipboard when it handles the key; then the old contents return,
        // unless something else has been copied meanwhile.
        let restore = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(450))
            guard pasteboard.changeCount == mine else { return }
            pasteboard.clearContents()
            let items = saved.map { entries -> NSPasteboardItem in
                let item = NSPasteboardItem()
                for (type, data) in entries { item.setData(data, forType: type) }
                return item
            }
            if !items.isEmpty { pasteboard.writeObjects(items) }
        }
        if waitsForClipboard { await restore.value }
    }

    private func type(_ text: String) async throws {
        let system = AXUIElementCreateSystemWide()
        var focusedValue: CFTypeRef?
        AXUIElementCopyAttributeValue(system, kAXFocusedUIElementAttribute as CFString, &focusedValue)
        if let focusedValue, CFGetTypeID(focusedValue) == AXUIElementGetTypeID() {
            let focused = focusedValue as! AXUIElement
            if Self.string(focused, kAXSubroleAttribute) == "AXSecureTextField" {
                throw Failure.refused(String(localized: "That is a password field; type passwords yourself"))
            }
            // Inserting at the caret through Accessibility is instant and independent of the
            // input method; apps that do not take it get key events.
            var settable = DarwinBoolean(false)
            if AXUIElementIsAttributeSettable(focused, kAXSelectedTextAttribute as CFString, &settable) == .success, settable.boolValue,
               let before = Self.string(focused, kAXValueAttribute),
               AXUIElementSetAttributeValue(focused, kAXSelectedTextAttribute as CFString, text as CFString) == .success,
               let after = Self.string(focused, kAXValueAttribute), after != before {
                return
            }
        }
        // One character per key event: apps that read keys one at a time (Calculator, games,
        // terminals) take only the first character of a longer string.
        for (offset, character) in text.enumerated() {
            let units = Array(String(character).utf16)
            for down in [true, false] {
                guard let event = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: down) else { continue }
                event.flags = []
                event.keyboardSetUnicodeString(stringLength: units.count, unicodeString: units)
                event.post(tap: .cghidEventTap)
            }
            // Let the app drain its queue now and then; long text must not arrive out of order.
            if offset % 24 == 23 { try? await Task.sleep(for: .milliseconds(8)) }
        }
    }

    // MARK: Clicking by name

    /// Presses the control named `label` in the front app's focused window, else in its menus.
    private func click(_ label: String) async throws -> String {
        guard let app = NSWorkspace.shared.frontmostApplication else { throw Failure.notFound(label) }
        let pid = app.processIdentifier
        let names = VoiceCommandRouter.clickNames(for: label)
        let found = await Task.detached(priority: .userInitiated) { () -> VoiceControlFinder.Match? in
            for name in names { if let match = VoiceControlFinder.find(name, pid: pid) { return match } }
            return nil
        }.value
        guard let found else { throw Failure.notFound(label) }
        if AXUIElementPerformAction(found.element, kAXPressAction as CFString) == .success { return found.name }
        if found.isText, AXUIElementSetAttributeValue(found.element, kAXFocusedAttribute as CFString, kCFBooleanTrue) == .success { return found.name }
        // No press action (a web link, a custom view): click its middle, and put the pointer back.
        guard let frame = found.frame else { throw Failure.notFound(label) }
        let point = CGPoint(x: frame.midX, y: frame.midY)
        let back = CGEvent(source: nil)?.location
        for type in [CGEventType.leftMouseDown, .leftMouseUp] {
            CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: point, mouseButton: .left)?.post(tap: .cghidEventTap)
        }
        if let back {
            try? await Task.sleep(for: .milliseconds(60))
            CGWarpMouseCursorPosition(back)
        }
        return found.name
    }

    // MARK: Volume

    private func volume(_ change: VoiceStep.Volume) -> String {
        switch change {
        case .up:
            postMediaKey(0); postMediaKey(0)
            return String(localized: "Volume up")
        case .down:
            postMediaKey(1); postMediaKey(1)
            return String(localized: "Volume down")
        case .mute:
            if !SystemVolume.setMuted(true) { postMediaKey(7) }
            return String(localized: "Muted")
        case .unmute:
            _ = SystemVolume.setMuted(false)
            return String(localized: "Unmuted")
        case .set(let value):
            _ = SystemVolume.setMuted(false)
            guard SystemVolume.set(Float(value) / 100) else { return String(localized: "This output has no volume control") }
            return String(localized: "Volume \(value)%")
        }
    }

    // MARK: Accessibility helpers

    nonisolated static func string(_ element: AXUIElement, _ attribute: String) -> String? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else { return nil }
        return value as? String
    }

    nonisolated static func frame(of element: AXUIElement) -> CGRect? {
        var position: CFTypeRef?
        var size: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXPositionAttribute as CFString, &position) == .success,
              AXUIElementCopyAttributeValue(element, kAXSizeAttribute as CFString, &size) == .success,
              let position, let size, CFGetTypeID(position) == AXValueGetTypeID(), CFGetTypeID(size) == AXValueGetTypeID() else { return nil }
        var origin = CGPoint.zero
        var extent = CGSize.zero
        AXValueGetValue(position as! AXValue, .cgPoint, &origin)
        AXValueGetValue(size as! AXValue, .cgSize, &extent)
        return CGRect(origin: origin, size: extent)
    }

    nonisolated static func focusedWindow(pid: pid_t) -> AXUIElement? {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.6)
        for attribute in [kAXFocusedWindowAttribute, kAXMainWindowAttribute] {
            var value: CFTypeRef?
            if AXUIElementCopyAttributeValue(app, attribute as CFString, &value) == .success, let value, CFGetTypeID(value) == AXUIElementGetTypeID() {
                return (value as! AXUIElement)
            }
        }
        return nil
    }

    nonisolated static func focusedWindowFrame(pid: pid_t) -> CGRect? {
        focusedWindow(pid: pid).flatMap(frame(of:))
    }
}

/// Finds a control by what it says, in the focused window and then in the menu bar.
///
/// This is how "点击登录" works without a model looking at a screenshot: the window already
/// tells Accessibility what every button is called. Breadth-first with a time and element
/// budget; the best match wins (exact, then prefix, then part of the name).
enum VoiceControlFinder {
    struct Match {
        let element: AXUIElement
        let name: String
        let frame: CGRect?
        let isText: Bool
    }

    static let budget: Duration = .milliseconds(450)
    static let maxElements = 6_000

    private static let pressable: Set<String> = ["AXButton", "AXLink", "AXMenuItem", "AXMenuButton", "AXPopUpButton", "AXCheckBox", "AXRadioButton",
                                                 "AXTab", "AXMenuBarItem", "AXDisclosureTriangle", "AXCell", "AXStaticText", "AXImage", "AXTextField",
                                                 "AXTextArea", "AXComboBox", "AXSearchField", "AXSwitch", "AXToggle"]
    private static let textRoles: Set<String> = ["AXTextField", "AXTextArea", "AXComboBox", "AXSearchField"]
    private static let attributes = [kAXRoleAttribute, kAXTitleAttribute, kAXDescriptionAttribute, kAXValueAttribute, kAXChildrenAttribute,
                                     kAXEnabledAttribute, kAXPlaceholderValueAttribute, kAXHelpAttribute] as CFArray

    static func normal(_ text: String) -> String {
        String(text.lowercased().unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) })
    }

    /// 3 exact, 2 starts with, 1 contains; 0 no match.
    static func score(_ candidate: String, wanted: String) -> Int {
        guard !candidate.isEmpty else { return 0 }
        if candidate == wanted { return 3 }
        if candidate.hasPrefix(wanted) { return 2 }
        if wanted.count >= 2, candidate.contains(wanted), candidate.count <= wanted.count * 4 + 8 { return 1 }
        return 0
    }

    static func find(_ label: String, pid: pid_t) -> Match? {
        let wanted = normal(label)
        guard !wanted.isEmpty else { return nil }
        let deadline = ContinuousClock.now + budget
        var best: (match: Match, score: Int, length: Int)?
        var visited = 0

        func consider(_ element: AXUIElement, values: [AnyObject]) {
            guard let role = values[0] as? String, pressable.contains(role) else { return }
            if let enabled = values[5] as? Bool, !enabled { return }
            // Static text and images only by their exact words: they are everywhere.
            let loose = role != "AXStaticText" && role != "AXImage" && role != "AXCell"
            let names = [values[1] as? String, values[2] as? String, role == "AXStaticText" || role == "AXLink" ? values[3] as? String : nil,
                         values[6] as? String, textRoles.contains(role) ? nil : values[7] as? String].compactMap { $0 }
            for name in names {
                let candidate = normal(name)
                let points = score(candidate, wanted: wanted)
                guard points == 3 || (loose && points > 0) else { continue }
                // Controls beat plain text with the same words.
                let ranked = points * 2 + (loose ? 1 : 0)
                if best == nil || ranked > best!.score || (ranked == best!.score && candidate.count < best!.length) {
                    best = (Match(element: element, name: name, frame: VoiceActionExecutor.frame(of: element), isText: textRoles.contains(role)), ranked, candidate.count)
                }
            }
        }

        func walk(from root: AXUIElement, maxDepth: Int) {
            var queue: [(AXUIElement, Int)] = [(root, 0)]
            var head = 0
            while head < queue.count, visited < maxElements, ContinuousClock.now < deadline {
                let (element, depth) = queue[head]
                head += 1
                visited += 1
                var raw: CFArray?
                guard AXUIElementCopyMultipleAttributeValues(element, attributes, [], &raw) == .success, let values = raw as? [AnyObject], values.count == 8 else { continue }
                consider(element, values: values)
                if best?.score == 7 { return }
                if depth < maxDepth, let children = values[4] as? [AXUIElement] {
                    for child in children { queue.append((child, depth + 1)) }
                }
            }
        }

        if let window = VoiceActionExecutor.focusedWindow(pid: pid) { walk(from: window, maxDepth: 40) }
        if best?.score ?? 0 < 6 {
            let app = AXUIElementCreateApplication(pid)
            var menuBar: CFTypeRef?
            if AXUIElementCopyAttributeValue(app, kAXMenuBarAttribute as CFString, &menuBar) == .success, let menuBar, CFGetTypeID(menuBar) == AXUIElementGetTypeID() {
                walk(from: menuBar as! AXUIElement, maxDepth: 4)
            }
        }
        return best?.match
    }
}

/// The default output device's volume, through CoreAudio.
enum SystemVolume {
    private static func device() -> AudioDeviceID? {
        var id = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice, mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &id) == noErr, id != 0 else { return nil }
        return id
    }

    private static func volumeAddress() -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: kAudioHardwareServiceDeviceProperty_VirtualMainVolume, mScope: kAudioDevicePropertyScopeOutput,
                                   mElement: kAudioObjectPropertyElementMain)
    }

    static func get() -> Float? {
        guard let device = device() else { return nil }
        var address = volumeAddress()
        var value = Float32(0)
        var size = UInt32(MemoryLayout<Float32>.size)
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, &value) == noErr else { return nil }
        return value
    }

    static func set(_ value: Float) -> Bool {
        guard let device = device() else { return false }
        var address = volumeAddress()
        guard AudioObjectHasProperty(device, &address) else { return false }
        var volume = Float32(min(max(value, 0), 1))
        return AudioObjectSetPropertyData(device, &address, 0, nil, UInt32(MemoryLayout<Float32>.size), &volume) == noErr
    }

    static func setMuted(_ muted: Bool) -> Bool {
        guard let device = device() else { return false }
        var address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyMute, mScope: kAudioDevicePropertyScopeOutput, mElement: kAudioObjectPropertyElementMain)
        guard AudioObjectHasProperty(device, &address) else { return false }
        var value = UInt32(muted ? 1 : 0)
        return AudioObjectSetPropertyData(device, &address, 0, nil, UInt32(MemoryLayout<UInt32>.size), &value) == noErr
    }
}
#endif
