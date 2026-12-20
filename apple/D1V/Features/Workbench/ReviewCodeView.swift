#if os(macOS)
import AppKit
import SwiftUI

struct ReviewDocument: Sendable {
    let text: String
    let lines: [ReviewPatch.Line]
    let starts: [Int]
    let colors: [(NSRange, SyntaxHighlighter.Kind)]
    let diff: Bool

    init(source: String, path: String, diff: Bool) {
        self.diff = diff
        let rows = diff ? ReviewPatch(source).lines : []
        lines = rows
        let code = diff ? rows.map(\.text).joined(separator: "\n") : source
        text = code
        var indices = [0]
        for (i, c) in code.utf16.enumerated() where c == 10 { indices.append(i + 1) }
        starts = indices
        let ext = (path as NSString).pathExtension
        let language = ext.isEmpty ? (path as NSString).lastPathComponent : ext
        colors = SyntaxHighlighter.tokens(in: code, language: language).map { (NSRange($0.range, in: code), $0.kind) }
    }

    func row(_ offset: Int) -> Int {
        var lo = 0, hi = starts.count
        while lo + 1 < hi {
            let mid = (lo + hi) / 2
            if starts[mid] <= offset { lo = mid } else { hi = mid }
        }
        return lo
    }

    func location(_ range: NSRange) -> String {
        let a = row(range.location), b = row(NSMaxRange(range) - 1)
        func span(_ first: Int, _ last: Int) -> String { first == last ? "\(first)" : "\(first)–\(last)" }
        guard diff, b < lines.count else { return span(a + 1, b + 1) }
        let old = lines[a...b].compactMap(\.old), new = lines[a...b].compactMap(\.new)
        var parts: [String] = []
        if let x = old.first, let y = old.last { parts.append("−" + span(x, y)) }
        if let x = new.first, let y = new.last { parts.append("+" + span(x, y)) }
        return parts.isEmpty ? "@@" : parts.joined(separator: " / ")
    }
}

struct ReviewCodeView: View {
    let store: LocalAgentStore
    let sessionID: String
    let path: String
    let source: String
    var diff = false
    @State private var document: ReviewDocument?
    @State private var selection: NSRange?
    @State private var editing = false
    @State private var comment = ""
    @State private var error: String?
    @State private var sending = false
    @FocusState private var focused: Bool

    var body: some View {
        VStack(spacing: 0) {
            if let document {
                ReviewText(document: document) { range in
                    if !editing { selection = range }
                }
                .frame(minHeight: 100)
                if let selection {
                    let location = document.location(selection)
                    Divider()
                    VStack(alignment: .leading, spacing: 7) {
                        HStack {
                            Text(verbatim: "# " + location).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                            Spacer()
                            if editing {
                                Button("Cancel") { editing = false; comment = ""; error = nil }.disabled(sending)
                            } else {
                                Button {
                                    editing = true
                                    focused = true
                                } label: { Label("Add comment", systemImage: "text.bubble") }
                            }
                        }
                        if editing {
                            HStack {
                                TextField("Tell D1V what to change", text: $comment, axis: .vertical)
                                    .textFieldStyle(.plain).lineLimit(1...5).focused($focused).disabled(sending)
                                Button {
                                    let quote = (document.text as NSString).substring(with: selection)
                                    let message = "\(path) #\(location)\n\(comment)\n\n" + quote.components(separatedBy: "\n").map { "> " + $0 }.joined(separator: "\n")
                                    sending = true
                                    Task {
                                        defer { sending = false }
                                        do {
                                            try await store.sendMessage(message, to: sessionID)
                                            comment = ""; editing = false; error = nil
                                            self.selection = nil
                                        } catch { self.error = LocalAgentStore.message(for: error) }
                                    }
                                } label: { Image(systemName: "arrow.up.circle.fill").font(.title2) }
                                .help(Text("Send")).disabled(sending || comment.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                            }
                            .padding(9)
                            .background(.background, in: RoundedRectangle(cornerRadius: 8))
                            .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.accentColor.opacity(0.7)))
                        }
                        if let error { Text(verbatim: error).font(.caption).foregroundStyle(.red) }
                    }
                    .buttonStyle(.plain).padding(10).background(Color.accentColor.opacity(0.07))
                }
            } else {
                ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .task(id: source) {
            let job = Task.detached(priority: .userInitiated) { [source, path, diff] in
                ReviewDocument(source: source, path: path, diff: diff)
            }
            let result = await job.value
            guard !Task.isCancelled else { return }
            selection = nil; editing = false; comment = ""; error = nil
            document = result
        }
    }
}

private struct ReviewText: NSViewRepresentable {
    let document: ReviewDocument
    let selected: (NSRange?) -> Void

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        let view = ReviewTextView(frame: scroll.contentView.bounds)
        view.isEditable = false
        view.isSelectable = true
        view.drawsBackground = false
        view.isVerticallyResizable = true
        view.isHorizontallyResizable = false
        view.autoresizingMask = .width
        view.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        view.textContainer?.widthTracksTextView = true
        view.setAccessibilityLabel(String(localized: "File Contents"))
        scroll.documentView = view
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let view = scroll.documentView as? ReviewTextView else { return }
        view.selected = selected
        if view.document?.text != document.text || view.document?.lines.count != document.lines.count {
            view.install(document)
            scroll.contentView.scroll(to: .zero)
        }
    }
}

