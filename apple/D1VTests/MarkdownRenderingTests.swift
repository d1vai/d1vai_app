#if os(macOS)
import AppKit
import SwiftUI
import XCTest
@testable import D1V

/// Parsing, styling, highlighting, copying and speed of the Markdown renderer.
@MainActor
final class MarkdownRenderingTests: XCTestCase {
    private let style = MarkdownStyle.workbench

    // MARK: Parsing

    func testEveryBlockTypeParses() {
        let blocks = MarkdownDocument.parse(MarkdownFixtures.everyElement)
        func count(_ match: (MarkdownBlock) -> Bool) -> Int { blocks.filter(match).count }
        XCTAssertEqual(count { if case .heading = $0 { return true }; return false }, 4)
        XCTAssertEqual(count { if case .code = $0 { return true }; return false }, 6)
        XCTAssertEqual(count { if case .list = $0 { return true }; return false }, 3)
        XCTAssertEqual(count { if case .quote = $0 { return true }; return false }, 1)
        XCTAssertEqual(count { if case .table = $0 { return true }; return false }, 1)
        XCTAssertEqual(count { if case .rule = $0 { return true }; return false }, 1)
        // The ordered list keeps the code block of its second item inside the item.
        let ordered = blocks.first { if case .list(true, _, _) = $0 { return true }; return false }
        guard case .list(_, 1, let items)? = ordered else { return XCTFail("no ordered list") }
        XCTAssertEqual(items.count, 3)
        XCTAssertEqual(items[1].blocks.last, .code(language: "bash", code: "pnpm db:migrate && pm2 restart worker # restarts in place", closed: true))
    }

    func testTableAlignmentsAndImages() {
        XCTAssertEqual(MarkdownDocument.parse("| a | b | c |\n|:--|:-:|--:|\n| 1 | 2 | 3 |"),
                       [.table(header: ["a", "b", "c"], rows: [["1", "2", "3"]], alignments: [.leading, .center, .trailing])])
        XCTAssertEqual(MarkdownDocument.parse("![Chart](https://example.com/c.png \"title\")"),
                       [.image(source: "https://example.com/c.png", alt: "Chart")])
        // An image inside text stays a paragraph.
        XCTAssertEqual(MarkdownDocument.parse("See ![x](a.png) here"), [.paragraph("See ![x](a.png) here")])
    }

    func testNestedAndTaskLists() {
        let blocks = MarkdownDocument.parse("- a\n  - b\n    - c\n- [x] done\n- [ ] open")
        guard case .list(false, _, let items) = blocks.first else { return XCTFail("no list") }
        XCTAssertEqual(items.count, 3)
        guard case .list(_, _, let level2) = items[0].blocks[1], case .list(_, _, let level3) = level2[0].blocks[1] else {
            return XCTFail("not nested")
        }
        XCTAssertEqual(level3, [MarkdownListItem(blocks: [.paragraph("c")])])
        XCTAssertEqual(items[1].checked, true)
        XCTAssertEqual(items[2].checked, false)
    }

    // MARK: Styling

    func testInlineStyles() {
        let builder = MarkdownSegmentBuilder(style: style)
        let text = builder.inline("**bold** *it* ~~gone~~ `code` [link](https://d1v.ai)", size: 14, bold: false, color: style.text)
        let string = text.string as NSString
        func attributes(of word: String) -> [NSAttributedString.Key: Any] {
            text.attributes(at: string.range(of: word).location, effectiveRange: nil)
        }
        XCTAssertTrue((attributes(of: "bold")[.font] as? NSFont)?.fontDescriptor.symbolicTraits.contains(.bold) == true)
        XCTAssertTrue((attributes(of: "it")[.font] as? NSFont)?.fontDescriptor.symbolicTraits.contains(.italic) == true)
        XCTAssertEqual(attributes(of: "gone")[.strikethroughStyle] as? Int, NSUnderlineStyle.single.rawValue)
        XCTAssertEqual(attributes(of: "code")[.markdownInlineCode] as? Bool, true)
        XCTAssertTrue((attributes(of: "code")[.font] as? NSFont)?.fontDescriptor.symbolicTraits.contains(.monoSpace) == true)
        XCTAssertEqual(attributes(of: "link")[.link] as? URL, URL(string: "https://d1v.ai"))
        // A line break inside a paragraph does not start a new paragraph.
        XCTAssertEqual(builder.inline("one\ntwo", size: 14, bold: false, color: style.text).string, "one\u{2028}two")
    }

