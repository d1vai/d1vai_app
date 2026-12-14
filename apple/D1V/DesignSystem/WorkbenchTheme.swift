import SwiftUI

/// Design tokens of the local workbench and background-tasks page: a flat, Notion-like look
/// with warm neutral greys and no system materials, copied from the yuyan Mac app's `Theme`.
///
/// Only the workbench screens use these; the rest of the app keeps its system look.
public enum WorkbenchTheme {
    // MARK: Colours (light / dark)

    /// Page background (transcript, task list).
    public static let page = Color.workbench(light: 0xFFFFFF, dark: 0x191919)
    /// Sidebar background.
    public static let sidebar = Color.workbench(light: 0xF7F7F5, dark: 0x202020)
    /// Raised surfaces: cards, the composer, menus.
    public static let surface = Color.workbench(light: 0xFFFFFF, dark: 0x252525)
    /// Subtle filled areas: code, tool rows, input fields.
    public static let fill = Color.workbench(light: 0xF1F1EF, dark: 0x2C2C2C)

    public static let text = Color.workbench(light: 0x37352F, dark: 0xD4D4D4)
    public static let secondaryText = Color.workbench(light: 0x787774, dark: 0x9B9B9B)
    public static let tertiaryText = Color.workbench(light: 0xA5A29C, dark: 0x6B6B6B)
    /// Sidebar row text, slightly softer than body text.
    public static let sidebarText = Color.workbench(light: 0x5F5E5B, dark: 0xB4B4B4)

    public static let hover = Color.workbench(light: 0x37352F, dark: 0xFFFFFF, lightAlpha: 0.06, darkAlpha: 0.055)
    public static let selected = Color.workbench(light: 0x37352F, dark: 0xFFFFFF, lightAlpha: 0.08, darkAlpha: 0.08)
    public static let divider = Color.workbench(light: 0x37352F, dark: 0xFFFFFF, lightAlpha: 0.09, darkAlpha: 0.094)
    public static let accent = Color.workbench(light: 0x2383E2, dark: 0x2383E2)

    /// Status colours of dots and outcome labels.
    public enum Status {
        public static let running = Color.workbench(light: 0x2383E2, dark: 0x529CCA)
        public static let waiting = Color.workbench(light: 0xD9730D, dark: 0xFFA344)
        public static let success = Color.workbench(light: 0x0F7B6C, dark: 0x4DAB9A)
        public static let failure = Color.workbench(light: 0xE03E3E, dark: 0xFF7369)
        public static let idle = Color.workbench(light: 0xA5A29C, dark: 0x6B6B6B)
    }

    /// Twelve session tag colours. `SessionInfo.color` indexes this list, so a session keeps
    /// its colour on every screen.
    public static let sessionPalette: [Color] = [
        Color.workbench(light: 0xE03E3E, dark: 0xFF7369), // red
        Color.workbench(light: 0xD9730D, dark: 0xFFA344), // orange
        Color.workbench(light: 0xCB912F, dark: 0xFFDC49), // yellow
        Color.workbench(light: 0x6C9B23, dark: 0x9DCC5B), // lime
        Color.workbench(light: 0x0F7B6C, dark: 0x4DAB9A), // green
        Color.workbench(light: 0x0B8A9E, dark: 0x4FC3D6), // teal
        Color.workbench(light: 0x2383E2, dark: 0x529CCA), // blue
        Color.workbench(light: 0x4B5FD6, dark: 0x8A9BF2), // indigo
        Color.workbench(light: 0x9065B0, dark: 0x9A6DD7), // purple
        Color.workbench(light: 0xC14C8A, dark: 0xE255A1), // pink
        Color.workbench(light: 0x9F6B53, dark: 0xBA856F), // brown
        Color.workbench(light: 0x787774, dark: 0x9B9B9B), // grey
    ]

    /// The tag colour of a session.
    public static func sessionColor(_ index: UInt8) -> Color {
        sessionPalette[Int(index) % sessionPalette.count]
    }

    // MARK: Metrics

    public enum Metrics {
        public static let cornerRadius: CGFloat = 6
        public static let sidebarRowHeight: CGFloat = 30
        public static let sidebarIndent: CGFloat = 16
        /// Readable column width of the transcript.
        public static let contentWidth: CGFloat = 760
        /// Space above the transcript's first row, under the window toolbar.
        public static let transcriptTopInset: CGFloat = 28
    }

    // MARK: Type

    public enum Fonts {
        /// Point sizes of the reading text, shared by the SwiftUI fonts below, the composer's
        /// `NSFont` and the transcript's Markdown.
        public enum Size {
            public static let body: CGFloat = 15
            /// Quiet one-line rows of the transcript: step groups, markers, the live status.
            public static let step: CGFloat = 14
            public static let rowTitle: CGFloat = 14
            public static let caption: CGFloat = 13
            public static let mono: CGFloat = 13
        }

