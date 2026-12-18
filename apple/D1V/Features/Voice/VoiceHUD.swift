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
    /// While listening: the part of `transcript` the recognizer may still change.
    var draft = ""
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
    /// Whether the pill can be closed now (it shows ✕): while listening, working or asking.
    var isClosable: Bool { phase == .listening || phase == .working || phase == .confirm }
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
        if let transcript {
            model.transcript = transcript
            model.draft = ""
        }
        model.message = message
        model.phase = phase
        if phase != .listening { model.level = 0 }
        // While it can be closed it takes the click; otherwise the mouse goes through it.
        isInteractive = model.isClosable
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

    /// The words so far: `draft` is the end of `transcript` that may still change.
    func update(transcript: String, draft: String = "") {
        guard model.transcript != transcript || model.draft != draft else { return }
        model.transcript = transcript
        model.draft = draft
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
        return frame.insetBy(dx: VoiceHUDView.margin - 2, dy: VoiceHUDView.margin - 2).contains(point)
    }

    /// Where the pill is on the screen, while it is shown.
    var frame: CGRect? {
        guard let panel, panel.isVisible else { return nil }
        return panel.frame
    }

    /// Whether the pill takes clicks (to close it) or lets them through to the app underneath.
    private(set) var isInteractive = false {
        didSet { panel?.ignoresMouseEvents = !isInteractive }
    }

    private func makePanel() -> NSPanel {
        let panel = VoiceHUDPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = .statusBar
        panel.ignoresMouseEvents = !isInteractive
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle, .transient]
        // Shown in screenshots and recordings, so the caption can be captured.
        panel.sharingType = .readOnly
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

/// The pill's window. It never becomes key, and swallows the click that closes it (the click
/// is read by the mouse monitor, which sees it whether or not D1V is in front).
private final class VoiceHUDPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .leftMouseDown || event.type == .leftMouseUp { return }
        super.sendEvent(event)
    }
}

/// The pill: a translucent glass capsule with one line that follows the voice, like a subtitle. A small
/// waveform while listening, a tick when done, and a quiet ✕ while there is something to close.
struct VoiceHUDView: View {
    let model: VoiceHUDModel

    private static let shape = RoundedRectangle(cornerRadius: 22, style: .continuous)

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            mark
                .frame(width: 18, height: 18)
            caption
                .font(.system(size: 15, weight: .medium))
                .lineLimit(2)
                // Long dictation keeps its newest words in sight.
                .truncationMode(.head)
                .multilineTextAlignment(.leading)
                .frame(maxWidth: 460, alignment: .leading)
                .fixedSize(horizontal: true, vertical: true)
            if !hint.isEmpty {
                Text(verbatim: hint)
                    .font(.system(size: 12))
                    .foregroundStyle(Color.primary.opacity(0.45))
                    .lineLimit(1)
                    .frame(maxWidth: 260, alignment: .leading)
                    .fixedSize(horizontal: true, vertical: false)
            }
            if model.isClosable {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(Color.primary.opacity(0.5))
                    .frame(width: 18, height: 18)
                    .contentShape(Rectangle())
                    .accessibilityLabel(Text("Close"))
            }
        }
        .padding(.leading, 14)
        .padding(.trailing, model.isClosable ? 10 : 16)
        .padding(.vertical, 10)
        .frame(minHeight: 40)
        .modifier(VoiceGlass(shape: Self.shape))
        .shadow(color: .black.opacity(0.16), radius: 12, y: 4)
        .padding(VoiceHUDView.margin)
    }

    /// Room around the capsule for its shadow.
    static let margin: CGFloat = 20

    /// The words. While listening they come as they are heard: what the recognizer has
    /// settled on in full strength, what it may still change lighter.
    @ViewBuilder private var caption: some View {
        switch model.phase {
        case .listening:
            if model.transcript.isEmpty {
                Text(verbatim: placeholder).foregroundStyle(Color.primary.opacity(0.5))
            } else {
                VoiceCaptionText(settled: String(model.transcript.dropLast(model.draft.count)), draft: model.draft)
            }
        case .working, .confirm, .done, .failed:
            VoiceCaptionText(settled: model.message.isEmpty ? model.transcript : model.message, draft: "")
        }
    }

    private var placeholder: String {
        switch model.mode {
        case .dictation: return String(localized: "Speak to type")
        case .control: return String(localized: "Say a command")
        case .continuous: return String(localized: "Listening")
        }
    }

    private var hint: String {
        switch model.phase {
        case .listening:
            guard model.transcript.isEmpty else { return "" }
            return model.mode == .continuous ? String(localized: "\(model.hotkey) ×3 to stop") : ""
        case .working: return String(localized: "Esc Esc to stop")
        case .confirm:
            return model.mode == .continuous ? String(localized: "say “confirm” or tap \(model.hotkey)") : String(localized: "tap \(model.hotkey) to confirm")
        case .done, .failed: return model.message.isEmpty ? "" : model.transcript
        }
    }

    @ViewBuilder private var mark: some View {
        switch model.phase {
        case .listening:
            VoiceWave(level: model.level)
        case .working:
            ProgressView().controlSize(.small).scaleEffect(0.8)
        case .done:
            Image(systemName: "checkmark").font(.system(size: 12, weight: .semibold)).foregroundStyle(Color.green)
        case .failed:
            Image(systemName: "exclamationmark").font(.system(size: 13, weight: .semibold)).foregroundStyle(Color.orange)
        case .confirm:
            Image(systemName: "questionmark").font(.system(size: 13, weight: .semibold)).foregroundStyle(Color.orange)
        }
    }
}

