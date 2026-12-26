package ai.d1v.android.data

import org.json.JSONArray
import org.json.JSONObject
import java.util.concurrent.atomic.AtomicLong

/** One renderable piece of a message. */
internal sealed interface ChatPart {
    data class Text(val text: String) : ChatPart
    data class Thinking(val text: String) : ChatPart
    data class Tool(val id: String? = null, val name: String, val input: String? = null, val status: ToolStatus = ToolStatus.Processing,
        val output: String? = null, val failed: Boolean = false) : ChatPart
    /** Output that still has to be attached to its call. */
    data class ToolResult(val id: String?, val text: String, val failed: Boolean) : ChatPart
    data class Commit(val message: String, val files: List<String>) : ChatPart
    data class Push(val branch: String, val success: Boolean, val error: String?) : ChatPart
    data class Deployment(val phase: DeployPhase, val url: String? = null, val retry: Int? = null, val maxRetries: Int? = null, val detail: String? = null) : ChatPart
    data class Result(val summary: String, val failed: Boolean, val durationMs: Long?) : ChatPart
    data class Failure(val message: String) : ChatPart
    data object Cancelled : ChatPart
}
internal enum class ToolStatus { Processing, Done, Error, Stopped }
internal enum class DeployPhase { Started, Checking, Fixing, Succeeded, Failed, GaveUp;
    val inProgress get() = this == Started || this == Checking || this == Fixing }

/**
 * A `ChatRow` carries two strings. Plain prose keeps its role and literal text; anything structured
 * has the role `parts` and its pieces as JSON.
 */
internal object ChatParts {
    const val ROLE = "parts"

    fun row(id: String, role: String, parts: List<ChatPart>, createdAt: String = "", sessionId: String? = null,
        delta: Boolean = false, terminal: Boolean = false): ChatRow {
        val only = parts.singleOrNull()
        val (kind, text) = when {
            parts.isEmpty() -> role to ""
            only is ChatPart.Text && only.text.isNotBlank() -> role to only.text
            only is ChatPart.Failure && only.message.isNotBlank() -> "error" to only.message
            else -> ROLE to encode(parts)
        }
        return ChatRow(id, kind, text, createdAt, sessionId, delta, terminal)
    }

    fun of(row: ChatRow): List<ChatPart> = when (row.role) {
        ROLE -> decode(row.text)
        "error" -> listOf(ChatPart.Failure(row.text))
        "tool" -> listOf(ChatPart.Tool(name = "output", status = ToolStatus.Done, output = row.text))
        else -> listOf(ChatPart.Text(row.text))
    }

    fun encode(parts: List<ChatPart>): String = JSONArray().also { list ->
        parts.forEach { p ->
            val o = JSONObject()
            when (p) {
                is ChatPart.Text -> o.put("k", "text").put("text", p.text)
                is ChatPart.Thinking -> o.put("k", "thinking").put("text", p.text)
                is ChatPart.Tool -> o.put("k", "tool").putOpt("id", p.id).put("name", p.name).putOpt("input", p.input)
                    .put("status", p.status.name).putOpt("output", p.output).put("failed", p.failed)
                is ChatPart.ToolResult -> o.put("k", "out").putOpt("id", p.id).put("text", p.text).put("failed", p.failed)
                is ChatPart.Commit -> o.put("k", "commit").put("message", p.message).put("files", JSONArray(p.files))
                is ChatPart.Push -> o.put("k", "push").put("branch", p.branch).put("success", p.success).putOpt("error", p.error)
                is ChatPart.Deployment -> o.put("k", "deploy").put("phase", p.phase.name).putOpt("url", p.url).putOpt("retry", p.retry)
                    .putOpt("max", p.maxRetries).putOpt("detail", p.detail)
                is ChatPart.Result -> o.put("k", "result").put("summary", p.summary).put("failed", p.failed).putOpt("duration", p.durationMs)
                is ChatPart.Failure -> o.put("k", "failure").put("message", p.message)
                ChatPart.Cancelled -> o.put("k", "cancelled")
            }
            list.put(o)
        }
    }.toString()

