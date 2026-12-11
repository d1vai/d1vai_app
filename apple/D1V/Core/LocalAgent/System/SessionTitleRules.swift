#if os(macOS)
import Foundation

/// Arguments of the `titler` provider's `session_title` tool, as the daemon sends them.
public struct SessionTitleRequest: Equatable, Sendable {
    public var userText: String
    public var assistantText: String?
    /// The emojis the answer must pick from.
    public var emojis: [String]
    /// Language to write the title in, such as `zh-Hans` or `en`.
    public var languageHint: String

    public init(userText: String, assistantText: String? = nil, emojis: [String], languageHint: String) {
        self.userText = userText
        self.assistantText = assistantText
        self.emojis = emojis
        self.languageHint = languageHint
    }

    public init(arguments: JSONValue) throws {
        guard let user = arguments["user_text"]?.stringValue,
              !user.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw LocalRPCError(code: .invalidParams, message: "session_title needs user_text")
        }
        let emojis = (arguments["emojis"]?.arrayValue ?? []).compactMap(\.stringValue).filter { !$0.isEmpty }
        let assistant = arguments["assistant_text"]?.stringValue
        self.init(userText: user, assistantText: assistant?.isEmpty == true ? nil : assistant, emojis: emojis,
                  languageHint: arguments["language_hint"]?.stringValue ?? "")
    }
}

/// The tool's answer: `output` is this, encoded as a JSON string.
public struct SessionTitleResult: Codable, Equatable, Sendable {
    public var emoji: String
    public var title: String
}

/// Checks and tidies what the on-device model wrote, so the daemon always gets a usable title.
public enum SessionTitleRules {
    public static let toolName = "session_title"
    public static let providerName = "titler"
    public static let maxWords = 8
    public static let maxCJKCharacters = 16
    /// Used when the daemon sends no emoji list.
    public static let defaultEmoji = "💬"

    /// The given emoji when it is one of the allowed ones, else the first allowed one.
    public static func emoji(_ candidate: String, allowed: [String]) -> String {
        let trimmed = candidate.trimmingCharacters(in: .whitespacesAndNewlines)
        if allowed.contains(trimmed) { return trimmed }
        // Tolerate a variation selector the model added or dropped (`❤` vs `❤️`).
        if let match = allowed.first(where: { withoutVariationSelector($0) == withoutVariationSelector(trimmed) }) {
            return match
        }
        return allowed.first ?? defaultEmoji
    }

    /// One line, no quotes or trailing punctuation, at most 8 words or 16 CJK characters. Nil when nothing is left.
    public static func title(_ raw: String) -> String? {
        var text = raw.components(separatedBy: .newlines).first { !$0.trimmingCharacters(in: .whitespaces).isEmpty } ?? ""
        text = text.trimmingCharacters(in: .whitespaces)
        for prefix in ["Title:", "title:", "标题：", "标题:"] where text.hasPrefix(prefix) {
            text = String(text.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces)
        }
        let quotes = CharacterSet(charactersIn: "\"'“”‘’「」『』《》`*")
        text = text.trimmingCharacters(in: quotes.union(.whitespaces))
        text = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")

        if isMostlyCJK(text) {
            text = truncateCJK(text, limit: maxCJKCharacters)
        } else {
            let words = text.split(separator: " ")
            if words.count > maxWords { text = words.prefix(maxWords).joined(separator: " ") }
        }
        text = stripTrailingPunctuation(text)
        return text.isEmpty ? nil : text
    }

    /// The checked answer for a request.
    public static func result(emoji: String, title: String, request: SessionTitleRequest) throws -> SessionTitleResult {
        guard let title = self.title(title) else {
            throw LocalRPCError(code: .internal, message: "the on-device model wrote no title")
        }
        return SessionTitleResult(emoji: self.emoji(emoji, allowed: request.emojis), title: title)
    }

