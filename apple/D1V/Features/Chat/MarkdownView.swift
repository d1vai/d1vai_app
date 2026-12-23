import SwiftUI

/// Renders assistant Markdown natively, styled by the environment's `MarkdownStyle`.
///
/// On macOS, runs of text (headings, paragraphs, lists, quotes) are one TextKit view each, so
/// a selection can span them; code blocks, tables and images are their own views between them.
/// On iOS every block is a SwiftUI view.
///
/// Each view keeps what it rendered (`MarkdownRenderState`), so while it shows the same text it
/// never parses, styles or lays out again, whatever happens to the shared cache: the settled part
/// of a streaming reply stays the same objects until the cut moves. The shared cache only saves
/// work for a view that is created again (a row scrolled back into view). The view is also
/// `Equatable`, so a parent re-rendering with the same text does not evaluate its body.
struct MarkdownView: View, Equatable {
    let text: String
    @Environment(\.markdownStyle) private var style
    @State private var rendered = MarkdownRenderState()

    init(text: String) {
        self.text = text
    }

    static func == (lhs: MarkdownView, rhs: MarkdownView) -> Bool { lhs.text == rhs.text }

    var body: some View {
        #if os(macOS)
        MarkdownSegmentsView(segments: rendered.segments(for: text, style: style), style: style)
        #else
        MarkdownBlocksView(blocks: rendered.blocks(for: text), style: style)
        #endif
    }
}

/// What one `MarkdownView` rendered last, kept for as long as the view lives. Returns the same
/// objects while the text and style are unchanged; only a new text or style builds again (through
/// `MarkdownRenderCache`, which may or may not still hold it). Not observable: reading it never
/// invalidates a view.
final class MarkdownRenderState {
    private var text: String?
    private var styleId: String?
    private var blocks: [MarkdownBlock] = []
    #if os(macOS)
    private var segments: [MarkdownSegment] = []
    #endif
    /// How many times this view built its content, for tests.
    private(set) var builds = 0

    func blocks(for text: String) -> [MarkdownBlock] {
        if self.text != text || styleId != nil {
            blocks = MarkdownRenderCache.blocks(for: text)
            self.text = text
            styleId = nil
            builds += 1
        }
        return blocks
    }

    #if os(macOS)
    func segments(for text: String, style: MarkdownStyle) -> [MarkdownSegment] {
        if self.text != text || styleId != style.id {
            segments = MarkdownRenderCache.segments(for: text, style: style)
            self.text = text
            styleId = style.id
            builds += 1
        }
        return segments
    }
    #endif
}

/// Parsed blocks, laid-out segments and highlighted code by their text, so a row that scrolls back
/// into view or is evaluated again does not parse, style or highlight again. Bounded by text length.
enum MarkdownRenderCache {
    private final class Box<Value>: NSObject {
        let value: Value
        init(_ value: Value) { self.value = value }
    }

    private static let blockCache: NSCache<NSString, Box<[MarkdownBlock]>> = {
        let cache = NSCache<NSString, Box<[MarkdownBlock]>>()
        cache.totalCostLimit = 4_000_000
        return cache
    }()

    private static let codeCache: NSCache<NSString, Box<AttributedString>> = {
        let cache = NSCache<NSString, Box<AttributedString>>()
        cache.totalCostLimit = 2_000_000
        return cache
    }()

    /// Drops everything (tests use it to show that views do not depend on the cache).
    static func removeAll() {
        blockCache.removeAllObjects()
        codeCache.removeAllObjects()
        #if os(macOS)
        segmentCache.removeAllObjects()
        #endif
    }

    static func blocks(for text: String) -> [MarkdownBlock] {
        let key = text as NSString
        if let hit = blockCache.object(forKey: key) { return hit.value }
        let blocks = MarkdownDocument.parse(text)
        blockCache.setObject(Box(blocks), forKey: key, cost: key.length)
        return blocks
    }

    #if os(macOS)
    private static let segmentCache: NSCache<NSString, Box<[MarkdownSegment]>> = {
        let cache = NSCache<NSString, Box<[MarkdownSegment]>>()
        cache.totalCostLimit = 4_000_000
        return cache
    }()

