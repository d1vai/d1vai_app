package ai.d1v.android.remote

import java.util.Base64
import org.json.JSONArray
import org.json.JSONObject

internal fun obj(vararg values: Pair<String, Any?>): JSONObject = JSONObject().also { json ->
    values.forEach { (key, value) -> if (value != null) json.put(key, value) }
}

internal fun JSONArray.objects(): List<JSONObject> = (0 until length()).map { getJSONObject(it) }
internal fun ByteArray.b64(): String = Base64.getEncoder().encodeToString(this)
internal fun String.bytes64(): ByteArray = Base64.getDecoder().decode(this)

internal enum class Grant(val wire: String) {
    VIEW("view"), CONTROL("control"), FULL("full");
    fun mayWrite(preset: String) = this != VIEW && (this == FULL || preset in setOf("read_only", "ask", "accept_edits"))
    companion object { fun parse(s: String) = entries.firstOrNull { it.wire == s } ?: error("Unrecognized host access level.") }
}

internal data class Computer(val id: String, val name: String, val platform: String, val key: String, val online: Boolean)
internal data class AgentSession(val id: String, val title: String, val folder: String, val state: String, val preset: String, val model: String, val cwd: String) {
    companion object {
        fun read(j: JSONObject) = AgentSession(j.getString("id"), j.getString("title"),
            if (j.isNull("project_root")) j.optString("cwd") else j.getString("project_root"),
            j.getString("state"), j.getString("preset"), j.optString("model"), j.getString("cwd"))
    }
}
internal data class Approval(val session: String, val id: String, val title: String, val detail: String, val diff: String, val localOnly: Boolean, val pattern: String?) {
    val canGrant get() = !pattern.isNullOrBlank()
}
internal data class Entry(val seq: Long, val kind: String, val text: String)
internal data class Question(val prompt: String, val options: List<String>)
internal data class Timeline(val rows: Map<Long, Entry> = emptyMap(), val approvals: Map<String, Approval> = emptyMap(), val seen: Long = 0L, val question: Question? = null) {
    /** Loading an older page must never resurrect an approval that has already been resolved. */
    fun prepend(id: String, events: List<JSONObject>): Timeline {
        val history = events.sortedBy { it.getLong("seq") }.fold(Timeline()) { t, ev -> t.append(id, ev) }
        return copy(rows = (history.rows + rows).toSortedMap().entries.takeLastRows(2_000))
    }
    /** Replay and live events can overlap. Process material in sequence before deriving approvals. */
    fun append(id: String, e: JSONObject): Timeline {
        if (e.optString("session_id") != id) return this
        val seq = e.getLong("seq")
        if (seq <= seen) return this
        val type = e.getString("type")
        val label = when (type) {
            "message" -> "Message" to e.optString("text")
            "assistant_text" -> "Assistant" to e.optString("text")
            "tool_call" -> "Tool" to e.optString("name")
            "tool_result" -> "Result" to e.optString("output").take(6000)
            "turn_finished" -> "Turn" to e.optString("outcome")
            "error" -> "Error" to e.optString("message")
            else -> null
        }
        val next = when (type) {
            "approval_requested" -> e.getJSONObject("approval").let { a ->
                val key = a.getString("id")
                approvals + (key to Approval(id, key, a.getString("summary"), a.getString("subject"),
                    if (a.isNull("diff")) "" else a.getString("diff"), (a.has("local_only") && a.opt("local_only") != false), a.opt("grant_pattern") as? String))
            }
            "approval_resolved" -> approvals - e.getString("approval_id")
            "turn_finished" -> emptyMap()
            else -> approvals
        }
        val history = if (label == null || label.second.isBlank()) rows else {
            // Make one ordered copy on append rather than copying twice per transcript entry.
            LinkedHashMap(rows).apply {
                put(seq, Entry(seq, label.first, label.second))
                if (size > 2_000) remove(keys.first())
            }
        }
        val prompt = when (type) {
            "turn_started", "message" -> null
            "turn_finished" -> e.optJSONObject("wrap_up")?.let { wrap ->
                val q = wrap.opt("ask") as? String ?: return@let null
                val options = wrap.optJSONArray("actions") ?: return@let null
                Question(q, (0 until options.length()).mapNotNull { options.opt(it) as? String }.take(8))
                    .takeIf { it.options.isNotEmpty() && it.prompt.isNotBlank() }
            }
            else -> question
        }
        return Timeline(history, next, seq, prompt)
    }
}
private fun Set<Map.Entry<Long, Entry>>.takeLastRows(limit: Int): Map<Long, Entry> =
    if (size <= limit) associate { it.key to it.value } else drop(size - limit).associate { it.key to it.value }

internal data class ModelOption(val provider: String, val model: String, val name: String, val effort: Boolean)
internal fun models(result: JSONObject): List<ModelOption> = result.optJSONArray("providers")?.objects().orEmpty()
    .filter { it.optBoolean("available", true) }
    .flatMap { p ->
        val key = if (p.isNull("id")) "" else p.getString("id")
        val label = if (p.isNull("name")) "D1V PAI" else p.getString("name")
        p.optJSONArray("models")?.objects().orEmpty().map { m ->
            val id = m.getString("id")
            ModelOption(key, id, label + " · " + if (m.isNull("name")) id else m.getString("name"), m.optBoolean("supports_effort"))
        }
    }
/** A session switch invalidates even requests that return after two quick A → B → A selections. */
internal class Selection {
    var value = 0L; private set
    fun advance() = ++value
    fun accept(ticket: Long) = value == ticket
}

/** Tail of provisional text; no published Compose state is mutated per incoming token.
 * Flush at most every interval, with immediate first text and a delayed trailing flush.
 * A monotonically increasing revision guards against stale sessions.get snapshots. */
internal class LiveTextBuffer(private val limit: Int = 64_000, private val intervalMs: Long = 33) {
    private val text = StringBuilder()
    private var lastPublished: Long? = null
    var revision: Long = 0L; private set
    init { require(limit > 0 && intervalMs > 0) }
    private fun tail(value: String) = value.takeLast(limit)
    fun append(value: String) {
        if (value.isEmpty()) return
        // Trim in batches rather than shifting a nearly full buffer for every character.
        if (value.length >= limit) {
            text.clear(); text.append(tail(value))
        } else {
            text.append(value)
            if (text.length > limit.toLong() * 2) text.delete(0, text.length - limit)
        }
        revision++
    }
    fun replace(value: String) {
        text.clear(); text.append(tail(value))
        lastPublished = null
        revision++
    }
    fun remaining(now: Long): Long = lastPublished?.let { (intervalMs - (now - it)).coerceIn(0, intervalMs) } ?: 0
    fun publish(now: Long): String {
        lastPublished = now
        if (text.length > limit) text.delete(0, text.length - limit)
        return text.toString()
    }
}
internal data class ScrollAnchor(val key: Any?, val offset: Int, val newest: Boolean)
internal fun scrollIndex(anchor: ScrollAnchor, rows: List<Entry>, live: Boolean): Pair<Int, Int>? {
    if (anchor.newest) return 0 to 0
    if (anchor.key == "live" && live) return 0 to anchor.offset
    val index = rows.asReversed().indexOfFirst { it.seq == anchor.key }
    return if (index < 0) null else (index + if (live) 1 else 0) to anchor.offset
}
