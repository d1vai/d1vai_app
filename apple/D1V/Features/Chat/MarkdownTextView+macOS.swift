#if os(macOS)
import AppKit
import SwiftUI

/// A run of Markdown text (headings, paragraphs, lists, quotes, rules) in one read-only
/// `NSTextView`, so a selection can cross paragraphs and list items and copies as Markdown-ish
/// plain text. TextKit 1, with `MarkdownLayoutManager` drawing code pills, quote bars and rules.
struct MarkdownTextRun: NSViewRepresentable {
    let text: MarkdownRichText
    let style: MarkdownStyle

    func makeNSView(context: Context) -> MarkdownTextNSView {
        let view = MarkdownTextNSView.make(style: style)
        view.show(text, style: style)
        return view
    }

    func updateNSView(_ view: MarkdownTextNSView, context: Context) {
        view.show(text, style: style)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView view: MarkdownTextNSView, context: Context) -> CGSize? {
        if let width = proposal.width, width.isFinite, width > 0 {
            return CGSize(width: width, height: view.measure(width: width).height)
        }
        // Ideal size: the widest line, unwrapped up to a generous limit.
        return view.measure(width: 10_000)
    }
}

final class MarkdownTextNSView: NSTextView {
    private(set) var source: MarkdownRichText?
    private var measured: (width: CGFloat, size: CGSize)?
    /// How many times a text was put in the view (each one is laid out again), for tests.
    private(set) var loads = 0

    static func make(style: MarkdownStyle) -> MarkdownTextNSView {
        let storage = NSTextStorage()
        let layout = MarkdownLayoutManager()
        layout.style = style
        storage.addLayoutManager(layout)
        let container = NSTextContainer(size: CGSize(width: 600, height: CGFloat.greatestFiniteMagnitude))
        container.widthTracksTextView = true
        container.lineFragmentPadding = 0
        layout.addTextContainer(container)
        let view = MarkdownTextNSView(frame: .zero, textContainer: container)
        view.isEditable = false
        view.isSelectable = true
        view.isRichText = true
        view.drawsBackground = false
        view.textContainerInset = .zero
        view.isVerticallyResizable = false
        view.isHorizontallyResizable = false
        view.usesFindBar = false
        view.isAutomaticLinkDetectionEnabled = false
        view.displaysLinkToolTips = true
        view.linkTextAttributes = [
            .foregroundColor: style.link,
            .underlineStyle: NSUnderlineStyle.single.rawValue,
            .underlineColor: style.link.withAlphaComponent(0.35),
            .cursor: NSCursor.pointingHand,
        ]
        return view
    }

    func show(_ text: MarkdownRichText, style: MarkdownStyle) {
        if let layout = layoutManager as? MarkdownLayoutManager, layout.style != style {
            layout.style = style
            linkTextAttributes?[.foregroundColor] = style.link
            needsDisplay = true
        }
        guard source !== text else { return }
        source = text
        loads += 1
        measured = nil
        textStorage?.setAttributedString(text.string)
        invalidateIntrinsicContentSize()
    }

    /// Size of the laid-out text at `width`; remembered until the text or width changes.
    func measure(width: CGFloat) -> CGSize {
        if let measured, abs(measured.width - width) < 0.5 { return measured.size }
        guard let container = textContainer, let layout = layoutManager else { return .zero }
        // SwiftUI probes the ideal width even after the view has its final frame.
        // AppKit only resets a tracking container on resize. Never leave a mounted
        // text view laid out at a speculative width (e.g. 10,000 points).
        let displayedWidth = bounds.width
        defer {
            if displayedWidth > 0, abs(container.size.width - displayedWidth) >= 0.5 {
                container.size = CGSize(width: displayedWidth, height: CGFloat.greatestFiniteMagnitude)
            }
        }
        if abs(container.size.width - width) >= 0.5 {
            container.size = CGSize(width: width, height: CGFloat.greatestFiniteMagnitude)
        }
        layout.ensureLayout(for: container)
        let used = layout.usedRect(for: container)
        let size = CGSize(width: min(width, ceil(used.width)), height: ceil(used.height))
        measured = (width, size)
        return size
    }

    override func copy(_ sender: Any?) {
        guard let storage = textStorage else { return super.copy(sender) }
        let parts = selectedRanges.map(\.rangeValue).filter { $0.length > 0 }.map {
            Self.plainText(storage.attributedSubstring(from: $0))
        }
        guard !parts.isEmpty else { return }
        ChatPasteboard.copy(parts.joined(separator: "\n"))
    }

    /// The text as it is copied: list markers and checkboxes as Markdown, rules as `---`,
    /// in-paragraph line breaks as newlines.
    static func plainText(_ text: NSAttributedString) -> String {
        var result = ""
        text.enumerateAttribute(.markdownCopyText, in: NSRange(location: 0, length: text.length)) { value, range, _ in
            if let replacement = value as? String {
                result += replacement
            } else {
                result += (text.string as NSString).substring(with: range)
            }
        }
        return result
            .replacingOccurrences(of: "\u{2028}", with: "\n")
            .replacingOccurrences(of: "\u{200B}", with: "")
            .replacingOccurrences(of: "\u{FFFC}", with: "")
            .replacingOccurrences(of: "\u{2003}", with: "")
    }
}

/// Draws what attributes cannot: rounded pills behind inline code, bars beside quotes, rules.
final class MarkdownLayoutManager: NSLayoutManager {
    var style = MarkdownStyle.chat

    override func drawBackground(forGlyphRange glyphsToShow: NSRange, at origin: NSPoint) {
        if let storage = textStorage, let container = textContainers.first {
            let characters = characterRange(forGlyphRange: glyphsToShow, actualGlyphRange: nil)
            drawQuoteBars(storage, characters, origin)
            drawRules(storage, characters, container, origin)
            drawCodePills(storage, characters, container, origin)
        }
        super.drawBackground(forGlyphRange: glyphsToShow, at: origin)
    }

