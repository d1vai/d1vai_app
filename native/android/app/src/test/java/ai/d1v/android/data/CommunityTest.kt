package ai.d1v.android.data

import ai.d1v.android.ui.CommunityFeed
import ai.d1v.android.ui.CommunityPublishForm
import ai.d1v.android.ui.CommunityStore
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test
import java.io.IOException

private class CommunityHttp(val reply: (method: String, path: String, query: Map<String, String>, body: Any?) -> Any?) : AccountHttp {
    val calls = mutableListOf<String>()
    var lastBody: JSONObject? = null
    override suspend fun call(method: String, path: String, query: Map<String, String>, body: Any?): Any? {
        calls += "$method $path"
        lastBody = body as? JSONObject
        return reply(method, path, query, body)
    }
}

class CommunityTest {
    private val scope = CoroutineScope(Dispatchers.Unconfined)

    @Test fun postFromTheServerShape() {
        val post = CommunityPost.from(JSONObject("""{"id":"7","project_id":"p","user_id":12,"slug":"a","title":"A","summary":null,
            "cover_url":null,"tags":["x",3],"status":"published","published_at":"2026-01-02T03:04:05","embed_url":"https://a.d1v.app",
            "author":{"slug":null,"email":"mika@example.com"},"like_count":"3","is_liked":1}"""))!!
        assertEquals(7L, post.id); assertEquals("", post.summary); assertEquals("mika", post.authorName); assertEquals("", post.authorSlug)
        assertEquals(listOf("x"), post.tags); assertEquals(3, post.likes); assertTrue(post.liked); assertEquals("12", post.userId)
        assertEquals("2026-01-02T03:04:05Z", post.date.toString())
    }

    @Test fun missingFieldsDoNotFailAList() {
        val post = CommunityPost.from(JSONObject("""{"id":1}"""))!!
        assertEquals("1", post.slug); assertNull(post.date); assertFalse(post.published)
        assertNull(CommunityPost.from(JSONObject("""{"title":"no id"}""")))
        assertNull(CommunityComponent.from(JSONObject("{}")))
        assertEquals("", CommunitySkill.from(JSONObject("""{"slug":"s"}"""))!!.publisher)
    }

    @Test fun skillSourceAndInstallCommand() {
        val skill = CommunitySkill.from(JSONObject("""{"id":1,"repo_url":"https://github.com/a/b","source_path":"/skills/x","publisher":{"login":"me"}}"""))!!
        assertEquals("https://github.com/a/b/tree/HEAD/skills/x", skill.sourceUrl)
        assertEquals("me", skill.publisher)
        assertNull(CommunitySkill("1", "s", repoUrl = "file:///etc").sourceUrl)
        assertEquals("npm install d3 @radix-ui/react-slot", CommunityComponent("1", "a", dependencies = listOf("d3", "@radix-ui/react-slot")).installCommand)
        assertNull(CommunityComponent("1", "a", dependencies = listOf("d3; rm -rf ~")).installCommand)
        assertNull(CommunityComponent("1", "a").installCommand)
    }

    @Test fun weeksStartOnSunday() {
        // 2026-01-03 is a Saturday.
        val activity = CommunityActivity.from(JSONObject("""{"counts":[{"date":"2026-01-03","count":2},{"date":"2026-01-04","count":"5"},{"date":"bad"}]}"""))
        assertEquals(7, activity.total); assertEquals(2, activity.activeDays)
        assertEquals(listOf(listOf(null, null, null, null, null, null, 2), listOf(5, null, null, null, null, null, null)), activity.weeks())
    }

    @Test fun componentsSurviveMissingLikeStats() {
        val http = CommunityHttp { _, path, _, _ ->
            if (path == "/api/likes/stats") throw IOException("down")
            JSONObject("""{"items":[{"id":"c1","title":"Hero","description":"d","previewImageUrl":"https://x/y.png"}],"total":1}""")
        }
        kotlinx.coroutines.runBlocking {
            val page = CommunityService(http).components("", 0, "")
            assertEquals("d", page.items.single().summary); assertEquals("https://x/y.png", page.items.single().previewImage)
        }
    }

    @Test fun feedPagesUntilAShortPageAndStopsOnRepeats() {
        val asked = mutableListOf<Int>()
        val feed = CommunityFeed(scope, 2) { _, offset -> asked += offset; CommunityPage(if (offset < 4) listOf(offset, offset + 1) else listOf(4), if (offset < 4) 2 else 1) }
        feed.load(""); feed.more(); feed.more(); feed.more()
        assertEquals(listOf(0, 2, 4), asked); assertEquals((0..4).toList(), feed.keys); assertTrue(feed.end)

        val stuck = CommunityFeed(scope, 2) { _, _ -> CommunityPage(listOf(1, 2), 2) }
        stuck.load(""); stuck.more()
        assertTrue(stuck.end)
    }