    static func segments(for text: String, style: MarkdownStyle) -> [MarkdownSegment] {
        let key = "\(style.id)\u{0}\(text)" as NSString
        if let hit = segmentCache.object(forKey: key) { return hit.value }
        let segments = MarkdownSegmentBuilder.segments(for: blocks(for: text), style: style)
        segmentCache.setObject(Box(segments), forKey: key, cost: key.length)
        return segments
    }
    #endif

    static func highlighted(_ code: String, language: String?) -> AttributedString {
        let key = "\(language ?? "")\u{0}\(code)" as NSString
        if let hit = codeCache.object(forKey: key) { return hit.value }
        let attributed = CodeHighlighting.attributed(code, language: language)
        codeCache.setObject(Box(attributed), forKey: key, cost: key.length)
        return attributed
    }
}

#if os(macOS)
private struct MarkdownSegmentsView: View, Equatable {
    let segments: [MarkdownSegment]
    let style: MarkdownStyle

    var body: some View {
        VStack(alignment: .leading, spacing: style.blockSpacing) {
            ForEach(Array(segments.enumerated()), id: \.offset) { _, segment in
                MarkdownSegmentView(segment: segment, style: style).equatable()
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct MarkdownSegmentView: View, Equatable {
    let segment: MarkdownSegment
    let style: MarkdownStyle

    var body: some View {
        Group {
            switch segment.kind {
            case .text(let text):
                MarkdownTextRun(text: text, style: style)
            case .code(let language, let code):
                CodeBlockView(code: code, language: language)
            case .table(let header, let rows, let alignments):
                MarkdownTableView(header: header, rows: rows, alignments: alignments, style: style)
            case .image(let source, let alt):
                MarkdownImageView(source: source, alt: alt, style: style)
            }
        }
        .padding(.leading, segment.indent)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
#endif

/// Each block as a SwiftUI view (the iOS renderer).
private struct MarkdownBlocksView: View {
    let blocks: [MarkdownBlock]
    let style: MarkdownStyle

    var body: some View {
        VStack(alignment: .leading, spacing: style.blockSpacing) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in
                MarkdownBlockView(block: block, style: style).equatable()
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct MarkdownBlockView: View, Equatable {
    let block: MarkdownBlock
    let style: MarkdownStyle

    var body: some View {
        switch block {
        case .heading(let level, let text):
            Text(MarkdownInline.attributed(text, style: style))
                .font(.system(size: style.headingSize(level), weight: .semibold))
                .foregroundStyle(style.text.swiftUI)
                .padding(.top, style.headingSpacing(level) - style.blockSpacing)
                .accessibilityAddTraits(.isHeader)
        case .paragraph(let text):
            Text(MarkdownInline.attributed(text, style: style))
                .font(.system(size: style.bodySize))
                .foregroundStyle(style.text.swiftUI)
                .lineSpacing(style.lineHeight - style.bodySize * 1.2)
                .fixedSize(horizontal: false, vertical: true)
        case .code(let language, let code, _):
            CodeBlockView(code: code, language: language)
        case .list(let ordered, let start, let items):
            VStack(alignment: .leading, spacing: style.itemSpacing) {
                ForEach(Array(items.enumerated()), id: \.offset) { index, item in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        marker(ordered: ordered, number: start + index, checked: item.checked)
                        MarkdownBlocksView(blocks: item.blocks, style: style)
                    }
                }
            }
        case .quote(let blocks):
            MarkdownBlocksView(blocks: blocks, style: style)
                .foregroundStyle(style.secondaryText.swiftUI)
                .padding(.leading, 14)
                .overlay(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 1.5).fill(style.quoteBar.swiftUI).frame(width: 3)
                }
        case .table(let header, let rows, let alignments):
            MarkdownTableView(header: header, rows: rows, alignments: alignments, style: style)
        case .image(let source, let alt):
            MarkdownImageView(source: source, alt: alt, style: style)
        case .rule:
            Rectangle().fill(style.border.swiftUI).frame(height: 1).padding(.vertical, 4)
        }
    }

    @ViewBuilder
    private func marker(ordered: Bool, number: Int, checked: Bool?) -> some View {
        if let checked {
            Image(systemName: checked ? "checkmark.square.fill" : "square")
                .foregroundStyle(checked ? style.checkbox.swiftUI : style.tertiaryText.swiftUI)
                .accessibilityLabel(checked ? Text("Completed") : Text("Not completed"))
        } else if ordered {
            Text(verbatim: "\(number).")
                .font(.system(size: style.bodySize).monospacedDigit())
                .foregroundStyle(style.secondaryText.swiftUI)
        } else {
            Text(verbatim: "•")
                .font(.system(size: style.bodySize, weight: .bold))
                .foregroundStyle(style.tertiaryText.swiftUI)
        }
    }
}

/// A table: header row on a tint, zebra rows, hairlines between rows, column alignment from the
/// separator row. Scrolls sideways when wider than the column.
struct MarkdownTableView: View, Equatable {
    let header: [String]
    let rows: [[String]]
    let alignments: [MarkdownTableAlignment]
    let style: MarkdownStyle

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            MarkdownTableLayout(columns: columns) {
                ForEach(0..<(rows.count + 1) * columns, id: \.self) { index in
                    let row = index / columns, column = index % columns
                    let line = row == 0 ? header : rows[row - 1]
                    cell(column < line.count ? line[column] : "", column: column, bold: row == 0)
                        .background(row == 0 ? style.tableHeader.swiftUI : row % 2 == 0 ? style.tableStripe.swiftUI : Color.clear)
                        .overlay(alignment: .top) {
                            if row > 0 { Rectangle().fill(style.border.swiftUI).frame(height: 1) }
                        }
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: style.cornerRadius, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: style.cornerRadius, style: .continuous).strokeBorder(style.border.swiftUI)
            }
            .padding(1)
        }
        #if os(macOS)
        .textSelection(.enabled)
        #endif
    }

    private var columns: Int { max(1, header.count) }

    private func cell(_ text: String, column: Int, bold: Bool) -> some View {
        let alignment = column < alignments.count ? alignments[column] : .leading
        let horizontal: HorizontalAlignment = alignment == .center ? .center : alignment == .trailing ? .trailing : .leading
        let frameAlignment = Alignment(horizontal: horizontal, vertical: .center)
        return Text(MarkdownInline.attributed(text, style: style))
            .font(.system(size: style.bodySize - 1, weight: bold ? .semibold : .regular))
            .foregroundStyle(style.text.swiftUI)
            .multilineTextAlignment(alignment == .center ? .center : alignment == .trailing ? .trailing : .leading)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: frameAlignment)
    }
}

/// Places a table's cells, given row by row. A column is as wide as its widest cell on one line,
/// up to a limit where text wraps, and a row is as tall as its tallest cell at those widths.
/// (`Grid` in a horizontal scroll view takes the height a cell has on one line, so wrapped cells
/// ran into the rows around them.)
struct MarkdownTableLayout: Layout {
    let columns: Int
    var minWidth: CGFloat = 72
    var maxWidth: CGFloat = 384

    struct Cache {
        var widths: [CGFloat] = []
        var heights: [CGFloat] = []
    }

    func makeCache(subviews: Subviews) -> Cache {
        var widths = [CGFloat](repeating: minWidth, count: columns)
        for (index, cell) in subviews.enumerated() {
            let ideal = cell.sizeThatFits(.unspecified).width.rounded(.up)
            widths[index % columns] = max(widths[index % columns], min(ideal, maxWidth))
        }
        var heights = [CGFloat](repeating: 0, count: (subviews.count + columns - 1) / columns)
        for (index, cell) in subviews.enumerated() {
            let height = cell.sizeThatFits(ProposedViewSize(width: widths[index % columns], height: nil)).height.rounded(.up)
            heights[index / columns] = max(heights[index / columns], height)
        }
        return Cache(widths: widths, heights: heights)
    }

    func updateCache(_ cache: inout Cache, subviews: Subviews) { cache = makeCache(subviews: subviews) }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) -> CGSize {
        CGSize(width: cache.widths.reduce(0, +), height: cache.heights.reduce(0, +))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) {
        var y = bounds.minY
        for (row, height) in cache.heights.enumerated() {
            var x = bounds.minX
            for (column, width) in cache.widths.enumerated() where row * columns + column < subviews.count {
                subviews[row * columns + column].place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(width: width, height: height))
                x += width
            }
            y += height
        }
    }
}

/// An image paragraph: loaded from an http(s) URL; anything else shows its alt text.
struct MarkdownImageView: View, Equatable {
    let source: String
    let alt: String
    let style: MarkdownStyle

