package ai.d1v.android.data

import java.io.IOException
import org.json.JSONObject

/** One project's overview, settings, deployments, releases, domains and environment variables. */
internal class ProjectAdmin(private val http: AccountHttp, val projectId: String) {
    private val id get() = Wire.segment(projectId)
    private val project get() = "/api/projects/$id"
    private val deployment get() = "/api/deployment/$id"

    private fun obj(raw: Any?) = raw as? JSONObject ?: throw IOException("Unexpected reply")
    private suspend fun read(path: String, query: Map<String, String> = emptyMap()) = obj(http.call("GET", path, query))
    private suspend fun post(path: String, body: JSONObject = JSONObject(), query: Map<String, String> = emptyMap()) =
        http.call("POST", path, query, body)

    // Project
    suspend fun project() = ProjectInfo.parse(read(project))
    suspend fun update(name: String, summary: String, emoji: String) {
        http.call("PUT", project, body = JSONObject().put("project_name", name).put("project_description", summary).put("emoji", emoji))
    }
    suspend fun delete() { http.call("DELETE", project) }
    /** The new owner has to accept the request. */
    suspend fun transfer(email: String) { post("$project/transfer", JSONObject().put("target_email", email)) }
    suspend fun storageReady(): Boolean = read("$project/integrations/storage-status").let {
        it.optBoolean("enabled") && it.optBoolean("provisioned")
    }

    // Deployments
    suspend fun deployments() = Deployment.parseList(http.call("GET", "$deployment/deployments", mapOf("limit" to "50")))
    suspend fun log(vercelId: String) = DeploymentLog.parse(read("/api/deployment/logs/${Wire.segment(vercelId)}"))
    suspend fun deployPreview() { post("$deployment/preview") }
    suspend fun previewStatus() = DeployReply.parse(read("$deployment/preview/status"))
    suspend fun preflight() = Preflight.parse(read("$deployment/release-preflight"))
    suspend fun createRelease(body: JSONObject) = Release.parse(obj(post("$deployment/releases", body)))
    suspend fun release(releaseId: String) = Release.parse(read("$deployment/releases/${Wire.segment(releaseId)}"))
    suspend fun retryRelease(releaseId: String) = Release.parse(obj(post("$deployment/releases/${Wire.segment(releaseId)}/retry")))

    // Domains
    suspend fun domains() = DomainList.parse(read("$deployment/domains"))
    suspend fun addDomain(name: String) = Domain.parse(obj(post("$deployment/domains", JSONObject().put("domain", name))))
    suspend fun verifyDomain(domain: Int) = Domain.parse(obj(post("$deployment/domains/$domain/verify")))
    suspend fun deleteDomain(domain: Int) { http.call("DELETE", "$deployment/domains/$domain") }

    // Environment variables
    private fun scoped(scope: EnvScope) = mapOf("environment" to scope.wire)
    suspend fun variables(scope: EnvScope, showValues: Boolean = false) = EnvVar.parseList(
        http.call("GET", "$project/env-vars", if (showValues) scoped(scope) + ("show_values" to "true") else scoped(scope)))
    suspend fun createVariable(scope: EnvScope, key: String, value: String, description: String, sensitive: Boolean) {
        val body = JSONObject().put("key", key).put("value", value).put("is_sensitive", sensitive)
        if (description.isNotEmpty()) body.put("description", description)
        post("$project/env-vars", body, scoped(scope))
    }
    /** A null value keeps the stored one. */
    suspend fun updateVariable(scope: EnvScope, variable: Int, value: String?, description: String, sensitive: Boolean) {
        val body = JSONObject().put("description", description).put("is_sensitive", sensitive)
        if (value != null) body.put("value", value)
        http.call("PATCH", "$project/env-vars/$variable", scoped(scope), body)
    }
    suspend fun deleteVariable(scope: EnvScope, variable: Int) { http.call("DELETE", "$project/env-vars/$variable", scoped(scope)) }
    /** Development only; the server does not export production values. */
    suspend fun export() = EnvExport.parse(read("$project/env-vars/export", scoped(EnvScope.DEV)))
    suspend fun import(scope: EnvScope, content: String, overwrite: Boolean) = ImportResult.parse(obj(
        post("$project/env-vars/batch-import", JSONObject().put("env_content", content).put("overwrite", overwrite), scoped(scope))))
    /** True when hosting already had everything. */
    suspend fun sync(): Boolean = obj(post("$project/env-vars/sync-vercel")).let {
        it.optBoolean("dev_up_to_date") && it.optBoolean("prod_up_to_date")
    }
}