/// Draw only the gutter and bands intersecting the dirty rect. Native selection and copy
/// operate on source text alone, including when a logical line wraps.
private final class ReviewTextView: NSTextView {
    var document: ReviewDocument?
    var selected: ((NSRange?) -> Void)?
    private var gutter: CGFloat = 0

    func install(_ doc: ReviewDocument) {
        document = doc
        gutter = doc.diff ? 86 : 46
        let paragraph = NSMutableParagraphStyle()
        paragraph.headIndent = gutter
        paragraph.firstLineHeadIndent = gutter
        paragraph.lineSpacing = 3
        paragraph.paragraphSpacing = 3
        paragraph.lineBreakMode = .byCharWrapping
        let string = NSMutableAttributedString(string: doc.text, attributes: [
            .font: NSFont.monospacedSystemFont(ofSize: 12, weight: .regular),
            .foregroundColor: NSColor.labelColor, .paragraphStyle: paragraph
        ])
        for (range, kind) in doc.colors {
            string.addAttribute(.foregroundColor, value: MarkdownStyle.syntaxColor(kind), range: range)
        }
        for (i, line) in doc.lines.enumerated() where line.mark == "@" {
            string.addAttribute(.foregroundColor, value: NSColor.secondaryLabelColor,
                                range: NSRange(location: doc.starts[i], length: line.text.utf16.count))
        }
        // Compare adjacent replacements only. Skip large lines and whole-line changes.
        for i in doc.lines.indices.dropFirst() where doc.lines[i].mark == "+" && doc.lines[i-1].mark == "-" {
            let old = doc.lines[i-1].text as NSString, new = doc.lines[i].text as NSString
            guard max(old.length, new.length) <= 1000 else { continue }
            let prefix = old.commonPrefix(with: new as String, options: .literal).utf16.count
            let a = String(old.substring(from: prefix).reversed())
            let b = String(new.substring(from: prefix).reversed())
            let suffix = a.commonPrefix(with: b, options: .literal).utf16.count
            guard prefix + suffix >= 3 else { continue }
            for (index, size, color) in [(i-1, old.length, NSColor.systemRed), (i, new.length, NSColor.systemGreen)] {
                let length = size - prefix - suffix
                if length > 0 {
                    string.addAttribute(.backgroundColor, value: color.withAlphaComponent(0.22),
                        range: NSRange(location: doc.starts[index] + prefix, length: length))
                }
            }
        }
        textContainerInset = NSSize(width: 2, height: 8)
        textStorage?.setAttributedString(string)
        needsDisplay = true
    }

    override func mouseDown(with event: NSEvent) {
        super.mouseDown(with: event)
        publish()
    }

    override func keyDown(with event: NSEvent) {
        super.keyDown(with: event)
        publish()
    }

    private func publish() {
        let range = selectedRange()
        selected?(range.length > 0 && range.location != NSNotFound ? range : nil)
    }

    override func drawBackground(in rect: NSRect) {
        super.drawBackground(in: rect)
        guard let document, let layoutManager, let textContainer else { return }
        let origin = textContainerOrigin
        let glyphs = layoutManager.glyphRange(forBoundingRect: rect.offsetBy(dx: -origin.x, dy: -origin.y), in: textContainer)
        let font = NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .regular)
        layoutManager.enumerateLineFragments(forGlyphRange: glyphs) { fragment, _, _, range, _ in
            let index = layoutManager.characterIndexForGlyph(at: range.location)
            let row = document.row(index)
            let line = row < document.lines.count ? document.lines[row] : nil
            let band = NSRect(x: 0, y: origin.y + fragment.minY, width: self.bounds.width, height: fragment.height)
            let tint: NSColor? = line?.mark == "+" ? .systemGreen : line?.mark == "-" ? .systemRed : nil
            if let tint {
                tint.withAlphaComponent(0.115).setFill()
                band.fill()
                tint.setFill()
                NSRect(x: 0, y: band.minY, width: 3, height: band.height).fill()
            } else if line?.mark == "@" {
                NSColor.quaternaryLabelColor.withAlphaComponent(0.07).setFill()
                band.fill()
            }
            guard index == document.starts[row] else { return }
            func number(_ value: Int?, right: CGFloat) {
                guard let value else { return }
                let label = String(value) as NSString
                let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor.secondaryLabelColor]
                label.draw(at: NSPoint(x: right - label.size(withAttributes: attrs).width, y: band.minY + 1), withAttributes: attrs)
            }
            if let line {
                number(line.old, right: 34)
                number(line.new, right: 66)
                if let tint {
                    String(line.mark).draw(at: NSPoint(x: 73, y: band.minY), withAttributes: [.foregroundColor: tint, .font: font])
                }
            } else { number(row + 1, right: 39) }
        }
    }
}
#endif
