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

    private var hotkey = VoiceHotkey.fn
    private var hold = VoiceHoldRecognizer()
    private var escape = VoiceDoubleEscape()
    private var monitors: [Any] = []
    private var timer: Timer?

    var isRunning: Bool { !monitors.isEmpty }

    func start(hotkey: VoiceHotkey) {
        stop()
        self.hotkey = hotkey
        hold = VoiceHoldRecognizer()
        let mask: NSEvent.EventTypeMask = [.flagsChanged, .keyDown, .leftMouseDown, .rightMouseDown]
        if let global = NSEvent.addGlobalMonitorForEvents(matching: mask, handler: { [weak self] event in
            MainActor.assumeIsolated { self?.handle(event) }
        }) {
            monitors.append(global)
        }
        if let local = NSEvent.addLocalMonitorForEvents(matching: mask, handler: { [weak self] event in
            MainActor.assumeIsolated { self?.handle(event) }
            return event
        }) {
            monitors.append(local)
        }
    }

    func stop() {
        monitors.forEach(NSEvent.removeMonitor)
        monitors = []
        timer?.invalidate()
        timer = nil
    }

    private func flag(for hotkey: VoiceHotkey) -> NSEvent.ModifierFlags {
        switch hotkey {
        case .fn: return .function
        case .rightOption: return .option
        case .rightCommand: return .command
        }
    }

    func handle(_ event: NSEvent) {
        let now = event.timestamp
        switch event.type {
        case .flagsChanged:
            if event.keyCode == hotkey.keyCode {
                let down = event.modifierFlags.contains(flag(for: hotkey))
                // Held together with another modifier it is a shortcut, not talking.
                let others = event.modifierFlags.intersection([.command, .option, .control, .shift]).subtracting(flag(for: hotkey))
                if down, !others.isEmpty { return }
                emit(hold.hotkey(down: down, at: now))
                if down { startTimer() } else { timer?.invalidate(); timer = nil }
            } else {
                emit(hold.otherKey())
            }
        case .keyDown:
            emit(hold.otherKey())
            if event.keyCode == 53, !event.isARepeat, escape.escape(at: now) { onDoubleEscape?() }
        case .leftMouseDown, .rightMouseDown:
            // A click while holding is fn-click or a drag, not talking; but only before speech starts
            // would it be surprising, so it is left alone.
            break
        default:
            break
        }
    }

    private func emit(_ output: VoiceHoldRecognizer.Output?) {
        if let output { onOutput?(output) }
    }

    private func startTimer() {
        timer?.invalidate()
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.emit(self.hold.tick(at: ProcessInfo.processInfo.systemUptime))
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }
}
#endif
