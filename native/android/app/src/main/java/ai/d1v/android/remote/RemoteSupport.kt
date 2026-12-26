package ai.d1v.android.remote

import java.util.Base64
import org.json.JSONArray
import org.json.JSONObject

internal fun obj(vararg values: Pair<String, Any?>): JSONObject = JSONObject().also { json ->
    values.forEach { (key, value) -> if (value != null) json.put(key, value) }
}

/** A string field; "" when it is missing or null. */
internal fun JSONObject.text(key: String): String = if (isNull(key)) "" else optString(key)

internal fun JSONArray.objects(): List<JSONObject> = (0 until length()).map { getJSONObject(it) }
internal fun ByteArray.b64(): String = Base64.getEncoder().encodeToString(this)
internal fun String.bytes64(): ByteArray = Base64.getDecoder().decode(this)

internal enum class Grant(val wire: String) {
    VIEW("view"), CONTROL("control"), FULL("full");
    fun mayWrite(preset: String) = this != VIEW && (this == FULL || preset in setOf("read_only", "ask", "accept_edits"))
    companion object { fun parse(s: String) = entries.firstOrNull { it.wire == s } ?: error("Unrecognized host access level.") }
}

internal data class Computer(
    val id: String, val name: String, val platform: String, val key: String, val online: Boolean,
    /** The account's plan does not cover it: the relay refuses phones. */
    val paused: Boolean = false,
    val lastSeen: Long? = null,
    /** This device holds the computer's key; `access` is the level it last gave, when known. */
    val allowed: Boolean = false, val access: Grant? = null,
)
/** How many computers the plan covers. When `enforced` is false nothing is paused. */
internal data class HostLimit(val maxComputers: Int?, val enforced: Boolean) {
    val covered get() = maxComputers?.takeIf { enforced }
}

/** Online first, those the plan pauses after the others, then by name. */
internal fun List<Computer>.ordered() = sortedWith(compareBy<Computer> { !it.online }.thenBy { it.paused }.thenBy { it.name.lowercase() })

internal data class AgentSession(
    val id: String, val title: String, val folder: String, val state: String, val preset: String, val model: String, val cwd: String,
    val emoji: String = "", val updatedAt: Long = 0, val lastSeq: Long = 0, val provider: String = "", val effort: String? = null,
    val branch: String = "",
    /** The agent only reads until its plan is approved. */
    val plan: Boolean = false,
) {
    val working get() = state == "running" || state == "waiting"
    val folderName get() = folder.trimEnd('/').substringAfterLast('/').ifEmpty { folder }
    companion object {
        /** Null for an entry without an id, so one bad row does not hide the list. */
        fun read(j: JSONObject): AgentSession? {
            val id = j.text("id").ifEmpty { return null }
            val cwd = j.text("cwd")
            return AgentSession(id, j.text("title"), j.text("project_root").ifEmpty { cwd }, j.text("state").ifEmpty { "idle" },
                j.text("preset").ifEmpty { "ask" }, j.text("model"), cwd, j.text("emoji"), j.optLong("updated_at"), j.optLong("last_seq"),
                j.text("provider"), j.text("effort").ifEmpty { null }, j.text("branch"), j.optBoolean("plan"))
        }
    }
}

/** The sessions waiting for an answer first (folder ""), then by project folder; newest first. */
internal fun sessionSections(sessions: List<AgentSession>, search: String, pending: Set<String> = emptySet()): List<Pair<String, List<AgentSession>>> {
    val terms = search.lowercase().split(Regex("\\s+")).filter(String::isNotEmpty)
    val found = sessions.filter { s -> val text = "${s.title} ${s.folderName} ${s.branch}".lowercase(); terms.all { it in text } }
        .sortedWith(compareByDescending<AgentSession> { it.updatedAt }.thenBy { it.id })
    val (waiting, rest) = found.partition { it.state == "waiting" || it.id in pending }
    return (if (waiting.isEmpty()) emptyList() else listOf("" to waiting)) + rest.groupBy { it.folder }.toList()
}

internal data class ModelInfo(val id: String, val name: String, val effort: Boolean, val free: Boolean)
internal data class ModelProvider(val id: String, val name: String, val available: Boolean, val reason: String, val models: List<ModelInfo>)
internal data class ModelChoice(val provider: String, val model: String, val effort: String? = null)
internal data class ModelCatalog(val providers: List<ModelProvider>, val default: ModelChoice?) {
    fun info(choice: ModelChoice?) = choice?.let { c -> providers.firstOrNull { it.id == c.provider }?.models?.firstOrNull { it.id == c.model } }
    fun filtered(query: String): List<ModelProvider> {
        val terms = query.lowercase().split(Regex("\\s+")).filter(String::isNotEmpty)
        return providers.mapNotNull { p ->
            val found = p.models.filter { m -> val text = "${p.name} ${p.id} ${m.name} ${m.id}".lowercase(); terms.all { it in text } }
            if (found.isEmpty()) null else p.copy(models = found)
        }
    }
    companion object {
        /** The provider with no id is the folder's D1V PAI key; it is chosen by sending "". */
        fun read(result: JSONObject) = ModelCatalog(result.optJSONArray("providers")?.objects().orEmpty().map { p ->
            val key = p.text("id")
            ModelProvider(key, if (key.isEmpty()) "D1V · PAI" else p.text("name").ifEmpty { key }, p.optBoolean("available", true), p.text("reason"),
                p.optJSONArray("models")?.objects().orEmpty().mapNotNull { m ->
                    val id = m.text("id")
                    if (id.isEmpty()) null else ModelInfo(id, m.text("name").ifEmpty { id }, m.optBoolean("supports_effort"), m.optBoolean("free"))
                })
        }, result.optJSONObject("default")?.let { ModelChoice(it.text("provider"), it.text("model")) })
    }
}

internal data class SlashCommand(val name: String, val description: String)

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
