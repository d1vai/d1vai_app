#if os(macOS)
import AppKit
import SwiftUI

/// The sign on the window the agent is operating: a soft orange halo around it and a small
/// pill above it with what the agent is doing and a Stop button.
///
/// - Not a live view and not a screen takeover: nothing is mirrored, the cursor and focus stay
///   the user's, and the halo sits right above the target window (ordered relative to it), so
///   windows the user put in front of it cover the halo too.
/// - The halo ignores the mouse; the pill takes clicks without activating D1V.
/// - The pill turns into "✋ Waiting for you" while the session waits for an approval or an
///   answer, the same sign the Chrome tab group uses.
/// - Window positions come from the window server (`CGWindowListCopyWindowInfo`), polled a few
///   times a second only while a run is active.
@MainActor
final class ComputerUseOverlayController {
    var onStop: ((LocalSessionID) -> Void)?
    var onOpen: ((LocalSessionID) -> Void)?

    private final class Pair {
        let halo: NSPanel
        let pill: NSPanel
        let model: PillModel
        init(halo: NSPanel, pill: NSPanel, model: PillModel) {
            self.halo = halo
            self.pill = pill
            self.model = model
        }
    }

    private var pairs: [UUID: Pair] = [:]
    private var runs: [ComputerUseActivityCenter.Run] = []
    private var timer: Timer?

    func sync(_ active: [ComputerUseActivityCenter.Run]) {
        runs = active.filter { $0.windowID != nil }
        let keep = Set(runs.map(\.id))
        for (id, pair) in pairs where !keep.contains(id) {
            pair.halo.orderOut(nil)
            pair.pill.orderOut(nil)
            pairs[id] = nil
        }
        for run in runs where pairs[run.id] == nil {
            pairs[run.id] = makePair(for: run)
        }
        refreshLabels(active)
        layout()
        if runs.isEmpty {
            timer?.invalidate()
            timer = nil
        } else if timer == nil {
            let timer = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.layout() }
            }
            RunLoop.main.add(timer, forMode: .common)
            self.timer = timer
        }
    }

    func refreshLabels(_ active: [ComputerUseActivityCenter.Run]) {
        for run in active {
            guard let model = pairs[run.id]?.model else { continue }
            if model.label != run.label { model.label = run.label }
            if model.waiting != run.isWaiting { model.waiting = run.isWaiting }
            if model.confirmation != run.confirmation { model.confirmation = run.confirmation }
        }
    }

    func indicate(_ id: UUID, _ point: CGPoint, _ typing: Bool) {
        guard let pair = pairs[id], pair.halo.isVisible else { return }
        let height = NSScreen.screens.first?.frame.height ?? 0
        let local = pair.halo.convertPoint(fromScreen: CGPoint(x: point.x, y: height - point.y))
        guard local.x >= 0, local.y >= 0, local.x < pair.halo.frame.width, local.y < pair.halo.frame.height else { return }
        pair.model.marker = Marker(position: CGPoint(x: local.x, y: pair.halo.frame.height - local.y), typing: typing)
    }

    // MARK: Layout

    private func layout() {
        for run in runs {
            guard let pair = pairs[run.id], let windowID = run.windowID else { continue }
            guard let bounds = Self.onScreenBounds(of: windowID) else {
                pair.halo.orderOut(nil)
                pair.pill.orderOut(nil)
                continue
            }
            let frame = Self.cocoaRect(bounds)
            let inset: CGFloat = -HaloView.spread
            let haloFrame = frame.insetBy(dx: inset, dy: inset)
            if pair.halo.frame != haloFrame { pair.halo.setFrame(haloFrame, display: true) }
            let size = pair.pill.contentView?.fittingSize ?? CGSize(width: 260, height: 30)
            // Above the window's top edge when there is room, else just inside it.
            let screen = NSScreen.screens.first { $0.frame.intersects(frame) }?.visibleFrame ?? frame
            var origin = CGPoint(x: frame.midX - size.width / 2, y: frame.maxY + 6)
            if origin.y + size.height > screen.maxY { origin.y = frame.maxY - size.height - 34 }
            let pillFrame = CGRect(origin: origin, size: size).integral
            if pair.pill.frame != pillFrame { pair.pill.setFrame(pillFrame, display: true) }
            // Right above the target window, below whatever covers it.
            pair.halo.order(.above, relativeTo: Int(windowID))
            pair.pill.order(.above, relativeTo: Int(windowID))
        }
    }

    /// The window's bounds in global top-left coordinates, nil when it is not on screen.
    static func onScreenBounds(of windowID: CGWindowID) -> CGRect? {
        guard let info = (CGWindowListCopyWindowInfo([.optionIncludingWindow], windowID) as? [[String: Any]])?.first,
              (info[kCGWindowIsOnscreen as String] as? Bool) == true,
              let dictionary = info[kCGWindowBounds as String] as? NSDictionary,
              let bounds = CGRect(dictionaryRepresentation: dictionary), bounds.width > 1 else { return nil }
        return bounds
    }

    /// Global top-left coordinates → AppKit's bottom-left ones.
    static func cocoaRect(_ rect: CGRect) -> CGRect {
        let height = NSScreen.screens.first?.frame.height ?? rect.maxY
        return CGRect(x: rect.minX, y: height - rect.maxY, width: rect.width, height: rect.height)
    }

    // MARK: Panels

    private func makePair(for run: ComputerUseActivityCenter.Run) -> Pair {
        let halo = Self.panel(interactive: false)
        let model = PillModel(sessionId: run.sessionId, appName: run.appName, label: run.label, waiting: run.isWaiting)
        halo.contentView = NSHostingView(rootView: HaloView(model: model))
        model.stop = { [weak self] in self?.onStop?(run.sessionId) }
        model.open = { [weak self] in self?.onOpen?(run.sessionId) }
        let pill = Self.panel(interactive: true)
        let hosting = NSHostingView(rootView: PillView(model: model))
        hosting.sizingOptions = [.intrinsicContentSize]
        pill.contentView = hosting
        return Pair(halo: halo, pill: pill, model: model)
    }

    private static func panel(interactive: Bool) -> NSPanel {
        let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = .normal
        panel.ignoresMouseEvents = !interactive
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.becomesKeyOnlyIfNeeded = true
        panel.isExcludedFromWindowsMenu = true
        panel.animationBehavior = .none
        panel.collectionBehavior = [.fullScreenAuxiliary, .ignoresCycle, .transient]
        // Never in D1V's own screenshots of other windows, nor in screen sharing.
        panel.sharingType = .none
        return panel
    }
}

