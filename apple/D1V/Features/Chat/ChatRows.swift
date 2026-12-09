import Foundation

/// One row of the transcript. Assistant messages are split into their parts, and consecutive
/// tool calls (even across messages) are folded into one group.
enum ChatRow: Identifiable, Equatable {
    case user(ChatMessage)
    case content(id: String, messageID: String, content: ChatContent)
    case tools(id: String, calls: [ToolCall])

    var id: String {
        switch self {
        case .user(let message): return message.id
        case .content(let id, _, _): return id
        case .tools(let id, _): return id
        }
    }

    /// Text for copy and share.
    var copyText: String {
        switch self {
        case .user(let message):
            return message.copyText
        case .content(_, _, let content):
            return ChatMessage(id: "", role: .assistant, contents: [content]).copyText
        case .tools(_, let calls):
            return calls.map { call in
                [call.name, ToolSummary.subtitle(for: call), call.output].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "\n")
            }.joined(separator: "\n\n")
        }
    }

    static func rows(from messages: [ChatMessage]) -> [ChatRow] {
        var rows: [ChatRow] = []
        var pendingTools: [ToolCall] = []
        var pendingID = ""

        func flushTools() {
            guard !pendingTools.isEmpty else { return }
            rows.append(.tools(id: pendingID, calls: pendingTools))
            pendingTools.removeAll()
        }

        // Runs on every streamed chunk: `allSatisfy` stops at the first visible character instead of
        // copying each message to trim it.
        for message in messages {
            if message.role == .user {
                flushTools()
                rows.append(.user(message))
                continue
            }
            for (index, content) in message.contents.enumerated() {
                let rowID = "\(message.id)#\(index)"
                switch content {
                case .tool(let call):
                    if pendingTools.isEmpty { pendingID = rowID }
                    pendingTools.append(call)
                case .text(let text) where text.allSatisfy(\.isWhitespace):
                    continue
                case .code(let code, _) where code.allSatisfy(\.isWhitespace):
                    continue
                default:
                    flushTools()
                    rows.append(.content(id: rowID, messageID: message.id, content: content))
                }
            }
        }
        flushTools()
        return rows
    }
}

/// Short descriptions of tool calls for the collapsed card.
enum ToolSummary {
    static func symbol(for name: String) -> String {
        switch name.lowercased() {
        case "bash", "shell", "exec", "run_command": return "terminal"
        case "read", "view", "cat": return "doc.text"
        case "write", "create": return "doc.badge.plus"
        case "edit", "multiedit", "str_replace", "apply_patch", "notebookedit": return "pencil.line"
        case "grep", "glob", "search", "ls", "list": return "magnifyingglass"
        case "webfetch", "websearch", "fetch": return "globe"
        case "todowrite", "todo": return "checklist"
        case "task", "agent": return "person.2"
        case "output": return "text.alignleft"
        default: return "wrench.and.screwdriver"
        }
    }

    /// The most telling argument: the command, the file, the pattern…
    static func subtitle(for call: ToolCall) -> String? {
        guard let fields = call.input?.fields else {
            return call.input?.text?.nonEmptyOrNil
        }
        for key in ["command", "file_path", "path", "pattern", "query", "url", "description", "prompt", "notebook_path", "name"] {
            if let value = fields[key]?.text?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty {
                return value.components(separatedBy: "\n").first
            }
        }
        if let todos = fields["todos"]?.arrayValue { return String(localized: "\(todos.count) items") }
        return nil
    }

    /// The input as readable text for the expanded card.
    static func inputText(for call: ToolCall) -> String? {
        guard let input = call.input, !input.isJSONNull else { return nil }
        if let text = input.text { return text.nonEmptyOrNil }
        guard let fields = input.fields, !fields.isEmpty else { return nil }
        if fields.count == 1, let only = fields.values.first?.text { return only }
        return input.prettyJSON
    }
}
