#if os(macOS)
import AppKit
import SwiftUI

/// What the voice HUD shows.
@MainActor
@Observable
final class VoiceHUDModel {
    enum Phase: Equatable {
        case listening
        /// The agent is on it.
        case working
        case done
        case failed
        /// Waiting for a tap of the talk key.
        case confirm
    }

    var phase = Phase.listening
    /// What was heard.
    var transcript = ""
    /// What happened or what is asked.
    var message = ""
    var level: Float = 0
    var hotkey = "fn"

    enum Mode: Equatable {
        case dictation, control
        /// Hands-free: stays on until turned off.
        case continuous
    }

    var mode = Mode.control
    /// A click on the pill (only taken in hands-free mode).
    @ObservationIgnored var onClick: (() -> Void)?
}

/// A small pill near the bottom of the screen: the words as they are heard, then what was done.
///
/// It never takes focus or the mouse, so the app being talked to stays in front and keys still
/// go to it.
@MainActor
final class VoiceHUDController {
    let model = VoiceHUDModel()
    private var panel: NSPanel?
    private var hideTask: Task<Void, Never>?
    private var resizeObserver: NSObjectProtocol?

    func show(_ phase: VoiceHUDModel.Phase, transcript: String? = nil, message: String = "", hideAfter: Duration? = nil) {
        hideTask?.cancel()
        hideTask = nil
        if let transcript { model.transcript = transcript }
        model.message = message
        model.phase = phase
        if phase != .listening { model.level = 0 }
        let panel = self.panel ?? makePanel()
        self.panel = panel
        layout(panel)
        // Once more when SwiftUI has measured the new words, or a longer line sits off centre.
        DispatchQueue.main.async { [weak self] in
            guard let self, let panel = self.panel, panel.isVisible else { return }
            self.layout(panel)
        }
        if !panel.isVisible {
            panel.alphaValue = 0
            panel.orderFrontRegardless()
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.12
                panel.animator().alphaValue = 1
            }
        }
        if let hideAfter {
            hideTask = Task { [weak self] in
                try? await Task.sleep(for: hideAfter)
                guard !Task.isCancelled else { return }
                self?.hide()
            }
        }
    }

    func update(transcript: String) {
        guard model.transcript != transcript else { return }
        model.transcript = transcript
        if let panel, panel.isVisible { layout(panel) }
    }

    func hide() {
        hideTask?.cancel()
        hideTask = nil
        guard let panel, panel.isVisible else { return }
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = 0.15
            panel.animator().alphaValue = 0
        }, completionHandler: {
            DispatchQueue.main.async { if panel.alphaValue == 0 { panel.orderOut(nil) } }
        })
    }

    var isVisible: Bool { panel?.isVisible ?? false }

    /// Whether a point on the screen is on the pill.
    func contains(_ point: CGPoint) -> Bool {
        guard let frame else { return false }
        return frame.insetBy(dx: 6, dy: 6).contains(point)
    }

    /// Where the pill is on the screen, while it is shown.
    var frame: CGRect? {
        guard let panel, panel.isVisible else { return nil }
        return panel.frame
    }

    /// Whether the pill takes clicks. Only in hands-free mode, where a click turns it off;
    /// otherwise the mouse goes through it to the app underneath.
    var isInteractive = false {
        didSet { panel?.ignoresMouseEvents = !isInteractive }
    }

    private func makePanel() -> NSPanel {
        let panel = VoiceHUDPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.onClick = { [weak self] in self?.model.onClick?() }
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .statusBar
        panel.ignoresMouseEvents = !isInteractive
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle, .transient]
        // Not in screenshots the agent takes, and not in the user's recordings of other apps.
        panel.sharingType = .none
        let host = NSHostingView(rootView: VoiceHUDView(model: model))
        // Only `layout` sizes the window. Left to itself the hosting view resizes it too, and
        // then the window is neither centred nor where `frame` says it is.
        host.sizingOptions = []
        panel.contentView = host
        // SwiftUI still grows the window when the words get longer; keep it centred.
        resizeObserver = NotificationCenter.default.addObserver(forName: NSWindow.didResizeNotification, object: panel, queue: .main) { [weak self, weak panel] _ in
            DispatchQueue.main.async {
                guard let self, let panel else { return }
                self.centre(panel)
            }
        }
        return panel
    }

    /// Moves the window, at the size it has, to the bottom centre of the screen.
    private func centre(_ panel: NSPanel) {
        let mouse = NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(mouse) }) ?? NSScreen.main ?? NSScreen.screens.first else { return }
        let visible = screen.visibleFrame
        let origin = CGPoint(x: (visible.midX - panel.frame.width / 2).rounded(), y: (visible.minY + 72).rounded())
        if panel.frame.origin != origin { panel.setFrameOrigin(origin) }
    }

    private func layout(_ panel: NSPanel) {
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { $0.frame.contains(mouse) } ?? NSScreen.main ?? NSScreen.screens.first
        guard let screen else { return }
        let fitting = panel.contentView?.fittingSize ?? CGSize(width: 320, height: 44)
        let size = CGSize(width: min(max(fitting.width, 180), 560), height: fitting.height)
        let visible = screen.visibleFrame
        let frame = CGRect(x: visible.midX - size.width / 2, y: visible.minY + 72, width: size.width, height: size.height).integral
        if panel.frame != frame { panel.setFrame(frame, display: true) }
    }
}

