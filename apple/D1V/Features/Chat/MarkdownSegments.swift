#if os(macOS)
import AppKit

/// A reply laid out for display: runs of text (headings, paragraphs, lists, quotes, rules) as
/// one attributed string each, so a selection can run across them, and the blocks that need
/// their own views (code, tables, images) in between.
struct MarkdownSegment: Equatable {
    enum Kind: Equatable {
        case text(MarkdownRichText)
        case code(language: String?, code: String)
        case table(header: [String], rows: [[String]], alignments: [MarkdownTableAlignment])
        case image(source: String, alt: String)
    }

    var kind: Kind
    /// Leading indent in points (a code block inside a list item lines up with its text).
    var indent: CGFloat
}

/// An attributed string compared by identity: built once per text and style, then cached.
final class MarkdownRichText: Equatable {
    let string: NSAttributedString
    init(_ string: NSAttributedString) { self.string = string }
    static func == (lhs: MarkdownRichText, rhs: MarkdownRichText) -> Bool { lhs === rhs }
}

extension NSAttributedString.Key {
    /// Inline code: drawn on a rounded pill by `MarkdownLayoutManager`.
    static let markdownInlineCode = NSAttributedString.Key("d1v.markdown.inlineCode")
    /// Block quote: an array of bar x positions (one per nesting level).
    static let markdownQuoteBars = NSAttributedString.Key("d1v.markdown.quoteBars")
    /// A task list checkbox (true when checked), drawn over an em space.
    static let markdownCheckbox = NSAttributedString.Key("d1v.markdown.checkbox")
    /// A horizontal rule paragraph: its left indent.
    static let markdownRule = NSAttributedString.Key("d1v.markdown.rule")
    /// What a range is copied as when it differs from its characters (list markers, checkboxes).
    static let markdownCopyText = NSAttributedString.Key("d1v.markdown.copyText")
}

/// Turns parsed blocks into segments with a `MarkdownStyle`.
struct MarkdownSegmentBuilder {
    let style: MarkdownStyle

    private var segments: [MarkdownSegment] = []
    private var current = NSMutableAttributedString()
    private var previous: Previous = .none

    private enum Previous: Equatable {
        case none, heading, paragraph, item(tight: Bool), rule
    }

    private struct Context {
        var indent: CGFloat = 0
        var listLevel = 0
        var quoteBars: [CGFloat] = []
        var secondary = false
        /// The marker of a list item, put before the item's first paragraph.
        var marker: Marker?
        var tightList = false
        var inItem = false
    }

    private struct Marker {
        var text: NSAttributedString
        var copyText: String
        var markerEnd: CGFloat
        var parentIndent: CGFloat
    }

    init(style: MarkdownStyle) {
        self.style = style
    }

    static func segments(for blocks: [MarkdownBlock], style: MarkdownStyle) -> [MarkdownSegment] {
        var builder = MarkdownSegmentBuilder(style: style)
        var context = Context()
        builder.emit(blocks, &context)
        builder.flushText()
        return builder.segments
    }

    // MARK: Fonts

    private var bodyFont: NSFont { .systemFont(ofSize: style.bodySize) }

    private func font(size: CGFloat, bold: Bool, italic: Bool, code: Bool) -> NSFont {
        var font: NSFont = code ? .monospacedSystemFont(ofSize: size, weight: bold ? .semibold : .regular)
            : .systemFont(ofSize: size, weight: bold ? .semibold : .regular)
        if italic { font = NSFontManager.shared.convert(font, toHaveTrait: .italicFontMask) }
        return font
    }

    // MARK: Blocks

    private mutating func emit(_ blocks: [MarkdownBlock], _ context: inout Context) {
        for block in blocks {
            switch block {
            case .heading(let level, let text):
                let size = style.headingSize(level)
                let spacing = spacingBefore(.heading, headingLevel: level)
                appendParagraph(text, context: &context, size: size, bold: true, spacingBefore: spacing,
                                color: context.secondary ? style.secondaryText : style.text, kind: .heading)
            case .paragraph(let text):
                let kind: Previous = context.inItem ? .item(tight: context.tightList) : .paragraph
                appendParagraph(text, context: &context, size: style.bodySize, bold: false, spacingBefore: spacingBefore(kind),
                                color: context.secondary ? style.secondaryText : style.text, kind: kind)
            case .list(let ordered, let start, let items):
                emitList(ordered: ordered, start: start, items: items, &context)
            case .quote(let inner):
                var quote = context
                quote.quoteBars.append(context.indent + 1)
                quote.indent += (style.bodySize * 1.15).rounded()
                quote.secondary = true
                emitPendingMarker(&quote)
                quote.marker = nil
                emit(inner, &quote)
                context.marker = nil
            case .rule:
                emitPendingMarker(&context)
                appendRule(context)
            case .code(let language, let code, _):
                emitPendingMarker(&context)
                flushText()
                segments.append(MarkdownSegment(kind: .code(language: language, code: code), indent: context.indent))
            case .table(let header, let rows, let alignments):
                emitPendingMarker(&context)
                flushText()
                segments.append(MarkdownSegment(kind: .table(header: header, rows: rows, alignments: alignments), indent: context.indent))
            case .image(let source, let alt):
                emitPendingMarker(&context)
                flushText()
                segments.append(MarkdownSegment(kind: .image(source: source, alt: alt), indent: context.indent))
            }
        }
    }