        public static let sidebarRow = Font.system(size: 14)
        public static let sidebarSection = Font.system(size: 12, weight: .medium)
        public static let sectionLabel = Font.system(size: 12, weight: .medium)
        public static let body = Font.system(size: Size.body)
        /// A step group's summary, the turn's footer, the live status line.
        public static let step = Font.system(size: Size.step)
        public static let rowTitle = Font.system(size: Size.rowTitle, weight: .medium)
        /// Titles of tool and step rows inside the transcript.
        public static let toolTitle = Font.system(size: Size.caption, weight: .semibold)
        public static let caption = Font.system(size: Size.caption)
        public static let chip = Font.system(size: 11, weight: .medium)
        public static let mono = Font.system(size: Size.mono, design: .monospaced)
        public static let monoTitle = Font.system(size: Size.mono, weight: .semibold, design: .monospaced)
        /// Small glyphs in transcript rows (status icons, row symbols).
        public static let rowIcon = Font.system(size: 12)
        /// Disclosure chevrons.
        public static let chevron = Font.system(size: 9, weight: .semibold)
        public static let pageTitle = Font.system(size: 22, weight: .bold)
    }
}

extension Color {
    /// A colour that follows light/dark appearance, from 0xRRGGBB values.
    static func workbench(light: UInt32, dark: UInt32, lightAlpha: CGFloat = 1, darkAlpha: CGFloat = 1) -> Color {
        func components(_ hex: UInt32) -> (CGFloat, CGFloat, CGFloat) {
            (CGFloat((hex >> 16) & 0xFF) / 255, CGFloat((hex >> 8) & 0xFF) / 255, CGFloat(hex & 0xFF) / 255)
        }
        let (lr, lg, lb) = components(light)
        let (dr, dg, db) = components(dark)
        #if os(iOS)
        return Color(uiColor: UIColor { traits in
            traits.userInterfaceStyle == .dark
                ? UIColor(red: dr, green: dg, blue: db, alpha: darkAlpha)
                : UIColor(red: lr, green: lg, blue: lb, alpha: lightAlpha)
        })
        #else
        return Color(nsColor: NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                ? NSColor(srgbRed: dr, green: dg, blue: db, alpha: darkAlpha)
                : NSColor(srgbRed: lr, green: lg, blue: lb, alpha: lightAlpha)
        })
        #endif
    }
}

// MARK: - Components

/// A row background that shows the hover colour under the pointer, and the selection colour.
public struct HoverHighlight: ViewModifier {
    var isSelected = false
    var cornerRadius = WorkbenchTheme.Metrics.cornerRadius
    @State private var hovering = false

    public func body(content: Content) -> some View {
        content
            .background(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(isSelected ? WorkbenchTheme.selected : hovering ? WorkbenchTheme.hover : .clear)
            )
            .onHover { hovering = $0 }
    }
}

extension View {
    public func hoverHighlight(selected: Bool = false, cornerRadius: CGFloat = WorkbenchTheme.Metrics.cornerRadius) -> some View {
        modifier(HoverHighlight(isSelected: selected, cornerRadius: cornerRadius))
    }

    /// Removes a list's own row chrome so rows draw their own hover and selection.
    public func workbenchRowChrome() -> some View {
        listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: 0, trailing: 0))
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
    }
}

/// Quiet button used in workbench chrome: secondary text, hover fill, no border.
public struct GhostButtonStyle: ButtonStyle {
    public init() {}

    public func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(WorkbenchTheme.secondaryText)
            .padding(.horizontal, 6)
            .padding(.vertical, 4)
            .background(
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill(configuration.isPressed ? WorkbenchTheme.selected : .clear)
            )
            .hoverHighlight(cornerRadius: 5)
            .contentShape(Rectangle())
    }
}

extension ButtonStyle where Self == GhostButtonStyle {
    /// See `GhostButtonStyle`.
    public static var ghost: GhostButtonStyle { GhostButtonStyle() }
}

/// A small filled button for the primary choice on a card (Allow once, Send).
public struct WorkbenchFilledButtonStyle: ButtonStyle {
    var tint: Color = WorkbenchTheme.accent
    @Environment(\.isEnabled) private var isEnabled

    public init(tint: Color = WorkbenchTheme.accent) {
        self.tint = tint
    }

    public func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(tint.opacity(configuration.isPressed ? 0.8 : 1)))
            .opacity(isEnabled ? 1 : 0.5)
            .contentShape(Rectangle())
    }
}

/// A bordered secondary button for cards (Always allow, Reject, recap actions).
public struct WorkbenchOutlineButtonStyle: ButtonStyle {
    public init() {}

