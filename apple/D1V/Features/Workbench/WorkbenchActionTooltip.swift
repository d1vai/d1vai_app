#if os(macOS)
import AppKit
import SwiftUI

/// The caption of a small action button, as in the Claude app: a dark rounded bubble above the
/// button with a title and, for some buttons, a dimmer line saying what happens.
///
/// It appears about 0.35 s after the pointer comes to rest on a button, and at once when the
/// pointer moves on to a neighbouring button while a caption is showing (or has just gone). It is
/// drawn in a borderless child window that ignores the mouse, so the transcript's clipped scroll
/// view cannot cut it off and it never takes the hover from the row under it. A click, a scroll, a
/// key press, the app going to the background or the bar hiding takes it away.
struct ActionTooltipBubble: View {
    let title: Text
    var detail: Text?

    /// Widest the bubble gets before the description wraps.
    static let maxWidth: CGFloat = 260

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            title
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Color.white)
            if let detail {
                detail
                    .font(.system(size: 11.5))
                    .foregroundStyle(Color.white.opacity(0.62))
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: Self.maxWidth, alignment: .leading)
        .fixedSize()
        .padding(.horizontal, 9)
        .padding(.vertical, 6)
        .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color(white: 0.11)))
        // Visible against a dark window too.
        .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(Color.white.opacity(0.13), lineWidth: 0.5))
        .shadow(color: .black.opacity(0.22), radius: 6, y: 2)
        // Room for the shadow inside the window.
        .padding(ActionTooltipCenter.shadowInset)
        .environment(\.colorScheme, .dark)
    }
}

/// Shows one caption at a time across the app.
@MainActor
final class ActionTooltipCenter {
    static let shared = ActionTooltipCenter()

    /// How long the pointer rests on a button before its caption shows.
    static let delay: Duration = .milliseconds(350)
    /// After a caption went away, another one within this time shows at once (moving along a bar).
    static let grace: TimeInterval = 0.6
    /// Distance between the button and the bubble.
    static let gap: CGFloat = 4
    static let shadowInset: CGFloat = 8

    private var panel: NSPanel?
    private var host: NSHostingView<ActionTooltipBubble>?
    /// The button whose caption shows or is about to.
    private weak var owner: NSView?
    /// The button under the pointer after a click took its caption away: it stays away until the
    /// pointer leaves that button.
    private weak var suppressed: NSView?
    private var pending: Task<Void, Never>?
    private var lastHidden: Date = .distantPast
    private var monitor: Any?
    private var observers: [NSObjectProtocol] = []

    /// True while a caption is on screen.
    var isShowing: Bool { panel?.isVisible == true }
    /// The caption on screen, for tests.
    private(set) var shown: (title: Text, detail: Text?)?
    /// The window the caption is drawn in, for tests and snapshots.
    var captionWindow: NSWindow? { panel }

    /// The pointer entered a button.
    func enter(_ anchor: NSView, title: Text, detail: Text?) {
        guard anchor.window != nil, suppressed !== anchor else { return }
        pending?.cancel()
        owner = anchor
        watchEvents()
        if isShowing || Date().timeIntervalSince(lastHidden) < Self.grace {
            show(title: title, detail: detail, over: anchor)
            return
        }
        pending = Task { [weak self, weak anchor] in
            try? await Task.sleep(for: Self.delay)
            guard !Task.isCancelled, let self, let anchor, self.owner === anchor else { return }
            self.show(title: title, detail: detail, over: anchor)
        }
    }

    /// The pointer left a button (or the button went away).
    func exit(_ anchor: NSView) {
        if suppressed === anchor { suppressed = nil }
        guard owner === anchor else { return }
        hide()
    }

    /// The caption of `anchor` changed while it shows (a button's state flipped).
    func update(_ anchor: NSView, title: Text, detail: Text?) {
        guard owner === anchor, isShowing else { return }
        show(title: title, detail: detail, over: anchor)
    }

    /// Takes the caption away (a click, a scroll, a key press). The button under the pointer shows
    /// it again only after the pointer has left it.
    func dismiss() {
        if let owner { suppressed = owner }
        hide()
        // No "at once" for the next button after a dismissal.
        lastHidden = .distantPast
    }

    private func hide() {
        pending?.cancel()
        pending = nil
        if isShowing { lastHidden = Date() }
        owner = nil
        shown = nil
        if let panel {
            panel.parent?.removeChildWindow(panel)
            panel.orderOut(nil)
        }
        unwatchEvents()
    }

