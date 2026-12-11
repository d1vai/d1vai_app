#if os(macOS)
import Foundation

/// A background task's result handed to the session that started it, as the daemon delivers it:
/// a message whose text is a `<background-result>…</background-result>` envelope. Subagents
/// always run as background tasks and report this way.
///
/// The envelope's inner shape is not fixed, so parsing is lenient: the name, task id and status
/// are looked for in the opening tag's attributes and in child elements, and the body is the
/// `<result>` or `<output>` element when there is one, else whatever text is left.
public struct LocalBackgroundResult: Equatable, Sendable {
    /// The subagent or task name, when the envelope gives one (`explore#2`).
    public var name: String?
    public var taskId: LocalTaskID?
    /// As written in the envelope (`completed`, `failed`, …).
    public var status: String?
    public var body: String

    public init(name: String? = nil, taskId: LocalTaskID? = nil, status: String? = nil, body: String) {
        self.name = name
        self.taskId = taskId
        self.status = status
        self.body = body
    }

    static let tag = "background-result"

    /// Keys that name the subagent or task, most specific first.
    private static let nameKeys = ["agent", "subagent", "agent_name", "name", "task_name", "title", "description"]
    private static let taskIdKeys = ["task_id", "task", "id"]
    private static let statusKeys = ["status", "state", "outcome"]
    private static let bodyKeys = ["result", "output", "content", "body"]

    /// True when the text is an envelope (leading whitespace allowed).
    public static func isEnvelope(_ text: String) -> Bool {
        let trimmed = text.drop { $0.isWhitespace }
        guard trimmed.hasPrefix("<" + tag) else { return false }
        let next = trimmed.dropFirst(tag.count + 1).first
        return next == ">" || next == "/" || next?.isWhitespace == true
    }

    /// Parses an envelope; nil when the text is not one.
    public static func parse(_ text: String) -> LocalBackgroundResult? {
        guard isEnvelope(text) else { return nil }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let openEnd = trimmed.firstIndex(of: ">") else {
            return LocalBackgroundResult(body: "")
        }
        let openTag = trimmed[trimmed.index(after: trimmed.startIndex)..<openEnd]
        var attributes = Self.attributes(in: String(openTag.dropFirst(tag.count)))
        var inner = String(trimmed[trimmed.index(after: openEnd)...])
        if let close = inner.range(of: "</\(tag)>", options: .backwards) {
            inner = String(inner[..<close.lowerBound])
        }

        // A body element is taken out first, so markup inside it is not read as metadata.
        var body: String?
        for key in bodyKeys {
            if let (value, range) = element(key, in: inner) {
                body = value
                inner.removeSubrange(range)
                break
            }
        }
        // Child elements fill in what the attributes did not say; what is left is the body.
        for key in nameKeys + taskIdKeys + statusKeys {
            if let (value, range) = element(key, in: inner) {
                if attributes[key] == nil { attributes[key] = value }
                inner.removeSubrange(range)
            }
        }
        return LocalBackgroundResult(
            name: first(of: nameKeys, in: attributes),
            taskId: first(of: taskIdKeys, in: attributes),
            status: first(of: statusKeys, in: attributes),
            body: unescape(body ?? inner).trimmingCharacters(in: .whitespacesAndNewlines))
    }

    private static func first(of keys: [String], in values: [String: String]) -> String? {
        for key in keys {
            if let value = values[key]?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty { return value }
        }
        return nil
    }

    /// `key="value"` and `key='value'` pairs, keys lowercased with `-` read as `_`.
    static func attributes(in text: String) -> [String: String] {
        var result: [String: String] = [:]
        var rest = Substring(text)
        while let equals = rest.firstIndex(of: "=") {
            let key = rest[..<equals].split(whereSeparator: { $0.isWhitespace }).last.map(String.init) ?? ""
            var after = rest[rest.index(after: equals)...].drop { $0.isWhitespace }
            guard let quote = after.first, quote == "\"" || quote == "'" else {
                // An unquoted value runs to the next space.
                let value = after.prefix { !$0.isWhitespace && $0 != "/" }
                if !key.isEmpty { result[normalizedKey(key)] = unescape(String(value)) }
                rest = after.dropFirst(value.count)
                continue
            }
            after = after.dropFirst()
            guard let end = after.firstIndex(of: quote) else { break }
            if !key.isEmpty { result[normalizedKey(key)] = unescape(String(after[..<end])) }
            rest = after[after.index(after: end)...]
        }
        return result
    }

    /// The first `<key …>value</key>` element (any case, `-` or `_`), and its range in `text`.
    private static func element(_ key: String, in text: String) -> (String, Range<String.Index>)? {
        for spelling in Set([key, key.replacingOccurrences(of: "_", with: "-")]) {
            guard let open = text.range(of: "<\(spelling)", options: .caseInsensitive) else { continue }
            let afterName = text[open.upperBound...].first
            guard afterName == ">" || afterName?.isWhitespace == true,
                  let openEnd = text[open.upperBound...].firstIndex(of: ">"),
                  let close = text.range(of: "</\(spelling)>", options: .caseInsensitive, range: text.index(after: openEnd)..<text.endIndex)
            else { continue }
            let value = String(text[text.index(after: openEnd)..<close.lowerBound])
            return (value, open.lowerBound..<close.upperBound)
        }
        return nil
    }

    private static func normalizedKey(_ key: String) -> String {
        key.lowercased().replacingOccurrences(of: "-", with: "_")
    }

    private static func unescape(_ text: String) -> String {
        guard text.contains("&") else { return text }
        return text
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&apos;", with: "'")
            .replacingOccurrences(of: "&amp;", with: "&")
    }
}

/// The notice a session gets after asking `session_send` to tell it when another session goes
/// idle: a system message `<session-idle session="…" title="…" state="idle|deleted" outcome="…">`.
public struct LocalSessionIdleNotice: Equatable, Sendable {
    public enum State: String, Equatable, Sendable {
        /// The session ended a turn.
        case idle
        /// The session was archived and will not reply.
        case deleted
    }

    public var sessionId: LocalSessionID
    /// The session's title when the notice was written.
    public var title: String?
    public var state: State
    /// How the turn ended (`completed`, `failed`, `interrupted`, `step_limit`), for `idle`.
    public var outcome: String?

    public init(sessionId: LocalSessionID, title: String? = nil, state: State, outcome: String? = nil) {
        self.sessionId = sessionId
        self.title = title
        self.state = state
        self.outcome = outcome
    }

    static let tag = "session-idle"

    /// Parses a notice; nil when the text is not one or names no session.
    public static func parse(_ text: String) -> LocalSessionIdleNotice? {
        let trimmed = text.drop { $0.isWhitespace }
        guard trimmed.hasPrefix("<" + tag) else { return nil }
        let next = trimmed.dropFirst(tag.count + 1).first
        guard next == ">" || next?.isWhitespace == true, let openEnd = trimmed.firstIndex(of: ">") else { return nil }
        let attributes = LocalBackgroundResult.attributes(in: String(trimmed[trimmed.index(trimmed.startIndex, offsetBy: tag.count + 1)..<openEnd]))
        guard let sessionId = attributes["session"], !sessionId.isEmpty else { return nil }
        let title = attributes["title"].flatMap { $0.isEmpty ? nil : $0 }
        let state = attributes["state"].flatMap(State.init(rawValue:)) ?? .idle
        return LocalSessionIdleNotice(sessionId: sessionId, title: title, state: state,
                                      outcome: state == .idle ? attributes["outcome"] : nil)
    }
}
#endif
