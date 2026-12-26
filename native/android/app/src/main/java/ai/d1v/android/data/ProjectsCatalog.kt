package ai.d1v.android.data

import kotlinx.coroutines.delay
import kotlinx.coroutines.withTimeoutOrNull
import org.json.JSONArray
import org.json.JSONObject
import java.io.IOException
import java.time.Instant
import java.time.LocalDateTime
import java.time.OffsetDateTime
import java.time.ZoneOffset

internal enum class ProjectState { Live, Preview, Draft, SettingUp, Failed, Archived, Other;
    companion object {
        /** An active project is as far along as its newest address. */
        fun of(status: String, live: Boolean, preview: Boolean) = when (status.lowercase(java.util.Locale.ROOT)) {
            "archived" -> Archived
            "creating", "initializing", "pending", "provisioning" -> SettingUp
            "failed", "error" -> Failed
            "", "active" -> if (live) Live else if (preview) Preview else Draft
            else -> Other
        }
    }
}

internal data class ProjectItem(
    val id: String, val name: String, val summary: String, val emoji: String?, val tags: List<String>,
    val status: String, val updatedAt: Long?, val previewUrl: String?, val productionUrl: String?, val deviceDefault: Boolean,
) {
    val state: ProjectState get() = ProjectState.of(status, productionUrl != null, previewUrl != null)
    fun matches(query: String): Boolean {
        val needle = query.trim()
        return needle.isEmpty() || name.contains(needle, true) || summary.contains(needle, true) || tags.any { it.contains(needle, true) }
    }
}

internal data class PlanSummary(
    val plan: String, val maxProjects: Int, val projects: Int, val secondsPerMonth: Long?, val seconds: Long,
    val canCreateProject: Boolean,
) {
    val projectsFraction: Float get() = if (maxProjects <= 0) (if (projects > 0) 1f else 0f) else (projects.toFloat() / maxProjects).coerceIn(0f, 1f)
    /** Null when the plan has unlimited hours. */
    val hoursFraction: Float? get() = secondsPerMonth?.let { if (it <= 0) 1f else (seconds.toFloat() / it).coerceIn(0f, 1f) }
}

internal data class Template(val repo: String, val name: String, val summary: String, val category: String, val featured: Boolean, val rank: Int)

internal data class GitHubStatus(val configured: Boolean, val connected: Boolean, val tokenValid: Boolean, val login: String?) {
    val usable get() = connected && tokenValid
}
internal data class Installation(val id: Long, val account: String)
internal data class GitHubRepo(val id: Long, val name: String, val fullName: String, val description: String, val language: String, val isPrivate: Boolean)
internal data class RepoPage(val items: List<GitHubRepo>, val page: Int, val totalPages: Int)

internal data class CreatedProject(val id: String, val name: String)

internal object ProjectsWire {
    private fun JSONObject.text(key: String): String = if (isNull(key)) "" else opt(key)?.takeIf { it is String || it is Number }?.toString().orEmpty()
    private fun JSONObject.optional(key: String): String? = text(key).trim().ifEmpty { null }
    private fun JSONObject.long(key: String): Long? = text(key).toDoubleOrNull()?.toLong()
    private fun JSONObject.flag(key: String, fallback: Boolean): Boolean = when (val v = opt(key)) {
        is Boolean -> v
        is Number -> v.toInt() != 0
        is String -> v.equals("true", true) || v == "1"
        else -> fallback
    }
    fun array(reply: Any?, vararg keys: String): JSONArray = reply as? JSONArray
        ?: keys.firstNotNullOfOrNull { (reply as? JSONObject)?.optJSONArray(it) } ?: throw IOException("Expected a list")
    private fun obj(reply: Any?): JSONObject = reply as? JSONObject ?: throw IOException("Expected an object")

