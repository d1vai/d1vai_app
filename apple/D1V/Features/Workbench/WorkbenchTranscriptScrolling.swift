#if os(macOS)
import AppKit
import SwiftUI

// MARK: - Following the end of the transcript

/// Whether the transcript keeps itself scrolled to its end as text streams in. It follows while
/// the reader is at (or near) the end; scrolling up detaches it, and it follows again once the
/// reader is back at the end, sends a message, or jumps to the latest row.
///
/// Growing content never detaches it: text added at the end leaves the scroll offset where it
/// was, and only a reader moves the offset up while the content keeps its height.
struct TranscriptFollow: Equatable {
    /// Where the scroll view is, in points from the top of its content.
    struct Position: Equatable {
        /// Top of the visible part.
        var offset: CGFloat
        /// The offset that shows the end of the content.
        var maxOffset: CGFloat
        var contentHeight: CGFloat

        var distanceFromBottom: CGFloat { maxOffset - offset }
    }

    /// Within this of the end counts as at the end.
    static let bottomTolerance: CGFloat = 40

    private(set) var isFollowing = true

    /// Takes a new scroll position. `userIsScrolling` is true during a gesture or its momentum
    /// (not during a programmatic scroll).
    mutating func update(from old: Position?, to new: Position, userIsScrolling: Bool) {
        if new.distanceFromBottom <= Self.bottomTolerance {
            isFollowing = true
        } else if userIsScrolling {
            isFollowing = false
        } else if let old, new.offset < old.offset - 0.5, abs(new.contentHeight - old.contentHeight) < 0.5 {
            // A mouse wheel or the scroller moved up (neither reports a scroll phase).
            isFollowing = false
        }
    }

    /// Follows again: the reader sent a message or asked for the latest row.
    mutating func resume() { isFollowing = true }
}

extension View {
    /// Feeds `follow` from the scroll view this is applied to, on macOS 15 and later: its scroll
    /// geometry and phase. Updates `follow` only when it changes. Pair it with
    /// `transcriptFollowProbe` on the scroll view's content, which does the same on macOS 14.
    /// `legacy` leaves the work to the probe on any system (for tests).
    @ViewBuilder
    func trackingTranscriptFollow(_ follow: Binding<TranscriptFollow>, userIsScrolling: Binding<Bool>, legacy: Bool = false) -> some View {
        if #available(macOS 15.0, *), !legacy {
            self
                .onScrollPhaseChange { _, phase in
                    let scrolling = phase == .tracking || phase == .interacting || phase == .decelerating
                    if userIsScrolling.wrappedValue != scrolling { userIsScrolling.wrappedValue = scrolling }
                }
                .onScrollGeometryChange(for: TranscriptFollow.Position.self) { geometry in
                    TranscriptFollow.Position(
                        offset: geometry.contentOffset.y,
                        maxOffset: geometry.contentSize.height + geometry.contentInsets.bottom - geometry.containerSize.height,
                        contentHeight: geometry.contentSize.height)
                } action: { old, new in
                    var next = follow.wrappedValue
                    next.update(from: old, to: new, userIsScrolling: userIsScrolling.wrappedValue)
                    if next != follow.wrappedValue { follow.wrappedValue = next }
                }
        } else {
            self
        }
    }

    /// macOS 14 (or `legacy`): feeds `follow` from the `NSScrollView` around this content.
    /// Apply it to the content inside the scroll view; it does nothing on macOS 15 and later.
    @ViewBuilder
    func transcriptFollowProbe(_ follow: Binding<TranscriptFollow>, userIsScrolling: Binding<Bool>, legacy: Bool = false) -> some View {
        if #available(macOS 15.0, *), !legacy {
            self
        } else {
            self.background(LegacyScrollProbe(follow: follow, userIsScrolling: userIsScrolling))
        }
    }
}