    fun decode(json: String): List<ChatPart> {
        val list = runCatching { JSONArray(json) }.getOrNull() ?: return emptyList()
        return list.items().mapNotNull { o ->
            fun str(key: String) = o.opt(key) as? String
            fun int(key: String) = (o.opt(key) as? Number)?.toInt()
            when (str("k")) {
                "text" -> ChatPart.Text(o.optString("text"))
                "thinking" -> ChatPart.Thinking(o.optString("text"))
                "tool" -> ChatPart.Tool(str("id"), o.optString("name"), str("input"),
                    ToolStatus.entries.firstOrNull { it.name == str("status") } ?: ToolStatus.Done, str("output"), o.optBoolean("failed"))
                "out" -> ChatPart.ToolResult(str("id"), o.optString("text"), o.optBoolean("failed"))
                "commit" -> ChatPart.Commit(o.optString("message"), o.optJSONArray("files").strings())
                "push" -> ChatPart.Push(o.optString("branch"), o.optBoolean("success"), str("error"))
                "deploy" -> DeployPhase.entries.firstOrNull { it.name == str("phase") }
                    ?.let { ChatPart.Deployment(it, str("url"), int("retry"), int("max"), str("detail")) }
                "result" -> ChatPart.Result(o.optString("summary"), o.optBoolean("failed"), (o.opt("duration") as? Number)?.toLong())
                "failure" -> ChatPart.Failure(o.optString("message"))
                "cancelled" -> ChatPart.Cancelled
                else -> null
            }
        }
    }
}

private fun JSONArray?.strings(): List<String> = if (this == null) emptyList() else (0 until length()).map { opt(it).toString() }

/** The same envelopes as the Apple transcript; never render a raw unknown control frame. */
internal object ChatWire {
    private val emptyTypes = setOf("history", "history_complete", "proxy_status", "system", "turn_started", "ping", "pong")
    private val historySkipped = emptyTypes + setOf("complete", "deployment_start", "deployment_status", "deployment_complete")
    private val terminalTypes = setOf("result", "complete", "error", "session_failure", "cancelled", "session_cancelled")
    /** Row types whose structured payload says more than the flattened `message_text`. */
    private val payloadTypes = setOf("result", "assistant", "user", "tool_result", "git_commit", "git_push", "assistant_message",
        "codex_event", "tool_start", "tool_end", "tool_output_delta", "session_failure", "deployment_checking", "deployment_success",
        "deployment_failed", "deployment_auto_fixing", "deployment_max_retries_reached", "task_update", "content_block_delta",
        "message_delta", "error", "cancelled")
    private const val OUTPUT_LIMIT = 20_000

    private fun objectValue(raw: Any?): JSONObject? = when (raw) {
        is JSONObject -> raw
        is String -> runCatching { JSONObject(raw) }.getOrNull()
        else -> null
    }

    private fun present(v: Any?): Any? = v.takeUnless { it == null || it == JSONObject.NULL }
    private fun JSONObject.value(key: String): Any? = present(opt(key))
    private fun JSONObject.flag(key: String): Boolean? = when (val v = value(key)) {
        is Boolean -> v
        is Number -> v.toInt() != 0
        is String -> v.equals("true", true) || v == "1"
        else -> null
    }
    private fun JSONObject.number(key: String): Long? = when (val v = value(key)) {
        is Number -> v.toLong()
        is String -> v.toLongOrNull()
        else -> null
    }
    private fun loose(v: Any?): String = present(v)?.toString().orEmpty()

    /** A tool result's content: text, a list of text blocks, or JSON. */
    private fun outputText(v: Any?): String {
        fun one(x: Any?) = (x as? JSONObject)?.opt("text")?.let { it as? String } ?: loose(x)
        return (if (v is JSONArray) (0 until v.length()).joinToString("\n") { one(v.opt(it)) } else one(v)).takeLast(OUTPUT_LIMIT)
    }

