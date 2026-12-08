import Foundation

/// Turns backend chat payloads (history rows and WebSocket frames) into `ChatMessage` values.
///
/// Pure functions only: no UI, no networking. The behavior follows the web client so the same
/// history renders the same way on every platform.
public enum ChatPayloadParser {
    // MARK: - Small helpers

    /// `client_turn_id` / `turn_id`, on the payload or on its `message`.
    public static func turnId(_ raw: JSONValue) -> String? {
        let payload = raw.coercedPayload
        guard let fields = payload.fields else { return nil }
        for source in [fields, fields["message"]?.fields ?? [:]] {
            for key in ["client_turn_id", "turn_id"] {
                if let value = source[key]?.text?.trimmingCharacters(in: .whitespaces), !value.isEmpty {
                    return value
                }
            }
        }
        return nil
    }

    static func normalizeRole(_ raw: String?) -> ChatRole? {
        switch (raw ?? "").lowercased().trimmingCharacters(in: .whitespaces) {
        case "user": return .user
        case "system": return .system
        case "assistant", "ai", "assistant_message", "bot": return .assistant
        case "warning": return .warning
        case "error": return .error
        default: return nil
        }
    }

    /// Frame types that carry state, not something to show as a message.
    static func isNonRenderableType(_ raw: String?) -> Bool {
        let type = (raw ?? "").lowercased().trimmingCharacters(in: .whitespaces)
        return ["complete", "system", "history", "history_complete", "proxy_status",
                "deployment_start", "deployment_complete"].contains(type)
    }

    /// Types after which a run is over.
    public static func isTerminalType(_ raw: String?) -> Bool {
        ["complete", "result", "error", "cancelled"].contains((raw ?? "").lowercased().trimmingCharacters(in: .whitespaces))
    }

    public static func isSystemPayload(_ raw: JSONValue) -> Bool {
        guard let fields = raw.coercedPayload.fields else { return false }
        if normalizeRole(fields["type"]?.looseText) == .system { return true }
        if normalizeRole(fields["role"]?.looseText) == .system { return true }
        return normalizeRole(fields["message"]?.fields?["role"]?.looseText) == .system
    }

    /// The frame type, looking in the places different senders put it.
    public static func frameType(_ payload: JSONValue) -> String? {
        guard let fields = payload.fields else { return nil }
        let candidates = [fields["type"], fields["payload"]?.fields?["type"], fields["message"]?.fields?["type"], fields["message_type"]]
        for candidate in candidates {
            if let candidate, !candidate.isJSONNull {
                let type = candidate.looseText.trimmingCharacters(in: .whitespaces)
                return type.isEmpty ? nil : type
            }
        }
        return nil
    }

    /// Text carried by a streaming delta or a plain `message` / `detail` field.
    public static func deltaText(_ payload: JSONValue) -> String? {
        guard let fields = payload.fields else { return nil }
        let type = fields["type"]?.text
        if type == "assistant_message", let blocks = fields["content"]?.arrayValue {
            let texts = blocks.compactMap { block -> String? in
                guard block.fields?["type"]?.text == "text", let value = block.fields?["text"], !value.isJSONNull else { return nil }
                return value.looseText
            }
            return texts.isEmpty ? nil : texts.joined(separator: "\n")
        }
        if type == "content_block_delta", let delta = fields["delta"]?.fields,
           delta["type"]?.text == "text_delta", let value = delta["text"]?.text {
            return value
        }
        if type == "message_delta", let value = fields["delta"]?.fields?["text"]?.text {
            return value
        }
        if let value = fields["message"]?.text { return value }
        if let value = fields["detail"]?.text { return value }
        return nil
    }

    /// The best URL to show for a finished deployment.
    public static func previewURL(from payload: JSONValue?) -> String? {
        guard let fields = payload?.fields else { return nil }
        for key in ["custom_url", "production_url", "latest_dev_deployment_url", "latest_preview_url", "vercel_url", "url"] {
            if let value = fields[key], !value.isJSONNull {
                let url = value.looseText.trimmingCharacters(in: .whitespaces)
                if !url.isEmpty { return url }
            }
        }
        return nil
    }

