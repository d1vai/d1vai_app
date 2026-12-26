package ai.d1v.android.data

import kotlinx.coroutines.CancellationException
import org.json.JSONArray
import org.json.JSONObject
import java.io.IOException

/** A page of a list: the parsed items and how many the server sent, which decides whether more follow. */
internal data class CommunityPage<T>(val items: List<T>, val received: Int)

/** Showcase posts, components, skills, likes and public profiles. */
internal class CommunityService(private val api: AccountHttp) {
    suspend fun posts(query: String, offset: Int, limit: Int = POSTS_PAGE): CommunityPage<CommunityPost> =
        page("/api/community/posts", listQuery(query, offset, limit), CommunityPost::from)

    suspend fun post(slug: String): CommunityPost =
        CommunityPost.from(obj("GET", "/api/community/posts/${Wire.segment(slug)}")) ?: throw IOException("Invalid community post")

    /** The post of one of the user's own projects, or null when it was never shared. */
    suspend fun projectPost(projectId: String): CommunityPost? =
        (api.call("GET", "/api/community/projects/${Wire.segment(projectId)}/post") as? JSONObject)?.let(CommunityPost::from)

    /** Creates or updates the post of a project. The server keeps a published post published. */
    suspend fun upsert(projectId: String, title: String, summary: String, coverUrl: String?, publish: Boolean): CommunityPost? {
        val body = JSONObject().put("project_id", projectId).put("title", title).put("summary", summary).put("publish", publish)
        if (coverUrl != null) body.put("cover_url", coverUrl)
        return (api.call("POST", "/api/community/posts", body = body) as? JSONObject)?.let(CommunityPost::from)
    }

    suspend fun setPublished(postId: Long, published: Boolean) {
        api.call("POST", "/api/community/posts/$postId/${if (published) "publish" else "unpublish"}", body = JSONObject())
    }

    suspend fun uploadCover(bytes: ByteArray, mime: String, filename: String): String {
        val name = ImageUpload.prepare(bytes, mime, filename)
        val url = api.upload("/api/upload/pic", bytes, mime, name) as? String ?: throw IOException("Image upload returned no URL")
        return ImageUpload.safeUrl(url)
    }

    /** The list carries no likes, so they are read separately; without them the list still shows. */
    suspend fun components(query: String, offset: Int, category: String, limit: Int = COMPONENTS_PAGE): CommunityPage<CommunityComponent> {
        val params = listQuery(query, offset, limit) + if (category.isBlank()) emptyMap() else mapOf("category" to category)
        val page = page("/api/community-components", params, CommunityComponent::from)
        if (page.items.isEmpty()) return page
        val stats = try {
            val reply = api.call("GET", "/api/likes/stats", mapOf("content_type" to COMPONENT,
                "content_ids" to page.items.joinToString(",") { it.id }))
            (reply as? JSONArray)?.items().orEmpty().associateBy { it.string("content_id").orEmpty() }
        } catch (e: CancellationException) {
            throw e
        } catch (_: IOException) {
            emptyMap()
        }
        return page.copy(items = page.items.map { item ->
            val stat = stats[item.id] ?: return@map item
            val like = CommunityLike.from(stat)
            item.copy(likes = like.count ?: item.likes, liked = like.liked)
        })
    }

    suspend fun skills(query: String, offset: Int, limit: Int = SKILLS_PAGE): CommunityPage<CommunitySkill> =
        page("/api/community-skills", listQuery(query, offset, limit), CommunitySkill::from)

    suspend fun likePost(id: Long): CommunityLike = like("community_post", id.toString())
    suspend fun likeComponent(id: String): CommunityLike = like(COMPONENT, id)

    suspend fun user(slug: String): CommunityUser =
        CommunityUser.from(obj("GET", "/api/user/public/slug/${Wire.segment(slug)}"), slug)

    suspend fun activity(slug: String): CommunityActivity = CommunityActivity.from(
        obj("GET", "/api/user/activity/prompt-daily/slug/${Wire.segment(slug)}", mapOf("days" to "182")))

    suspend fun myUserId(): String = obj("GET", "/api/user/info").string("id") ?: throw IOException("Missing account id")

    private suspend fun like(type: String, id: String) = CommunityLike.from(
        api.call("POST", "/api/likes/toggle", body = JSONObject().put("content_type", type).put("content_id", id)) as? JSONObject
            ?: throw IOException("Invalid like reply"))

    private suspend fun obj(method: String, path: String, query: Map<String, String> = emptyMap()): JSONObject =
        api.call(method, path, query) as? JSONObject ?: throw IOException("Invalid community reply")

    private fun listQuery(query: String, offset: Int, limit: Int) = buildMap {
        put("limit", limit.toString())
        put("offset", offset.toString())
        if (query.isNotBlank()) put("q", query.trim())
    }

    private suspend fun <T> page(path: String, query: Map<String, String>, parse: (JSONObject) -> T?): CommunityPage<T> {
        val reply = api.call("GET", path, query)
        val list = reply as? JSONArray ?: (reply as? JSONObject)?.optJSONArray("items") ?: throw IOException("Invalid community list")
        return CommunityPage(list.items().mapNotNull(parse), list.length())
    }

    companion object {
        const val POSTS_PAGE = 30
        const val COMPONENTS_PAGE = 24
        const val SKILLS_PAGE = 30
        private const val COMPONENT = "community_component"
    }
}
