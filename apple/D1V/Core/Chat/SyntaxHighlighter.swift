import Foundation

/// A small single-pass tokenizer for coloring code. It knows comments, strings, numbers and
/// keywords for common languages; it is not a parser and never fails.
public enum SyntaxHighlighter {
    public enum Kind: Equatable, Sendable {
        case keyword, string, comment, number, type
        /// A key: JSON object keys, YAML/TOML/INI keys, CSS properties, HTML tag names.
        case property
        /// Diff lines: added, removed, and hunk or file headers.
        case inserted, deleted, meta
    }

    public struct Token: Equatable, Sendable {
        public var range: Range<String.Index>
        public var kind: Kind
    }

    /// Above this size highlighting is skipped so large files stay responsive.
    public static let maxLength = 200_000

    struct Grammar {
        var lineComments: [String] = []
        var blockComment: (open: String, close: String)?
        var stringDelimiters: [Character] = ["\"", "'"]
        var keywords: Set<String> = []
        var capitalizedTypes = true
        /// A word or string that starts its line and is followed by `:` or `=` is a key.
        var keys = false
    }

    /// Maps a file extension or a code-fence info string to a grammar name.
    public static func language(for hint: String?) -> String? {
        switch (hint ?? "").lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ". ")) {
        case "swift": return "swift"
        case "js", "jsx", "mjs", "cjs", "javascript", "ts", "tsx", "typescript": return "javascript"
        case "py", "python": return "python"
        case "json", "jsonc": return "json"
        case "html", "htm", "xml", "svg", "vue", "svelte", "astro": return "markup"
        case "css", "scss", "less": return "css"
        case "sh", "bash", "zsh", "shell", "console", "dockerfile", "env": return "shell"
        case "yml", "yaml", "toml", "ini", "conf", "gitignore": return "config"
        case "go", "golang": return "go"
        case "rs", "rust": return "rust"
        case "java", "kt", "kotlin", "dart", "c", "h", "cpp", "cc", "hpp", "cs", "php", "m", "mm": return "clike"
        case "rb", "ruby": return "ruby"
        case "sql": return "sql"
        case "diff", "patch", "udiff": return "diff"
        default: return nil
        }
    }

    static func grammar(_ language: String) -> Grammar {
        func words(_ text: String) -> Set<String> { Set(text.split(separator: " ").map(String.init)) }
        switch language {
        case "swift":
            return Grammar(lineComments: ["//"], blockComment: ("/*", "*/"), stringDelimiters: ["\""], keywords: words(
                "actor any as associatedtype async await break case catch class continue default defer deinit do else enum extension fallthrough false fileprivate final for func guard if import in indirect init inout internal is lazy let mutating nil nonisolated open operator override private protocol public repeat rethrows return self Self some static struct subscript super switch throw throws true try typealias var weak where while"))
        case "javascript":
            return Grammar(lineComments: ["//"], blockComment: ("/*", "*/"), stringDelimiters: ["\"", "'", "`"], keywords: words(
                "abstract any as async await boolean break case catch class const continue debugger declare default delete do else enum export extends false finally for from function get if implements import in instanceof interface keyof let namespace new null number of private protected public readonly return satisfies set static string super switch this throw true try type typeof undefined unknown var void while yield"))
        case "python":
            return Grammar(lineComments: ["#"], keywords: words(
                "and as assert async await break class continue def del elif else except False finally for from global if import in is lambda None nonlocal not or pass raise return self True try while with yield match case"))
        case "json":
            return Grammar(stringDelimiters: ["\""], keywords: words("true false null"), capitalizedTypes: false, keys: true)
        case "markup":
            return Grammar(blockComment: ("<!--", "-->"), capitalizedTypes: false)
        case "css":
            return Grammar(lineComments: ["//"], blockComment: ("/*", "*/"), keywords: words("important media import supports keyframes from to"), capitalizedTypes: false, keys: true)
        case "shell":
            return Grammar(lineComments: ["#"], keywords: words(
                "if then else elif fi for in do done while until case esac function return export local readonly echo cd exit set unset source sudo"), capitalizedTypes: false)
        case "config":
            return Grammar(lineComments: ["#", ";"], keywords: words("true false null yes no on off"), capitalizedTypes: false, keys: true)
        case "go":
            return Grammar(lineComments: ["//"], blockComment: ("/*", "*/"), stringDelimiters: ["\"", "'", "`"], keywords: words(
                "break case chan const continue default defer else fallthrough for func go goto if import interface map package range return select struct switch type var nil true false"))
        case "rust":
            return Grammar(lineComments: ["//"], blockComment: ("/*", "*/"), stringDelimiters: ["\""], keywords: words(
                "as async await break const continue crate dyn else enum extern false fn for if impl in let loop match mod move mut pub ref return self Self static struct super trait true type unsafe use where while"))
        case "ruby":
            return Grammar(lineComments: ["#"], keywords: words(
                "alias and begin break case class def defined do else elsif end ensure false for if in module next nil not or redo rescue retry return self super then true undef unless until when while yield require"))
        case "sql":
            return Grammar(lineComments: ["--"], blockComment: ("/*", "*/"), stringDelimiters: ["'"], keywords: words(
                "select from where insert into values update set delete create table alter drop index view join left right inner outer on as and or not null primary key foreign references default unique order by group having limit offset union all distinct case when then else end begin commit rollback if exists constraint returning with true false SELECT FROM WHERE INSERT INTO VALUES UPDATE SET DELETE CREATE TABLE ALTER DROP INDEX VIEW JOIN LEFT RIGHT INNER OUTER ON AS AND OR NOT NULL PRIMARY KEY FOREIGN REFERENCES DEFAULT UNIQUE ORDER BY GROUP HAVING LIMIT OFFSET UNION ALL DISTINCT CASE WHEN THEN ELSE END BEGIN COMMIT ROLLBACK IF EXISTS CONSTRAINT RETURNING WITH TRUE FALSE"), capitalizedTypes: false)
        default:
            return Grammar(lineComments: ["//"], blockComment: ("/*", "*/"), keywords: words(
                "abstract async await bool boolean break case catch char class const continue default do double dynamic else enum extends false final finally float for foreach fun function if implements import in int interface internal is late long namespace new null nullptr object override package private protected public required return short static string struct super switch this throw throws true try typedef union unsigned use using val var virtual void volatile when while"))
        }
    }

    /// Tokens in source order. Text between tokens is plain.
    public static func tokens(in code: String, language hint: String?) -> [Token] {
        guard let language = language(for: hint), code.utf8.count <= maxLength else { return [] }
        if language == "diff" { return diffTokens(in: code) }
        let grammar = grammar(language)
        var tokens: [Token] = []
        var index = code.startIndex
        let end = code.endIndex

        func hasPrefix(_ prefix: String, at position: String.Index) -> Bool {
            code[position...].hasPrefix(prefix)
        }

        /// Only spaces, tabs or a YAML list dash between the line start and `position`.
        func startsLine(_ position: String.Index) -> Bool {
            var cursor = position
            while cursor > code.startIndex {
                let previous = code.index(before: cursor)
                let character = code[previous]
                if character == "\n" { return true }
                guard character == " " || character == "\t" || character == "-" || character == "{" || character == "," else { return false }
                cursor = previous
            }
            return true
        }

        /// The next character after spaces is `:` (or `=` outside JSON).
        func followedByKeySeparator(_ position: String.Index, json: Bool) -> Bool {
            var cursor = position
            while cursor < end, code[cursor] == " " || code[cursor] == "\t" { cursor = code.index(after: cursor) }
            guard cursor < end else { return false }
            return code[cursor] == ":" || (!json && code[cursor] == "=")
        }

        while index < end {
            let character = code[index]

            if let comment = grammar.lineComments.first(where: { hasPrefix($0, at: index) }) {
                // "#" inside a word (CSS colors, URLs) is not a comment.
                let startsWord = index == code.startIndex || !(code[code.index(before: index)].isLetter || code[code.index(before: index)].isNumber)
                if comment != "#" || startsWord {
                    let stop = code[index...].firstIndex(of: "\n") ?? end
                    tokens.append(Token(range: index..<stop, kind: .comment))
                    index = stop
                    continue
                }
            }

            if let block = grammar.blockComment, hasPrefix(block.open, at: index) {
                let bodyStart = code.index(index, offsetBy: block.open.count)
                let stop = code.range(of: block.close, range: bodyStart..<end)?.upperBound ?? end
                tokens.append(Token(range: index..<stop, kind: .comment))
                index = stop
                continue
            }

            if grammar.stringDelimiters.contains(character) {
                var cursor = code.index(after: index)
                while cursor < end {
                    let current = code[cursor]
                    if current == "\\" {
                        cursor = code.index(after: cursor)
                        if cursor < end { cursor = code.index(after: cursor) }
                        continue
                    }
                    if current == character {
                        cursor = code.index(after: cursor)
                        break
                    }
                    // Only backtick strings span lines.
                    if current == "\n", character != "`" { break }
                    cursor = code.index(after: cursor)
                }
                // A JSON string before `:` is a key wherever it is; elsewhere only at the start of a line.
                let isKey = grammar.keys && (language == "json" || startsLine(index)) && followedByKeySeparator(cursor, json: language == "json")
                tokens.append(Token(range: index..<cursor, kind: isKey ? .property : .string))
                index = cursor
                continue
            }

            if character.isASCII, character.isNumber {
                var cursor = index
                while cursor < end, code[cursor].isASCII, code[cursor].isLetter || code[cursor].isNumber || code[cursor] == "." || code[cursor] == "_" {
                    cursor = code.index(after: cursor)
                }
                tokens.append(Token(range: index..<cursor, kind: .number))
                index = cursor
                continue
            }

            if language == "markup", character == "<" {
                // A tag name: `<div`, `</span`.
                var start = code.index(after: index)
                if start < end, code[start] == "/" { start = code.index(after: start) }
                var cursor = start
                while cursor < end, code[cursor].isLetter || code[cursor].isNumber || code[cursor] == "-" || code[cursor] == ":" {
                    cursor = code.index(after: cursor)
                }
                if cursor > start {
                    tokens.append(Token(range: start..<cursor, kind: .property))
                    index = cursor
                    continue
                }
            }

            if character.isLetter || character == "_" || character == "$" || character == "@" {
                var cursor = code.index(after: index)
                while cursor < end, code[cursor].isLetter || code[cursor].isNumber || code[cursor] == "_" || code[cursor] == "$"
                    || (grammar.keys && (code[cursor] == "-" || code[cursor] == ".")) {
                    cursor = code.index(after: cursor)
                }
                let word = String(code[index..<cursor])
                if grammar.keys, startsLine(index), followedByKeySeparator(cursor, json: false) {
                    tokens.append(Token(range: index..<cursor, kind: .property))
                } else if grammar.keywords.contains(word) {
                    tokens.append(Token(range: index..<cursor, kind: .keyword))
                } else if grammar.capitalizedTypes, let first = word.first, first.isUppercase, word.count > 1 {
                    tokens.append(Token(range: index..<cursor, kind: .type))
                }
                index = cursor
                continue
            }

            index = code.index(after: index)
        }
        return tokens
    }

    /// Whole lines of a unified diff: `+` added, `-` removed, `@@` hunks and file headers.
    private static func diffTokens(in code: String) -> [Token] {
        var tokens: [Token] = []
        var lineStart = code.startIndex
        while lineStart < code.endIndex {
            let lineEnd = code[lineStart...].firstIndex(of: "\n") ?? code.endIndex
            let line = code[lineStart..<lineEnd]
            let kind: Kind?
            if line.hasPrefix("+++") || line.hasPrefix("---") || line.hasPrefix("@@") || line.hasPrefix("diff ") || line.hasPrefix("index ") {
                kind = .meta
            } else if line.hasPrefix("+") {
                kind = .inserted
            } else if line.hasPrefix("-") {
                kind = .deleted
            } else {
                kind = nil
            }
            if let kind, !line.isEmpty { tokens.append(Token(range: lineStart..<lineEnd, kind: kind)) }
            lineStart = lineEnd < code.endIndex ? code.index(after: lineEnd) : code.endIndex
        }
        return tokens
    }
}