    /// The summary text of a `result` payload.
    public static func resultText(_ raw: JSONValue) -> String {
        let payload = raw.coercedPayload
        if let value = payload.text { return value.trimmingCharacters(in: .whitespacesAndNewlines) }
        guard let fields = payload.fields else { return "" }
        if let direct = fields["result"]?.text ?? fields["output"]?.text {
            return direct.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if let message = fields["message"]?.text {
            return message.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return (deltaText(payload) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: - Payload → contents

    private static func toolResultText(_ value: JSONValue?) -> String {
        func one(_ item: JSONValue) -> String {
            if let text = item.text { return text }
            if let text = item.fields?["text"]?.text { return text }
            return item.looseText
        }
        guard let value, !value.isJSONNull else { return "" }
        if let list = value.arrayValue { return list.map(one).joined(separator: "\n") }
        return one(value)
    }

    private static func toolResultSubtype(isError: Bool, toolUseId: String?) -> String {
        let base = isError ? "tool_result_error" : "tool_result"
        let id = (toolUseId ?? "").trimmingCharacters(in: .whitespaces)
        return id.isEmpty ? base : "\(base):\(id)"
    }

    /// Anthropic-style assistant blocks: text, thinking and tool_use.
    private static func assistantContents(_ blocks: [JSONValue], renderAsThinking: Bool) -> [ChatContent] {
        let toolTotal = blocks.filter { $0.fields?["type"]?.text == "tool_use" }.count
        var toolSeen = 0
        var contents: [ChatContent] = []
        for block in blocks {
            guard let item = block.fields else { continue }
            switch item["type"]?.text {
            case "text":
                guard let value = item["text"], !value.isJSONNull else { continue }
                contents.append(renderAsThinking ? .thinking(value.looseText) : .text(value.looseText))
            case "thinking":
                guard let value = item["thinking"], !value.isJSONNull else { continue }
                contents.append(.thinking(value.looseText))
            case "tool_use":
                guard let name = item["name"], !name.isJSONNull else { continue }
                toolSeen += 1
                // Only the newest call of a message can still be running.
                contents.append(.tool(ToolCall(
                    id: item["id"]?.stringValue, name: name.looseText, input: item["input"],
                    status: toolSeen >= toolTotal ? .processing : .done
                )))
            default:
                continue
            }
        }
        return contents
    }

    /// User-role blocks: tool results (as `.code`) and text.
    private static func userContents(_ blocks: [JSONValue]) -> [ChatContent] {
        var contents: [ChatContent] = []
        for block in blocks {
            guard let item = block.fields else { continue }
            if item["type"]?.text == "tool_result" {
                let subtype = toolResultSubtype(isError: item["is_error"]?.boolValue == true, toolUseId: item["tool_use_id"]?.stringValue)
                contents.append(.code(toolResultText(item["content"]), subtype: subtype))
            } else if item["type"]?.text == "text" {
                contents.append(.text(toolResultText(item["text"])))
            }
        }
        return contents
    }

    private static func clipped(_ value: JSONValue?, limit: Int = 800) -> String? {
        guard let value, !value.isJSONNull else { return nil }
        let text = value.looseText
        return text.isEmpty ? nil : String(text.prefix(limit))
    }

    private static func deploymentContents(type: String, fields: [String: JSONValue]) -> [ChatContent]? {
        let inner = fields["payload"]?.fields ?? [:]
        let retry = inner["retry_count"]?.intValue
        switch type {
        case "deployment_start":
            return [.deployment(DeploymentStatus(phase: .started))]
        case "deployment_checking":
            return [.deployment(DeploymentStatus(phase: .checking, retryCount: retry))]
        case "deployment_auto_fixing":
            return [.deployment(DeploymentStatus(phase: .autoFixing, retryCount: retry))]
        case "deployment_success", "deployment_complete":
            let url = inner["custom_url"]?.text ?? inner["vercel_url"]?.text
                ?? previewURL(from: fields["message"]) ?? previewURL(from: fields["payload"]) ?? previewURL(from: .object(fields))
            return [.deployment(DeploymentStatus(phase: .succeeded, url: url))]
        case "deployment_failed":
            return [.deployment(DeploymentStatus(phase: .failed, retryCount: retry, maxRetries: inner["max_retries"]?.intValue,
                                                 detail: clipped(inner["error_logs"])))]
        case "deployment_max_retries_reached":
            return [.deployment(DeploymentStatus(phase: .gaveUp, retryCount: retry, detail: clipped(inner["last_error"])))]
        default:
            return nil
        }
    }

    private static func codexContents(_ fields: [String: JSONValue]) -> [ChatContent]? {
        guard let event = fields["event"]?.fields else { return nil }
        let eventType = (event["type"]?.looseText ?? "").trimmingCharacters(in: .whitespaces)
        guard !eventType.isEmpty else { return nil }
        if ["thread.started", "turn.started", "turn.completed"].contains(eventType) { return [] }

        let item = event["item"]?.fields
        let itemType = (item?["type"]?.looseText ?? "").trimmingCharacters(in: .whitespaces)

        func resultText(_ result: JSONValue?) -> String {
            guard let result, !result.isJSONNull else { return "" }
            if let text = result.text { return text }
            if let dict = result.fields {
                if let parts = dict["content"]?.arrayValue {
                    let texts = parts.map { $0.fields?["text"]?.text ?? $0.looseText }
                        .filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
                    if !texts.isEmpty { return texts.joined(separator: "\n") }
                }
                if let text = dict["text"]?.text { return text }
            }
            return result.looseText
        }

        if eventType == "item.started", itemType == "mcp_tool_call" {
            return [.tool(ToolCall(id: item?["id"]?.stringValue, name: item?["tool"]?.stringValue ?? "mcp_tool",
                                   input: item?["arguments"] ?? .object([:]), status: .processing))]
        }
        if eventType == "item.completed" {
            if itemType == "reasoning" {
                let text = (item?["text"]?.looseText ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                return text.isEmpty ? [] : [.thinking(text)]
            }
            if itemType == "mcp_tool_call" {
                let failed = !(item?["error"]?.isJSONNull ?? true)
                let output = resultText(item?["result"])
                let merged = output.isEmpty ? (item?["error"]?.looseText ?? "") : output
                return [.tool(ToolCall(id: item?["id"]?.stringValue, name: item?["tool"]?.stringValue ?? "mcp_tool",
                                       input: item?["arguments"] ?? .object([:]), status: failed ? .error : .done,
                                       output: merged.isEmpty ? nil : merged, outputIsError: failed))]
            }
            let text = (item?["text"]?.looseText ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            return text.isEmpty ? [] : [.text(text)]
        }
        return nil
    }

    /// Contents for one payload. An empty result means "show nothing".
    public static func contents(fromPayload raw: JSONValue) -> [ChatContent] {
        let payload = raw.coercedPayload
        if payload.isJSONNull { return [.text("")] }
        guard let fields = payload.fields else { return [.text(payload.looseText)] }
        if isSystemPayload(payload) { return [] }

        let type = fields["type"]?.text
        let renderAsThinking = (fields["render_as"]?.looseText ?? "").trimmingCharacters(in: .whitespaces).lowercased() == "thinking"

        // Some senders wrap the blocks in `message` under an unrelated `type` (for example
        // `session_message`), so the wrapped role decides first.
        if let wrapped = fields["message"]?.fields, let blocks = wrapped["content"]?.arrayValue {
            switch normalizeRole(wrapped["role"]?.looseText) {
            case .assistant:
                let contents = assistantContents(blocks, renderAsThinking: renderAsThinking)
                if !contents.isEmpty { return contents }
            case .user:
                let contents = userContents(blocks)
                if !contents.isEmpty { return contents }
            default:
                break
            }
        }

        // A stored prompt has no type, only the text the user sent.
        if type == nil, let prompt = fields["prompt"]?.text {
            return [.text(prompt)]
        }

        switch type {
        case "git_commit":
            let files = fields["files"]?.arrayValue?.map(\.looseText) ?? []
            return [.gitCommit(projectId: fields["project_id"]?.text, message: fields["message"]?.looseText ?? "", files: files)]

        case "git_push":
            return [.gitPush(projectId: fields["project_id"]?.text, branch: fields["branch"]?.looseText ?? "",
                             success: fields["success"]?.boolValue ?? false, error: fields["error"]?.text)]

        case "assistant_message":
            let contents = assistantContents(fields["content"]?.arrayValue ?? [], renderAsThinking: renderAsThinking)
            return contents.isEmpty ? [.text("")] : contents

        case "codex_event":
            if let contents = codexContents(fields) { return contents }

        case "tool_start":
            return [.tool(ToolCall(id: fields["tool_call_id"]?.stringValue, name: fields["tool_name"]?.stringValue ?? "unknown",
                                   input: fields["input"], status: .processing))]

        case "tool_end":
            return [.tool(ToolCall(id: fields["tool_call_id"]?.stringValue, name: fields["tool_name"]?.stringValue ?? "unknown",
                                   input: fields["input"], status: fields["success"]?.boolValue == false ? .error : .done))]

        case "tool_output_delta":
            let delta = fields["delta"]?.looseText ?? ""
            return [.tool(ToolCall(id: fields["tool_call_id"]?.stringValue, name: fields["tool_name"]?.stringValue ?? "unknown",
                                   input: fields["input"], status: .processing,
                                   output: delta.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : delta))]

        case "deployment_start", "deployment_checking", "deployment_success", "deployment_complete", "deployment_failed",
             "deployment_auto_fixing", "deployment_max_retries_reached":
            if let contents = deploymentContents(type: type ?? "", fields: fields) { return contents }

        case "result":
            return [.result(payload)]

        case "assistant":
            if let blocks = fields["message"]?.fields?["content"]?.arrayValue {
                let contents = assistantContents(blocks, renderAsThinking: renderAsThinking)
                return contents.isEmpty ? [.text("")] : contents
            }

        case "user":
            if let blocks = fields["message"]?.fields?["content"]?.arrayValue {
                let contents = userContents(blocks)
                return contents.isEmpty ? [.text("")] : contents
            }

        case "error":
            let message = [fields["message"], fields["error"]].compactMap { $0 }.first { !$0.isJSONNull }?.looseText ?? ""
            return [.failure(message)]

        case "session_failure":
            let message = fields["message"]?.text ?? fields["error"]?.fields?["message"]?.looseText ?? fields["error"]?.text ?? ""
            return [.failure(message)]

        case "cancelled":
            return [.cancelled]

        case "complete":
            // Only a status signal; the stream handler ends the run on it.
            return []

        case "tool_result":
            let content = [fields["content"], fields["message"]].compactMap { $0 }.first { !$0.isJSONNull }
            let text = toolResultText(content)
            if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                let subtype = toolResultSubtype(isError: fields["is_error"]?.boolValue == true, toolUseId: fields["tool_use_id"]?.stringValue)
                return [.code(text, subtype: subtype)]
            }

        case "task_update":
            if let content = fields["content"]?.text ?? fields["message"]?.text {
                return [.code(content, subtype: fields["is_error"]?.boolValue == true ? "tool_result_error" : "tool_result")]
            }

        case "content_block_delta", "message_delta":
            if let text = fields["delta"]?.fields?["text"]?.text { return [.text(text)] }

        default:
            if let message = fields["message"]?.fields, let content = message["content"], !content.isJSONNull {
                if let text = content.text { return [.text(text)] }
                if let blocks = content.arrayValue {
                    let contents = blocks.compactMap { block -> ChatContent? in
                        guard let item = block.fields else { return nil }
                        if item["type"]?.text == "text", let text = item["text"]?.text { return .text(text) }
                        if item["type"]?.text == "thinking", let text = item["thinking"]?.text { return .thinking(text) }
                        return nil
                    }
                    if !contents.isEmpty { return contents }
                }
            }
            if let text = deltaText(payload)?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty {
                return [.text(text)]
            }
        }

        return [.raw(payload)]
    }

    private static let payloadPriorityTypes: Set<String> = [
        "result", "assistant", "user", "tool_result", "git_commit", "git_push", "assistant_message", "codex_event",
        "tool_start", "tool_end", "tool_output_delta", "session_failure", "deployment_checking", "deployment_success",
        "deployment_failed", "deployment_auto_fixing", "deployment_max_retries_reached", "task_update",
        "content_block_delta", "message_delta", "error", "cancelled",
    ]

    /// Contents for a history row: structured payloads win over the flattened `message_text`.
    public static func contents(messageText: String?, payload raw: JSONValue) -> [ChatContent] {
        let payload = raw.coercedPayload
        if let fields = payload.fields {
            let type = fields["type"]?.text
            if type == "complete" { return [] }
            if let type, payloadPriorityTypes.contains(type) {
                return contents(fromPayload: payload)
            }
            if let blocks = fields["message"]?.fields?["content"]?.arrayValue,
               blocks.contains(where: { ["tool_use", "tool_result"].contains($0.fields?["type"]?.text ?? "") }) {
                return contents(fromPayload: payload)
            }
        }
        if let text = messageText?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty {
            return [.text(text)]
        }
        return contents(fromPayload: payload)
    }

    // MARK: - History

    private static func isBlank(_ contents: [ChatContent]) -> Bool {
        contents.isEmpty || contents.allSatisfy { ($0.plainText ?? "x").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }

    /// A history row as a message, or `nil` when it has nothing to show.
    public static func message(from entry: ChatHistoryEntry) -> ChatMessage? {
        var payload = entry.payload.coercedPayload
        var payloadType = payload.fields?["type"]?.looseText
        let entryType = entry.messageType?.trimmingCharacters(in: .whitespaces) ?? ""

        if isNonRenderableType(entryType.isEmpty ? payloadType : entryType) { return nil }

        // Some rows carry the type only on the row itself.
        if var fields = payload.fields, (payloadType ?? "").trimmingCharacters(in: .whitespaces).isEmpty, !entryType.isEmpty {
            fields["type"] = .string(entryType)
            payload = .object(fields)
            payloadType = entryType
        }

        var role = normalizeRole(payload.fields?["message"]?.fields?["role"]?.looseText)
            ?? normalizeRole(payload.fields?["role"]?.looseText)
            ?? normalizeRole(payloadType)
            ?? normalizeRole(entry.messageType)
            ?? normalizeRole(entry.direction)
            ?? (entry.direction == "user" ? .user : .assistant)
        if role == .system { return nil }

        // History never looks "in progress".
        let contents = contents(messageText: entry.messageText, payload: payload).map { content -> ChatContent in
            guard case .tool(var call) = content, call.status == .processing else { return content }
            call.status = .done
            return .tool(call)
        }
        if isBlank(contents) { return nil }
        if contents.contains(.cancelled) { role = .warning }

        var message = ChatMessage(id: entry.id, role: role, createdAt: entry.createdAt, contents: contents, turnId: turnId(payload))
        if role == .user, message.contents.count == 1, case .text(let text) = message.contents[0] {
            let split = splitAttachments(text)
            if !split.urls.isEmpty {
                message.contents = [.text(split.prompt)]
                message.attachments = split.urls
            }
        }
        return message
    }

    // MARK: - Image attachments

    /// The prompt sent to the agent: the text followed by one Markdown image per attachment.
    public static func composePrompt(_ prompt: String, imageURLs: [String]) -> String {
        let text = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !imageURLs.isEmpty else { return text }
        let images = imageURLs.map { "![image](\($0))" }.joined(separator: "\n")
        return text.isEmpty ? images : "\(text)\n\n\(images)"
    }

    /// Splits a stored prompt back into its text and the trailing image attachments.
    public static func splitAttachments(_ text: String) -> (prompt: String, urls: [String]) {
        var lines = text.components(separatedBy: "\n")
        var urls: [String] = []
        while let last = lines.last {
            let line = last.trimmingCharacters(in: .whitespaces)
            if line.isEmpty, !urls.isEmpty || lines.count > 1 {
                lines.removeLast()
                continue
            }
            guard line.hasPrefix("!["), line.hasSuffix(")"), let open = line.range(of: "](") else { break }
            let url = String(line[open.upperBound..<line.index(before: line.endIndex)])
            guard url.hasPrefix("http://") || url.hasPrefix("https://"), !url.contains(" ") else { break }
            urls.insert(url, at: 0)
            lines.removeLast()
        }
        guard !urls.isEmpty else { return (text, []) }
        return (lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines), urls)
    }

    private static func entryType(_ entry: ChatHistoryEntry) -> String? {
        let payload = entry.payload.coercedPayload
        let candidates: [String?]
        if let fields = payload.fields {
            candidates = [fields["type"]?.looseText, entry.messageType, fields["message"]?.fields?["type"]?.looseText]
        } else {
            candidates = [entry.messageType]
        }
        for candidate in candidates {
            if let candidate {
                let type = candidate.trimmingCharacters(in: .whitespaces).lowercased()
                return type.isEmpty ? nil : type
            }
        }
        return nil
    }

    static func filterNonDeploymentEntries(_ entries: [ChatHistoryEntry]) -> [ChatHistoryEntry] {
        entries.filter { entry in
            guard let type = entryType(entry) else { return true }
            return !["deployment_start", "deployment_status", "deployment_complete", "system"].contains(type)
        }
    }

    /// Keeps everything that belongs to one turn next to its prompt, and drops a prompt stored twice.
    static func regroupTurns(_ entries: [ChatHistoryEntry]) -> [ChatHistoryEntry] {
        var standalone = Set<Int>()
        var grouped: [String: [Int]] = [:]
        var promptTurns = Set<String>()
        let turnIds = entries.map { turnId($0.payload) }

        for (index, entry) in entries.enumerated() {
            let turn = turnIds[index]
            if entry.messageType == "prompt" {
                if let turn {
                    let text = entry.messageText?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    let duplicate = (grouped[turn] ?? []).contains { other in
                        entries[other].messageType == "prompt"
                            && (entries[other].messageText?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "") == text
                    }
                    if !duplicate { grouped[turn, default: []].append(index) }
                    promptTurns.insert(turn)
                } else {
                    standalone.insert(index)
                }
            } else if let turn, promptTurns.contains(turn) {
                grouped[turn, default: []].append(index)
            } else {
                standalone.insert(index)
            }
        }

        var result: [ChatHistoryEntry] = []
        for (index, entry) in entries.enumerated() {
            if entry.messageType == "prompt", let turn = turnIds[index] {
                if let group = grouped.removeValue(forKey: turn) {
                    result.append(contentsOf: group.map { entries[$0] })
                }
                continue
            }
            if standalone.contains(index) { result.append(entry) }
        }
        return result.isEmpty ? entries : result
    }

    private static func primaryText(_ message: ChatMessage) -> String? {
        guard message.isOnlyText else { return nil }
        let text = message.contents.compactMap(\.plainText)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }

    private static func comparableText(_ message: ChatMessage) -> String? {
        guard let text = primaryText(message) else { return nil }
        var normalized = text.replacingOccurrences(of: "\r\n", with: "\n")
            .split(separator: "\n", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .joined(separator: "\n")
        while normalized.contains("\n\n\n") {
            normalized = normalized.replacingOccurrences(of: "\n\n\n", with: "\n\n")
        }
        return normalized.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Drops an assistant text repeated within a turn, and a `result` that only repeats what the
    /// assistant already said.
    public static func dedupeRepeatedResults(_ messages: [ChatMessage]) -> [ChatMessage] {
        var output: [ChatMessage] = []
        var assistantTexts: [String: Set<String>] = [:]
        var resultKeys = Set<String>()

        for message in messages {
            let resultPayload = message.contents.compactMap(\.resultPayload).first
            let turn = message.turnId?.trimmingCharacters(in: .whitespaces).nonEmptyOrNil
                ?? message.contents.compactMap(\.resultPayload).compactMap(turnId).first

            if message.role == .assistant, let turn, let text = primaryText(message) {
                if assistantTexts[turn, default: []].contains(text) { continue }
                assistantTexts[turn, default: []].insert(text)
                output.append(message)
                continue
            }

            if let resultPayload {
                let text = resultText(resultPayload)
                let key = "\(turn ?? "")|\(text)"
                if resultKeys.contains(key) { continue }
                resultKeys.insert(key)
                if let turn, !text.isEmpty, assistantTexts[turn]?.contains(text) == true { continue }
            }
            output.append(message)
        }
        return output
    }

    /// Shows only the latest state when several deployment updates follow one another.
    static func collapseDeploymentRuns(_ messages: [ChatMessage]) -> [ChatMessage] {
        var output: [ChatMessage] = []
        for message in messages {
            if isDeploymentOnly(message), let last = output.last, isDeploymentOnly(last) {
                output[output.count - 1] = message
            } else {
                output.append(message)
            }
        }
        return output
    }

    static func isDeploymentOnly(_ message: ChatMessage) -> Bool {
        !message.contents.isEmpty && message.contents.allSatisfy { $0.deployment != nil }
    }

    /// History rows (oldest first) as the messages to display.
    public static func prepareHistory(_ entries: [ChatHistoryEntry]) -> [ChatMessage] {
        let mapped = filterNonDeploymentEntries(regroupTurns(entries)).compactMap(message(from:))
        let merged = mergeToolResults(mapped)
        return collapseDeploymentRuns(dedupeRepeatedResults(merged)).filter { !isBlank($0.contents) }
    }

    /// After a history refresh, keeps prompts that were sent from this device but are not stored yet.
    public static func mergeRefreshedHistory(_ history: [ChatMessage], local: [ChatMessage]) -> [ChatMessage] {
        let transient = local.filter { $0.role == .user && ($0.delivery == .pending || $0.delivery == .failed) }
        guard !transient.isEmpty else { return history }

        var merged = history
        for message in transient {
            let localText = comparableText(message)
            let localAt = message.createdAt.timeIntervalSince1970
            let present = merged.contains { other in
                guard other.role == message.role, let localText, comparableText(other) == localText else { return false }
                let at = other.createdAt.timeIntervalSince1970
                return at >= localAt - 30 && at <= localAt + 600
            }
            if !present { merged.append(message) }
        }
        return merged.sorted { ($0.createdAt, $0.id) < ($1.createdAt, $1.id) }
    }

    /// Puts an older page in front of the current list without repeating messages.
    public static func prependOlder(_ older: [ChatMessage], current: [ChatMessage]) -> [ChatMessage] {
        var seen = Set<String>()
        return (older + current).filter { message in
            let key = "\(message.role.rawValue)|\(message.id)|\(message.createdAt.timeIntervalSince1970)|\(primaryText(message) ?? "")"
            return seen.insert(key).inserted
        }
    }

    /// What the newest rows say about the session: whether it ended and how to continue it.
    public struct HistoryTail: Equatable, Sendable {
        /// Type of the newest row.
        public var latestType: String?
        /// Type and time of the newest row that is not bookkeeping.
        public var lastMeaningfulType: String?
        public var lastMeaningfulAt: Date?
        /// Session of the newest row that names one, with the time of that row.
        public var sessionId: String?
        public var sessionAt: Date?
        /// Model and engine of the newest prompt in that session.
        public var model: String?
        public var engine: String?

        public var endedRun: Bool { ChatPayloadParser.isTerminalType(latestType) || ChatPayloadParser.isTerminalType(lastMeaningfulType) }
    }

    public static func historyTail(_ entries: [ChatHistoryEntry]) -> HistoryTail {
        var tail = HistoryTail()
        var latest: ChatHistoryEntry?
        var meaningful: ChatHistoryEntry?
        var withSession: ChatHistoryEntry?

        for entry in entries {
            if latest == nil || entry.createdAt > latest!.createdAt { latest = entry }
            if let type = entryType(entry), !["history_complete", "deployment_start", "deployment_complete"].contains(type),
               meaningful == nil || entry.createdAt > meaningful!.createdAt {
                meaningful = entry
            }
            if let session = entry.payload.coercedPayload.fields?["session_id"]?.text, !session.isEmpty,
               withSession == nil || entry.createdAt > withSession!.createdAt {
                withSession = entry
            }
        }

        func rowType(_ entry: ChatHistoryEntry?) -> String? {
            guard let entry else { return nil }
            let raw = entry.payload.coercedPayload.fields?["type"]?.looseText ?? entry.messageType
            let type = (raw ?? "").trimmingCharacters(in: .whitespaces).lowercased()
            return type.isEmpty ? nil : type
        }

        tail.latestType = rowType(latest)
        tail.lastMeaningfulType = rowType(meaningful)
        tail.lastMeaningfulAt = meaningful?.createdAt
        tail.sessionId = withSession?.payload.coercedPayload.fields?["session_id"]?.text
        tail.sessionAt = withSession?.createdAt

        if let session = tail.sessionId {
            let prompt = entries.sorted { $0.createdAt < $1.createdAt }.last { entry in
                (entry.messageType ?? "").trimmingCharacters(in: .whitespaces) == "prompt"
                    && entry.payload.coercedPayload.fields?["session_id"]?.text?.trimmingCharacters(in: .whitespaces) == session
            }
            let fields = prompt?.payload.coercedPayload.fields
            tail.model = fields?["model"]?.looseText.trimmingCharacters(in: .whitespaces).nonEmptyOrNil
            tail.engine = fields?["engine"]?.looseText.trimmingCharacters(in: .whitespaces).nonEmptyOrNil
        }
        return tail
    }

    // MARK: - Stream identity

    /// Identity of a frame for de-duplication. Tool frames are keyed by their tool id so the same
    /// call delivered under two message ids is still recognized.
    public static func renderableKey(_ payload: JSONValue, fallback: String?, type: String?) -> String? {
        guard let fields = payload.fields else { return fallback }
        func toolUseKey(_ blocks: [JSONValue]?) -> String? {
            for block in blocks ?? [] {
                if block.fields?["type"]?.text == "tool_use", let id = block.fields?["id"], !id.isJSONNull {
                    return "tool_use:\(id.looseText)"
                }
            }
            return nil
        }
        switch type {
        case "assistant":
            if let key = toolUseKey(fields["message"]?.fields?["content"]?.arrayValue) { return key }
        case "assistant_message":
            if let key = toolUseKey(fields["content"]?.arrayValue) { return key }
        case "tool_result":
            if let direct = (fields["tool_use_id"]?.text ?? fields["parent_tool_use_id"]?.text)?.trimmingCharacters(in: .whitespaces),
               !direct.isEmpty {
                return "tool_result:\(direct)"
            }
            for block in fields["message"]?.fields?["content"]?.arrayValue ?? [] {
                if block.fields?["type"]?.text == "tool_result",
                   let id = block.fields?["tool_use_id"]?.text?.trimmingCharacters(in: .whitespaces), !id.isEmpty {
                    return "tool_result:\(id)"
                }
            }
        default:
            break
        }
        return fallback
    }

    /// `uuid`, then `message.id`, then `id`; refined by `renderableKey`.
    public static func streamKey(_ payload: JSONValue, type: String?) -> String? {
        guard let fields = payload.fields else { return nil }
        var key = fields["uuid"]?.text?.trimmingCharacters(in: .whitespaces).nonEmptyOrNil
            ?? fields["message"]?.fields?["id"]?.text?.trimmingCharacters(in: .whitespaces).nonEmptyOrNil
            ?? fields["id"]?.text?.trimmingCharacters(in: .whitespaces).nonEmptyOrNil
        if key == nil, type == "cancelled", let session = fields["session_id"]?.text?.trimmingCharacters(in: .whitespaces), !session.isEmpty {
            key = "cancelled:\(session)"
        }
        return renderableKey(payload, fallback: key, type: type)
    }

    /// Content-based identity, for frames the server sends twice within a few seconds under different ids.
    public static func eventFingerprint(_ payload: JSONValue, type: String?) -> String? {
        guard let fields = payload.fields, let type else { return nil }
        let session = fields["session_id"]?.looseText ?? ""
        func stable(_ candidates: JSONValue?...) -> String {
            (candidates.compactMap { $0 }.first { !$0.isJSONNull } ?? .array([])).stableJSON
        }
        func loose(_ key: String) -> String { fields[key]?.looseText ?? "" }
        let messageContent = fields["message"]?.fields?["content"]

        switch type {
        case "assistant_message":
            return "assistant_message:\(session):\(stable(fields["content"], messageContent))"
        case "assistant":
            return "assistant:\(session):\(stable(messageContent, fields["content"]))"
        case "tool_start", "tool_end":
            return "\(type):\(session):\(loose("tool_call_id")):\(loose("tool_name"))"
        case "tool_output_delta":
            return "\(type):\(session):\(loose("tool_call_id")):\(loose("delta"))"
        case "tool_result":
            let id = fields["tool_use_id"]?.looseText ?? fields["parent_tool_use_id"]?.looseText ?? ""
            return "tool_result:\(session):\(id):\(stable(fields["content"], fields["message"]))"
        case "user":
            for block in messageContent?.arrayValue ?? [] where block.fields?["type"]?.text == "tool_result" {
                return "user_tool_result:\(session):\(block.fields?["tool_use_id"]?.looseText ?? ""):\(stable(block.fields?["content"]))"
            }
            return "user:\(session):\(stable(messageContent, fields["message"]))"
        case "result":
            return "result:\(session):\(fields["result"]?.looseText ?? fields["output"]?.looseText ?? "")"
        case "codex_event":
            return "codex_event:\(session):\(stable(fields["event"]))"
        case "git_commit":
            return "git_commit:\(session):\(loose("project_id")):\(loose("message")):\(stable(fields["files"]))"
        case "git_push":
            return "git_push:\(session):\(loose("project_id")):\(loose("branch")):\(loose("success"))"
        case "deployment_start", "deployment_status", "deployment_complete", "deployment_success":
            return "\(type):\(session):\(payload.stableJSON)"
        default:
            return nil
        }
    }

    // MARK: - Tool results

    static let toolOutputLimit = 120_000

    private static func isToolResultSubtype(_ subtype: String?) -> Bool {
        let value = (subtype ?? "").lowercased().trimmingCharacters(in: .whitespaces)
        return value == "tool_result" || value == "tool_result_error"
            || value.hasPrefix("tool_result:") || value.hasPrefix("tool_result_error:")
    }

    private static func isErrorSubtype(_ subtype: String?) -> Bool {
        (subtype ?? "").lowercased().trimmingCharacters(in: .whitespaces).hasPrefix("tool_result_error")
    }

    private static func toolUseId(inSubtype subtype: String?) -> String? {
        guard let subtype, let colon = subtype.firstIndex(of: ":") else { return nil }
        return String(subtype[subtype.index(after: colon)...]).trimmingCharacters(in: .whitespaces).nonEmptyOrNil
    }

    private static func capped(_ text: String) -> String {
        text.count > toolOutputLimit ? String(text.suffix(toolOutputLimit)) : text
    }

    private static func joined(_ previous: String, _ next: String) -> String {
        previous.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? next : "\(previous)\n\n\(next)"
    }

    private static func trimmedRight(_ text: String) -> String {
        var view = Substring(text)
        while let last = view.last, last.isWhitespace { view.removeLast() }
        return String(view)
    }

    /// Moves tool results into the tool call they belong to, so a result never shows as its own
    /// message. Results are matched by tool id, then to the nearest earlier call; results with no
    /// call at all become a standalone call named `output`.
    public static func mergeToolResults(_ messages: [ChatMessage]) -> [ChatMessage] {
        struct Result { var text: String; var isError: Bool }

        var resultsById: [String: [Result]] = [:]
        var toolIds = Set<String>()
        for message in messages {
            for content in message.contents {
                switch content {
                case .code(let code, let subtype) where isToolResultSubtype(subtype):
                    if let id = toolUseId(inSubtype: subtype) {
                        resultsById[id, default: []].append(Result(text: code, isError: isErrorSubtype(subtype)))
                    }
                case .tool(let call):
                    if let id = call.trimmedID { toolIds.insert(id) }
                default:
                    break
                }
            }
        }
        let attachable = Set(resultsById.keys).intersection(toolIds)
        var attached = Set<String>()
        var output: [ChatMessage] = []

        for message in messages {
            let resultCodes: [(code: String, subtype: String?)] = message.contents.compactMap { content in
                if case .code(let code, let subtype) = content, isToolResultSubtype(subtype) { return (code, subtype) }
                return nil
            }
            let isResultMessage = !resultCodes.isEmpty && message.contents.allSatisfy { content in
                switch content {
                case .code(_, let subtype): return isToolResultSubtype(subtype)
                case .text(let text): return text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                default: return false
                }
            }

            if isResultMessage {
                var orphans: [(text: String, isError: Bool, id: String?)] = []
                for item in resultCodes {
                    let id = toolUseId(inSubtype: item.subtype)
                    if let id, attachable.contains(id) { continue }
                    let isError = isErrorSubtype(item.subtype)
                    if id == nil, attachToNearestTool(&output, text: item.code, isError: isError) { continue }
                    orphans.append((item.code, isError, id))
                }
                let text = orphans.map { trimmedRight($0.text) }.filter { !$0.isEmpty }.joined(separator: "\n\n")
                guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
                let anyError = orphans.contains { $0.isError }
                let firstId = orphans.compactMap { $0.id?.trimmingCharacters(in: .whitespaces).nonEmptyOrNil }.first
                var standalone = message
                standalone.role = .assistant
                standalone.contents = [.tool(ToolCall(id: firstId, name: "output", input: nil, status: anyError ? .error : .done,
                                                      output: text, outputIsError: anyError))]
                output.append(standalone)
                continue
            }

            var next = message
            for (index, content) in message.contents.enumerated() {
                guard case .tool(var call) = content, let id = call.trimmedID, attachable.contains(id), !attached.contains(id),
                      let results = resultsById[id], !results.isEmpty else { continue }
                var text = call.output ?? ""
                var sawError = call.outputIsError
                for result in results {
                    if result.isError { sawError = true }
                    let piece = trimmedRight(result.text)
                    if !piece.isEmpty { text = joined(text, piece) }
                }
                attached.insert(id)
                call.status = sawError ? .error : .done
                call.output = text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? call.output : capped(text)
                call.outputIsError = sawError
                next.contents[index] = .tool(call)
            }
            output.append(next)
        }
        return output
    }

    private static func attachToNearestTool(_ messages: inout [ChatMessage], text: String, isError: Bool) -> Bool {
        let piece = trimmedRight(text)
        if piece.isEmpty { return true }
        for messageIndex in messages.indices.reversed() {
            for contentIndex in messages[messageIndex].contents.indices.reversed() {
                guard case .tool(var call) = messages[messageIndex].contents[contentIndex] else { continue }
                call.output = capped(joined(call.output ?? "", piece))
                call.status = isError ? .error : .done
                call.outputIsError = isError || call.outputIsError
                messages[messageIndex].contents[contentIndex] = .tool(call)
                return true
            }
        }
        return false
    }
}

extension String {
    /// `nil` when empty.
    var nonEmptyOrNil: String? { isEmpty ? nil : self }
}