    /** The text of an unknown envelope, wherever its sender put it. */
    private fun contentText(obj: JSONObject): String? {
        fun text(v: Any?): String? = when (v) {
            is String -> v.takeIf { it.isNotBlank() }
            is JSONObject -> v.string("text", "content", "output", "message", "name")
            is JSONArray -> (0 until v.length()).mapNotNull {
                when (val block = v.opt(it)) {
                    is JSONObject -> block.string("text", "content", "output")
                    is String -> block
                    else -> null
                }
            }.joinToString("\n").takeIf(String::isNotBlank)
            else -> null
        }
        return obj.optJSONObject("delta")?.string("text") ?: text(obj.optJSONObject("message")?.opt("content")) ?: text(obj.opt("content"))
            ?: text(obj.opt("result")) ?: obj.string("text", "message", "detail", "output", "error", "prompt")
    }

    private fun blocks(list: JSONArray, asThinking: Boolean): List<ChatPart> {
        val items = list.items()
        val calls = items.count { it.string("type") == "tool_use" }
        var seen = 0
        return items.mapNotNull { b ->
            when (b.string("type")) {
                "text" -> b.value("text")?.toString()?.let { if (asThinking) ChatPart.Thinking(it) else ChatPart.Text(it) }
                "thinking" -> b.value("thinking")?.toString()?.let(ChatPart::Thinking)
                "tool_use" -> b.string("name")?.let {
                    seen++
                    // Only the newest call of a message can still be running.
                    ChatPart.Tool(b.string("id"), it, b.value("input")?.toString(), if (seen >= calls) ToolStatus.Processing else ToolStatus.Done)
                }
                "tool_result" -> ChatPart.ToolResult(b.string("tool_use_id"), outputText(b.value("content")), b.flag("is_error") == true)
                else -> null
            }
        }
    }

    private fun codex(p: JSONObject): List<ChatPart>? {
        val event = p.optJSONObject("event") ?: return null
        val type = event.string("type") ?: return null
        if (type in setOf("thread.started", "turn.started", "turn.completed")) return emptyList()
        val item = event.optJSONObject("item") ?: return null
        val kind = item.string("type").orEmpty()
        fun call(status: ToolStatus, output: String? = null) = ChatPart.Tool(item.string("id"), item.string("tool", "name") ?: "mcp_tool",
            item.value("arguments")?.toString(), status, output, status == ToolStatus.Error)
        if (type == "item.started") return when (kind) {
            "mcp_tool_call" -> listOf(call(ToolStatus.Processing))
            "command_execution" -> listOf(ChatPart.Tool(item.string("id"), "shell", item.string("command")))
            else -> emptyList()
        }
        if (type != "item.completed") return null
        val text = item.string("text")?.trim().orEmpty()
        return when (kind) {
            "reasoning" -> if (text.isEmpty()) emptyList() else listOf(ChatPart.Thinking(text))
            "mcp_tool_call" -> {
                val result = item.value("result")
                val output = ((result as? JSONObject)?.value("content")?.let(::outputText) ?: outputText(result))
                    .ifBlank { loose(item.value("error")) }
                listOf(call(if (item.value("error") != null) ToolStatus.Error else ToolStatus.Done, output.takeIf(String::isNotBlank)))
            }
            "command_execution" -> {
                val failed = (item.number("exit_code") ?: 0L) != 0L
                listOf(ChatPart.Tool(item.string("id"), "shell", item.string("command"), if (failed) ToolStatus.Error else ToolStatus.Done,
                    item.string("aggregated_output")?.takeLast(OUTPUT_LIMIT), failed))
            }
            else -> (text.ifEmpty { item.string("aggregated_output").orEmpty() }).let { if (it.isEmpty()) emptyList() else listOf(ChatPart.Text(it)) }
        }
    }

