#if os(macOS)
import AppKit

/// Watches the keyboard for the talk key, in every app.
///
/// Uses AppKit's global and local event monitors: read-only, nothing is swallowed or re-posted,
/// so typing is never delayed. Global key monitoring needs the Accessibility permission, which
/// voice control needs anyway to act.
@MainActor
final class VoiceHotkeyMonitor {
    var onOutput: ((VoiceHoldRecognizer.Output) -> Void)?
    var onDoubleEscape: (() -> Void)?
    /// Every press of Escape.
    var onEscape: (() -> Void)?

    /// Ends the hold in progress as if another key had been pressed (the pill was closed).
    func cancelHold() {
        emit(hold.otherKey())
        timer?.cancel()
        timer = nil
    }

    /// A left click anywhere, in screen coordinates.
    var onMouseDown: ((CGPoint) -> Void)?
    private var hotkey = VoiceHotkey.fn
    /// The talk key in the settings right now; asked when a candidate key moves.
    var currentHotkey: (() -> VoiceHotkey)?
    var onHotkeyChanged: ((VoiceHotkey) -> Void)?
    private var hold = VoiceHoldRecognizer()
    private var escape = VoiceDoubleEscape()
    private var monitors: [Any] = []
    private var timer: Task<Void, Never>?

    var isRunning: Bool { !monitors.isEmpty }

    /// `listening: false` leaves the keyboard alone, for tests that feed `handle` themselves.
    func start(hotkey: VoiceHotkey, listening: Bool = true) {
        stop()
        self.hotkey = hotkey
        hold = VoiceHoldRecognizer()
        guard listening else { return }
        let mask: NSEvent.EventTypeMask = [.flagsChanged, .keyDown, .leftMouseDown, .rightMouseDown]
        // AppKit calls both monitors on the main thread; the hop keeps that a fact the compiler
        // can see, without `MainActor.assumeIsolated` (which crashed in the optimized build).
        if let global = NSEvent.addGlobalMonitorForEvents(matching: mask, handler: { [weak self] event in
            DispatchQueue.main.async { self?.handle(event) }
        }) {
            monitors.append(global)
        }
        if let local = NSEvent.addLocalMonitorForEvents(matching: mask, handler: { [weak self] event in
            DispatchQueue.main.async { self?.handle(event) }
            return event
        }) {
            monitors.append(local)
        }
    }

    func stop() {
        monitors.forEach(NSEvent.removeMonitor)
        monitors = []
        timer?.cancel()
        timer = nil
    }

    private func flag(for hotkey: VoiceHotkey) -> NSEvent.ModifierFlags {
        switch hotkey {
        case .fn: return .function
        case .rightOption: return .option
        case .rightCommand: return .command
        }
    }

    /// Whether another program posted the event, rather than the keyboard. Tools that remap the
    /// talk key press a modifier of their own right after it (fn → right ⌥); that is not the
    /// user reaching for a shortcut, so it must not end the hold.
    static func isSynthetic(_ event: NSEvent) -> Bool {
        let poster = event.cgEvent?.getIntegerValueField(.eventSourceUnixProcessID) ?? 0
        return poster != 0 && poster != Int64(ProcessInfo.processInfo.processIdentifier)
    }

    func handle(_ event: NSEvent) {
        let now = event.timestamp
        switch event.type {
        case .flagsChanged:
            // The talk key can be changed from outside while this runs (FnRoute gives each voice
            // app its own key by writing the app's preferences): ask when one of the keys moves.
            if VoiceHotkey.allCases.contains(where: { $0.keyCode == event.keyCode }),
               let fresh = currentHotkey?(), fresh != hotkey {
                hotkey = fresh
                timer?.cancel()
                timer = nil
                hold = VoiceHoldRecognizer()
                onHotkeyChanged?(fresh)
            }
            if event.keyCode == hotkey.keyCode {
                let down = event.modifierFlags.contains(flag(for: hotkey))
                // Held together with another modifier it is a shortcut, not talking.
                let others = event.modifierFlags.intersection([.command, .option, .control, .shift]).subtracting(flag(for: hotkey))
                if down, !others.isEmpty { return }
                emit(hold.hotkey(down: down, at: now))
                if down { startTimer() } else { timer?.cancel(); timer = nil }
            } else if event.keyCode != VoiceHotkey.fn.keyCode, !Self.isSynthetic(event) {
                // fn alone is no shortcut. With another talk key, a router such as FnRoute turns
                // the user's fn into that key, and fn going up must not end the hold it began.
                emit(hold.otherKey())
            }
        case .keyDown:
            if !Self.isSynthetic(event) { emit(hold.otherKey()) }
            if event.keyCode == 53, !event.isARepeat {
                onEscape?()
                if escape.escape(at: now) { onDoubleEscape?() }
            }
        case .leftMouseDown, .rightMouseDown:
            // A click while holding is fn-click or a drag, not talking, so the hold is left alone.
            // Where it landed is passed on: a click on the hands-free pill turns it off.
            if event.type == .leftMouseDown { onMouseDown?(NSEvent.mouseLocation) }
        default:
            break
        }
    }

    private func emit(_ output: VoiceHoldRecognizer.Output?) {
        if let output { onOutput?(output) }
    }

    /// Ends a hold that never gets its key-up (a stuck key, or the event was lost).
    private func startTimer() {
        timer?.cancel()
        timer = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled, let self else { return }
                self.emit(self.hold.tick(at: ProcessInfo.processInfo.systemUptime))
                if !self.hold.isHeld { return }
            }
        }
    }
}
#endif
