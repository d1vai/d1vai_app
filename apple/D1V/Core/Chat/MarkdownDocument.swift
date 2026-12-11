import Foundation

/// A block of Markdown, parsed just far enough to lay it out natively. Inline formatting
/// (bold, links, inline code…) stays in the text and is handled by `AttributedString`.
public indirect enum MarkdownBlock: Equatable, Sendable {
    case heading(level: Int, text: String)
    case paragraph(String)
    /// `closed` is false while a streamed code fence has not been terminated yet.
    case code(language: String?, code: String, closed: Bool)
    case list(ordered: Bool, start: Int, items: [MarkdownListItem])
    case quote([MarkdownBlock])
    case table(header: [String], rows: [[String]], alignments: [MarkdownTableAlignment] = [])
    /// A paragraph that is a single image, `![alt](source)`.
    case image(source: String, alt: String)
    case rule
}

/// Column alignment from a table's separator row (`:--`, `:-:`, `--:`).
public enum MarkdownTableAlignment: Equatable, Sendable {
    case leading, center, trailing
}

public struct MarkdownListItem: Equatable, Sendable {
    /// `nil` for a normal item; true or false for a task list item.
    public var checked: Bool?
    public var blocks: [MarkdownBlock]

    public init(checked: Bool? = nil, blocks: [MarkdownBlock]) {
        self.checked = checked
        self.blocks = blocks
    }
}

/// Line-based Markdown block parser for chat messages.
///
/// It is tolerant of incomplete input so text can be rendered while it is still streaming: an
/// unterminated code fence becomes an open code block, a half-written table stays a paragraph.
public enum MarkdownDocument {
    public static func parse(_ text: String) -> [MarkdownBlock] {
        let normalized = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\t", with: "    ")
        return parse(lines: normalized.components(separatedBy: "\n")[...], depth: 0)
    }

    private static let maxDepth = 6

    private static func parse(lines: ArraySlice<String>, depth: Int) -> [MarkdownBlock] {
        var blocks: [MarkdownBlock] = []
        var paragraph: [String] = []
        var index = lines.startIndex

        func flush() {
            let text = paragraph.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            if let image = image(text) {
                blocks.append(image)
            } else if !text.isEmpty {
                blocks.append(.paragraph(text))
            }
            paragraph.removeAll()
        }

        while index < lines.endIndex {
            let line = lines[index]
            let trimmed = line.trimmingCharacters(in: .whitespaces)

            if trimmed.isEmpty {
                flush()
                index += 1
                continue
            }

            if let fence = fenceMarker(trimmed) {
                flush()
                let indent = leadingSpaces(line)
                var body: [String] = []
                var closed = false
                index += 1
                while index < lines.endIndex {
                    let candidate = lines[index].trimmingCharacters(in: .whitespaces)
                    if candidate.hasPrefix(fence.marker), candidate.allSatisfy({ $0 == fence.marker.first }) {
                        closed = true
                        index += 1
                        break
                    }
                    body.append(removingIndent(lines[index], upTo: indent))
                    index += 1
                }
                blocks.append(.code(language: fence.language, code: body.joined(separator: "\n"), closed: closed))
                continue
            }

            if let heading = heading(trimmed) {
                flush()
                blocks.append(.heading(level: heading.level, text: heading.text))
                index += 1
                continue
            }

            if isRule(trimmed) {
                flush()
                blocks.append(.rule)
                index += 1
                continue
            }

            if trimmed.hasPrefix(">"), depth < maxDepth {
                flush()
                var inner: [String] = []
                while index < lines.endIndex {
                    let candidate = lines[index].trimmingCharacters(in: .whitespaces)
                    guard candidate.hasPrefix(">") else { break }
                    var rest = candidate.dropFirst()
                    if rest.hasPrefix(" ") { rest = rest.dropFirst() }
                    inner.append(String(rest))
                    index += 1
                }
                blocks.append(.quote(parse(lines: inner[...], depth: depth + 1)))
                continue
            }

            if let marker = listMarker(line), depth < maxDepth {
                flush()
                let (list, next) = parseList(lines: lines, from: index, first: marker, depth: depth)
                blocks.append(list)
                index = next
                continue
            }

            if trimmed.contains("|"), index + 1 < lines.endIndex, isTableSeparator(lines[index + 1]) {
                let header = tableCells(trimmed)
                let separator = tableCells(lines[index + 1])
                if separator.count == header.count {
                    flush()
                    var rows: [[String]] = []
                    index += 2
                    while index < lines.endIndex {
                        let candidate = lines[index].trimmingCharacters(in: .whitespaces)
                        guard !candidate.isEmpty, candidate.contains("|") else { break }
                        var cells = tableCells(candidate)
                        while cells.count < header.count { cells.append("") }
                        rows.append(Array(cells.prefix(header.count)))
                        index += 1
                    }
                    blocks.append(.table(header: header, rows: rows, alignments: separator.map(alignment)))
                    continue
                }
            }

            paragraph.append(trimmed)
            index += 1
        }
        flush()
        return blocks
    }