    func testSegmentsSplitAroundCodeTablesAndImages() {
        let segments = MarkdownSegmentBuilder.segments(for: MarkdownDocument.parse(MarkdownFixtures.everyElement), style: style)
        let kinds = segments.map { segment -> String in
            switch segment.kind {
            case .text: return "text"
            case .code(let language, _): return "code:\(language ?? "")"
            case .table: return "table"
            case .image: return "image"
            }
        }
        XCTAssertEqual(kinds, ["text", "code:bash", "text", "code:swift", "code:ts", "code:python", "code:json", "code:yaml", "code:diff",
                               "text", "table", "text"])
        // The code block of a list item lines up with the item's text.
        XCTAssertGreaterThan(segments[1].indent, 0)
        XCTAssertEqual(segments[3].indent, 0)
    }

    func testListParagraphsHangAndCopyAsMarkdown() throws {
        let segments = MarkdownSegmentBuilder.segments(for: MarkdownDocument.parse("Intro\n\n- one\n  - two\n- [x] done\n\n1. first\n\n---\n\n> quoted"), style: style)
        guard case .text(let rich)? = segments.first?.kind, segments.count == 1 else { return XCTFail("one text run expected") }
        let string = rich.string
        let one = (string.string as NSString).range(of: "one")
        let paragraph = try XCTUnwrap(string.attribute(.paragraphStyle, at: one.location, effectiveRange: nil) as? NSParagraphStyle)
        XCTAssertEqual(paragraph.tabStops.last?.location, paragraph.headIndent, "wrapped lines start under the text, not the bullet")
        let two = (string.string as NSString).range(of: "two")
        let nested = try XCTUnwrap(string.attribute(.paragraphStyle, at: two.location, effectiveRange: nil) as? NSParagraphStyle)
        XCTAssertGreaterThan(nested.headIndent, paragraph.headIndent)
        XCTAssertNotNil(string.attribute(.markdownQuoteBars, at: (string.string as NSString).range(of: "quoted").location, effectiveRange: nil))
        XCTAssertEqual(MarkdownTextNSView.plainText(string), "Intro\n- one\n  - two\n- [x] done\n1. first\n---\nquoted")
    }

    func testTextRunSelectsAcrossParagraphsAndMeasures() {
        let segments = MarkdownSegmentBuilder.segments(for: MarkdownDocument.parse("# Title\n\nFirst paragraph.\n\n- item"), style: style)
        guard case .text(let rich)? = segments.first?.kind else { return XCTFail("no text") }
        let view = MarkdownTextNSView.make(style: style)
        view.show(rich, style: style)
        let narrow = view.measure(width: 80)
        let wide = view.measure(width: 600)
        XCTAssertGreaterThan(narrow.height, wide.height)
        XCTAssertGreaterThan(wide.height, 3 * style.lineHeight)
        view.setFrameSize(CGSize(width: 80, height: narrow.height))
        _ = view.measure(width: 10_000)
        XCTAssertEqual(view.textContainer?.size.width, 80)
        // One selection covers the heading, the paragraph and the list item.
        view.setSelectedRange(NSRange(location: 0, length: rich.string.length))
        XCTAssertEqual(MarkdownTextNSView.plainText(rich.string.attributedSubstring(from: view.selectedRange())), "Title\nFirst paragraph.\n- item")
    }

    // MARK: Highlighting