    var body: some View {
        if let url = URL(string: source), ["http", "https"].contains(url.scheme?.lowercased() ?? "") {
            AsyncImage(url: url) { phase in
                if let image = phase.image {
                    image.resizable().scaledToFit()
                        .frame(maxWidth: 640, maxHeight: 420, alignment: .leading)
                        .clipShape(RoundedRectangle(cornerRadius: style.cornerRadius, style: .continuous))
                        .accessibilityLabel(Text(verbatim: alt))
                } else {
                    placeholder(failed: phase.error != nil)
                }
            }
        } else {
            placeholder(failed: true)
        }
    }

    private func placeholder(failed: Bool) -> some View {
        Label {
            Text(verbatim: alt.isEmpty ? source : alt).lineLimit(1)
        } icon: {
            Image(systemName: failed ? "photo" : "photo.badge.arrow.down")
        }
        .font(.system(size: style.bodySize - 1))
        .foregroundStyle(style.secondaryText.swiftUI)
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(style.codeBackground.swiftUI, in: RoundedRectangle(cornerRadius: style.cornerRadius, style: .continuous))
    }
}

/// Inline Markdown (bold, italic, strikethrough, links, inline code).
enum MarkdownInline {
    private static let options = AttributedString.MarkdownParsingOptions(
        allowsExtendedAttributes: false,
        interpretedSyntax: .inlineOnlyPreservingWhitespace,
        failurePolicy: .returnPartiallyParsedIfPossible
    )