    // MARK: - Lists

    private struct ListMarker {
        var indent: Int
        var ordered: Bool
        var number: Int
        /// Column where the item's text starts.
        var contentColumn: Int
        var content: String
    }

    private static func listMarker(_ line: String) -> ListMarker? {
        let indent = leadingSpaces(line)
        let rest = line.dropFirst(indent)
        guard let first = rest.first else { return nil }

        if "-*+".contains(first) {
            let after = rest.dropFirst()
            guard after.hasPrefix(" ") else { return nil }
            let content = after.drop { $0 == " " }
            // "* * *" and "- - -" are rules, handled before lists; an empty bullet is not a list.
            guard !content.isEmpty else { return nil }
            return ListMarker(indent: indent, ordered: false, number: 1, contentColumn: indent + 2, content: String(content))
        }

        let digits = rest.prefix { $0.isASCII && $0.isNumber }
        guard !digits.isEmpty, digits.count <= 9 else { return nil }
        let after = rest.dropFirst(digits.count)
        guard let delimiter = after.first, delimiter == "." || delimiter == ")" else { return nil }
        let tail = after.dropFirst()
        guard tail.hasPrefix(" ") else { return nil }
        let content = tail.drop { $0 == " " }
        guard !content.isEmpty else { return nil }
        return ListMarker(indent: indent, ordered: true, number: Int(digits) ?? 1,
                          contentColumn: indent + digits.count + 2, content: String(content))
    }

    private static func parseList(lines: ArraySlice<String>, from start: Int, first: ListMarker, depth: Int) -> (MarkdownBlock, Int) {
        var items: [MarkdownListItem] = []
        var index = start
        var current: [String] = []
        var column = first.contentColumn

        func finishItem() {
            guard !current.isEmpty else { return }
            var body = current
            var checked: Bool?
            let head = body[0]
            for (prefix, value) in [("[ ] ", false), ("[x] ", true), ("[X] ", true)] where head.hasPrefix(prefix) {
                checked = value
                body[0] = String(head.dropFirst(prefix.count))
            }
            items.append(MarkdownListItem(checked: checked, blocks: parse(lines: body[...], depth: depth + 1)))
            current.removeAll()
        }

        while index < lines.endIndex {
            let line = lines[index]
            if line.trimmingCharacters(in: .whitespaces).isEmpty {
                // A blank line stays in the item only when indented content or another item follows.
                var next = index + 1
                while next < lines.endIndex, lines[next].trimmingCharacters(in: .whitespaces).isEmpty { next += 1 }
                guard next < lines.endIndex else { break }
                let nextIndent = leadingSpaces(lines[next])
                let continuesItem = nextIndent >= column
                let nextItem = listMarker(lines[next]).map { $0.indent == first.indent && $0.ordered == first.ordered } ?? false
                guard continuesItem || nextItem else { break }
                if continuesItem { current.append("") }
                index += 1
                continue
            }

            let indent = leadingSpaces(line)
            if let marker = listMarker(line), marker.indent <= first.indent + 1 {
                guard marker.indent >= first.indent - 1, marker.ordered == first.ordered else { break }
                finishItem()
                column = marker.contentColumn
                current.append(marker.content)
            } else if indent >= min(column, first.indent + 2) || (!current.isEmpty && isLazyContinuation(line)) {
                current.append(removingIndent(line, upTo: column))
            } else {
                break
            }
            index += 1
        }
        finishItem()
        return (.list(ordered: first.ordered, start: first.number, items: items), index)
    }