    func testLanguageDetectionAndTokenClasses() {
        func kinds(_ code: String, _ language: String) -> [String: SyntaxHighlighter.Kind] {
            Dictionary(SyntaxHighlighter.tokens(in: code, language: language).map { (String(code[$0.range]), $0.kind) }, uniquingKeysWith: { a, _ in a })
        }
        XCTAssertEqual(SyntaxHighlighter.language(for: "patch"), "diff")
        XCTAssertEqual(SyntaxHighlighter.language(for: "toml"), "config")
        XCTAssertEqual(SyntaxHighlighter.language(for: "rs"), "rust")
        XCTAssertEqual(SyntaxHighlighter.language(for: "golang"), "go")

        let diff = kinds("@@ -1 +1 @@\n-old\n+new\n same", "diff")
        XCTAssertEqual(diff["@@ -1 +1 @@"], .meta)
        XCTAssertEqual(diff["-old"], .deleted)
        XCTAssertEqual(diff["+new"], .inserted)
        XCTAssertNil(diff[" same"])

        let yaml = kinds("services:\n  web-app:\n    image: \"x\"\n    replicas: 2", "yaml")
        XCTAssertEqual(yaml["services"], .property)
        XCTAssertEqual(yaml["web-app"], .property)
        XCTAssertEqual(yaml["\"x\""], .string)
        XCTAssertEqual(yaml["2"], .number)
        XCTAssertEqual(kinds("[server]\nport = 8080", "toml")["port"], .property)

        let json = kinds("{\"a\":1,\"b\": \"c\"}", "json")
        XCTAssertEqual(json["\"a\""], .property)
        XCTAssertEqual(json["\"b\""], .property)
        XCTAssertEqual(json["\"c\""], .string)

        XCTAssertEqual(kinds("<div class=\"x\"></div>", "html")["div"], .property)
        XCTAssertEqual(kinds("fn main() { let x = 1; }", "rust")["fn"], .keyword)
        XCTAssertEqual(kinds("SELECT id FROM t", "sql")["SELECT"], .keyword)
        XCTAssertEqual(kinds("echo \"hi\" # say", "sh")["# say"], .comment)
    }

    // MARK: Streaming

    /// While a reply streams, the view showing the settled part returns the same segments (so
    /// nothing is styled or laid out again) until the cut moves, even when the shared cache is
    /// emptied between updates (as `NSCache` may do under memory pressure); settled plus
    /// unsettled blocks equal the whole.
    func testSettledSegmentsStayIdenticalAsTextGrows() {
        // An indented fence (code in a list item) stops the cut from moving, so leave that item out.
        let fixture = MarkdownFixtures.everyElement.replacingOccurrences(
            of: "\n\n   ```bash\n   pnpm db:migrate && pm2 restart worker # restarts in place\n   ```\n", with: "\n")
        XCTAssertNotEqual(fixture, MarkdownFixtures.everyElement)
        let source = String(repeating: fixture + "\n\n" + PerfFixtures.assistantMarkdown + "\n\n", count: 4)
        var stream = LocalLiveStream(key: .init(turnId: "t", agentPath: ["main"], channel: .text), text: "")
        let settledView = MarkdownRenderState()
        var previous: (length: Int, segments: [MarkdownSegment])?
        var reused = 0
        var moves = 0
        var rest = Substring(source)
        while !rest.isEmpty {
            stream.append(String(rest.prefix(37)))
            rest = rest.dropFirst(37)
            guard stream.settledLength > 0 else { continue }
            MarkdownRenderCache.removeAll()
            let segments = settledView.segments(for: String(stream.settledText), style: style)
            if let previous, previous.length == stream.settledLength {
                XCTAssertEqual(segments, previous.segments)
                reused += 1
            } else {
                moves += 1
            }
            previous = (stream.settledLength, segments)
            XCTAssertEqual(MarkdownDocument.parse(String(stream.settledText)) + MarkdownDocument.parse(String(stream.unsettledText)),
                           MarkdownDocument.parse(stream.text))
        }
        XCTAssertGreaterThan(reused, 50)
        XCTAssertEqual(settledView.builds, moves, "built once per move of the cut, never in between")
    }