    override func drawGlyphs(forGlyphRange glyphsToShow: NSRange, at origin: NSPoint) {
        super.drawGlyphs(forGlyphRange: glyphsToShow, at: origin)
        guard let storage = textStorage, let container = textContainers.first else { return }
        let characters = characterRange(forGlyphRange: glyphsToShow, actualGlyphRange: nil)
        storage.enumerateAttribute(.markdownCheckbox, in: characters) { value, range, _ in
            guard let checked = (value as? NSNumber)?.boolValue,
                  let font = storage.attribute(.font, at: range.location, effectiveRange: nil) as? NSFont else { return }
            let glyph = glyphIndexForCharacter(at: range.location)
            let line = lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
            let bounds = boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: container)
            let side = (font.pointSize * 0.95).rounded()
            let baseline = line.minY + location(forGlyphAt: glyph).y
            let box = NSRect(x: origin.x + bounds.maxX - side, y: origin.y + baseline - font.capHeight / 2 - side / 2, width: side, height: side)
            Self.drawCheckbox(in: box, checked: checked, style: style)
        }
    }

    static func drawCheckbox(in box: NSRect, checked: Bool, style: MarkdownStyle) {
        let radius = box.width * 0.24
        if checked {
            style.checkbox.setFill()
            NSBezierPath(roundedRect: box, xRadius: radius, yRadius: radius).fill()
            let check = NSBezierPath()
            check.move(to: NSPoint(x: box.minX + box.width * 0.26, y: box.minY + box.height * 0.52))
            check.line(to: NSPoint(x: box.minX + box.width * 0.43, y: box.minY + box.height * 0.69))
            check.line(to: NSPoint(x: box.minX + box.width * 0.75, y: box.minY + box.height * 0.33))
            check.lineWidth = max(1.5, box.width * 0.12)
            check.lineCapStyle = .round
            check.lineJoinStyle = .round
            NSColor.white.setStroke()
            check.stroke()
        } else {
            let path = NSBezierPath(roundedRect: box.insetBy(dx: 0.6, dy: 0.6), xRadius: radius, yRadius: radius)
            path.lineWidth = 1.2
            style.secondaryText.withAlphaComponent(0.6).setStroke()
            path.stroke()
        }
    }

    private func drawQuoteBars(_ storage: NSTextStorage, _ characters: NSRange, _ origin: NSPoint) {
        storage.enumerateAttribute(.markdownQuoteBars, in: characters) { value, range, _ in
            guard let bars = value as? [NSNumber], !bars.isEmpty else { return }
            var top = CGFloat.greatestFiniteMagnitude
            var bottom = -CGFloat.greatestFiniteMagnitude
            enumerateLineFragments(forGlyphRange: glyphRange(forCharacterRange: range, actualCharacterRange: nil)) { _, used, _, _, _ in
                top = min(top, used.minY)
                bottom = max(bottom, used.maxY)
            }
            guard top < bottom else { return }
            style.quoteBar.setFill()
            for bar in bars {
                let rect = NSRect(x: origin.x + CGFloat(bar.doubleValue), y: origin.y + top + 1, width: 3, height: bottom - top - 2)
                NSBezierPath(roundedRect: rect, xRadius: 1.5, yRadius: 1.5).fill()
            }
        }
    }

    private func drawRules(_ storage: NSTextStorage, _ characters: NSRange, _ container: NSTextContainer, _ origin: NSPoint) {
        storage.enumerateAttribute(.markdownRule, in: characters) { value, range, _ in
            guard let indent = value as? NSNumber else { return }
            let glyph = glyphIndexForCharacter(at: range.location)
            let line = lineFragmentUsedRect(forGlyphAt: glyph, effectiveRange: nil)
            let x = origin.x + CGFloat(indent.doubleValue)
            let rect = NSRect(x: x, y: origin.y + line.midY.rounded() - 0.5, width: container.size.width - CGFloat(indent.doubleValue), height: 1)
            style.border.setFill()
            rect.fill(using: .sourceOver)
        }
    }

    private func drawCodePills(_ storage: NSTextStorage, _ characters: NSRange, _ container: NSTextContainer, _ origin: NSPoint) {
        storage.enumerateAttribute(.markdownInlineCode, in: characters) { value, range, _ in
            guard value != nil, let font = storage.attribute(.font, at: range.location, effectiveRange: nil) as? NSFont else { return }
            let pad = (font.pointSize / 0.9 * 0.3).rounded()
            let glyphs = glyphRange(forCharacterRange: range, actualCharacterRange: nil)
            style.inlineCodeBackground.setFill()
            enumerateLineFragments(forGlyphRange: glyphs) { lineRect, _, _, lineGlyphs, _ in
                let part = NSIntersectionRange(glyphs, lineGlyphs)
                guard part.length > 0 else { return }
                var bounds = self.boundingRect(forGlyphRange: part, in: container)
                // The last glyph's advance includes the kerning added after it.
                let endsRun = NSMaxRange(part) == NSMaxRange(glyphs)
                bounds.origin.x -= pad * 0.75
                bounds.size.width += pad * 0.75 - (endsRun ? pad * 0.25 : -pad * 0.5)
                let baseline = lineRect.minY + self.location(forGlyphAt: part.location).y
                let rect = NSRect(x: origin.x + bounds.minX, y: origin.y + baseline - font.ascender - 1.5,
                                  width: bounds.width, height: font.ascender - font.descender + 3)
                NSBezierPath(roundedRect: rect, xRadius: 4, yRadius: 4).fill()
            }
        }
    }
}
#endif