    private mutating func emitList(ordered: Bool, start: Int, items: [MarkdownListItem], _ context: inout Context) {
        emitPendingMarker(&context)
        let body = bodyFont
        let isTask = items.contains { $0.checked != nil }
        // Loose when an item holds more than one paragraph.
        let tight = !items.contains { $0.blocks.filter { if case .paragraph = $0 { return true } else { return false } }.count > 1 }
        let gap = (style.bodySize * 0.5).rounded()
        let markerBox: CGFloat
        if ordered {
            let widest = "\(start + max(items.count - 1, 0))." as NSString
            markerBox = max(ceil(widest.size(withAttributes: [.font: body]).width) + gap, (style.bodySize * 1.6).rounded())
        } else {
            markerBox = (style.bodySize * (isTask ? 1.75 : 1.6)).rounded()
        }
        let contentStart = context.indent + markerBox
        for (index, item) in items.enumerated() {
            var inner = context
            inner.indent = contentStart
            inner.listLevel = context.listLevel + 1
            inner.tightList = tight
            inner.inItem = true
            inner.marker = Marker(text: markerText(ordered: ordered, number: start + index, checked: item.checked, level: context.listLevel),
                                  copyText: String(repeating: "  ", count: context.listLevel)
                                    + (item.checked.map { $0 ? "- [x] " : "- [ ] " } ?? (ordered ? "\(start + index). " : "- ")),
                                  markerEnd: contentStart - gap, parentIndent: context.indent)
            if item.blocks.isEmpty {
                appendParagraph("", context: &inner, size: style.bodySize, bold: false, spacingBefore: spacingBefore(.item(tight: tight)),
                                color: style.text, kind: .item(tight: tight))
            }
            emit(item.blocks, &inner)
            emitPendingMarker(&inner)
        }
    }

    private func markerText(ordered: Bool, number: Int, checked: Bool?, level: Int) -> NSAttributedString {
        let body = bodyFont
        if let checked {
            // An em space the layout manager draws the box over (attachments do not follow dark mode).
            return NSAttributedString(string: "\u{2003}", attributes: [
                .font: body,
                .markdownCheckbox: NSNumber(value: checked),
            ])
        }
        if ordered {
            return NSAttributedString(string: "\(number).", attributes: [
                .font: NSFont.monospacedDigitSystemFont(ofSize: style.bodySize, weight: .regular),
                .foregroundColor: style.secondaryText,
            ])
        }
        let bullets = ["•", "◦", "▪︎"]
        return NSAttributedString(string: bullets[level % bullets.count], attributes: [
            .font: NSFont.systemFont(ofSize: style.bodySize, weight: .bold),
            .foregroundColor: style.tertiaryText,
        ])
    }

    /// Puts a list marker that no paragraph took (the item starts with code or a nested list) on its own line.
    private mutating func emitPendingMarker(_ context: inout Context) {
        guard context.marker != nil else { return }
        appendParagraph("", context: &context, size: style.bodySize, bold: false,
                        spacingBefore: spacingBefore(.item(tight: context.tightList)), color: style.text, kind: .item(tight: context.tightList))
    }

    private func spacingBefore(_ kind: Previous, headingLevel: Int = 0) -> CGFloat {
        switch (previous, kind) {
        case (.none, _): return 0
        case (_, .heading): return style.headingSpacing(headingLevel)
        case (.heading, _): return (style.bodySize * 0.45).rounded()
        case (.item(true), .item(true)): return style.itemSpacing
        default: return style.blockSpacing
        }
    }

    private func paragraphStyle(firstIndent: CGFloat, indent: CGFloat, spacingBefore: CGFloat, size: CGFloat,
                                tabs: [NSTextTab] = []) -> NSParagraphStyle {
        let paragraph = NSMutableParagraphStyle()
        paragraph.firstLineHeadIndent = firstIndent
        paragraph.headIndent = indent
        paragraph.paragraphSpacingBefore = spacingBefore
        let font = NSFont.systemFont(ofSize: size)
        let natural = font.ascender - font.descender + font.leading
        paragraph.lineSpacing = max(0, (size * 1.45).rounded() - natural)
        paragraph.tabStops = tabs
        paragraph.defaultTabInterval = 0
        paragraph.lineBreakMode = .byWordWrapping
        return paragraph
    }