    /// The same through SwiftUI: the settled part's text view is not given a new text (and laid out
    /// again) while the tail grows, with the shared cache emptied before every update.
    func testHostedSettledTextIsNotLaidOutAgainWhileTheTailGrows() throws {
        struct Row: View {
            let settled: String
            let tail: String
            var body: some View {
                VStack(alignment: .leading, spacing: 11) {
                    MarkdownView(text: settled).equatable()
                    MarkdownView(text: tail).equatable()
                }
                .markdownStyle(.workbench)
                .frame(width: 700)
            }
        }
        let settled = "# Settled\n\nA paragraph with `code` and a list:\n\n- one\n- two"
        let host = NSHostingView(rootView: Row(settled: settled, tail: "Tail"))
        host.frame = NSRect(x: 0, y: 0, width: 700, height: 600)
        host.layoutSubtreeIfNeeded()
        func textViews(_ view: NSView) -> [MarkdownTextNSView] {
            (view as? MarkdownTextNSView).map { [$0] } ?? view.subviews.flatMap(textViews)
        }
        let first = try XCTUnwrap(textViews(host).first { $0.string.contains("Settled") })
        XCTAssertEqual(first.loads, 1)
        var tail = "Tail"
        for word in 0..<40 {
            MarkdownRenderCache.removeAll()
            tail += " word\(word)"
            host.rootView = Row(settled: settled, tail: tail)
            host.layoutSubtreeIfNeeded()
        }
        XCTAssertEqual(textViews(host).first { $0.string.contains("Settled") }, first, "the settled text view was replaced")
        XCTAssertEqual(first.loads, 1, "the settled text was put in its view again")
        XCTAssertTrue(textViews(host).contains { $0.string.hasSuffix("word39") })
    }

    // MARK: Copy

    func testCodeBlockCopyWritesToItsPasteboard() {
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("ai.d1v.tests.markdown.\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        CodeBlockView(code: "let a = 1", language: "swift", pasteboard: pasteboard).copyCode()
        XCTAssertEqual(pasteboard.string(forType: .string), "let a = 1")
        XCTAssertEqual(CodeBlockView.label(for: "Swift"), "swift")
        XCTAssertEqual(CodeBlockView.label(for: nil), "")
    }

    // MARK: Performance

    func testLongReplyParsesAndStylesQuickly() {
        let source = String(repeating: MarkdownFixtures.everyElement + "\n\n", count: 5_000 / MarkdownFixtures.everyElement.split(separator: "\n").count + 1)
        let lines = source.split(separator: "\n", omittingEmptySubsequences: false).count
        XCTAssertGreaterThan(lines, 5_000)
        var start = monotonic()
        let blocks = MarkdownDocument.parse(source)
        let parse = monotonic() - start
        start = monotonic()
        let segments = MarkdownSegmentBuilder.segments(for: blocks, style: style)
        let styling = monotonic() - start
        start = monotonic()
        for segment in segments {
            if case .code(let language, let code) = segment.kind { _ = CodeHighlighting.attributed(code, language: language) }
        }
        let highlight = monotonic() - start
        start = monotonic()
        var height: CGFloat = 0
        for segment in segments {
            guard case .text(let rich) = segment.kind else { continue }
            let view = MarkdownTextNSView.make(style: style)
            view.show(rich, style: style)
            height += view.measure(width: 760).height
        }
        let layout = monotonic() - start
        print(String(format: "MDPERF lines=%d chars=%d segments=%d parse=%.1fms style=%.1fms highlight=%.1fms layout=%.1fms height=%.0f",
                     lines, source.count, segments.count, parse * 1e3, styling * 1e3, highlight * 1e3, layout * 1e3, height))
        XCTAssertLessThan(parse + styling + highlight, 3, "parse + style + highlight of a \(lines)-line reply")
        XCTAssertLessThan(layout, 5)
    }

    private func monotonic() -> Double { Double(DispatchTime.now().uptimeNanoseconds) / 1e9 }
}
#endif