@MainActor
@Observable
final class PillModel {
    let sessionId: LocalSessionID
    let appName: String
    var label: String
    var marker: Marker?
    var waiting: Bool
    var confirmation: ComputerUseActivityCenter.Confirmation?
    @ObservationIgnored var stop: () -> Void = {}
    @ObservationIgnored var open: () -> Void = {}

    init(sessionId: LocalSessionID, appName: String, label: String, waiting: Bool) {
        self.sessionId = sessionId
        self.appName = appName
        self.label = label
        self.waiting = waiting
    }
}

/// Where the agent is acting right now, inside the halo.
struct Marker: Identifiable {
    let id = UUID()
    let position: CGPoint
    let typing: Bool
}

/// The orange halo: a thin line on the window's edge with a soft glow outside it, breathing
/// slowly so it reads as "in progress" without drawing the eye like a blink.
struct HaloView: View {
    let model: PillModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var visible = false
    @State private var position: CGPoint = .zero
    private var tint: Color {
        let palette: [Color] = [.orange, .cyan, .pink, .purple, .mint]
        return palette[Int(model.sessionId.hashValue.magnitude % UInt(palette.count))]
    }
    static let spread: CGFloat = 10
    @State private var breathe = false

    var body: some View {
        // A ring hugging the window's edge, with a soft glow outside it that breathes.
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        ZStack {
            shape
                .stroke(ComputerUseStyle.accent.opacity(breathe ? 0.5 : 0.25), lineWidth: 6)
                .blur(radius: breathe ? 5 : 3)
            shape
                .strokeBorder(ComputerUseStyle.accent.opacity(breathe ? 1 : 0.8), lineWidth: 2.5)
        }
        .padding(Self.spread - 2.5)
        .overlay {
            if let marker = model.marker {
                ZStack {
                    Circle().stroke(tint, lineWidth: 2).frame(width: 32, height: 32)
                        .scaleEffect(visible || reduceMotion ? 1 : 0.45)
                    Image(systemName: marker.typing ? "text.cursor" : "cursorarrow")
                        .font(.system(size: 18, weight: .bold)).foregroundStyle(tint)
                        .shadow(color: .black.opacity(0.65), radius: 2)
                }
                .position(position)
                .opacity(visible ? 1 : 0)
                .task(id: marker.id) {
                    withAnimation(reduceMotion || !visible ? nil : .easeOut(duration: 0.12)) { position = marker.position }
                    withAnimation(reduceMotion ? nil : .easeOut(duration: 0.12)) { visible = true }
                    do { try await Task.sleep(for: .milliseconds(720)) } catch { return }
                    withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) { visible = false }
                }
            }
        }
            .allowsHitTesting(false)
            .onAppear {
                withAnimation(.easeInOut(duration: 1.6).repeatForever(autoreverses: true)) { breathe = true }
            }
    }
}