    /// Plain text right under an item belongs to it, unless it starts a block of its own.
    private static func isLazyContinuation(_ line: String) -> Bool {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        return fenceMarker(trimmed) == nil && heading(trimmed) == nil && !isRule(trimmed) && !trimmed.hasPrefix(">")
            && !trimmed.contains("|") && leadingSpaces(line) > 0
    }

    // MARK: - Line classifiers

    private static func leadingSpaces(_ line: String) -> Int {
        line.prefix { $0 == " " }.count
    }

    private static func removingIndent(_ line: String, upTo count: Int) -> String {
        String(line.dropFirst(min(count, leadingSpaces(line))))
    }

    private static func fenceMarker(_ trimmed: String) -> (marker: String, language: String?)? {
        for character in ["`", "~"] as [Character] {
            let run = trimmed.prefix { $0 == character }
            guard run.count >= 3 else { continue }
            let info = trimmed.dropFirst(run.count).trimmingCharacters(in: .whitespaces)
            // An inline "```code```" on one line is not a fence.
            if character == "`", info.contains("`") { return nil }
            let language = info.split(separator: " ").first.map(String.init)
            return (String(run), language?.isEmpty == false ? language : nil)
        }
        return nil
    }

    private static func heading(_ trimmed: String) -> (level: Int, text: String)? {
        let hashes = trimmed.prefix { $0 == "#" }
        guard (1...6).contains(hashes.count) else { return nil }
        let rest = trimmed.dropFirst(hashes.count)
        guard rest.hasPrefix(" ") else { return nil }
        var text = rest.trimmingCharacters(in: .whitespaces)
        while text.hasSuffix("#") { text.removeLast() }
        text = text.trimmingCharacters(in: .whitespaces)
        return text.isEmpty ? nil : (hashes.count, text)
    }

    private static func isRule(_ trimmed: String) -> Bool {
        let compact = trimmed.filter { $0 != " " }
        guard compact.count >= 3, let first = compact.first, "-*_".contains(first) else { return false }
        return compact.allSatisfy { $0 == first }
    }

    private static func alignment(_ separatorCell: String) -> MarkdownTableAlignment {
        switch (separatorCell.hasPrefix(":"), separatorCell.hasSuffix(":")) {
        case (true, true): return .center
        case (false, true): return .trailing
        default: return .leading
        }
    }

    /// `![alt](source)` alone on its paragraph, with an optional `"title"`.
    private static func image(_ text: String) -> MarkdownBlock? {
        guard text.hasPrefix("!["), text.hasSuffix(")"), !text.contains("\n"),
              let close = text.range(of: "]("), text.firstIndex(of: "]") == close.lowerBound else { return nil }
        let alt = String(text[text.index(text.startIndex, offsetBy: 2)..<close.lowerBound])
        var source = String(text[close.upperBound..<text.index(before: text.endIndex)]).trimmingCharacters(in: .whitespaces)
        if let space = source.firstIndex(of: " ") { source = String(source[..<space]) }
        if source.hasPrefix("<"), source.hasSuffix(">") { source = String(source.dropFirst().dropLast()) }
        guard !source.isEmpty, !source.contains(")"), !source.contains("(") else { return nil }
        return .image(source: source, alt: alt)
    }

    private static func isTableSeparator(_ line: String) -> Bool {
        let cells = tableCells(line)
        guard !cells.isEmpty, line.contains("-") else { return false }
        return cells.allSatisfy { cell in
            let core = cell.trimmingCharacters(in: CharacterSet(charactersIn: ":"))
            return !core.isEmpty && core.allSatisfy { $0 == "-" }
        }
    }

    private static func tableCells(_ line: String) -> [String] {
        var trimmed = Substring(line.trimmingCharacters(in: .whitespaces))
        if trimmed.hasPrefix("|") { trimmed = trimmed.dropFirst() }
        if trimmed.hasSuffix("|"), !trimmed.hasSuffix("\\|") { trimmed = trimmed.dropLast() }

        var cells: [String] = []
        var current = ""
        var escaped = false
        var inCode = false
        for character in trimmed {
            if escaped {
                current.append(character)
                escaped = false
            } else if character == "\\" {
                escaped = true
                current.append(character)
            } else if character == "`" {
                inCode.toggle()
                current.append(character)
            } else if character == "|", !inCode {
                cells.append(current.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "\\|", with: "|"))
                current = ""
            } else {
                current.append(character)
            }
        }
        cells.append(current.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "\\|", with: "|"))
        return cells
    }
}