    /// Parsed runs with `inlinePresentationIntent` and `link`, without styling.
    static func parsed(_ text: String) -> AttributedString {
        (try? AttributedString(markdown: text, options: options)) ?? AttributedString(text)
    }

    /// For SwiftUI `Text`: inline code monospaced on a tint, links in the link colour.
    static func attributed(_ text: String, style: MarkdownStyle = .chat) -> AttributedString {
        var result = parsed(text)
        for run in result.runs {
            if let intent = run.inlinePresentationIntent, intent.contains(.code) {
                result[run.range].font = .system(size: style.inlineCodeSize, design: .monospaced)
                result[run.range].backgroundColor = style.inlineCodeBackground.swiftUI
            }
            if run.link != nil {
                result[run.range].foregroundColor = style.link.swiftUI
            }
        }
        return result
    }
}

/// A fenced code block: language label, a copy button that shows on hover, and highlighted code
/// that scrolls sideways rather than wrapping. Its header has a fixed height, so the block does
/// not shift while code streams in.
struct CodeBlockView: View {
    let code: String
    let language: String?
    #if os(macOS)
    /// Where Copy writes; tests pass a private pasteboard.
    var pasteboard: NSPasteboard = .general
    #endif

    @Environment(\.markdownStyle) private var style
    @State private var copied = false
    @State private var hovering = false

    init(code: String, language: String?) {
        self.code = code
        self.language = language
    }

    #if os(macOS)
    init(code: String, language: String?, pasteboard: NSPasteboard) {
        self.code = code
        self.language = language
        self.pasteboard = pasteboard
    }
    #endif

    /// The label above the code: the fence's language, lowercased.
    static func label(for language: String?) -> String {
        (language ?? "").lowercased()
    }

    /// Copies the code (what the Copy button does).
    func copyCode() {
        #if os(macOS)
        ChatPasteboard.copy(code, to: pasteboard)
        #else
        ChatPasteboard.copy(code)
        #endif
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Text(verbatim: Self.label(for: language))
                    .font(.system(size: style.codeSize - 1, weight: .medium))
                    .foregroundStyle(style.secondaryText.swiftUI)
                Spacer(minLength: 0)
                copyButton
            }
            .frame(height: 22)
            .padding(.leading, 14)
            .padding(.trailing, 6)
            .padding(.top, 5)

            ScrollView(.horizontal, showsIndicators: false) {
                Text(MarkdownRenderCache.highlighted(code, language: language))
                    .font(.system(size: style.codeSize, design: .monospaced))
                    .foregroundStyle(style.text.swiftUI)
                    .lineSpacing(style.codeSize * 0.35)
                    .fixedSize(horizontal: true, vertical: true)
                    .textSelection(.enabled)
                    .padding(.horizontal, 14)
                    .padding(.top, 2)
                    .padding(.bottom, 12)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(style.codeBackground.swiftUI, in: RoundedRectangle(cornerRadius: style.cornerRadius, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: style.cornerRadius, style: .continuous).strokeBorder(style.border.swiftUI)
        }
        .onHover { hovering = $0 }
        .accessibilityElement(children: .contain)
    }