    private fun deployment(type: String, p: JSONObject): ChatPart.Deployment {
        val inner = p.optJSONObject("payload") ?: JSONObject()
        val retry = inner.number("retry_count")?.toInt()
        fun url(o: JSONObject?) = o?.string("custom_url", "production_url", "latest_dev_deployment_url", "latest_preview_url", "vercel_url", "url")
        return when (type) {
            "deployment_start" -> ChatPart.Deployment(DeployPhase.Started)
            "deployment_checking" -> ChatPart.Deployment(DeployPhase.Checking, retry = retry)
            "deployment_auto_fixing" -> ChatPart.Deployment(DeployPhase.Fixing, retry = retry)
            "deployment_failed" -> ChatPart.Deployment(DeployPhase.Failed, retry = retry, maxRetries = inner.number("max_retries")?.toInt(),
                detail = inner.string("error_logs")?.take(800))
            "deployment_max_retries_reached" -> ChatPart.Deployment(DeployPhase.GaveUp, retry = retry, detail = inner.string("last_error")?.take(800))
            else -> ChatPart.Deployment(DeployPhase.Succeeded, url = inner.string("custom_url", "vercel_url")
                ?: url(p.optJSONObject("message")) ?: url(inner) ?: url(p))
        }
    }

    /** The pieces of one payload. Empty means there is nothing to show. */
    private fun parts(type: String?, p: JSONObject): List<ChatPart> {
        val asThinking = p.string("render_as")?.trim()?.lowercase() == "thinking"
        val message = p.optJSONObject("message")
        val wrapped = message?.optJSONArray("content")
        // Some senders wrap the blocks in `message` under an unrelated type.
        if (wrapped != null && message.string("role") in setOf("assistant", "user")) {
            val found = blocks(wrapped, asThinking)
            if (found.isNotEmpty()) return found
        }
        if (type == null) p.string("prompt")?.let { return listOf(ChatPart.Text(it)) }
        when {
            type == "git_commit" -> return listOf(ChatPart.Commit(p.string("message").orEmpty(), p.optJSONArray("files").strings()))
            type == "git_push" -> return listOf(ChatPart.Push(p.string("branch").orEmpty(), p.flag("success") ?: false, p.string("error")))
            type == "assistant_message" || type == "assistant" || type == "user" -> {
                val list = wrapped ?: p.optJSONArray("content")
                if (list != null) return blocks(list, asThinking)
            }
            type == "codex_event" -> codex(p)?.let { return it }
            type == "tool_start" || type == "tool_end" || type == "tool_output_delta" -> {
                val failed = type == "tool_end" && p.flag("success") == false
                val status = when { failed -> ToolStatus.Error; type == "tool_end" -> ToolStatus.Done; else -> ToolStatus.Processing }
                return listOf(ChatPart.Tool(p.string("tool_call_id"), p.string("tool_name") ?: "tool", p.value("input")?.toString(), status,
                    if (type == "tool_output_delta") loose(p.value("delta")).takeIf(String::isNotBlank) else null, failed))
            }
            type?.startsWith("deployment_") == true -> return if (type == "deployment_status") emptyList() else listOf(deployment(type, p))
            type == "result" -> {
                val summary = p.string("result", "output", "message", "text").orEmpty().trim()
                val failed = p.flag("is_error") == true || p.string("subtype")?.contains("error", true) == true
                return listOf(ChatPart.Result(summary, failed, p.number("duration_ms")?.takeIf { it > 0 }))
            }
            type == "error" || type == "session_failure" ->
                return listOf(ChatPart.Failure(p.string("message", "error") ?: p.optJSONObject("error")?.string("message").orEmpty()))
            type == "cancelled" || type == "session_cancelled" -> return listOf(ChatPart.Cancelled)
            type == "complete" -> return emptyList()
            type == "tool_result" || type == "task_update" -> {
                val text = outputText(p.value("content") ?: p.value("message"))
                return if (text.isBlank()) emptyList()
                    else listOf(ChatPart.ToolResult(p.string("tool_use_id"), text, p.flag("is_error") == true))
            }
        }
        return contentText(p)?.let { listOf(ChatPart.Text(it)) }.orEmpty()
    }