/// macOS 14: reads the position from the `NSScrollView` around the transcript, and live
/// scrolling (trackpad gestures) from its notifications.
fileprivate struct LegacyScrollProbe: NSViewRepresentable {
    @Binding var follow: TranscriptFollow
    @Binding var userIsScrolling: Bool

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSView {
        let view = ProbeView()
        view.onWindow = { [weak coordinator = context.coordinator] probe in coordinator?.attach(to: probe.enclosingScrollView) }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        context.coordinator.onChange = { position, old in
            var next = follow
            next.update(from: old, to: position, userIsScrolling: userIsScrolling)
            if next != follow { follow = next }
        }
        context.coordinator.onLiveScroll = { scrolling in
            if userIsScrolling != scrolling { userIsScrolling = scrolling }
        }
    }

    final class ProbeView: NSView {
        var onWindow: ((NSView) -> Void)?
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window != nil { onWindow?(self) }
        }
    }

    @MainActor
    final class Coordinator {
        var onChange: ((TranscriptFollow.Position, TranscriptFollow.Position?) -> Void)?
        var onLiveScroll: ((Bool) -> Void)?
        private weak var scrollView: NSScrollView?
        private var last: TranscriptFollow.Position?
        private var observers: [NSObjectProtocol] = []

        func attach(to scrollView: NSScrollView?) {
            guard let scrollView, scrollView !== self.scrollView else { return }
            observers.forEach(NotificationCenter.default.removeObserver)
            self.scrollView = scrollView
            let center = NotificationCenter.default
            scrollView.contentView.postsBoundsChangedNotifications = true
            scrollView.documentView?.postsFrameChangedNotifications = true
            let changed: @Sendable (Notification) -> Void = { [weak self] _ in MainActor.assumeIsolated { self?.report() } }
            observers = [
                center.addObserver(forName: NSView.boundsDidChangeNotification, object: scrollView.contentView, queue: .main, using: changed),
                center.addObserver(forName: NSView.frameDidChangeNotification, object: scrollView.documentView, queue: .main, using: changed),
                center.addObserver(forName: NSScrollView.willStartLiveScrollNotification, object: scrollView, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.onLiveScroll?(true) }
                },
                center.addObserver(forName: NSScrollView.didEndLiveScrollNotification, object: scrollView, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.onLiveScroll?(false) }
                },
            ]
        }

        private func report() {
            guard let scrollView, let document = scrollView.documentView else { return }
            let clip = scrollView.contentView.bounds
            let height = document.frame.height
            let maxOffset = height - clip.height
            let offset = document.isFlipped ? clip.origin.y : maxOffset - clip.origin.y
            let position = TranscriptFollow.Position(offset: offset, maxOffset: maxOffset, contentHeight: height)
            guard position != last else { return }
            onChange?(position, last)
            last = position
        }

        deinit { observers.forEach(NotificationCenter.default.removeObserver) }
    }
}

/// Keeps what the reader sees where it is while rows are added above it. SwiftUI leaves the
/// offset from the top alone, which would move the whole conversation down by their height.
@MainActor
final class TranscriptPlace {
    fileprivate weak var scrollView: NSScrollView?
    private var observers: [NSObjectProtocol] = []
    /// From the top of the visible part to the end of the content.
    private var fromEnd: CGFloat = 0
    /// Rows were asked for and have not been laid out yet, however long that takes.
    private var isWaiting = false
    private var until = ContinuousClock.now

    /// Call right before adding the rows.
    func keep() {
        guard let scrollView, let document = scrollView.documentView else { return }
        fromEnd = document.frame.height - scrollView.contentView.bounds.minY
        isWaiting = true
    }

    fileprivate func attach(to scrollView: NSScrollView?) {
        guard let scrollView, scrollView !== self.scrollView, let document = scrollView.documentView else { return }
        observers.forEach(NotificationCenter.default.removeObserver)
        self.scrollView = scrollView
        document.postsFrameChangedNotifications = true
        scrollView.contentView.postsBoundsChangedNotifications = true
        let center = NotificationCenter.default
        observers = [
            // Posted while the layout runs, so nothing is drawn at the wrong place first.
            center.addObserver(forName: NSView.frameDidChangeNotification, object: document, queue: nil) { [weak self] _ in
                MainActor.assumeIsolated { self?.restore() }
            },
            // The reader went on scrolling: keep the new place.
            center.addObserver(forName: NSView.boundsDidChangeNotification, object: scrollView.contentView, queue: nil) { [weak self] _ in
                MainActor.assumeIsolated { self?.moved() }
            },
        ]
        height = document.frame.height
    }

    private var height: CGFloat = 0

    private func moved() {
        guard let scrollView, let document = scrollView.documentView, document.frame.height == height else { return }
        fromEnd = height - scrollView.contentView.bounds.minY
    }

    private func restore() {
        guard let scrollView, let document = scrollView.documentView else { return }
        defer { height = document.frame.height }
        guard isWaiting || .now < until, document.frame.height != height else { return }
        if isWaiting {
            isWaiting = false
            // Text in the new rows can take another layout to get its height.
            until = .now + .milliseconds(250)
        }
        let clip = scrollView.contentView
        clip.scroll(to: NSPoint(x: clip.bounds.minX, y: max(0, document.frame.height - fromEnd)))
        scrollView.reflectScrolledClipView(clip)
    }

    deinit { observers.forEach(NotificationCenter.default.removeObserver) }
}