    private var copyButton: some View {
        Button {
            copyCode()
            copied = true
            Task {
                try? await Task.sleep(for: .seconds(1.5))
                copied = false
            }
        } label: {
            Label {
                copied ? Text("Copied") : Text("Copy")
            } icon: {
                Image(systemName: copied ? "checkmark" : "doc.on.doc")
            }
            .font(.system(size: style.codeSize - 1))
            .contentTransition(.symbolEffect(.replace))
            .padding(.horizontal, 6)
            .padding(.vertical, 3)
            .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(hovering ? style.inlineCodeBackground.swiftUI : .clear))
        }
        .buttonStyle(.plain)
        .foregroundStyle(copied ? Color.green : style.secondaryText.swiftUI)
        #if os(macOS)
        .opacity(hovering || copied ? 1 : 0)
        #endif
        .help(Text("Copy"))
    }
}

/// Colours `SyntaxHighlighter` tokens with `MarkdownStyle`'s syntax palette (light and dark).
enum CodeHighlighting {
    static func color(_ kind: SyntaxHighlighter.Kind) -> Color {
        MarkdownStyle.syntaxColor(kind).swiftUI
    }

    static func attributed(_ code: String, language: String?) -> AttributedString {
        var result = AttributedString()
        forEachSegment(code, language: language) { text, kind in
            var piece = AttributedString(text)
            if let kind { piece.foregroundColor = color(kind) }
            result.append(piece)
        }
        return result
    }

    /// One attributed string per line, for the line-numbered file viewer.
    static func lines(_ code: String, language: String?) -> [AttributedString] {
        var lines: [AttributedString] = []
        var current = AttributedString()
        forEachSegment(code, language: language) { text, kind in
            var first = true
            for part in text.split(separator: "\n", omittingEmptySubsequences: false) {
                if !first {
                    lines.append(current)
                    current = AttributedString()
                }
                first = false
                guard !part.isEmpty else { continue }
                var piece = AttributedString(String(part))
                if let kind { piece.foregroundColor = color(kind) }
                current.append(piece)
            }
        }
        lines.append(current)
        return lines
    }

    private static func forEachSegment(_ code: String, language: String?, _ body: (Substring, SyntaxHighlighter.Kind?) -> Void) {
        var cursor = code.startIndex
        for token in SyntaxHighlighter.tokens(in: code, language: language) {
            if cursor < token.range.lowerBound { body(code[cursor..<token.range.lowerBound], nil) }
            body(code[token.range], token.kind)
            cursor = token.range.upperBound
        }
        if cursor < code.endIndex { body(code[cursor...], nil) }
    }
}

/// Cross-platform clipboard and image helpers used by the chat views.
enum ChatPasteboard {
    static func copy(_ text: String) {
        #if os(iOS)
        UIPasteboard.general.string = text
        #else
        copy(text, to: .general)
        #endif
    }

    #if os(macOS)
    static func copy(_ text: String, to pasteboard: NSPasteboard) {
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
    }
    #endif

    /// Image data on the clipboard, if any (macOS paste support).
    static func imageData() -> Data? {
        #if os(iOS)
        return UIPasteboard.general.image?.jpegData(compressionQuality: 0.9)
        #else
        let pasteboard = NSPasteboard.general
        if let data = pasteboard.data(forType: .png) ?? pasteboard.data(forType: .tiff) { return data }
        if let url = (pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingContentsConformToTypes: ["public.image"]]) as? [URL])?.first {
            return try? Data(contentsOf: url)
        }
        return nil
        #endif
    }
}

extension Image {
    /// An image from encoded data (PNG, JPEG…), or `nil` when it cannot be decoded.
    init?(chatImageData data: Data) {
        #if os(iOS)
        guard let image = UIImage(data: data) else { return nil }
        self.init(uiImage: image)
        #else
        guard let image = NSImage(data: data) else { return nil }
        self.init(nsImage: image)
        #endif
    }
}
