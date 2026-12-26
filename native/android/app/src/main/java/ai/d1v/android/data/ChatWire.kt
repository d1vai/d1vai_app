package ai.d1v.android.data

import org.json.JSONArray
import org.json.JSONObject
import java.util.concurrent.atomic.AtomicLong

/** The same text-bearing envelopes as the Apple transcript; never render a raw unknown control frame. */
internal object ChatWire {
    private val emptyTypes = setOf("history", "history_complete", "proxy_status", "system", "turn_started", "ping", "pong")
    private fun objectValue(raw: Any?): JSONObject? = when (raw) {
        is JSONObject -> raw
        is String -> runCatching { JSONObject(raw) }.getOrNull()
        else -> null
    }
    private fun contentText(obj: JSONObject): String? {
        fun text(v: Any?): String? = when (v) {
            is String -> v.takeIf { it.isNotBlank() }
            is JSONObject -> v.string("text", "content", "output", "message", "name")
            is JSONArray -> (0 until v.length()).mapNotNull {
                when (val block = v.opt(it)) {
                    is JSONObject -> block.string("text", "thinking", "content", "output", "name")
                    is String -> block
                    else -> null
                }
            }.joinToString("\n").takeIf(String::isNotBlank)
            else -> null
        }
        val message = obj.optJSONObject("message")
        val codex = obj.optJSONObject("event")?.optJSONObject("item")
        return obj.optJSONObject("delta")?.string("text") ?: text(message?.opt("content")) ?: text(obj.opt("content"))
            ?: codex?.string("text", "aggregated_output", "tool") ?: text(obj.opt("result")) ?: obj.string(
                "text", "message", "detail", "output", "error", "tool_name", "name", "prompt")
    }

    fun history(row: JSONObject): ChatRow? {
        val p = objectValue(row.opt("payload")) ?: JSONObject()
        val roleCandidate = p.optJSONObject("message")?.string("role") ?: p.string("role", "type")
        val type = row.string("message_type") ?: p.string("type")
        if (type in emptyTypes || type == "complete" || roleCandidate == "system") return null
        val text = contentText(p) ?: row.string("message_text") ?: return null
        val role = when {
            roleCandidate == "user" || type == "user" || row.string("direction") in setOf("user", "inbound", "incoming") -> "user"
            type in setOf("error", "session_failure") -> "error"
            type?.startsWith("tool") == true -> "tool"
            else -> "assistant"
        }
        return ChatRow(row.string("id") ?: return null, role, text, row.string("created_at").orEmpty(),
            row.string("session_id") ?: p.string("session_id"))
    }

    class Stream(private val session: String, expectedTurn: String? = null) {
        private val counter = AtomicLong()
        private var turn = expectedTurn
        private var done = false
        @Synchronized
        fun parse(raw: String): ChatRow? {
            if (done) return null
            val outer = objectValue(raw) ?: return null
            val p = objectValue(outer.opt("payload")) ?: outer
            if (listOfNotNull(outer.string("session_id"), p.string("session_id")).any { it != session }) return null
            val type = p.string("type", "message_type") ?: outer.string("type", "message_type") ?: return null
            val receivedTurn = p.string("client_turn_id", "turn_id") ?: p.optJSONObject("message")?.string("client_turn_id", "turn_id")
            if (turn != null && receivedTurn != null && receivedTurn != turn) return null
            if (turn == null && receivedTurn != null) turn = receivedTurn
            if (type in emptyTypes || p.string("role") == "system" || p.optJSONObject("message")?.string("role") == "system") return null
            val terminal = type in setOf("result", "complete", "error", "session_failure", "cancelled", "session_cancelled")
            val delta = type == "content_block_delta" || type == "message_delta"
            val role = when {
                type == "user" -> "user"
                type in setOf("error", "session_failure") -> "error"
                type.startsWith("tool_") -> "tool"
                else -> "assistant"
            }
            val text = contentText(p) ?: if (terminal) "" else return null
            done = terminal
            return ChatRow(p.string("message_id", "uuid") ?: "${session}:${counter.incrementAndGet()}",
                role, text, sessionId = session, delta = delta, terminal = terminal)
        }
    }
}
