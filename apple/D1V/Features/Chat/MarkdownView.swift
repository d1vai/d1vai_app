import SwiftUI

/// Renders assistant Markdown with native views: headings, lists, tables, quotes and code blocks.
///
/// Blocks are compared before they redraw, so while a reply streams in only the last block
/// is laid out again.
struct MarkdownView: View, Equatable {
    let text: String

    var body: some View {
        MarkdownBlocksView(blocks: MarkdownRenderCache.blocks(for: text))
    }
}

/// Parsed blocks and highlighted code by their text, so a row that scrolls back into view or is
/// evaluated again does not parse or highlight again. Bounded by total text length.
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

    static func blocks(for text: String) -> [MarkdownBlock] {
        let key = text as NSString
        if let hit = blockCache.object(forKey: key) { return hit.value }
        let blocks = MarkdownDocument.parse(text)
        blockCache.setObject(Box(blocks), forKey: key, cost: key.length)
        return blocks
    }

    static func highlighted(_ code: String, language: String?) -> AttributedString {
        let key = "\(language ?? "")\u{0}\(code)" as NSString
        if let hit = codeCache.object(forKey: key) { return hit.value }
        let attributed = CodeHighlighting.attributed(code, language: language)
        codeCache.setObject(Box(attributed), forKey: key, cost: key.length)
        return attributed
    }
}

private struct MarkdownBlocksView: View {
    let blocks: [MarkdownBlock]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in
                MarkdownBlockView(block: block).equatable()
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct MarkdownBlockView: View, Equatable {
    let block: MarkdownBlock

    var body: some View {
        switch block {
        case .heading(let level, let text):
            Text(MarkdownInline.attributed(text))
                .font(headingFont(level))
                .padding(.top, level <= 2 ? 6 : 2)
                .accessibilityAddTraits(.isHeader)
        case .paragraph(let text):
            Text(MarkdownInline.attributed(text))
                .fixedSize(horizontal: false, vertical: true)
        case .code(let language, let code, _):
            CodeBlockView(code: code, language: language)
        case .list(let ordered, let start, let items):
            VStack(alignment: .leading, spacing: 6) {
                ForEach(Array(items.enumerated()), id: \.offset) { index, item in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        marker(ordered: ordered, number: start + index, checked: item.checked)
                        MarkdownBlocksView(blocks: item.blocks)
                    }
                }
            }
        case .quote(let blocks):
            MarkdownBlocksView(blocks: blocks)
                .foregroundStyle(.secondary)
                .padding(.leading, 12)
                .overlay(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 1.5).fill(.tertiary).frame(width: 3)
                }
        case .table(let header, let rows):
            MarkdownTableView(header: header, rows: rows)
        case .rule:
            Divider().padding(.vertical, 2)
        }
    }

    private func headingFont(_ level: Int) -> Font {
        switch level {
        case 1: return .title2.weight(.bold)
        case 2: return .title3.weight(.semibold)
        case 3: return .headline
        default: return .subheadline.weight(.semibold)
        }
    }

    @ViewBuilder
    private func marker(ordered: Bool, number: Int, checked: Bool?) -> some View {
        if let checked {
            Image(systemName: checked ? "checkmark.square.fill" : "square")
                .foregroundStyle(checked ? Color.accentColor : Color.secondary)
                .accessibilityLabel(checked ? Text("Completed") : Text("Not completed"))
        } else if ordered {
            Text(verbatim: "\(number).")
                .monospacedDigit()
                .foregroundStyle(.secondary)
        } else {
            Text(verbatim: "•")
                .foregroundStyle(.secondary)
        }
    }
}

private struct MarkdownTableView: View {
    let header: [String]
    let rows: [[String]]

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 8) {
                GridRow {
                    ForEach(Array(header.enumerated()), id: \.offset) { _, cell in
                        Text(MarkdownInline.attributed(cell)).font(.subheadline.weight(.semibold))
                    }
                }
                Divider()
                ForEach(Array(rows.enumerated()), id: \.offset) { index, row in
                    GridRow {
                        ForEach(Array(row.enumerated()), id: \.offset) { _, cell in
                            Text(MarkdownInline.attributed(cell)).font(.subheadline)
                        }
                    }
                    if index < rows.count - 1 {
                        Divider().opacity(0.5)
                    }
                }
            }
            .padding(12)
        }
        .background(Color.cardBackground, in: RoundedRectangle(cornerRadius: DS.Radius.control, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: DS.Radius.control, style: .continuous).strokeBorder(.quaternary)
        }
    }
}

/// Inline Markdown (bold, italic, links, inline code) as an attributed string.
enum MarkdownInline {
    static func attributed(_ text: String) -> AttributedString {
        let options = AttributedString.MarkdownParsingOptions(
            allowsExtendedAttributes: false,
            interpretedSyntax: .inlineOnlyPreservingWhitespace,
            failurePolicy: .returnPartiallyParsedIfPossible
        )
        guard var result = try? AttributedString(markdown: text, options: options) else {
            return AttributedString(text)
        }
        for run in result.runs {
            guard let intent = run.inlinePresentationIntent, intent.contains(.code) else { continue }
            result[run.range].font = .system(.callout, design: .monospaced)
            result[run.range].backgroundColor = Color.secondary.opacity(0.14)
        }
        return result
    }
}

/// A fenced code block: language label, copy button and highlighted code that scrolls sideways.
struct CodeBlockView: View {
    let code: String
    let language: String?

    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(verbatim: (language ?? "").isEmpty ? "code" : language!.lowercased())
                    .font(.caption.weight(.medium).monospaced())
                    .foregroundStyle(.secondary)
                Spacer()
                Button {
                    ChatPasteboard.copy(code)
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
                    .font(.caption)
                        .contentTransition(.symbolEffect(.replace))
                }
                .buttonStyle(.borderless)
                .foregroundStyle(copied ? Color.green : Color.secondary)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 7)

            Divider()

            ScrollView(.horizontal, showsIndicators: false) {
                Text(MarkdownRenderCache.highlighted(code, language: language))
                    .font(.system(.footnote, design: .monospaced))
                    .textSelection(.enabled)
                    .padding(12)
            }
        }
        .background(Color.cardBackground, in: RoundedRectangle(cornerRadius: DS.Radius.control, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: DS.Radius.control, style: .continuous).strokeBorder(.quaternary)
        }
        .accessibilityElement(children: .contain)
    }
}

/// Colors `SyntaxHighlighter` tokens with system colors, which adapt to light and dark mode.
enum CodeHighlighting {
    static func color(_ kind: SyntaxHighlighter.Kind) -> Color {
        switch kind {
        case .keyword: return .pink
        case .string: return .orange
        case .comment: return .secondary
        case .number: return .blue
        case .type: return .teal
        }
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
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        #endif
    }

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