    private func show(title: Text, detail: Text?, over anchor: NSView) {
        guard let window = anchor.window else { return }
        let bubble = ActionTooltipBubble(title: title, detail: detail)
        let panel = self.panel ?? makePanel()
        if let host { host.rootView = bubble } else {
            let host = NSHostingView(rootView: bubble)
            panel.contentView = host
            self.host = host
        }
        guard let host else { return }
        let size = host.fittingSize
        let anchorRect = window.convertToScreen(anchor.convert(anchor.bounds, to: nil))
        let screen = (window.screen ?? NSScreen.main)?.visibleFrame ?? .infinite
        let inset = Self.shadowInset
        var origin = NSPoint(x: anchorRect.midX - size.width / 2, y: anchorRect.maxY + Self.gap - inset)
        // Below the button when there is no room above it.
        if origin.y + size.height > screen.maxY { origin.y = anchorRect.minY - Self.gap - size.height + inset }
        origin.x = min(max(origin.x, screen.minX), screen.maxX - size.width)
        panel.setFrame(NSRect(origin: origin, size: size), display: true)
        if panel.parent !== window {
            panel.parent?.removeChildWindow(panel)
            window.addChildWindow(panel, ordered: .above)
        }
        panel.orderFront(nil)
        shown = (title, detail)
        owner = anchor
    }

    private func makePanel() -> NSPanel {
        let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.isReleasedWhenClosed = false
        // Taken away on `didResignActive` instead, so an inactive window still gets captions,
        // as it gets hover effects.
        panel.hidesOnDeactivate = false
        panel.animationBehavior = .none
        panel.collectionBehavior = [.transient, .ignoresCycle, .fullScreenAuxiliary]
        panel.level = .floating
        self.panel = panel
        return panel
    }

    private func watchEvents() {
        if monitor == nil {
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel,
                                                                  .keyDown, .swipe, .magnify]) { [weak self] event in
                self?.dismiss()
                return event
            }
        }
        if observers.isEmpty {
            let center = NotificationCenter.default
            for name in [NSApplication.didResignActiveNotification, NSWindow.didResignKeyNotification, NSWindow.willCloseNotification] {
                observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.dismiss() }
                })
            }
        }
    }

    private func unwatchEvents() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        observers.removeAll()
    }
}

extension EnvironmentValues {
    /// False while the bar the buttons sit in is hidden: their captions do not show, and one that
    /// shows goes away.
    @Entry var actionTooltipsActive = true
}

extension View {
    /// Shows `title` (and `detail`) in an `ActionTooltipBubble` while the pointer rests on the view.
    /// Works on disabled controls too (it tracks the pointer with AppKit, not SwiftUI's hit testing).
    func actionTooltip(_ title: Text, detail: Text? = nil) -> some View {
        modifier(ActionTooltipModifier(title: title, detail: detail))
    }
}

private struct ActionTooltipModifier: ViewModifier {
    let title: Text
    let detail: Text?
    @Environment(\.actionTooltipsActive) private var active

    func body(content: Content) -> some View {
        content.background(ActionTooltipTracker(title: title, detail: detail, active: active))
    }
}

/// An AppKit view behind the button that only tracks the pointer: it is never hit, so clicks and
/// SwiftUI's own hover handling go on as before.
private struct ActionTooltipTracker: NSViewRepresentable {
    let title: Text
    let detail: Text?
    let active: Bool

    func makeNSView(context: Context) -> ActionTooltipTrackingView {
        let view = ActionTooltipTrackingView()
        view.caption = (title, detail)
        view.active = active
        return view
    }

    func updateNSView(_ view: ActionTooltipTrackingView, context: Context) {
        view.caption = (title, detail)
        view.active = active
    }

    static func dismantleNSView(_ view: ActionTooltipTrackingView, coordinator: ()) {
        ActionTooltipCenter.shared.exit(view)
    }
}

final class ActionTooltipTrackingView: NSView {
    var caption: (title: Text, detail: Text?) = (Text(verbatim: ""), nil) {
        didSet { if inside, active { ActionTooltipCenter.shared.update(self, title: caption.title, detail: caption.detail) } }
    }

    var active = true {
        didSet {
            guard active != oldValue else { return }
            if !active {
                ActionTooltipCenter.shared.exit(self)
            } else if inside {
                ActionTooltipCenter.shared.enter(self, title: caption.title, detail: caption.detail)
            }
        }
    }

    private var inside = false
    private var area: NSTrackingArea?

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let area { removeTrackingArea(area) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self)
        addTrackingArea(area)
        self.area = area
    }

    override func mouseEntered(with event: NSEvent) {
        inside = true
        if active { ActionTooltipCenter.shared.enter(self, title: caption.title, detail: caption.detail) }
    }

    override func mouseExited(with event: NSEvent) {
        inside = false
        ActionTooltipCenter.shared.exit(self)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil {
            inside = false
            ActionTooltipCenter.shared.exit(self)
        }
    }

    override func viewDidHide() {
        super.viewDidHide()
        inside = false
        ActionTooltipCenter.shared.exit(self)
    }
}
#endif