    @Test fun feedKeepsRowsWhenARefreshFailsButNotAcrossSearches() {
        var fail = false
        val feed = CommunityFeed(scope, 10) { _, _ -> if (fail) throw IOException("x"); CommunityPage(listOf(1), 1) }
        feed.load(""); fail = true
        feed.load("", force = true)
        assertEquals(listOf(1), feed.keys); assertNotNull(feed.error)
        feed.load("zebra")
        assertNull(feed.keys); assertNotNull(feed.error)
    }

    @Test fun likeRollsBackWhenTheRequestFails() {
        var fail = true
        val http = CommunityHttp { _, _, _, _ -> if (fail) throw ApiFailure(500, null, "nope"); JSONObject("""{"liked":true,"like_count":9}""") }
        val store = CommunityStore(http, scope)
        val post = store.put(CommunityPost(1, "a", likes = 3))
        var said = ""
        store.like(post) { said = it.message.orEmpty() }
        assertEquals("nope", said); assertEquals(3, store.posts[1]!!.likes); assertFalse(store.posts[1]!!.liked)
        fail = false
        store.like(post) {}
        assertEquals(9, store.posts[1]!!.likes); assertTrue(store.posts[1]!!.liked)
        assertEquals("community_post", http.lastBody!!.getString("content_type")); assertEquals("1", http.lastBody!!.getString("content_id"))
    }

    @Test fun mineListsOnlyOwnPosts() {
        val http = CommunityHttp { _, path, _, _ ->
            if (path == "/api/user/info") JSONObject("""{"id":5}""")
            else JSONArray("""[{"id":1,"user_id":5,"status":"published"},{"id":2,"user_id":6,"status":"published"}]""")
        }
        val store = CommunityStore(http, scope)
        store.postFeed.load("")
        assertEquals(emptyList<Long>(), store.visiblePosts(true)!!.map { it.id })
        store.loadMe()
        assertEquals(listOf(1L), store.visiblePosts(true)!!.map { it.id })
    }

    private fun publishHttp(existing: JSONObject?, failSave: Boolean = false) = CommunityHttp { method, path, _, body ->
        when {
            method == "GET" -> existing
            failSave -> throw ApiFailure(400, 1, "Title taken")
            path.endsWith("/unpublish") -> null
            else -> JSONObject("""{"id":3,"status":"published"}""").put("title", (body as JSONObject).getString("title"))
        }
    }

    @Test fun publishingSendsTheTrimmedFields() {
        val http = publishHttp(null)
        val form = CommunityPublishForm(CommunityService(http), scope)
        form.save()
        assertTrue(http.calls.isEmpty())
        form.choose("p1", "Atlas", "A map")
        assertEquals("Atlas", form.title); assertEquals("A map", form.summary)
        form.title = "  Atlas 2 "
        form.save()
        assertTrue(form.done)
        assertEquals(listOf("GET /api/community/projects/p1/post", "POST /api/community/posts"), http.calls)
        assertEquals("""["p1","Atlas 2","A map",true,false]""", http.lastBody!!.let {
            JSONArray(listOf(it.getString("project_id"), it.getString("title"), it.getString("summary"), it.getBoolean("publish"), it.has("cover_url"))).toString()
        })
    }

    @Test fun switchingVisibilityOffAlsoUnpublishes() {
        val http = publishHttp(JSONObject("""{"id":3,"title":"Old","status":"published"}"""))
        val form = CommunityPublishForm(CommunityService(http), scope)
        form.choose("p1", "Atlas", "")
        assertEquals("Old", form.title)
        form.visible = false
        form.save()
        assertEquals("POST /api/community/posts/3/unpublish", http.calls.last())
        assertEquals("draft", form.saved!!.status)
    }

    @Test fun aFailedSaveKeepsTheFormAndTheMessage() {
        val form = CommunityPublishForm(CommunityService(publishHttp(null, failSave = true)), scope)
        form.choose("p1", "Atlas", "")
        form.save()
        assertFalse(form.done); assertFalse(form.saving); assertEquals("Title taken", form.saveError!!.message); assertTrue(form.canSave)
    }

    @Test fun aFailedLookupBlocksSaving() {
        val form = CommunityPublishForm(CommunityService(CommunityHttp { _, _, _, _ -> throw IOException("down") }), scope)
        form.choose("p1", "Atlas", "")
        assertNotNull(form.checkError); assertFalse(form.canSave)
    }
}