    public func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(WorkbenchTheme.text)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(configuration.isPressed ? WorkbenchTheme.selected : WorkbenchTheme.surface))
            .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous).strokeBorder(WorkbenchTheme.divider))
            .hoverHighlight(cornerRadius: 5)
            .contentShape(Rectangle())
    }
}

/// Section title in a workbench sidebar, with optional trailing controls.
public struct SidebarSectionHeader<Trailing: View>: View {
    let title: Text
    let trailing: Trailing

    public init(_ title: LocalizedStringKey, @ViewBuilder trailing: () -> Trailing = { EmptyView() }) {
        self.title = Text(title)
        self.trailing = trailing()
    }

    public var body: some View {
        HStack {
            title
                .font(WorkbenchTheme.Fonts.sidebarSection)
                .foregroundStyle(WorkbenchTheme.tertiaryText)
                .textCase(nil)
            Spacer()
            trailing.foregroundStyle(WorkbenchTheme.secondaryText)
        }
        .padding(.horizontal, 6)
        .padding(.top, 10)
        .padding(.bottom, 2)
    }
}

/// A plain sidebar row: icon, title, optional badge.
public struct SidebarActionRow: View {
    let title: Text
    let icon: String
    var badge: Int?
    var tint: Color?
    var muted: Bool
    var isSelected: Bool
    let action: () -> Void

    public init(_ title: LocalizedStringKey, icon: String, badge: Int? = nil, tint: Color? = nil, muted: Bool = false,
                isSelected: Bool = false, action: @escaping () -> Void) {
        self.title = Text(title)
        self.icon = icon
        self.badge = badge
        self.tint = tint
        self.muted = muted
        self.isSelected = isSelected
        self.action = action
    }

    public var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: icon)
                    .font(.system(size: 13))
                    .foregroundStyle(tint ?? WorkbenchTheme.secondaryText)
                    .frame(width: 20)
                title
                    .font(WorkbenchTheme.Fonts.sidebarRow)
                    .foregroundStyle(muted ? WorkbenchTheme.secondaryText : WorkbenchTheme.sidebarText)
                    .lineLimit(1)
                Spacer(minLength: 4)
                if let badge {
                    Text(verbatim: "\(badge)")
                        .font(WorkbenchTheme.Fonts.caption)
                        .foregroundStyle(WorkbenchTheme.tertiaryText)
                }
            }
            .padding(.horizontal, 6)
            .frame(minHeight: WorkbenchTheme.Metrics.sidebarRowHeight)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .hoverHighlight(selected: isSelected)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// A small coloured tag: the session chip and agent chip of a task, a port, a kind.
public struct TagChip: View {
    let text: String
    let color: Color
    let systemImage: String?
    let filled: Bool
    let action: (() -> Void)?

    /// `text` is shown as-is (a session title, an agent path, a port).
    public init(verbatim text: String, color: Color = WorkbenchTheme.secondaryText, systemImage: String? = nil, filled: Bool = true,
                action: (() -> Void)? = nil) {
        self.text = text
        self.color = color
        self.systemImage = systemImage
        self.filled = filled
        self.action = action
    }

    public var body: some View {
        if let action {
            Button(action: action) { label }
                .buttonStyle(.plain)
        } else {
            label
        }
    }

    private var label: some View {
        HStack(spacing: 4) {
            if let systemImage {
                Image(systemName: systemImage).font(.system(size: 9, weight: .semibold))
            }
            Text(verbatim: text).lineLimit(1).truncationMode(.middle)
        }
        .font(WorkbenchTheme.Fonts.chip)
        .foregroundStyle(color)
        .padding(.horizontal, 6)
        .padding(.vertical, 2)
        .background(RoundedRectangle(cornerRadius: 4, style: .continuous).fill(filled ? color.opacity(0.14) : .clear))
        .overlay(RoundedRectangle(cornerRadius: 4, style: .continuous).strokeBorder(filled ? .clear : color.opacity(0.4)))
        .contentShape(Rectangle())
        .hoverHighlight(cornerRadius: 4)
    }
}

/// A coloured dot for a state; pulses while `active`.
public struct StatusDot: View {
    let color: Color
    let active: Bool
    let size: CGFloat
    @State private var pulse = false

    public init(_ color: Color, active: Bool = false, size: CGFloat = 8) {
        self.color = color
        self.active = active
        self.size = size
    }

    public var body: some View {
        Circle()
            .fill(color)
            .frame(width: size, height: size)
            .overlay {
                if active {
                    Circle()
                        .stroke(color.opacity(0.5), lineWidth: 1.5)
                        .scaleEffect(pulse ? 2 : 1)
                        .opacity(pulse ? 0 : 1)
                        .animation(.easeOut(duration: 1.2).repeatForever(autoreverses: false), value: pulse)
                        .onAppear { pulse = true }
                }
            }
            .frame(width: size * 2, height: size * 2)
            .accessibilityHidden(true)
    }
}