    fun history(row: JSONObject): ChatRow? {
        val p = objectValue(row.opt("payload")) ?: JSONObject()
        val roleCandidate = p.optJSONObject("message")?.string("role") ?: p.string("role", "type")
        val type = p.string("type") ?: row.string("message_type")
        if ((row.string("message_type") ?: type) in historySkipped || type == "complete" || roleCandidate == "system") return null
        val flat = row.string("message_text")
        val structured = p.string("type") in payloadTypes || p.optJSONObject("message")?.optJSONArray("content")?.items()
            .orEmpty().any { it.string("type") in setOf("tool_use", "tool_result") }
        val broken = type == "error" || type == "session_failure"
        val parts = (if (structured) parts(type, p)
            else flat?.let { listOf(if (broken) ChatPart.Failure(it) else ChatPart.Text(it)) } ?: parts(type, p))
            // History never looks in progress.
            .map { if (it is ChatPart.Tool && it.status == ToolStatus.Processing) it.copy(status = ToolStatus.Done) else it }
            .filterNot { it is ChatPart.Text && it.text.isBlank() }
        if (parts.isEmpty()) return null
        val fromUser = roleCandidate == "user" || type == "user" || row.string("direction") in setOf("user", "inbound", "incoming")
        val role = if (fromUser && parts.all { it is ChatPart.Text }) "user" else "assistant"
        val shown = if (role == "user") listOf(ChatPart.Text(parts.joinToString("\n") { (it as ChatPart.Text).text })) else parts
        return ChatParts.row(row.string("id") ?: return null, role, shown, row.string("created_at").orEmpty(),
            row.string("session_id") ?: p.string("session_id"))
    }

    /** Shared by all streams: a later run of the same session must not reuse an earlier row's id. */
    private val counter = AtomicLong()

    /**
     * Decodes one run. After its `result` only commit, push and deployment frames still come through
     * ([tailing]); after any other end, nothing does.
     */
    class Stream(private val session: String, expectedTurn: String? = null) {
        private var turn = expectedTurn
        private var done = false
        @Volatile var tailing = false
            private set
        /** A deployment is under way, so more frames are expected. */
        @Volatile var deploying = false
            private set
        @Synchronized
        fun parse(raw: String): ChatRow? {
            if (done && !tailing) return null
            val outer = objectValue(raw) ?: return null
            // Deployment frames carry their own "payload" beside the type; every other wrapper is an envelope.
            val p = objectValue(outer.opt("payload")).takeIf { outer.string("type")?.startsWith("deployment_") != true } ?: outer
            if (listOfNotNull(outer.string("session_id"), p.string("session_id")).any { it != session }) return null
            val type = p.string("type", "message_type") ?: outer.string("type", "message_type") ?: return null
            val receivedTurn = p.string("client_turn_id", "turn_id") ?: p.optJSONObject("message")?.string("client_turn_id", "turn_id")
            if (turn != null && receivedTurn != null && receivedTurn != turn) return null
            if (turn == null && receivedTurn != null) turn = receivedTurn
            if (type in emptyTypes || p.string("role") == "system" || p.optJSONObject("message")?.string("role") == "system") return null
            if (done && type != "git_commit" && type != "git_push" && !type.startsWith("deployment_")) return null
            val terminal = !done && type in terminalTypes
            val delta = type == "content_block_delta" || type == "message_delta"
            val parts = if (delta) {
                val d = p.optJSONObject("delta")
                d?.takeIf { it.string("type") in listOf(null, "text_delta") }?.opt("text")?.let { it as? String }
                    ?.takeIf(String::isNotEmpty)?.let { listOf(ChatPart.Text(it)) }.orEmpty()
            } else parts(type, p)
            if (parts.isEmpty() && !terminal) return null
            parts.filterIsInstance<ChatPart.Deployment>().lastOrNull()?.let { deploying = it.phase.inProgress }
            if (terminal) { done = true; tailing = type == "result" }
            val role = if (type == "user" && parts.all { it is ChatPart.Text }) "user" else "assistant"
            // Tool and state frames are separate events even when they share a message id.
            val own = if (type.startsWith("tool_") || type.startsWith("deployment_")) null else p.string("message_id", "uuid")
            val id = own ?: "$session:${counter.incrementAndGet()}"
            // A delta of only spaces is still part of the sentence.
            if (delta) return ChatRow(id, role, (parts.single() as ChatPart.Text).text, sessionId = session, delta = true)
            return ChatParts.row(id, role, parts, sessionId = session, terminal = terminal)
        }
    }
}
