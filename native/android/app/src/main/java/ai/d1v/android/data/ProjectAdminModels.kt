package ai.d1v.android.data

import java.time.Instant
import java.time.LocalDateTime
import java.time.OffsetDateTime
import java.time.ZoneOffset
import java.util.Locale
import org.json.JSONArray
import org.json.JSONObject

// Lenient readers: a missing or oddly typed optional field never fails a page.
private fun JSONObject.text(vararg names: String) = string(*names)
private fun JSONObject.flag(name: String): Boolean? = when (val v = opt(name)) {
    is Boolean -> v
    is Number -> v.toInt() != 0
    is String -> when (v.lowercase(Locale.ROOT)) { "true", "1", "yes" -> true; "false", "0", "no" -> false; else -> null }
    else -> null
}
private fun JSONObject.number(name: String): Int? = when (val v = opt(name)) {
    is Number -> v.toInt()
    is String -> v.toDoubleOrNull()?.toInt()
    else -> null
}
private fun JSONObject.list(name: String): List<JSONObject> = optJSONArray(name)?.items().orEmpty()

/** ISO 8601, with or without a zone (without means UTC). */
internal fun parseInstant(raw: String?): Instant? {
    val text = raw?.trim()?.replace(' ', 'T')?.takeIf(String::isNotEmpty) ?: return null
    return runCatching { Instant.parse(text) }.getOrNull()
        ?: runCatching { OffsetDateTime.parse(text).toInstant() }.getOrNull()
        ?: runCatching { LocalDateTime.parse(text).toInstant(ZoneOffset.UTC) }.getOrNull()
}

/** An address as the server writes it, with or without a scheme. Only web addresses pass. */
internal fun webAddress(raw: String?): String? {
    val text = raw?.trim().orEmpty()
    if (text.isEmpty() || text.any { it <= ' ' }) return null
    val url = if ("://" in text) text else "https://$text"
    return url.takeIf { it.startsWith("https://", true) || it.startsWith("http://", true) }
}
internal fun hostOf(url: String): String = url.substringAfter("://").substringBefore('/').ifEmpty { url }

// ---- Project -------------------------------------------------------------------------------

internal enum class ProjectState { LIVE, PREVIEW, DRAFT, SETTING_UP, FAILED, ARCHIVED, OTHER }

internal data class ProjectInfo(
    val id: String, val name: String, val summary: String, val emoji: String?, val status: String,
    val createdAt: Instant?, val updatedAt: Instant?, val previewUrl: String?, val productionUrl: String?,
    val hasDatabase: Boolean, val hasPayments: Boolean, val hasAnalytics: Boolean,
    val repository: String?, val branch: String?, val deviceDefault: Boolean,
) {
    val state: ProjectState get() = when (status.lowercase(Locale.ROOT)) {
        "archived" -> ProjectState.ARCHIVED
        "creating", "initializing", "pending", "provisioning" -> ProjectState.SETTING_UP
        "failed", "error" -> ProjectState.FAILED
        "", "active" -> if (productionUrl != null) ProjectState.LIVE else if (previewUrl != null) ProjectState.PREVIEW else ProjectState.DRAFT
        else -> ProjectState.OTHER
    }

    companion object {
        fun parse(o: JSONObject): ProjectInfo {
            val database = o.text("project_database_id")
            return ProjectInfo(
                id = o.text("id").orEmpty(), name = o.text("project_name").orEmpty(),
                summary = o.text("project_description").orEmpty(), emoji = o.text("emoji"),
                status = o.text("status") ?: "active",
                createdAt = parseInstant(o.text("created_at")), updatedAt = parseInstant(o.text("updated_at")),
                previewUrl = webAddress(o.text("latest_dev_deployment_url") ?: o.text("latest_preview_url") ?: o.text("latest_prod_deployment_url")),
                productionUrl = webAddress(o.text("vercel_prod_domain") ?: o.text("latest_prod_deployment_url")),
                hasDatabase = database != null && database != "0", hasPayments = o.text("project_pay_id") != null,
                hasAnalytics = o.text("analytics_id") != null,
                repository = o.text("repository_full_name"),
                branch = o.text("workspace_current_branch") ?: o.text("repository_current_branch") ?: o.text("repository_default_branch"),
                deviceDefault = o.text("device_tag") != null,
            )
        }
    }
}

// ---- Deployments ---------------------------------------------------------------------------

