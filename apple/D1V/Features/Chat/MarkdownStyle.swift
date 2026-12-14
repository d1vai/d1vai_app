import SwiftUI

/// Type scale, spacing and colours of rendered Markdown. The cloud chat uses `.chat` (system
/// colours); the local workbench sets `.workbench` (its warm neutral theme, a little larger).
///
/// Colours are dynamic platform colours, so one rendered string follows light and dark mode.
/// Two styles are equal when their `id`s are; caches key on it.
struct MarkdownStyle: Equatable {
    let id: String
    /// Body text size in points; headings and code are scaled from it.
    let bodySize: CGFloat
    let text: PlatformColor
    let secondaryText: PlatformColor
    let tertiaryText: PlatformColor
    let link: PlatformColor
    /// Code block and table container fill.
    let codeBackground: PlatformColor
    let inlineCodeBackground: PlatformColor
    let border: PlatformColor
    let quoteBar: PlatformColor
    let tableHeader: PlatformColor
    let tableStripe: PlatformColor
    let checkbox: PlatformColor

    static func == (lhs: Self, rhs: Self) -> Bool { lhs.id == rhs.id }

    // MARK: Metrics

    var codeSize: CGFloat { (bodySize * 0.88).rounded() }
    var inlineCodeSize: CGFloat { (bodySize * 0.9).rounded() }
    /// Line height of body text, about 1.45 × the font size.
    var lineHeight: CGFloat { (bodySize * 1.45).rounded() }
    /// Space between blocks (paragraphs, code blocks, tables).
    var blockSpacing: CGFloat { (bodySize * 0.8).rounded() }
    /// Space between the items of a tight list.
    var itemSpacing: CGFloat { (bodySize * 0.3).rounded() }
    var cornerRadius: CGFloat { 8 }

    func headingSize(_ level: Int) -> CGFloat {
        switch level {
        case 1: return (bodySize * 1.45).rounded()
        case 2: return (bodySize * 1.25).rounded()
        case 3: return (bodySize * 1.1).rounded()
        default: return bodySize
        }
    }

    /// Space above a heading that follows other content.
    func headingSpacing(_ level: Int) -> CGFloat {
        (bodySize * (level <= 2 ? 1.5 : 1.15)).rounded()
    }

    // MARK: Presets

    /// The cloud chat: system label colours on the window background.
    static let chat: MarkdownStyle = {
        #if os(macOS)
        let size = NSFont.systemFontSize + 1
        let text = PlatformColor.labelColor, secondary = PlatformColor.secondaryLabelColor, tertiary = PlatformColor.tertiaryLabelColor
        let link = PlatformColor.linkColor
        #else
        let size = UIFont.preferredFont(forTextStyle: .body).pointSize
        let text = PlatformColor.label, secondary = PlatformColor.secondaryLabel, tertiary = PlatformColor.tertiaryLabel
        let link = PlatformColor.link
        #endif
        return MarkdownStyle(
            id: "chat", bodySize: size, text: text, secondaryText: secondary, tertiaryText: tertiary, link: link,
            codeBackground: .dynamic(light: 0x000000, dark: 0xFFFFFF, lightAlpha: 0.035, darkAlpha: 0.05),
            inlineCodeBackground: .dynamic(light: 0x000000, dark: 0xFFFFFF, lightAlpha: 0.06, darkAlpha: 0.09),
            border: .dynamic(light: 0x000000, dark: 0xFFFFFF, lightAlpha: 0.09, darkAlpha: 0.11),
            quoteBar: .dynamic(light: 0x000000, dark: 0xFFFFFF, lightAlpha: 0.16, darkAlpha: 0.22),
            tableHeader: .dynamic(light: 0x000000, dark: 0xFFFFFF, lightAlpha: 0.04, darkAlpha: 0.06),
            tableStripe: .dynamic(light: 0x000000, dark: 0xFFFFFF, lightAlpha: 0.018, darkAlpha: 0.025),
            checkbox: link
        )
    }()