/// Tells `place` which scroll view it is in; goes behind the scrolled content.
struct TranscriptPlaceProbe: NSViewRepresentable {
    let place: TranscriptPlace

    func makeNSView(context: Context) -> NSView {
        let view = LegacyScrollProbe.ProbeView()
        view.onWindow = { [weak place] in place?.attach(to: $0.enclosingScrollView) }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {}
}

/// Shown over the bottom of a detached transcript: scrolls to the latest row and follows again.
struct JumpToLatestButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "arrow.down")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(WorkbenchTheme.text)
                .frame(width: 28, height: 28)
                .background(.regularMaterial, in: Circle())
                .overlay(Circle().strokeBorder(WorkbenchTheme.divider))
                .shadow(color: .black.opacity(0.15), radius: 4, y: 1)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help(Text("Jump to latest message"))
        .accessibilityLabel(Text("Jump to latest message"))
    }
}

// MARK: - Live thinking preview

/// The end of streaming thinking text, for the few lines the live preview shows. Laying out only
/// this tail keeps each delta cheap however long the thought grows.
enum LiveReasoningPreview {
    /// Lines the preview shows.
    static let lineCount = 3
    /// At most this many characters, enough to fill `lineCount` lines of the widest transcript.
    static let maxCharacters = 900
    /// At most this many newline-separated lines (each may wrap).
    static let maxLines = 6

    /// The last `maxLines` lines of `text`, at most `maxCharacters` long, without trailing
    /// blank lines. Walks back from the end only.
    static func tail(of text: some StringProtocol) -> Substring {
        var end = text.endIndex
        while end > text.startIndex, text[text.index(before: end)].isNewline { end = text.index(before: end) }
        let start = text.index(end, offsetBy: -maxCharacters, limitedBy: text.startIndex) ?? text.startIndex
        var cut = start
        var newlines = 0
        var index = end
        while index > start {
            let previous = text.index(before: index)
            if text[previous].isNewline {
                newlines += 1
                if newlines == maxLines { cut = index; break }
            }
            index = previous
        }
        return Substring(text[cut..<end])
    }
}

/// Thinking as it streams: a live "Thinking" line and the latest three lines of the text, the
/// older ones scrolling up out of the box. When the thought ends it becomes a step of the turn's
/// collapsed step group, where it opens to the full text.
struct LiveReasoningRow: View {
    let text: String
    var since: LocalMillis?

    var body: some View {
        let tail = LiveReasoningPreview.tail(of: text)
        VStack(alignment: .leading, spacing: 4) {
            LiveStatusLine(label: String(localized: "Thinking"), since: since)
            if !tail.isEmpty {
                LastLinesLayout {
                    Text(verbatim: String(tail))
                    // Sets the height: as tall as `lineCount` lines of the same font.
                    Text(verbatim: Array(repeating: " ", count: LiveReasoningPreview.lineCount).joined(separator: "\n"))
                        .hidden()
                        .accessibilityHidden(true)
                }
                .font(WorkbenchTheme.Fonts.caption)
                .foregroundStyle(WorkbenchTheme.secondaryText)
                .clipped()
                .mask(fade(overflows: tail.startIndex > text.startIndex))
                .padding(.leading, 24)
                .accessibilityElement(children: .combine)
            }
        }
    }

    /// The top line fades when there is more above it.
    private func fade(overflows: Bool) -> LinearGradient {
        LinearGradient(stops: [.init(color: .black.opacity(overflows ? 0.25 : 1), location: 0),
                               .init(color: .black, location: overflows ? 0.4 : 0)],
                       startPoint: .top, endPoint: .bottom)
    }
}

/// Two subviews: the text, and a placeholder whose height caps the box. As tall as the text
/// up to the cap; the text sits on the bottom edge, so its last lines show and the rest rises
/// out of the top (clip it).
struct LastLinesLayout: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard subviews.count == 2 else { return .zero }
        let width = proposal.width
        let text = subviews[0].sizeThatFits(ProposedViewSize(width: width, height: nil))
        let cap = subviews[1].sizeThatFits(ProposedViewSize(width: width, height: nil))
        return CGSize(width: width ?? text.width, height: min(text.height, cap.height))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard subviews.count == 2 else { return }
        let proposed = ProposedViewSize(width: bounds.width, height: nil)
        let text = subviews[0].sizeThatFits(proposed)
        subviews[0].place(at: CGPoint(x: bounds.minX, y: bounds.maxY - text.height), anchor: .topLeading, proposal: proposed)
        subviews[1].place(at: bounds.origin, anchor: .topLeading, proposal: proposed)
    }
}
#endif
