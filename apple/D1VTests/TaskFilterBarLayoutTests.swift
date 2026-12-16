#if os(macOS)
import AppKit
import SwiftUI
import XCTest
@testable import D1V

/// The filter bar of the background-tasks page keeps every control readable on a narrow pane.
@MainActor
final class TaskFilterBarLayoutTests: XCTestCase {
    private func hosting(width: CGFloat) -> NSHostingView<some View> {
        let bar = TaskFilterBar(filter: .constant(TaskFilter()), grouping: .constant(.session), sessions: [])
            .frame(width: width)
        let view = NSHostingView(rootView: bar)
        view.frame = NSRect(x: 0, y: 0, width: width, height: 200)
        view.layoutSubtreeIfNeeded()
        return view
    }

    /// A squeezed row used to stack "Has Ports" into a tall column (only its icon showed, floating
    /// above the row) and shrink the search field to an empty box.
    func testNarrowPaneWrapsToTwoRowsInsteadOfSqueezing() throws {
        for width: CGFloat in [440, 520, 900] {
            let view = hosting(width: width)
            let height = view.fittingSize.height
            XCTAssertLessThan(height, 90, "width \(width): at most two rows of controls, got \(height)")
            try snapshot(view, width: width, height: height)
        }
        XCTAssertLessThan(hosting(width: 900).fittingSize.height, 50, "a wide pane keeps one row")
    }

    /// Writes a PNG when `D1V_SNAPSHOT_DIR` is set (pass `TEST_RUNNER_D1V_SNAPSHOT_DIR` to xcodebuild).
    private func snapshot(_ view: NSView, width: CGFloat, height: CGFloat) throws {
        guard let dir = ProcessInfo.processInfo.environment["D1V_SNAPSHOT_DIR"] else { return }
        view.frame = NSRect(x: 0, y: 0, width: width, height: height)
        let window = NSWindow(contentRect: view.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: .darkAqua)
        window.contentView = view
        view.layoutSubtreeIfNeeded()
        let rep = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: rep)
        let png = try XCTUnwrap(rep.representation(using: .png, properties: [:]))
        try png.write(to: URL(fileURLWithPath: dir).appendingPathComponent("task-filter-bar-\(Int(width)).png"))
    }
}
#endif