internal enum class DeployState { QUEUED, BUILDING, DEPLOYING, READY, FAILED, CANCELLED, UNKNOWN;
    val inProgress get() = this == QUEUED || this == BUILDING || this == DEPLOYING
    companion object {
        fun of(raw: String) = when (raw.lowercase(Locale.ROOT)) {
            "pending", "queued" -> QUEUED
            "building", "initializing" -> BUILDING
            "deploying" -> DEPLOYING
            "success", "ready", "succeeded" -> READY
            "failed", "error" -> FAILED
            "cancelled", "canceled" -> CANCELLED
            else -> UNKNOWN
        }
    }
}

internal data class Deployment(
    val id: String, val state: DeployState, val production: Boolean, val createdAt: Instant?, val branch: String?,
    val sha: String?, val title: String?, val vercelId: String?, val url: String?, val durationSeconds: Int?, val error: String?,
) {
    val shortSha get() = sha?.take(7)

    companion object {
        fun parse(o: JSONObject) = Deployment(
            id = o.text("id") ?: o.text("vercel_deployment_id").orEmpty(), state = DeployState.of(o.text("status").orEmpty()),
            production = o.text("environment")?.lowercase(Locale.ROOT) in listOf("prod", "production"),
            createdAt = parseInstant(o.text("created_at") ?: o.text("started_at")), branch = o.text("git_branch"),
            sha = o.text("git_commit_sha", "commit_hash")?.trim(),
            title = o.text("git_commit_message")?.lineSequence()?.firstOrNull()?.trim()?.takeIf(String::isNotEmpty),
            vercelId = o.text("vercel_deployment_id"),
            url = webAddress(o.text("vercel_deployment_url") ?: o.text("url") ?: o.text("vercel_domain")),
            durationSeconds = o.number("deployment_duration_seconds"), error = o.text("error_message"),
        )
        /** The list arrives wrapped (`deployments` or `items`) or as a bare array. */
        fun parseList(raw: Any?): List<Deployment> {
            val array = raw as? JSONArray ?: (raw as? JSONObject)?.let { it.optJSONArray("deployments") ?: it.optJSONArray("items") }
            return array?.items().orEmpty().map(::parse).filter { it.id.isNotEmpty() }
        }
    }
}

internal data class DeploymentLog(val text: String, val durationSeconds: Int?) {
    companion object {
        fun parse(o: JSONObject) = DeploymentLog(o.text("build_log").orEmpty(), o.number("build_duration_seconds"))
    }
}

/** Reply of `POST …/preview` and `GET …/preview/status`. */
internal data class DeployReply(val success: Boolean, val message: String, val errorSummary: String?, val url: String?) {
    companion object {
        fun parse(o: JSONObject) = DeployReply(o.flag("success") ?: false, o.text("message").orEmpty(), o.text("error_summary"),
            webAddress(o.text("production_url") ?: o.text("vercel_url")))
    }
}

internal sealed interface PreviewStep {
    data class Building(val stage: String?) : PreviewStep
    data class Ready(val url: String?) : PreviewStep
    data class Failed(val message: String) : PreviewStep
}

/**
 * The deploy runs after `POST …/preview` is accepted, so for a short while the status endpoint still
 * describes the previous one. "Ready" or "failed" is believed once progress was seen, or after a grace period.
 */
internal class PreviewTracker(private val startedAt: Long) {
    private var sawProgress = false

    fun read(reply: DeployReply, now: Long): PreviewStep {
        val elapsed = now - startedAt
        val settled = sawProgress || elapsed >= 20_000
        if (elapsed >= 600_000) return PreviewStep.Failed(reply.errorSummary ?: reply.message)
        if (reply.success) return if (settled) PreviewStep.Ready(reply.url) else PreviewStep.Building(null)
        val message = reply.message.trim()
        val lowered = message.lowercase(Locale.ROOT)
        if (lowered.startsWith("deployment state:")) {
            val stage = message.substring("deployment state:".length).trim().uppercase(Locale.ROOT)
            if (stage in listOf("ERROR", "CANCELED", "CANCELLED", "FAILED")) {
                return if (settled) PreviewStep.Failed(reply.errorSummary.orEmpty()) else PreviewStep.Building(null)
            }
            sawProgress = true
            return PreviewStep.Building(stage.ifEmpty { null })
        }
        if (lowered == "dev project is being prepared") { sawProgress = true; return PreviewStep.Building(null) }
        if (lowered.isEmpty() || lowered == "no deployment found" || lowered == "deployment status temporarily unavailable") return PreviewStep.Building(null)
        return if (settled) PreviewStep.Failed(reply.errorSummary ?: message) else PreviewStep.Building(null)
    }
}

// ---- Production release --------------------------------------------------------------------

internal enum class EnvAction(val wire: String) { REUSE_DEV("reuse_dev"), KEEP_PROD("use_prod_existing"), SET_PROD("set_prod"), OMIT("omit") }

