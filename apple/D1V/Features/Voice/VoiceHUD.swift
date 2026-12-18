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
    /// The size of the capsule as drawn (its window is larger and does not move).
    var pillSize = CGSize.zero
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
        if !panel.isVisible { place(panel) }
        trackMouse()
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
    }

    func hide() {
        hideTask?.cancel()
        hideTask = nil
        mouseTimer?.invalidate()
        mouseTimer = nil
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
        return frame.insetBy(dx: -2, dy: -2).contains(point)
    }

    /// Where the capsule is on the screen, while it is shown: at the bottom centre of its window.
    var frame: CGRect? {
        guard let panel, panel.isVisible else { return nil }
        let size = model.pillSize == .zero ? CGSize(width: 180, height: 40) : model.pillSize
        return CGRect(x: panel.frame.midX - size.width / 2, y: panel.frame.minY + VoiceHUDView.margin, width: size.width, height: size.height)
    }

    /// Whether the pill takes clicks (to close it) or lets them through to the app underneath.
    private(set) var isInteractive = false {
        didSet { updateMouse() }
    }

    private var mouseTimer: Timer?

    /// The window is larger than the capsule and mostly empty: it takes the mouse only while
    /// the pointer is on the capsule, so clicks beside it still reach what is underneath.
    private func updateMouse() {
        guard let panel else { return }
        let takes = isInteractive && contains(NSEvent.mouseLocation)
        if panel.ignoresMouseEvents == takes { panel.ignoresMouseEvents = !takes }
    }

    private func trackMouse() {
        updateMouse()
        guard mouseTimer == nil else { return }
        let timer = Timer(timeInterval: 0.05, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.updateMouse() }
        }
        RunLoop.main.add(timer, forMode: .common)
        mouseTimer = timer
    }

    private func makePanel() -> NSPanel {
        let panel = VoiceHUDPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = .statusBar
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle, .transient]
        // Shown in screenshots and recordings, so the caption can be captured.
        panel.sharingType = .readOnly
        let host = NSHostingView(rootView: VoiceHUDView(model: model))
        // The window keeps one size for as long as it is shown and the capsule grows inside
        // it. Resizing the window with every word made the capsule jump between two places.
        host.sizingOptions = []
        panel.contentView = host
        return panel
    }

    /// Room for the widest, tallest capsule and its shadow.
    static let windowSize = CGSize(width: 720, height: 150)

    /// Puts the window at the bottom centre of the screen the pointer is on.
    private func place(_ panel: NSPanel) {
        let mouse = NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(mouse) }) ?? NSScreen.main ?? NSScreen.screens.first else { return }
        let visible = screen.visibleFrame
        let size = Self.windowSize
        let frame = CGRect(x: visible.midX - size.width / 2, y: visible.minY + 72 - VoiceHUDView.margin, width: size.width, height: size.height).integral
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
            VoiceCaptionBox(maxWidth: 460, lines: 3, lineSpacing: 2) {
                caption
                    .font(.system(size: 15, weight: .medium))
                    .lineSpacing(2)
                    .multilineTextAlignment(.leading)
            }
            .clipped()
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
        .background(GeometryReader { proxy in
            Color.clear.onChange(of: proxy.size, initial: true) { _, size in model.pillSize = size }
        })
        .shadow(color: .black.opacity(0.16), radius: 12, y: 4)
        .padding(VoiceHUDView.margin)
        // The window is fixed; the capsule sits at its bottom centre and grows upward.
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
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
                .lineLimit(2)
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

/// Sizes the caption like a subtitle: as wide as its words up to `maxWidth`, then wrapped, and
/// at most `lines` lines tall. Longer text keeps its lines and shows the last ones, so words
/// already on screen never move sideways and the box never squeezes the text.
private struct VoiceCaptionBox: Layout {
    let maxWidth: CGFloat
    let lines: Int
    let lineSpacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let text = subviews.first else { return .zero }
        let oneLine = text.sizeThatFits(.unspecified)
        guard oneLine.width > maxWidth else { return oneLine }
        let wrapped = text.sizeThatFits(ProposedViewSize(width: maxWidth, height: nil))
        let limit = oneLine.height * CGFloat(lines) + lineSpacing * CGFloat(lines - 1)
        return CGSize(width: maxWidth, height: min(wrapped.height, limit))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        // Full height, resting on the bottom: what does not fit leaves through the top.
        subviews.first?.place(at: CGPoint(x: bounds.minX, y: bounds.maxY), anchor: .bottomLeading,
                              proposal: ProposedViewSize(width: bounds.width, height: nil))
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