/// See-through in light and dark: Liquid Glass where the system has it, a thin material before.
private struct VoiceGlass<S: InsettableShape>: ViewModifier {
    let shape: S
    @Environment(\.colorScheme) private var scheme

    func body(content: Content) -> some View {
        if #available(macOS 26, *), scheme == .light {
            content.glassEffect(.regular, in: shape)
        } else {
            // Dark Liquid Glass over a bright window turns grey and loses the white words, so
            // dark uses a thin material under a dark wash: still see-through, always readable.
            content.background {
                ZStack {
                    shape.fill(.ultraThinMaterial)
                    shape.fill(scheme == .dark ? Color.black.opacity(0.38) : Color.white.opacity(0.22))
                    shape.strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.5)
                }
            }
        }
    }
}

/// Four thin bars that rise with the voice; at rest, four dots.
private struct VoiceWave: View {
    let level: Float
    private static let weights: [CGFloat] = [0.5, 1, 0.75, 0.4]

    var body: some View {
        HStack(spacing: 2.5) {
            ForEach(0..<4, id: \.self) { index in
                Capsule()
                    .fill(Color.primary.opacity(0.9))
                    .frame(width: 2.5, height: 2.5 + 13 * CGFloat(min(max(level, 0), 1)) * Self.weights[index])
            }
        }
        .animation(.easeOut(duration: 0.1), value: level)
    }
}

/// A caption that grows without jumping: settled words in full color, the draft after them
/// lighter. When the text changes, what it shares with the text before stays as it is and only
/// the new end fades in.
struct VoiceCaptionText: View {
    let settled: String
    let draft: String

    @State private var unchanged = Int.max
    @State private var version = 0

    private var full: String { settled + draft }

    var body: some View {
        Group {
            if #available(macOS 15, *) {
                text(markFresh: true)
                    .keyframeAnimator(initialValue: 1.0, trigger: version) { content, progress in
                        content.textRenderer(VoiceFadeInRenderer(progress: progress))
                    } keyframes: { _ in
                        MoveKeyframe(0)
                        LinearKeyframe(1, duration: 0.15)
                    }
            } else {
                text(markFresh: false)
            }
        }
        .onChange(of: full) { old, new in
            unchanged = zip(old, new).prefix { $0 == $1 }.count
            version &+= 1
        }
        .accessibilityLabel(Text(verbatim: full))
    }

    private func text(markFresh: Bool) -> Text {
        var pieces: [(String, AnyShapeStyle)] = [(settled, AnyShapeStyle(.primary))]
        if !draft.isEmpty { pieces.append((draft, AnyShapeStyle(.primary.opacity(0.45)))) }
        var remaining = unchanged
        var result = Text(verbatim: "")
        for (piece, style) in pieces {
            let keep = min(max(remaining, 0), piece.count)
            remaining -= piece.count
            let head = String(piece.prefix(keep))
            let tail = String(piece.dropFirst(keep))
            if !head.isEmpty { result = Text("\(result)\(Text(verbatim: head).foregroundStyle(style))") }
            if !tail.isEmpty {
                var fresh = Text(verbatim: tail).foregroundStyle(style)
                if markFresh, #available(macOS 15, *) { fresh = fresh.customAttribute(VoiceFreshText()) }
                result = Text("\(result)\(fresh)")
            }
        }
        return result
    }
}

/// Marks the characters that just changed.
@available(macOS 15, *)
private struct VoiceFreshText: TextAttribute {}

/// Draws fresh characters at `progress` opacity and everything else as usual.
@available(macOS 15, *)
private struct VoiceFadeInRenderer: TextRenderer, Animatable {
    var progress: Double

    var animatableData: Double {
        get { progress }
        set { progress = newValue }
    }

    func draw(layout: Text.Layout, in context: inout GraphicsContext) {
        for line in layout {
            for run in line {
                if run[VoiceFreshText.self] != nil, progress < 1 {
                    var faded = context
                    faded.opacity = progress
                    faded.draw(run)
                } else {
                    context.draw(run)
                }
            }
        }
    }
}
#endif
