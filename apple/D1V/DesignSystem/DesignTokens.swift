import SwiftUI

/// Shared layout constants. Prefer system defaults; reach for these when a custom layout needs numbers.
public enum DS {
    public enum Spacing {
        public static let xs: CGFloat = 4
        public static let s: CGFloat = 8
        public static let m: CGFloat = 12
        public static let l: CGFloat = 16
        public static let xl: CGFloat = 24
        public static let xxl: CGFloat = 32
    }

    public enum Radius {
        public static let control: CGFloat = 10
        public static let card: CGFloat = 14
    }

    /// Widest a form or reading column should grow on iPad and Mac.
    public static let readableWidth: CGFloat = 420
}

/// Semantic emphasis shared by pills, banners and usage bars.
public enum Tone: Sendable {
    case neutral, info, success, warning, danger

    public var color: Color {
        switch self {
        case .neutral: return .secondary
        case .info: return .accentColor
        case .success: return .green
        case .warning: return .orange
        case .danger: return .red
        }
    }
}

extension Color {
    /// Background of a card or grouped row on the current platform.
    public static var cardBackground: Color {
        #if os(iOS)
        Color(uiColor: .secondarySystemGroupedBackground)
        #else
        Color(nsColor: .controlBackgroundColor)
        #endif
    }

    /// Background behind grouped content on the current platform.
    public static var groupedBackground: Color {
        #if os(iOS)
        Color(uiColor: .systemGroupedBackground)
        #else
        Color(nsColor: .windowBackgroundColor)
        #endif
    }
}

extension View {
    /// Inset grouped on iOS and iPadOS, inset on macOS.
    @ViewBuilder
    public func platformGroupedListStyle() -> some View {
        #if os(iOS)
        listStyle(.insetGrouped)
        #else
        listStyle(.inset)
        #endif
    }

    /// For a form text field whose title is a hint ("name@example.com") rather than a name; pass
    /// the same text as the field's `prompt`. A grouped form on the Mac draws the title as a label
    /// beside an empty, right-aligned field; this leaves only the hint inside the field, as on iOS.
    @ViewBuilder
    public func titleAsPlaceholder() -> some View {
        #if os(macOS)
        labelsHidden().multilineTextAlignment(.leading)
        #else
        self
        #endif
    }

    /// Grows the tappable area of a small control by `inset` points on each side without changing
    /// its layout, so compact icon buttons still reach a 44-point touch target. No effect on macOS.
    /// Apply it to a button's label.
    @ViewBuilder
    public func expandedHitArea(_ inset: CGFloat) -> some View {
        #if os(iOS)
        padding(inset).contentShape(Rectangle()).padding(-inset)
        #else
        self
        #endif
    }

    /// Inline navigation title on iOS; no effect on macOS.
    @ViewBuilder
    public func inlineNavigationTitle() -> some View {
        #if os(iOS)
        navigationBarTitleDisplayMode(.inline)
        #else
        self
        #endif
    }
}