    /// `{"emoji": …, "title": …}`.
    public static func outputJSON(_ result: SessionTitleResult) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return String(decoding: try encoder.encode(result), as: UTF8.self)
    }

    /// The tool as registered with the daemon.
    public static var registration: LocalProvidersRegisterParams {
        let string: JSONValue = .object(["type": .string("string")])
        let schema: JSONValue = .object([
            "type": .string("object"),
            "properties": .object([
                "user_text": string,
                "assistant_text": .object(["type": .array([.string("string"), .string("null")])]),
                "emojis": .object(["type": .string("array"), "items": string]),
                "language_hint": string,
            ]),
            "required": .array([.string("user_text"), .string("emojis"), .string("language_hint")]),
        ])
        return LocalProvidersRegisterParams(provider: providerName, tools: [
            LocalToolDescriptor(name: toolName,
                                description: "Writes a short session title and picks an emoji, on this Mac with the system language model.",
                                parameters: schema, readOnly: true),
        ])
    }

    /// The prompt for the model: what the conversation is about and the rules for the answer.
    public static func prompt(for request: SessionTitleRequest, characterLimit: Int = 1_500) -> String {
        var lines = ["Write a title for this coding session and pick one emoji for it."]
        lines.append("Emoji: exactly one of \(request.emojis.isEmpty ? defaultEmoji : request.emojis.joined(separator: " ")).")
        lines.append("Title: 3 to 8 words (or at most 16 Chinese, Japanese or Korean characters), no trailing punctuation, no quotes.")
        let language = request.languageHint.isEmpty ? "the language of the user's message" : "the language \(request.languageHint)"
        lines.append("Write the title in \(language).")
        lines.append("")
        lines.append("User: \(request.userText.prefix(characterLimit))")
        if let assistant = request.assistantText {
            lines.append("Assistant: \(assistant.prefix(characterLimit))")
        }
        return lines.joined(separator: "\n")
    }

    /// Keeps at most `limit` units, where a CJK character is one unit and so is a run of other
    /// letters (`Safari`), so mixed titles are not cut in the middle of a word.
    static func truncateCJK(_ text: String, limit: Int) -> String {
        var units = 0
        var inWord = false
        var end = text.startIndex
        for index in text.indices {
            let character = text[index]
            if character.unicodeScalars.contains(where: isCJK) {
                units += 1
                inWord = false
            } else if character.isWhitespace || character.isPunctuation {
                inWord = false
            } else if !inWord {
                units += 1
                inWord = true
            }
            if units > limit { break }
            end = text.index(after: index)
        }
        return String(text[..<end]).trimmingCharacters(in: .whitespaces)
    }

    static func withoutVariationSelector(_ text: String) -> String {
        var scalars = String.UnicodeScalarView()
        scalars.append(contentsOf: text.unicodeScalars.filter { $0.value != 0xFE0F })
        return String(scalars)
    }

    static func isMostlyCJK(_ text: String) -> Bool {
        var cjk = 0, letters = 0
        for scalar in text.unicodeScalars where CharacterSet.letters.contains(scalar) {
            letters += 1
            if isCJK(scalar) { cjk += 1 }
        }
        return letters > 0 && cjk * 2 >= letters
    }

    static func isCJK(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x3040...0x30FF, 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xAC00...0xD7AF, 0xF900...0xFAFF, 0x20000...0x2FA1F: return true
        default: return false
        }
    }

    static func stripTrailingPunctuation(_ text: String) -> String {
        var result = text
        // `C#` and `C++` keep their ending.
        let trailing = CharacterSet.punctuationCharacters.union(.whitespaces).union(.symbols)
            .subtracting(CharacterSet(charactersIn: "+#"))
        while let last = result.unicodeScalars.last, trailing.contains(last), !isEmojiLike(last) {
            result.unicodeScalars.removeLast()
        }
        return result
    }

    private static func isEmojiLike(_ scalar: Unicode.Scalar) -> Bool {
        scalar.properties.isEmojiPresentation
    }
}
#endif