internal data class ReleaseVariable(
    val key: String, val description: String?, val sensitive: Boolean, val managed: Boolean,
    val preview: String?, val prodConfigured: Boolean, val recommended: String?,
)

internal data class Preflight(
    val firstRelease: Boolean, val mode: String, val devDatabase: String, val prodDatabase: String,
    val canCopyData: Boolean, val variables: List<ReleaseVariable>,
) {
    companion object {
        fun parse(o: JSONObject): Preflight {
            val database = o.optJSONObject("database") ?: JSONObject()
            return Preflight(o.flag("first_release") ?: false, o.text("mode") ?: "isolated",
                database.text("dev_status") ?: "not_configured", database.text("prod_status") ?: "not_created",
                database.flag("can_copy_development_data") ?: false,
                o.list("variables").mapNotNull { v ->
                    ReleaseVariable(v.text("key") ?: return@mapNotNull null, v.text("description"), v.flag("is_sensitive") ?: true,
                        v.text("source") == "platform", v.text("value_preview"), v.flag("prod_configured") ?: false, v.text("recommended_action"))
                })
        }
    }
}

/** The choices made before releasing, and when they can be sent. */
internal data class ReleaseDraft(
    val actions: Map<String, EnvAction> = emptyMap(), val values: Map<String, String> = emptyMap(),
    val copyData: Boolean = false, val confirmedReuse: Boolean = false, private val configured: Set<String> = emptySet(),
) {
    fun choices(key: String) = EnvAction.entries.filter { it != EnvAction.KEEP_PROD || key in configured }
    val needsReuseConfirmation get() = EnvAction.REUSE_DEV in actions.values
    val missingValues get() = actions.filter { it.value == EnvAction.SET_PROD && values[it.key].isNullOrBlank() }.keys
    val canSubmit get() = missingValues.isEmpty() && (!needsReuseConfirmation || confirmedReuse)

    fun body(projectId: String, nowMicros: Long): JSONObject = JSONObject()
        .put("idempotency_key", "app-$projectId-$nowMicros")
        .put("confirm_managed_reuse", needsReuseConfirmation && confirmedReuse)
        .put("copy_development_data", copyData)
        .put("environment_decisions", JSONArray(actions.map { (key, action) ->
            JSONObject().put("key", key).put("action", action.wire)
                .apply { if (action == EnvAction.SET_PROD) put("value", values[key].orEmpty()) }
        }))

    companion object {
        /** Keep the production value when there is one, otherwise follow the server's recommendation. */
        fun from(preflight: Preflight) = ReleaseDraft(
            actions = preflight.variables.associate { v ->
                v.key to if (v.prodConfigured) EnvAction.KEEP_PROD
                else EnvAction.entries.firstOrNull { it.wire == v.recommended && it != EnvAction.KEEP_PROD } ?: EnvAction.OMIT
            },
            configured = preflight.variables.filter { it.prodConfigured }.map { it.key }.toSet(),
        )
    }
}

internal enum class Phase(val wire: String) {
    PREFLIGHT("preflight"), DATABASE("provisioning_database"), SCHEMA("validating_schema"), DATA("copying_development_data"),
    MERGE("merging_code"), ENVIRONMENT("syncing_environment"), DEPLOY("deploying"), VERIFY("verifying"), COMPLETED("completed"),
}
internal enum class StepState { PENDING, ACTIVE, DONE, FAILED }

internal data class Release(
    val id: String, val status: String, val phase: String, val firstRelease: Boolean, val copyData: Boolean,
    val errorCode: String?, val errorMessage: String?, val productionUrl: String?,
) {
    val active get() = status == "pending" || status == "running"
    val succeeded get() = status == "succeeded"
    val failed get() = status == "failed"
    /** The steps that apply to this release, in order. */
    val steps get() = Phase.entries.filter { it != Phase.COMPLETED && (it != Phase.DATABASE || firstRelease) && (it != Phase.DATA || copyData) }
    fun stateOf(step: Phase): StepState {
        if (succeeded) return StepState.DONE
        val current = Phase.entries.firstOrNull { it.wire == phase }?.ordinal ?: 0
        return when {
            step.ordinal < current -> StepState.DONE
            step.ordinal > current -> StepState.PENDING
            failed -> StepState.FAILED
            else -> StepState.ACTIVE
        }
    }

    companion object {
        fun parse(o: JSONObject) = Release(
            id = o.text("release_id", "id").orEmpty(), status = o.text("status") ?: "pending", phase = o.text("phase") ?: "preflight",
            firstRelease = o.flag("first_release") ?: false, copyData = o.flag("copy_development_data") ?: false,
            errorCode = o.text("error_code"), errorMessage = o.text("error_message") ?: o.text("error"),
            productionUrl = webAddress(o.text("production_url")),
        )
    }
}