    /** The backend sends zoned and zone-less (UTC) timestamps. */
    fun time(raw: String): Long? {
        val value = raw.trim().replace(' ', 'T')
        if (value.isEmpty()) return null
        return runCatching { Instant.parse(value).toEpochMilli() }
            .recoverCatching { OffsetDateTime.parse(value).toInstant().toEpochMilli() }
            .recoverCatching { LocalDateTime.parse(value).toInstant(ZoneOffset.UTC).toEpochMilli() }
            .getOrNull()
    }

    fun project(x: JSONObject): ProjectItem? {
        val id = x.text("id").ifBlank { return null }
        val tags = x.optJSONArray("tags")?.let { a -> (0 until a.length()).mapNotNull { a.opt(it) as? String } }.orEmpty()
        val production = x.optional("vercel_prod_domain") ?: x.optional("latest_prod_deployment_url")
        val preview = x.optional("latest_dev_deployment_url") ?: x.optional("latest_preview_url") ?: x.optional("latest_prod_deployment_url")
        return ProjectItem(id, x.text("project_name").ifBlank { id }, x.text("project_description").trim(), x.optional("emoji"), tags,
            x.text("status"), time(x.text("updated_at")), preview, production, x.optional("device_tag") != null)
    }

    /** Newest first; rows without a date go last. */
    fun projects(reply: Any?): List<ProjectItem> = array(reply, "projects", "items").items().mapNotNull(::project)
        .distinctBy { it.id }.sortedByDescending { it.updatedAt ?: Long.MIN_VALUE }

    fun plan(reply: Any?): PlanSummary {
        val x = obj(reply)
        val limits = x.optJSONObject("limits") ?: JSONObject()
        val usage = x.optJSONObject("usage") ?: JSONObject()
        return PlanSummary(x.text("plan").lowercase().ifBlank { "free" }, limits.long("max_projects")?.toInt() ?: 0,
            usage.long("projects")?.toInt() ?: 0, limits.long("workspace_seconds_per_month"), usage.long("workspace_seconds") ?: 0,
            x.flag("can_create_project", true))
    }

    fun templates(reply: Any?): List<Template> = array(reply, "templates", "items").items().mapNotNull { x ->
        val repo = x.text("template_repo").ifBlank { return@mapNotNull null }
        Template(repo, x.text("name").ifBlank { repo.substringAfterLast('/') }, x.text("description"),
            x.text("category").ifBlank { "foundation" }, x.flag("featured", false), x.long("rank")?.toInt() ?: 9999)
    }.sortedWith(compareBy({ it.rank }, { it.name }))

    fun created(reply: Any?): CreatedProject {
        val x = obj(reply)
        val project = x.optJSONObject("project") ?: x
        val id = project.text("id").ifBlank { project.text("project_id") }.ifBlank { x.text("project_id") }
        if (id.isBlank()) throw IOException("Missing project id")
        return CreatedProject(id, project.text("project_name").ifBlank { id })
    }

    fun githubStatus(reply: Any?): GitHubStatus = obj(reply).let {
        GitHubStatus(it.flag("configured", false), it.flag("connected", false), it.flag("token_valid", false), it.optional("github_login"))
    }
    fun installations(reply: Any?): List<Installation> = array(reply, "installations", "items").items().mapNotNull { x ->
        x.long("id")?.let { Installation(it, x.text("account_login").ifBlank { it.toString() }) }
    }
    fun repositories(reply: Any?): RepoPage {
        val x = reply as? JSONObject
        val items = array(reply, "items", "repositories").items().mapNotNull { r ->
            val id = r.long("id") ?: return@mapNotNull null
            val name = r.text("name").ifBlank { return@mapNotNull null }
            GitHubRepo(id, name, r.text("full_name").ifBlank { name }, r.text("description"), r.text("language"), r.flag("is_private", false))
        }
        return RepoPage(items, x?.long("page")?.toInt() ?: 1, x?.long("total_pages")?.toInt() ?: 1)
    }