/// The pill's window. A click on a window of an app that is not in front is normally spent on
/// bringing it forward and never reaches the view, so the panel takes the click itself.
private final class VoiceHUDPanel: NSPanel {
    var onClick: (() -> Void)?

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .leftMouseDown {
            onClick?()
            return
        }
        super.sendEvent(event)
    }
}

struct VoiceHUDView: View {
    let model: VoiceHUDModel

    var body: some View {
        HStack(spacing: 10) {
            icon
            VStack(alignment: .leading, spacing: 2) {
                if !primary.isEmpty {
                    Text(verbatim: primary)
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(.primary)
                        .lineLimit(2)
                }
                if !secondary.isEmpty {
                    Text(verbatim: secondary)
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }
            .frame(maxWidth: 460, alignment: .leading)
            .fixedSize(horizontal: true, vertical: true)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(.separator, lineWidth: 0.5))
        .padding(8)
    }

    private var primary: String {
        switch model.phase {
        case .listening:
            guard model.transcript.isEmpty else { return model.transcript }
            switch model.mode {
            case .dictation: return String(localized: "Dictating…")
            case .control: return String(localized: "Say a command…")
            case .continuous: return String(localized: "Voice control is on")
            }
        case .working, .confirm: return model.message
        case .done, .failed: return model.message
        }
    }

    private var secondary: String {
        switch model.phase {
        case .listening:
            if model.mode == .continuous { return String(localized: "Tap \(model.hotkey) three times or click here to turn it off") }
            return model.transcript.isEmpty ? String(localized: "Release \(model.hotkey) when you are done") : ""
        case .working: return String(localized: "Press Esc twice to stop")
        case .confirm:
            return model.mode == .continuous ? String(localized: "Say “confirm” or tap \(model.hotkey)") : String(localized: "Tap \(model.hotkey) to confirm")
        case .done, .failed: return model.transcript
        }
    }

    @ViewBuilder private var icon: some View {
        switch model.phase {
        case .listening:
            if model.mode == .dictation {
                Image(systemName: "text.cursor").font(.system(size: 15, weight: .medium)).foregroundStyle(.secondary)
            }
            LevelBars(level: model.level)
        case .working:
            ProgressView().controlSize(.small).frame(width: 22, height: 22)
        case .done:
            Image(systemName: "checkmark.circle.fill").font(.system(size: 18)).foregroundStyle(.green)
        case .failed:
            Image(systemName: "exclamationmark.circle.fill").font(.system(size: 18)).foregroundStyle(.orange)
        case .confirm:
            Image(systemName: "hand.raised.fill").font(.system(size: 17)).foregroundStyle(.orange)
        }
    }
}

/// Four bars that follow the microphone level.
private struct LevelBars: View {
    let level: Float
    private static let weights: [CGFloat] = [0.55, 1, 0.8, 0.45]

    var body: some View {
        HStack(spacing: 2.5) {
            ForEach(0..<4, id: \.self) { index in
                Capsule()
                    .fill(Color.accentColor)
                    .frame(width: 3, height: 5 + 15 * CGFloat(level) * Self.weights[index])
            }
        }
        .frame(width: 22, height: 22)
        .animation(.easeOut(duration: 0.09), value: level)
    }
}
#endif
