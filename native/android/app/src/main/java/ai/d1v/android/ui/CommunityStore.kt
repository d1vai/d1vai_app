package ai.d1v.android.ui

import androidx.compose.runtime.*
import ai.d1v.android.data.*
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.launch

internal enum class CommunitySection { Posts, Components, Skills, Mine }

/** A list that grows as its end comes into view. Old rows stay while a new first page is read. */
@Stable internal class CommunityFeed<K>(
    private val scope: CoroutineScope, private val pageSize: Int,
    private val fetch: suspend (query: String, offset: Int) -> CommunityPage<K>,
) {
    var keys by mutableStateOf<List<K>?>(null); private set
    var loading by mutableStateOf(false); private set
    var loadingMore by mutableStateOf(false); private set
    var error by mutableStateOf<Exception?>(null); private set
    var moreError by mutableStateOf<Exception?>(null); private set
    var end by mutableStateOf(false); private set
    /** The search the rows on screen belong to. */
    var shownQuery by mutableStateOf(""); private set
    private var wanted: String? = null
    private var offset = 0
    private var job: Job? = null

    fun load(query: String, force: Boolean = false) {
        if (!force && query == wanted && (loading || keys != null && error == null)) return
        wanted = query
        job?.cancel()
        loading = true; loadingMore = false; error = null; moreError = null
        job = scope.launch {
            try {
                val page = fetch(query, 0)
                keys = page.items.distinct(); offset = page.received; end = page.received < pageSize; shownQuery = query
            } catch (e: CancellationException) { throw e } catch (e: Exception) {
                // Rows of another search would pass for results of this one.
                if (query != shownQuery) keys = null
                error = e
            }
            loading = false
        }
    }

    fun more() {
        val have = keys ?: return
        val query = wanted ?: return
        if (end || loading || loadingMore || error != null || moreError != null) return
        loadingMore = true
        job = scope.launch {
            try {
                val page = fetch(query, offset)
                val grown = (have + page.items).distinct()
                offset += page.received
                // A server that ignores the offset would otherwise be asked forever.
                end = page.received < pageSize || grown.size == have.size
                keys = grown
            } catch (e: CancellationException) { throw e } catch (e: Exception) { moreError = e }
            loadingMore = false
        }
    }

    fun retryMore() { moreError = null; more() }
    fun invalidate() { wanted = null }
}

/** What the community screens of one account share, so a like shows up everywhere. */
@Stable internal class CommunityStore(val api: AccountHttp, val scope: CoroutineScope) {
    val service = CommunityService(api)
    val posts = mutableStateMapOf<Long, CommunityPost>()
    val components = mutableStateMapOf<String, CommunityComponent>()
    val skills = mutableStateMapOf<String, CommunitySkill>()

    var section by mutableStateOf(CommunitySection.Posts)
    var query by mutableStateOf("")
    var category by mutableStateOf("")
    var mostLiked by mutableStateOf(false)
    /** Kept apart from the list, which shrinks to one category once it is chosen. */
    var categories by mutableStateOf(emptyList<String>()); private set
    var myId by mutableStateOf(""); private set

    val postFeed = CommunityFeed(scope, CommunityService.POSTS_PAGE) { query, offset ->
        service.posts(query, offset).let { page -> CommunityPage(page.items.map { put(it).id }, page.received) }
    }
    val componentFeed = CommunityFeed(scope, CommunityService.COMPONENTS_PAGE) { query, offset ->
        service.components(query, offset, category).let { page ->
            page.items.forEach { components[it.id] = it }
            categories = (categories + page.items.map { it.category }.filter(String::isNotBlank)).distinct().sorted()
            CommunityPage(page.items.map { it.id }, page.received)
        }
    }
    val skillFeed = CommunityFeed(scope, CommunityService.SKILLS_PAGE) { query, offset ->
        service.skills(query, offset).let { page ->
            page.items.forEach { skills[it.id] = it }
            CommunityPage(page.items.map { it.id }, page.received)
        }
    }

    fun put(post: CommunityPost): CommunityPost = post.over(posts[post.id]).also { posts[it.id] = it }
    fun post(slug: String): CommunityPost? = posts.values.firstOrNull { it.slug == slug }

    fun visiblePosts(mine: Boolean): List<CommunityPost>? {
        val list = postFeed.keys?.mapNotNull(posts::get)?.filter { if (mine) myId.isNotEmpty() && it.userId == myId else it.published }
        return if (mostLiked) list?.sortedWith(compareByDescending<CommunityPost> { it.likes }.thenByDescending { it.id }) else list
    }

    private var meJob: Job? = null
    fun loadMe() {
        if (myId.isNotEmpty() || meJob?.isActive == true) return
        meError = null
        meJob = scope.launch {
            try { myId = service.myUserId() } catch (e: CancellationException) { throw e } catch (e: Exception) { meError = e }
        }
    }
    var meError by mutableStateOf<Exception?>(null); private set

    private val liking = mutableSetOf<String>()

    /** Shows the new state at once and puts the old one back when the request fails. */
    fun like(post: CommunityPost, failed: (Exception) -> Unit) {
        val before = posts[post.id] ?: put(post)
        toggle("post/${post.id}", failed, before.liked, before.likes, { service.likePost(post.id) }) { liked, likes ->
            posts[post.id]?.let { posts[post.id] = it.copy(liked = liked, likes = likes) }
        }
    }

    fun like(component: CommunityComponent, failed: (Exception) -> Unit) {
        val before = components[component.id] ?: component.also { components[it.id] = it }
        toggle("component/${component.id}", failed, before.liked, before.likes, { service.likeComponent(component.id) }) { liked, likes ->
            components[component.id]?.let { components[it.id] = it.copy(liked = liked, likes = likes) }
        }
    }

    private fun toggle(key: String, failed: (Exception) -> Unit, liked: Boolean, likes: Int, send: suspend () -> CommunityLike, set: (Boolean, Int) -> Unit) {
        if (!liking.add(key)) return
        val next = (likes + if (liked) -1 else 1).coerceAtLeast(0)
        set(!liked, next)
        scope.launch {
            try {
                val reply = send()
                set(reply.liked, reply.count ?: next)
            } catch (e: CancellationException) {
                set(liked, likes); throw e
            } catch (e: Exception) {
                set(liked, likes); failed(e)
            } finally {
                liking.remove(key)
            }
        }
    }

    suspend fun setPublished(post: CommunityPost, published: Boolean) {
        service.setPublished(post.id, published)
        posts[post.id] = (posts[post.id] ?: post).copy(status = if (published) "published" else "draft")
    }

    companion object {
        private var shared: CommunityStore? = null
        /** One store per signed-in account: switching accounts hands the screens a new `api`. */
        fun of(api: AccountHttp): CommunityStore = shared?.takeIf { it.api === api }
            ?: CommunityStore(api, CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)).also { shared = it }
    }
}

@Composable internal fun communityStore(): CommunityStore {
    val api = LocalShell.current.api
    return remember(api) { CommunityStore.of(api) }
}