    /** A repository that was already imported answers 409 and names its project. */
    fun existingProject(e: ApiFailure): String? = if (e.status != 409 && e.code != 409) null
        else Regex("Project ID:\\s*([A-Za-z0-9_-]+)", RegexOption.IGNORE_CASE).find(e.message.orEmpty())?.groupValues?.get(1)

    fun createBody(prompt: String, template: String?, organization: String?): JSONObject = JSONObject()
        .put("prompt", prompt.trim()).put("max_desc_len", 120).put("enable_database", true).put("enable_pay", false).apply {
            if (!template.isNullOrBlank()) put("template_repo", template.trim())
            organization?.toLongOrNull()?.let { put("organization_id", it) }
        }
}

internal class ProjectsCatalog(private val api: AccountHttp) {
    private fun organizationQuery(id: String?) = id?.let { mapOf("organization_id" to it) }.orEmpty()

    suspend fun projects(organization: String?) = ProjectsWire.projects(api.call("GET", "/api/projects", organizationQuery(organization)))
    suspend fun plan() = ProjectsWire.plan(api.call("GET", "/api/user/membership"))
    suspend fun organizations(): List<Organization> = ProjectsWire.array(api.call("GET", "/api/organizations/context/current"), "organizations")
        .items().mapNotNull { x -> x.string("id")?.let { Organization(it, x.string("name", "slug") ?: it) } }
    suspend fun templates() = ProjectsWire.templates(api.call("GET", "/api/projects/templates"))
    suspend fun create(prompt: String, template: String?, organization: String?) = ProjectsWire.created(
        api.call("POST", "/api/projects/create-with-integrations", body = ProjectsWire.createBody(prompt, template, organization)))
    suspend fun delete(id: String) { api.call("DELETE", "/api/projects/${Wire.segment(id)}") }

    suspend fun githubStatus() = ProjectsWire.githubStatus(api.call("GET", "/api/github-app/status"))
    suspend fun installations() = ProjectsWire.installations(api.call("GET", "/api/github-app/installations"))
    suspend fun repositories(installation: Long, page: Int = 1) = ProjectsWire.repositories(api.call("GET", "/api/github-app/repositories",
        mapOf("installation_id" to installation.toString(), "page" to page.toString(), "page_size" to "100")))

    /** The import needs a running workspace, so it is started first, as the website does. */
    suspend fun importRepository(installation: Long, repo: GitHubRepo, name: String, organization: String?): CreatedProject {
        ensureWorkspace(organization)
        val body = JSONObject().put("installation_id", installation).put("repository_id", repo.id).put("project_name", name.trim())
        if (repo.description.isNotBlank()) body.put("project_description", repo.description)
        organization?.toLongOrNull()?.let { body.put("organization_id", it) }
        return ProjectsWire.created(api.call("POST", "/api/github-app/import", body = body))
    }

    suspend fun pull(projectId: String) { api.call("POST", "/api/github-ops/${Wire.segment(projectId)}/pull", body = JSONObject()) }

    private suspend fun ensureWorkspace(organization: String?) {
        val query = organizationQuery(organization)
        suspend fun status() = api.call("GET", "/api/workspace/status", query + mapOf("keepalive" to "1", "storage_scope" to "workspace")) as? JSONObject
        fun ready(x: JSONObject?): Boolean {
            if (x == null) return false
            if (x.string("error_code") == "workspace_hours_exhausted")
                throw ApiFailure(403, 40302, x.string("error_message") ?: "Workspace hours exhausted")
            return x.optBoolean("workspace_ready") || (x.string("ip") != null && x.optInt("port") > 0) ||
                x.string("status")?.uppercase() in setOf("ACTIVE", "READY", "RUNNING")
        }
        withTimeoutOrNull(120_000L) {
            var ok = ready(status()) || ready(api.call("POST", "/api/workspace/discover", query) as? JSONObject)
            var polls = 0
            while (!ok) { delay(if (polls++ < 10) 3000L else 5000L); ok = ready(status()) }
        } ?: throw IOException("Workspace warmup timed out")
    }
}