/// The two answers to a confirmation, on the pill and on the card.
struct ComputerUseConfirmationButtons: View {
    let confirmation: ComputerUseActivityCenter.Confirmation

    var body: some View {
        Button("Reject") { ComputerUseActivityCenter.shared.answer(confirmation.id, allow: false) }
            .controlSize(.small)
        Button("Allow Once") { ComputerUseActivityCenter.shared.answer(confirmation.id, allow: true) }
            .controlSize(.small)
            .buttonStyle(.borderedProminent)
            .tint(ComputerUseStyle.accent)
    }
}

struct PillView: View {
    let model: PillModel

    var body: some View {
        HStack(spacing: 8) {
            if let confirmation = model.confirmation {
                Text(verbatim: "✋")
                Text("Allow this action once?")
                    .fontWeight(.medium)
                Text(verbatim: confirmation.action)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(maxWidth: 220, alignment: .leading)
                    .help(confirmation.action)
                ComputerUseConfirmationButtons(confirmation: confirmation)
            } else if model.waiting {
                Text(verbatim: "✋")
                Text("Waiting for you in D1V")
                    .fontWeight(.medium)
                Button("Open") { model.open() }
                    .buttonStyle(.borderless)
                    .foregroundStyle(ComputerUseStyle.accent)
            } else {
                ComputerUsePulse()
                Text(verbatim: "D1V")
                    .fontWeight(.semibold)
                Text(verbatim: model.label.isEmpty ? String(localized: "Working in \(model.appName)") : model.label)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(maxWidth: 280, alignment: .leading)
                    .contentTransition(.opacity)
                    .animation(.easeOut(duration: 0.2), value: model.label)
                Button {
                    model.stop()
                } label: {
                    Image(systemName: "stop.circle.fill")
                        .symbolRenderingMode(.hierarchical)
                        .font(.system(size: 15))
                }
                .buttonStyle(.borderless)
                .help("Stop the agent")
                .accessibilityLabel(Text("Stop the agent"))
            }
        }
        .font(.system(size: 12))
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background {
            Capsule()
                .fill(Color(nsColor: .windowBackgroundColor))
                .overlay(Capsule().inset(by: 0.5).stroke(ComputerUseStyle.accent.opacity(0.6), lineWidth: 1))
        }
        .compositingGroup()
        .shadow(color: .black.opacity(0.18), radius: 6, y: 2)
        .fixedSize()
        .padding(8)
    }
}

/// A small dot that pulses while the agent works.
struct ComputerUsePulse: View {
    @State private var on = false

    var body: some View {
        Circle()
            .fill(ComputerUseStyle.accent)
            .frame(width: 7, height: 7)
            .overlay(Circle().stroke(ComputerUseStyle.accent.opacity(0.4), lineWidth: 4).scaleEffect(on ? 1.9 : 1).opacity(on ? 0 : 1))
            .onAppear {
                withAnimation(.easeOut(duration: 1.2).repeatForever(autoreverses: false)) { on = true }
            }
            .accessibilityHidden(true)
    }
}

enum ComputerUseStyle {
    /// The same orange as the Chrome working group, so both read as one sign.
    static let accent = Color(red: 0.96, green: 0.56, blue: 0.13)
}
#endif
