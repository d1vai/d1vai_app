package ai.d1v.android.data

import org.json.JSONObject
import java.util.Locale

internal data class ChatModel(val id: String, val name: String, val summary: String = "") {
    private val source get() = if (id.contains('/') || id.endsWith("-free", true)) id else name.trim().ifEmpty { id }
    val free get() = source.endsWith("-free", true) || source.endsWith(" free", true)
    /** Without the provider prefix or the free-tier suffix. */
    val displayName: String get() {
        val leaf = source.substringAfterLast('/').trim()
        return (if (leaf.endsWith("-free", true) || leaf.endsWith(" free", true)) leaf.dropLast(5) else leaf).ifEmpty { source }
    }
}
internal data class ModelConfig(val model: String, val models: List<ChatModel>) {
    /** The remembered model when it is still offered, else the server's. */
    fun selected(remembered: String?): ChatModel? = models.firstOrNull { it.id == remembered } ?: models.firstOrNull { it.id == model }
}

internal enum class WorkspacePhase { Unknown, Starting, Ready, Sleeping, Offline, Exhausted }

/** What the chat needs besides history and the run itself. */
internal class ChatService(private val api: AccountHttp) {
    suspend fun models(): ModelConfig = parseModels(api.call("GET", "/api/model-config"))

    suspend fun setModel(id: String) { api.call("PUT", "/api/model-config", body = JSONObject().put("model", id)) }

    /** Also keeps a running workspace from idling out; it never starts one. */
    suspend fun workspace(projectId: String): WorkspacePhase = phase(api.call("GET", "/api/workspace/status",
        mapOf("keepalive" to "1", "project_id" to projectId)))

    /** The deployed preview, dev first; null when the project was never deployed. */
    suspend fun previewUrl(projectId: String): String? = previewUrl(api.call("GET", "/api/projects/${Wire.segment(projectId)}"))

    companion object {
        fun parseModels(reply: Any?): ModelConfig {
            val o = reply as? JSONObject ?: throw java.io.IOException("Expected an object")
            val models = o.optJSONArray("available_models")?.items().orEmpty().mapNotNull { x ->
                val id = x.string("id")?.trim().orEmpty()
                if (id.isEmpty()) null else ChatModel(id, x.string("name") ?: id, x.string("description").orEmpty())
            }.distinctBy { it.id }
            return ModelConfig(o.string("model")?.trim().orEmpty(), models)
        }

        fun phase(reply: Any?): WorkspacePhase {
            val o = reply as? JSONObject ?: return WorkspacePhase.Unknown
            if (o.string("error_code") == "workspace_hours_exhausted") return WorkspacePhase.Exhausted
            val state = o.string("status")?.trim()?.uppercase(Locale.ROOT).orEmpty()
            return when {
                o.optBoolean("workspace_ready") || (o.string("ip") != null && o.optInt("port") > 0) ||
                    state in setOf("ACTIVE", "READY", "RUNNING") -> WorkspacePhase.Ready
                state == "STANDBY" || state == "ARCHIVED" -> WorkspacePhase.Sleeping
                listOf("SYNC", "PENDING", "START", "CREAT", "QUEUE").any(state::contains) -> WorkspacePhase.Starting
                state.contains("FAIL") || state.contains("ERROR") -> WorkspacePhase.Offline
                else -> WorkspacePhase.Unknown
            }
        }

        fun previewUrl(reply: Any?): String? {
            val o = reply as? JSONObject ?: return null
            return listOf("latest_dev_deployment_url", "latest_preview_url", "latest_prod_deployment_url")
                .firstNotNullOfOrNull { o.string(it)?.trim()?.takeIf(String::isNotEmpty) }?.let(::secureUrl)
        }

        /** https only; a bare host gets the scheme. */
        fun secureUrl(raw: String): String? {
            val text = raw.trim()
            val full = if (text.contains("://")) text else "https://$text"
            return full.takeIf { it.startsWith("https://", true) && it.length > 8 && text.isNotEmpty() && ' ' !in text }
        }
    }
}
