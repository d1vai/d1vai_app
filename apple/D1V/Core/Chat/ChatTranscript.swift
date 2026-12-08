import Foundation

/// The message list of one project chat, and the rules for folding stream frames into it.
///
/// A value type with no UI or networking, so the whole streaming behavior can be unit tested:
/// feed frames with `apply(_:now:)` and read `messages`.
public struct ChatTranscript: Sendable {
    /// What a frame meant for the run, beyond changing `messages`.
    public enum Event: Equatable, Sendable {
        /// Output arrived, so the run is alive.
        case activity
        /// The run ended normally (`result` or `complete`).
        case finished
        /// The run ended with an error.
        case failed(String)
        /// The run was cancelled.
        case cancelled
        /// The server could not reach the workspace; reconnecting will not help.
        case connectionRefused
        case deployment(DeploymentStatus)
    }

    public private(set) var messages: [ChatMessage]

    private var sessionId: String?
    private var seenKeys = Set<String>()
    private var fingerprints: [String: Date] = [:]
    private var currentTurnId: String?
    private var terminated = false
    /// The message currently being built from text deltas.
    private var streamingMessageID: String?
    private var lastDeploymentFinishedAt: Date?
    private var counter = 0

    static let fingerprintWindow: TimeInterval = 8

    public init(messages: [ChatMessage] = []) {
        self.messages = messages
    }

    // MARK: - Local edits

    /// Replaces the list, for example after loading history.
    public mutating func replaceMessages(_ messages: [ChatMessage]) {
        self.messages = messages
        streamingMessageID = nil
    }

    /// Call when a stream is opened. Switching session forgets what was seen on the previous one.
    public mutating func beginSession(_ id: String) {
        guard sessionId != id else { return }
        sessionId = id
        seenKeys.removeAll()
        fingerprints.removeAll()
        currentTurnId = nil
        terminated = false
    }

    /// Call when a prompt is dispatched: frames are accepted again after an earlier run ended.
    public mutating func beginRun(turnId: String? = nil) {
        terminated = false
        currentTurnId = turnId?.trimmingCharacters(in: .whitespaces).nonEmptyOrNil
        streamingMessageID = nil
    }

    @discardableResult
    public mutating func appendUserMessage(_ text: String, attachments: [String] = [], now: Date = Date()) -> String {
        let id = nextID("user")
        messages.append(ChatMessage(id: id, role: .user, createdAt: now, contents: [.text(text)], delivery: .pending, attachments: attachments))
        streamingMessageID = nil
        return id
    }

    public mutating func setDelivery(_ status: ChatDeliveryStatus, for id: String) {
        guard let index = messages.lastIndex(where: { $0.id == id }) else { return }
        messages[index].delivery = status
    }

    public mutating func removeMessage(id: String) {
        messages.removeAll { $0.id == id }
    }

    /// Shows the cancelled notice without waiting for the server to confirm.
    public mutating func markCancelled(now: Date = Date()) {
        setLastToolOutcome(.warning)
        appendCancelledNotice(now: now)
        terminated = true
        currentTurnId = nil
        streamingMessageID = nil
    }

    /// Nothing is "running" once the stream is gone.
    public mutating func settleRunningTools(as status: ToolStatus = .done) {
        for messageIndex in messages.indices {
            for contentIndex in messages[messageIndex].contents.indices {
                if case .tool(var call) = messages[messageIndex].contents[contentIndex], call.status == .processing {
                    call.status = status
                    messages[messageIndex].contents[contentIndex] = .tool(call)
                }
            }
        }
    }

    /// Appends streamed assistant text.
    public mutating func appendDelta(_ text: String, now: Date = Date()) {
        guard !text.isEmpty else { return }
        if let id = streamingMessageID, let last = messages.last, last.id == id, case .text(let existing)? = last.contents.last {
            messages[messages.count - 1].contents[last.contents.count - 1] = .text(existing + text)
            return
        }
        let id = nextID("asst")
        messages.append(ChatMessage(id: id, role: .assistant, createdAt: now, contents: [.text(text)]))
        streamingMessageID = id
    }

    // MARK: - Frames

