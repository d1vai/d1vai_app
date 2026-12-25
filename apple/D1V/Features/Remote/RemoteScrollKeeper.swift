#if os(iOS)
import SwiftUI
import UIKit

/// Holds the place of the scroll view it is put in: at the end while the reader is there, and
/// still while they are reading further up (see `RemoteScrollRule`).
struct RemoteScrollKeeper: UIViewRepresentable {
    @Binding var following: Bool
    /// Bumped to go back to the end.
    let jump: Int
    /// The first row drawn: when it changes, rows were put in front.
    let topId: UInt64?
    let animated: Bool
    let nearTop: () -> Void

    func makeUIView(context: Context) -> Probe {
        let probe = Probe()
        probe.jump = jump
        probe.topId = topId
        return probe
    }

    func updateUIView(_ probe: Probe, context: Context) {
        probe.nearTop = nearTop
        probe.changed = { value in
            // Not during a view update.
            DispatchQueue.main.async { following = value }
        }
        if probe.topId != topId {
            probe.topId = topId
            probe.prepended = true
        }
        if probe.jump != jump {
            probe.jump = jump
            probe.follow(animated: animated)
        }
    }

    final class Probe: UIView {
        var nearTop: () -> Void = {}
        var changed: (Bool) -> Void = { _ in }
        var topId: UInt64?
        var prepended = false
        var jump = 0
        private var following = true
        private weak var scroll: UIScrollView?
        private var observations: [NSKeyValueObservation] = []
        private var height: CGFloat = 0
        private var viewport: CGFloat = 0

        override func didMoveToWindow() {
            super.didMoveToWindow()
            guard window != nil, scroll == nil else { return }
            var view = superview
            while view != nil, !(view is UIScrollView) { view = view?.superview }
            guard let scroll = view as? UIScrollView else { return }
            self.scroll = scroll
            observations = [
                scroll.observe(\.contentSize) { [weak self] _, _ in MainActor.assumeIsolated { self?.sizeChanged() } },
                scroll.observe(\.bounds) { [weak self] _, _ in MainActor.assumeIsolated { self?.boundsChanged() } },
            ]
            sizeChanged()
        }

        func follow(animated: Bool) {
            set(true)
            guard let scroll else { return }
            scroll.setContentOffset(CGPoint(x: 0, y: endOffset(scroll)), animated: animated)
        }

        private func endOffset(_ scroll: UIScrollView) -> CGFloat {
            RemoteScrollRule.endOffset(contentHeight: scroll.contentSize.height, viewport: scroll.bounds.height,
                                       topInset: scroll.adjustedContentInset.top, bottomInset: scroll.adjustedContentInset.bottom)
        }

        private func sizeChanged() {
            guard let scroll, scroll.contentSize.height != height else { return }
            let old = height
            height = scroll.contentSize.height
            guard !scroll.isTracking else { return }
            if let y = RemoteScrollRule.offset(current: scroll.contentOffset.y, following: following, prepended: prepended && old > 0,
                                               oldHeight: old, newHeight: height, viewport: scroll.bounds.height,
                                               topInset: scroll.adjustedContentInset.top, bottomInset: scroll.adjustedContentInset.bottom) {
                scroll.contentOffset.y = y
            }
            prepended = false
        }

        private func boundsChanged() {
            guard let scroll else { return }
            if scroll.bounds.height != viewport {
                // The keyboard or the composer changed the visible area.
                viewport = scroll.bounds.height
                if following, !scroll.isTracking { scroll.contentOffset.y = endOffset(scroll) }
                return
            }
            guard scroll.isTracking || scroll.isDecelerating else { return }
            let distance = RemoteScrollRule.distanceFromEnd(offset: scroll.contentOffset.y, contentHeight: scroll.contentSize.height,
                                                            viewport: scroll.bounds.height, bottomInset: scroll.adjustedContentInset.bottom)
            set(distance < RemoteScrollRule.followDistance)
            if scroll.contentOffset.y + scroll.adjustedContentInset.top < scroll.bounds.height {
                DispatchQueue.main.async { [weak self] in self?.nearTop() }
            }
        }

        private func set(_ value: Bool) {
            guard following != value else { return }
            following = value
            changed(value)
        }
    }
}
#endif