    /// The local workbench transcript: `WorkbenchTheme` colours and body size (15 pt).
    static let workbench = MarkdownStyle(
        id: "workbench", bodySize: WorkbenchTheme.Fonts.Size.body,
        text: .dynamic(light: 0x37352F, dark: 0xD4D4D4),
        secondaryText: .dynamic(light: 0x787774, dark: 0x9B9B9B),
        tertiaryText: .dynamic(light: 0xA5A29C, dark: 0x6B6B6B),
        link: .dynamic(light: 0x2383E2, dark: 0x529CCA),
        codeBackground: .dynamic(light: 0xF7F6F3, dark: 0x202020),
        inlineCodeBackground: .dynamic(light: 0x878378, dark: 0xFFFFFF, lightAlpha: 0.15, darkAlpha: 0.085),
        border: .dynamic(light: 0x37352F, dark: 0xFFFFFF, lightAlpha: 0.09, darkAlpha: 0.094),
        quoteBar: .dynamic(light: 0x37352F, dark: 0xFFFFFF, lightAlpha: 0.22, darkAlpha: 0.25),
        tableHeader: .dynamic(light: 0x37352F, dark: 0xFFFFFF, lightAlpha: 0.04, darkAlpha: 0.05),
        tableStripe: .dynamic(light: 0x37352F, dark: 0xFFFFFF, lightAlpha: 0.018, darkAlpha: 0.022),
        checkbox: .dynamic(light: 0x2383E2, dark: 0x529CCA)
    )

    // MARK: Syntax colours (GitHub's light and dark palettes)

    static func syntaxColor(_ kind: SyntaxHighlighter.Kind) -> PlatformColor {
        switch kind {
        case .keyword: return keyword
        case .string: return string
        case .comment: return comment
        case .number: return number
        case .type: return type
        case .property: return property
        case .inserted: return inserted
        case .deleted: return deleted
        case .meta: return meta
        }
    }

    private static let keyword = PlatformColor.dynamic(light: 0xCF222E, dark: 0xFF7B72)
    private static let string = PlatformColor.dynamic(light: 0x0A3069, dark: 0xA5D6FF)
    private static let comment = PlatformColor.dynamic(light: 0x6E7781, dark: 0x8B949E)
    private static let number = PlatformColor.dynamic(light: 0x0550AE, dark: 0x79C0FF)
    private static let type = PlatformColor.dynamic(light: 0x953800, dark: 0xFFA657)
    private static let property = PlatformColor.dynamic(light: 0x116329, dark: 0x7EE787)
    private static let inserted = PlatformColor.dynamic(light: 0x116329, dark: 0x7EE787)
    private static let deleted = PlatformColor.dynamic(light: 0x82071E, dark: 0xFFA198)
    private static let meta = PlatformColor.dynamic(light: 0x8250DF, dark: 0xD2A8FF)
}

extension PlatformColor {
    /// A colour that follows light/dark appearance, from 0xRRGGBB values.
    static func dynamic(light: UInt32, dark: UInt32, lightAlpha: CGFloat = 1, darkAlpha: CGFloat = 1) -> PlatformColor {
        func components(_ hex: UInt32) -> (CGFloat, CGFloat, CGFloat) {
            (CGFloat((hex >> 16) & 0xFF) / 255, CGFloat((hex >> 8) & 0xFF) / 255, CGFloat(hex & 0xFF) / 255)
        }
        let (lr, lg, lb) = components(light)
        let (dr, dg, db) = components(dark)
        #if os(iOS)
        return UIColor { traits in
            traits.userInterfaceStyle == .dark
                ? UIColor(red: dr, green: dg, blue: db, alpha: darkAlpha)
                : UIColor(red: lr, green: lg, blue: lb, alpha: lightAlpha)
        }
        #else
        return NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                ? NSColor(srgbRed: dr, green: dg, blue: db, alpha: darkAlpha)
                : NSColor(srgbRed: lr, green: lg, blue: lb, alpha: lightAlpha)
        }
        #endif
    }

    var swiftUI: Color {
        #if os(iOS)
        Color(uiColor: self)
        #else
        Color(nsColor: self)
        #endif
    }
}

private struct MarkdownStyleKey: EnvironmentKey {
    static let defaultValue = MarkdownStyle.chat
}

extension EnvironmentValues {
    /// The look of `MarkdownView`s below; `.chat` unless a screen sets another.
    var markdownStyle: MarkdownStyle {
        get { self[MarkdownStyleKey.self] }
        set { self[MarkdownStyleKey.self] = newValue }
    }
}

extension View {
    func markdownStyle(_ style: MarkdownStyle) -> some View {
        environment(\.markdownStyle, style)
    }
}