    /// Folds one WebSocket frame into the transcript.
    @discardableResult
    public mutating func apply(_ frame: JSONValue, now: Date = Date()) -> [Event] {
        let payload = frame.coercedPayload
        guard payload.fields != nil, let type = ChatPayloadParser.frameType(payload) else { return [] }

        if let fingerprint = ChatPayloadParser.eventFingerprint(payload, type: type) {
            if let seenAt = fingerprints[fingerprint], now.timeIntervalSince(seenAt) < ChatTranscript.fingerprintWindow { return [] }
            fingerprints[fingerprint] = now
            if fingerprints.count > 400 {
                fingerprints = fingerprints.filter { now.timeIntervalSince($0.value) <= 15 }
            }
        }

        if type == "system" || ChatPayloadParser.isSystemPayload(payload) { return [] }

        let key = ChatPayloadParser.streamKey(payload, type: type)
        let turn = ChatPayloadParser.turnId(payload)

        if terminated, !ChatTranscript.allowedAfterTermination(type) { return [] }

        if type == "turn_started", let turn {
            currentTurnId = turn
            return []
        }
        let skipsTurnGate = ["history", "history_complete", "proxy_status"].contains(type)
        if let turn, let currentTurnId, turn != currentTurnId, !skipsTurnGate { return [] }

        // History is loaded over HTTP; replaying it from the socket would duplicate it.
        if type == "history" || type == "history_complete" { return [] }

        if type == "proxy_status" {
            return payload.fields?["status"]?.looseText == "remote_connect_failed" ? [.connectionRefused] : []
        }

        let isDelta = type == "content_block_delta" || type == "message_delta"
        if !isDelta, type != "assistant_message", let key {
            if seenKeys.contains(key) { return [] }
            seenKeys.insert(key)
            if seenKeys.count > 500 { seenKeys.removeAll() }
        }

        switch type {
        case "content_block_delta", "message_delta":
            guard let delta = ChatPayloadParser.deltaText(payload), !delta.isEmpty else { return [] }
            appendDelta(delta, now: now)
            return [.activity]

        case "assistant_message", "assistant":
            finishLastRunningTool()
            let contents = ChatPayloadParser.contents(fromPayload: payload)
            guard !contents.isEmpty else { return [] }
            let messageKey = contents.allSatisfy(\.isThinking) ? nil : ChatTranscript.contentKey(contents, fallback: key)
            upsertAssistant(contents, key: messageKey, turn: turn, now: now)
            messages = ChatPayloadParser.dedupeRepeatedResults(messages)
            return [.activity]

        case "codex_event":
            finishLastRunningTool()
            let contents = ChatPayloadParser.contents(fromPayload: payload)
            guard !contents.isEmpty else { return [] }
            let prose = contents.filter { $0.toolCall == nil }
            if !prose.isEmpty {
                let messageKey = prose.allSatisfy(\.isThinking) ? nil : ChatTranscript.contentKey(prose, fallback: key)
                appendUnlessSeen(ChatMessage(id: nextID("codex"), role: .assistant, createdAt: now, contents: prose, turnId: turn, streamKey: messageKey))
            }
            for call in contents.compactMap(\.toolCall) {
                upsertTool(call, key: call.trimmedID.map { "tool_use:\($0)" } ?? key, turn: turn, now: now)
            }
            return [.activity]

        case "tool_start", "tool_output_delta", "tool_end":
            guard let call = ChatPayloadParser.contents(fromPayload: payload).compactMap(\.toolCall).first else { return [] }
            upsertTool(call, key: key, turn: turn, now: now)
            return [.activity]

        case "deployment_start", "deployment_checking", "deployment_auto_fixing", "deployment_failed",
             "deployment_max_retries_reached", "deployment_complete", "deployment_success":
            guard let status = ChatPayloadParser.contents(fromPayload: payload).compactMap(\.deployment).first else { return [] }
            if status.phase == .started, let finishedAt = lastDeploymentFinishedAt, now.timeIntervalSince(finishedAt) < 12 {
                // A late "start" after "complete" would leave the card stuck in progress.
                return []
            }
            finishLastRunningTool()
            if status.phase == .succeeded { lastDeploymentFinishedAt = now }
            upsertDeployment(status, turn: turn, now: now)
            return [.deployment(status)]

        case "deployment_status":
            return []

        case "tool_result", "task_update":
            if type == "task_update" { finishLastRunningTool() }
            if type == "tool_result" {
                setLastToolOutcome(payload.fields?["is_error"]?.boolValue == true ? .error : .done)
            }
            let contents = ChatPayloadParser.contents(fromPayload: payload)
            guard !contents.isEmpty, !contents.contains(where: { if case .raw = $0 { return true } else { return false } }) else { return [.activity] }
            messages = ChatPayloadParser.mergeToolResults(messages + [ChatMessage(id: nextID("tool"), role: .assistant, createdAt: now, contents: contents)])
            return [.activity]

        case "result":
            finishLastRunningTool()
            let contents = ChatPayloadParser.contents(fromPayload: payload)
            let messageKey = ChatTranscript.contentKey(contents, fallback: key) ?? turn.map { "result:\($0)" }
            if !contents.isEmpty, !(messageKey.map { key in messages.contains { $0.streamKey == key } } ?? false) {
                let message = ChatMessage(id: nextID("res"), role: .assistant, createdAt: now, contents: contents, turnId: turn, streamKey: messageKey)
                if messages.last?.contents != contents {
                    messages = ChatPayloadParser.dedupeRepeatedResults(ChatTranscript.droppingRepeatedSummary(messages + [message]))
                }
            }
            endRun()
            return [.finished]

        case "complete":
            finishLastRunningTool()
            endRun()
            return [.finished]

        case "error", "session_failure":
            setLastToolOutcome(.error)
            var text = ""
            if case .failure(let message)? = ChatPayloadParser.contents(fromPayload: payload).first { text = message }
            if case .failure(let previous)? = messages.last?.contents.last, previous == text {
                // Already shown.
            } else {
                messages.append(ChatMessage(id: nextID("err"), role: .error, createdAt: now, contents: [.failure(text)], turnId: turn))
            }
            endRun()
            return [.failed(text)]

        case "cancelled":
            setLastToolOutcome(.warning)
            appendCancelledNotice(now: now)
            endRun()
            return [.cancelled]

        case "user":
            let contents = ChatPayloadParser.contents(fromPayload: payload)
            let hasToolResult = contents.contains { if case .code = $0 { return true } else { return false } }
            if hasToolResult {
                let failed = contents.contains { if case .code(_, let subtype) = $0 { return (subtype ?? "").hasPrefix("tool_result_error") } else { return false } }
                setLastToolOutcome(failed ? .error : .done)
                let message = ChatMessage(id: nextID("ws"), role: .assistant, createdAt: now, contents: contents, turnId: turn)
                messages = ChatPayloadParser.dedupeRepeatedResults(ChatPayloadParser.mergeToolResults(messages + [message]))
                return [.activity]
            }
            // The server echoing the prompt back: already shown as the user's own message.
            return []

        default:
            let contents = ChatPayloadParser.contents(fromPayload: payload)
            guard !contents.isEmpty else { return [] }
            if contents.count == 1, case .raw = contents[0] { return [] }
            let messageKey = ChatTranscript.contentKey(contents, fallback: key) ?? turn.map { "\(type):\($0)" }
            appendUnlessSeen(ChatMessage(id: nextID("ws"), role: .assistant, createdAt: now, contents: contents, turnId: turn, streamKey: messageKey))
            return [.activity]
        }
    }

