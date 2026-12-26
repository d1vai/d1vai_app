package ai.d1v.android.data

import org.json.JSONArray
import org.json.JSONObject
import java.io.IOException

enum class CatalogKind(internal val endpoint: String) {
    POSTS("/api/community/posts"), COMPONENTS("/api/community-components"), SKILLS("/api/community-skills")
}
data class CatalogItem(val id: String, val slug: String, val title: String, val summary: String,
    val author: String, val content: String = "")
interface CommunityCatalogApi {
    suspend fun catalog(kind: CatalogKind, query: String = "", offset: Int = 0, limit: Int = 30): List<CatalogItem>
    suspend fun catalogPost(slug: String): CatalogItem
}

internal fun catalogItem(x: JSONObject, detailed: Boolean): CatalogItem? {
    val id = x.string("id", "slug") ?: return null
    return CatalogItem(id, x.string("slug").orEmpty(), x.string("title", "name") ?: id,
        x.string("description", "summary").orEmpty(),
        x.optJSONObject("author")?.string("slug") ?: x.optJSONObject("publisher")?.string("login","name").orEmpty(),
        if (detailed) x.string("content").orEmpty() else "")
}
internal suspend fun D1vClient.catalogPage(kind: CatalogKind, search: String, offset: Int, limit: Int): List<CatalogItem> {
    require(offset >= 0 && limit in 1..100)
    val params = mutableMapOf("limit" to limit.toString(), "offset" to offset.toString())
    if (search.isNotBlank()) params["q"] = search.trim()
    val value = request("GET", kind.endpoint, params)
    val list = value as? JSONArray ?: (value as? JSONObject)?.optJSONArray("items") ?: throw IOException("Invalid catalog response")
    return list.items().mapNotNull { catalogItem(it, false) }
}