// ---- Domains -------------------------------------------------------------------------------

internal data class DnsRecord(val type: String, val name: String, val value: String)

internal data class Domain(val id: Int, val name: String, val status: String, val primary: Boolean, val records: List<DnsRecord>, val error: String?) {
    val verified get() = status.equals("verified", true)

    companion object {
        fun parse(o: JSONObject) = Domain(
            id = o.number("id") ?: 0, name = o.text("domain").orEmpty(), status = o.text("status") ?: "pending_dns",
            primary = o.flag("is_primary") ?: false,
            records = o.list("verification").mapNotNull { r ->
                DnsRecord(r.text("type").orEmpty().uppercase(Locale.ROOT), r.text("domain").orEmpty(), r.text("value") ?: return@mapNotNull null)
            },
            error = o.text("error_message"),
        )
    }
}

internal data class DomainList(val platform: String?, val domains: List<Domain>) {
    companion object {
        fun parse(o: JSONObject) = DomainList(o.text("platform_domain"), o.list("domains").map(Domain::parse).filter { it.name.isNotEmpty() })
    }
}

internal object DomainName {
    /** Lower case, without scheme, path or trailing dot. */
    fun normalize(raw: String) = raw.trim().lowercase(Locale.ROOT).substringAfter("://").substringBefore('/').trimEnd('.')
    fun isValid(raw: String): Boolean {
        val host = normalize(raw)
        val labels = host.split('.')
        return host.length <= 253 && labels.size >= 2 && labels.all { label ->
            label.length in 1..63 && !label.startsWith('-') && !label.endsWith('-') && label.all { it in 'a'..'z' || it in '0'..'9' || it == '-' }
        }
    }
}

// ---- Environment variables -----------------------------------------------------------------

internal enum class EnvScope(val wire: String) { DEV("dev"), PROD("prod") }

internal data class EnvVar(
    val id: Int, val key: String, val value: String, val preview: String?, val description: String?,
    val sensitive: Boolean, val scope: EnvScope, val managed: Boolean, val locked: Boolean,
) {
    /** True when the server did not send the real value. */
    val masked get() = value.isEmpty() || value == "***"
    override fun toString() = "EnvVar($key)"

    companion object {
        fun parse(o: JSONObject) = EnvVar(
            id = o.number("id") ?: 0, key = o.text("key").orEmpty(),
            value = if (o.isNull("value")) "" else o.optString("value", ""), preview = o.text("value_preview")?.trim(),
            description = o.text("description"), sensitive = o.flag("is_sensitive") ?: o.flag("is_encrypted") ?: false,
            scope = if (o.text("environment")?.startsWith("prod") == true) EnvScope.PROD else EnvScope.DEV,
            managed = o.text("source") == "platform", locked = o.flag("is_locked") ?: false,
        )
        fun parseList(raw: Any?) = (raw as? JSONArray)?.items().orEmpty().map(::parse).filter { it.key.isNotEmpty() }
    }
}

internal data class ImportResult(val created: Int, val updated: Int, val skipped: Int) {
    companion object {
        fun parse(o: JSONObject) = ImportResult(o.number("created") ?: 0, o.number("updated") ?: 0, o.number("skipped") ?: 0)
    }
}

internal data class EnvExport(val content: String, val filename: String) {
    override fun toString() = "EnvExport($filename)"
    companion object {
        fun parse(o: JSONObject) = EnvExport(o.optString("content", ""), o.text("filename") ?: ".env")
    }
}

/** Reads `.env` text the way the server's import does, so the sheet can show what it found. */
internal object DotEnv {
    fun isValidKey(key: String) = key.isNotEmpty() && key.first() !in '0'..'9' &&
        key.all { it in 'a'..'z' || it in 'A'..'Z' || it in '0'..'9' || it == '_' || it == '-' }

    /** Skips blanks and comments, accepts `export `, strips matching quotes; a later key wins. */
    fun parse(text: String): List<Pair<String, String>> {
        val entries = LinkedHashMap<String, String>()
        for (raw in text.lineSequence()) {
            var line = raw.trim()
            if (line.isEmpty() || line.startsWith('#')) continue
            line = line.removePrefix("export ").trim()
            val equals = line.indexOf('=')
            if (equals < 0) continue
            val key = line.take(equals).trim().uppercase(Locale.ROOT)
            if (!isValidKey(key)) continue
            var value = line.substring(equals + 1).trim()
            value = if (value.length >= 2 && value.first() in "\"'" && value.last() == value.first()) value.substring(1, value.length - 1)
            else value.substringBefore(" #").trim()
            entries[key] = value
        }
        return entries.toList()
    }
}