    // MARK: - Internals

    static func allowedAfterTermination(_ type: String) -> Bool {
        ["history", "history_complete", "proxy_status", "git_commit", "git_push", "deployment_start", "deployment_status",
         "deployment_complete", "deployment_success", "deployment_checking", "deployment_failed", "deployment_auto_fixing",
         "deployment_max_retries_reached"].contains(type)
    }

    /// Identity for content that has no id of its own.
    static func contentKey(_ contents: [ChatContent], fallback: String?) -> String? {
        if let fallback = fallback?.trimmingCharacters(in: .whitespaces), !fallback.isEmpty { return fallback }
        switch contents.first {
        case .gitCommit(let projectId, let message, let files)?:
            return "git_commit:\(projectId ?? ""):\(message):\(files.joined(separator: ","))"
        case .gitPush(let projectId, let branch, let success, let error)?:
            return "git_push:\(projectId ?? ""):\(branch):\(success):\(error ?? "")"
        case .result(let payload)?:
            return "result_content:\(payload.stableJSON)"
        default:
            return nil
        }
    }

    /// A `result` whose text the assistant already said as its last message adds nothing.
    private static func droppingRepeatedSummary(_ messages: [ChatMessage]) -> [ChatMessage] {
        guard let last = messages.last, let payload = last.contents.compactMap(\.resultPayload).first else { return messages }
        let summary = ChatPayloadParser.resultText(payload)
        guard !summary.isEmpty else { return messages }
        for message in messages.dropLast().reversed() {
            if message.role == .user { break }
            guard message.role == .assistant else { continue }
            let texts = message.contents.compactMap(\.plainText).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            if texts.contains(summary) { return Array(messages.dropLast()) }
            if !texts.isEmpty { break }
        }
        return messages
    }

    private mutating func nextID(_ prefix: String) -> String {
        counter += 1
        return "\(prefix)-local-\(counter)"
    }

    private mutating func endRun() {
        terminated = true
        currentTurnId = nil
        streamingMessageID = nil
    }

    private mutating func appendUnlessSeen(_ message: ChatMessage) {
        if let key = message.streamKey, messages.contains(where: { $0.streamKey == key }) { return }
        messages.append(message)
        streamingMessageID = nil
    }

    private mutating func appendCancelledNotice(now: Date) {
        if messages.last?.contents == [.cancelled] { return }
        messages.append(ChatMessage(id: nextID("cancelled"), role: .warning, createdAt: now, contents: [.cancelled]))
    }