    private mutating func appendParagraph(_ markdown: String, context: inout Context, size: CGFloat, bold: Bool, spacingBefore: CGFloat,
                                          color: NSColor, kind: Previous) {
        let paragraphText = NSMutableAttributedString()
        var firstIndent = context.indent
        var tabs: [NSTextTab] = []
        if let marker = context.marker {
            firstIndent = marker.parentIndent
            tabs = [NSTextTab(textAlignment: .right, location: marker.markerEnd), NSTextTab(textAlignment: .left, location: context.indent)]
            let prefix = NSMutableAttributedString(string: "\t", attributes: [.font: bodyFont])
            prefix.append(marker.text)
            prefix.append(NSAttributedString(string: "\t", attributes: [.font: bodyFont]))
            prefix.addAttribute(.markdownCopyText, value: marker.copyText, range: NSRange(location: 0, length: prefix.length))
            paragraphText.append(prefix)
            context.marker = nil
        }
        paragraphText.append(inline(markdown, size: size, bold: bold, color: color))
        if paragraphText.length == 0 { paragraphText.append(NSAttributedString(string: "\u{200B}", attributes: [.font: bodyFont])) }
        let whole = NSRange(location: 0, length: paragraphText.length)
        paragraphText.addAttribute(.paragraphStyle, value: paragraphStyle(firstIndent: firstIndent, indent: context.indent,
                                                                          spacingBefore: current.length == 0 ? 0 : spacingBefore,
                                                                          size: size, tabs: tabs), range: whole)
        if !context.quoteBars.isEmpty {
            paragraphText.addAttribute(.markdownQuoteBars, value: context.quoteBars.map { NSNumber(value: Double($0)) }, range: whole)
        }
        appendToCurrent(paragraphText)
        previous = kind
    }

    private mutating func appendRule(_ context: Context) {
        let spacing = current.length == 0 ? 0 : style.blockSpacing
        let rule = NSMutableAttributedString(string: "\u{200B}", attributes: [
            .font: NSFont.systemFont(ofSize: style.bodySize * 0.5),
            .markdownRule: NSNumber(value: Double(context.indent)),
            .markdownCopyText: "---",
        ])
        let paragraph = NSMutableParagraphStyle()
        paragraph.paragraphSpacingBefore = spacing
        paragraph.paragraphSpacing = 0
        paragraph.firstLineHeadIndent = context.indent
        paragraph.headIndent = context.indent
        rule.addAttribute(.paragraphStyle, value: paragraph, range: NSRange(location: 0, length: rule.length))
        appendToCurrent(rule)
        previous = .rule
    }

    private mutating func appendToCurrent(_ paragraph: NSAttributedString) {
        if current.length > 0 {
            // A paragraph's terminator belongs to it: give it the previous paragraph's plain attributes.
            var attributes = current.attributes(at: current.length - 1, effectiveRange: nil)
            for key in [NSAttributedString.Key.attachment, .markdownCopyText, .link, .markdownInlineCode, .kern, .strikethroughStyle] {
                attributes[key] = nil
            }
            current.append(NSAttributedString(string: "\n", attributes: attributes))
        }
        current.append(paragraph)
    }

    private mutating func flushText() {
        guard current.length > 0 else { return }
        segments.append(MarkdownSegment(kind: .text(MarkdownRichText(current)), indent: 0))
        current = NSMutableAttributedString()
        previous = .none
    }

    // MARK: Inline

    /// Inline Markdown as attributed text: bold, italic, strikethrough, code pills and links.
    /// Line breaks inside a paragraph stay line breaks (U+2028) without starting a paragraph.
    func inline(_ markdown: String, size: CGFloat, bold: Bool, color: NSColor) -> NSAttributedString {
        let result = NSMutableAttributedString()
        guard !markdown.isEmpty else { return result }
        let parsed = MarkdownInline.parsed(markdown)
        let codePad = (size * 0.3).rounded()
        for run in parsed.runs {
            let intent = run.inlinePresentationIntent ?? []
            let isCode = intent.contains(.code)
            var text = String(parsed[run.range].characters)
            text = text.replacingOccurrences(of: "\n", with: "\u{2028}")
            guard !text.isEmpty else { continue }
            var attributes: [NSAttributedString.Key: Any] = [
                .font: font(size: isCode ? (size * 0.9).rounded() : size, bold: bold || intent.contains(.stronglyEmphasized),
                            italic: intent.contains(.emphasized), code: isCode),
                .foregroundColor: color,
            ]
            if intent.contains(.strikethrough) {
                attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue
                attributes[.foregroundColor] = style.secondaryText
            }
            if let link = run.link {
                attributes[.link] = link
            }
            if isCode {
                attributes[.markdownInlineCode] = true
                // Room for the pill on both sides: kerning after the character before and the last one inside.
                if result.length > 0 {
                    let last = NSRange(location: result.length - 1, length: 1)
                    let kern = (result.attribute(.kern, at: last.location, effectiveRange: nil) as? CGFloat) ?? 0
                    result.addAttribute(.kern, value: kern + codePad, range: last)
                }
            }
            let piece = NSMutableAttributedString(string: text, attributes: attributes)
            if isCode {
                piece.addAttribute(.kern, value: codePad, range: NSRange(location: piece.length - 1, length: 1))
            }
            result.append(piece)
        }
        return result
    }
}
#endif
