package ai.d1v.android.data

import org.json.JSONArray
import org.json.JSONObject
import java.io.IOException

enum class InspectorSection { DEPLOYMENTS, DOMAINS, COMMITS, SCHEMA, STORAGE, ANALYTICS, PAYMENTS }
data class InspectorRecord(val title: String, val subtitle: String)
interface ProjectInspectorApi {
    suspend fun inspect(projectId: String, section: InspectorSection): List<InspectorRecord>
}

/** ProjectDetailService read-only counterparts. Each tab loads only its own allow-listed metadata. */
internal suspend fun D1vClient.inspectSection(projectId: String, section: InspectorSection): List<InspectorRecord> {
    val id = segment(projectId)
    suspend fun get(path: String, query: Map<String, String> = emptyMap()) = request("GET", path, query)
    fun obj(value: Any?) = value as? JSONObject ?: throw IOException("Expected project metadata")
    fun array(value: Any?, field: String? = null): JSONArray = value as? JSONArray ?: field?.let { (value as? JSONObject)?.optJSONArray(it) }
        ?: throw IOException("Expected project metadata list")
    fun format(vararg data: String?) = data.filterNotNull().filter(String::isNotBlank).joinToString(" · ")
    fun metrics(x: JSONObject, entries: Map<String, String>) = entries.mapNotNull { (key, label) ->
        // Numeric/boolean summaries only. Do not accidentally paint a backend object on screen.
        val value = x.opt(key)
        if (value is Number || value is Boolean || (value is String && value.toDoubleOrNull() != null))
            InspectorRecord(label, value.toString()) else null
    }
    return when (section) {
        InspectorSection.DEPLOYMENTS -> array(get("/api/deployment/$id/deployments", mapOf("limit" to "50")), "deployments").items().mapNotNull {
            val name = it.string("id", "vercel_deployment_id") ?: return@mapNotNull null
            InspectorRecord(name, format(it.string("status"), it.string("environment"), it.string("created_at")))
        }
        InspectorSection.DOMAINS -> {
            val x = obj(get("/api/deployment/$id/domains"))
            val primary = x.string("platform_domain")?.let { InspectorRecord(it, "") }
            listOfNotNull(primary) + x.optJSONArray("domains")?.items().orEmpty().mapNotNull {
                it.string("domain")?.let { domain -> InspectorRecord(domain, it.string("status").orEmpty()) }
            }.filterNot { it.title == primary?.title }
        }
        InspectorSection.SCHEMA -> array(get("/api/projects/$id/db/schema", mapOf("environment" to "dev", "include_views" to "true",
            "with_row_counts" to "false")), "tables").items().mapNotNull {
            val table = it.string("name", "table_name") ?: return@mapNotNull null
            InspectorRecord(listOfNotNull(it.string("schema", "schema_name"), table).joinToString("."), it.string("kind").orEmpty())
        }
        InspectorSection.STORAGE -> {
            val x = obj(get("/api/projects/$id/integrations/storage-status"))
            metrics(x, mapOf("enabled" to "Enabled", "provisioned" to "Provisioned", "writable" to "Writable")) +
                metrics(x.optJSONObject("usage") ?: JSONObject(), mapOf("storedBytes" to "Stored bytes", "downloadBytes" to "Download bytes",
                    "writeOps" to "Writes", "readOps" to "Reads"))
        }
        InspectorSection.ANALYTICS -> {
            val x = obj(get("/api/analytics/data/$id/website/active"))
            (x.string("visitors", "x")?.toLongOrNull())?.let { listOf(InspectorRecord("Active visitors", it.toString())) }.orEmpty()
        }
        InspectorSection.PAYMENTS -> metrics(obj(get("/api/projects/$id/pay/dashboard/metrics", mapOf("days" to "30"))),
            mapOf("totalRevenue" to "Total revenue", "activeUsers" to "Active users", "totalProducts" to "Products", "pendingWithdrawals" to "Pending withdrawals"))
        InspectorSection.COMMITS -> {
            val branches = array(get("/api/github-ops/$id/branches"))
            val names = (0 until branches.length()).mapNotNull {
                when (val x = branches.opt(it)) { is JSONObject -> x.string("name"); is String -> x; else -> null }
            }.filter(String::isNotBlank)
            val branch = listOf("main", "master").firstOrNull { it in names } ?: names.firstOrNull() ?: return emptyList()
            array(get("/api/github-ops/$id/commits", mapOf("branch" to branch, "limit" to "50", "include_stats" to "false"))).items().mapNotNull {
                val sha = it.string("sha") ?: return@mapNotNull null
                InspectorRecord(it.string("message")?.lineSequence()?.firstOrNull()?.take(160) ?: sha.take(10), format(branch, sha.take(10)))
            }
        }
    }
}