    /// A whole assistant message arrived: it replaces the text streamed so far, or a snapshot of
    /// the same message, otherwise it is appended.
    private mutating func upsertAssistant(_ contents: [ChatContent], key: String?, turn: String?, now: Date) {
        defer { streamingMessageID = nil }

        if let key, let index = messages.lastIndex(where: { $0.streamKey == key }) {
            // Same message again. Refresh prose; never reset a tool call that already has its result.
            if messages[index].contents.allSatisfy({ $0.toolCall == nil }), contents.allSatisfy({ $0.toolCall == nil }) {
                messages[index].contents = contents
            }
            return
        }

        if let last = messages.last, last.role == .assistant, last.isOnlyText {
            let streamed = last.id == streamingMessageID
            let previous = last.contents.compactMap(\.plainText).joined()
            let incoming = contents.compactMap(\.plainText).first ?? ""
            let grows = last.streamKey == nil && !previous.isEmpty && incoming.hasPrefix(previous)
            if streamed || grows {
                messages[messages.count - 1].contents = contents
                messages[messages.count - 1].createdAt = now
                if let key { messages[messages.count - 1].streamKey = key }
                if let turn { messages[messages.count - 1].turnId = turn }
                return
            }
        }
        messages.append(ChatMessage(id: nextID("asst"), role: .assistant, createdAt: now, contents: contents, turnId: turn, streamKey: key))
    }

    /// Updates the call with the same id (appending output), or adds a new tool message.
    private mutating func upsertTool(_ call: ToolCall, key: String?, turn: String?, now: Date) {
        if let id = call.trimmedID {
            for messageIndex in messages.indices.reversed() {
                for contentIndex in messages[messageIndex].contents.indices.reversed() {
                    guard case .tool(var existing) = messages[messageIndex].contents[contentIndex], existing.trimmedID == id else { continue }
                    let previous = existing.output ?? ""
                    let next = call.output ?? ""
                    let merged = !previous.isEmpty && !next.isEmpty
                        ? (previous.hasSuffix(next) ? previous : previous + next)
                        : (next.isEmpty ? previous : next)
                    existing.name = call.name
                    if let input = call.input, !input.isJSONNull { existing.input = input }
                    existing.status = call.status
                    existing.output = merged.isEmpty ? existing.output : merged
                    existing.outputIsError = call.outputIsError || existing.outputIsError
                    messages[messageIndex].contents[contentIndex] = .tool(existing)
                    return
                }
            }
        }
        messages.append(ChatMessage(id: nextID("tool"), role: .assistant, createdAt: now, contents: [.tool(call)], turnId: turn,
                                    streamKey: key?.trimmingCharacters(in: .whitespaces).nonEmptyOrNil))
        streamingMessageID = nil
    }

    /// One card per deployment: later updates replace the card shown since the last prompt.
    private mutating func upsertDeployment(_ status: DeploymentStatus, turn: String?, now: Date) {
        var merged = status
        for index in messages.indices.reversed() {
            if messages[index].role == .user { break }
            guard ChatPayloadParser.isDeploymentOnly(messages[index]), let existing = messages[index].contents.first?.deployment else { continue }
            if existing.phase == .succeeded, status.phase.isInProgress { break }
            if merged.url == nil { merged.url = existing.url }
            messages[index].contents = [.deployment(merged)]
            return
        }
        messages.append(ChatMessage(id: nextID("deploy"), role: .assistant, createdAt: now, contents: [.deployment(merged)], turnId: turn))
        streamingMessageID = nil
    }

    private mutating func finishLastRunningTool() {
        for messageIndex in messages.indices.reversed() {
            for contentIndex in messages[messageIndex].contents.indices.reversed() {
                guard case .tool(var call) = messages[messageIndex].contents[contentIndex], call.status == .processing else { continue }
                call.status = .done
                messages[messageIndex].contents[contentIndex] = .tool(call)
                return
            }
        }
    }

    /// Sets the outcome of the newest tool call, never downgrading an error.
    private mutating func setLastToolOutcome(_ status: ToolStatus) {
        for messageIndex in messages.indices.reversed() {
            for contentIndex in messages[messageIndex].contents.indices.reversed() {
                guard case .tool(var call) = messages[messageIndex].contents[contentIndex] else { continue }
                let shouldUpdate: Bool
                switch status {
                case .error: shouldUpdate = call.status != .error
                case .warning: shouldUpdate = call.status == .processing
                default: shouldUpdate = call.status == .processing
                }
                guard shouldUpdate else { return }
                call.status = status
                messages[messageIndex].contents[contentIndex] = .tool(call)
                return
            }
        }
    }
}
