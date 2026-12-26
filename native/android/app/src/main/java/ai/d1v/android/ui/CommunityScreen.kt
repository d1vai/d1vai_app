package ai.d1v.android.ui

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.grid.*
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.*
import androidx.compose.material3.*
import androidx.compose.material3.pulltorefresh.PullToRefreshBox
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.*
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import ai.d1v.android.R
import ai.d1v.android.data.CommunityPost
import kotlinx.coroutines.delay

/** Routes: community */
@Composable internal fun CommunityRoutes(route: Route) {
    when (route.name) {
        "community/post" -> CommunityPostScreen(route.arg(0))
        "community/preview" -> CommunityPreviewScreen(route.arg(0))
        "community/component" -> CommunityComponentScreen(route.arg(0))
        "community/skill" -> CommunitySkillScreen(route.arg(0))
        "community/user" -> CommunityUserScreen(route.arg(0))
        "community/publish" -> CommunityPublishScreen(route.arg(0))
        else -> CommunityHome()
    }
}

/** Cards share one width rule, so a phone shows one column and a tablet two or three. */
internal val CommunityColumns = GridCells.Adaptive(272.dp)

@OptIn(ExperimentalMaterial3Api::class)
@Composable private fun CommunityHome() {
    val store = communityStore()
    val nav = LocalShell.current.nav
    val section = store.section
    val feed = when (section) {
        CommunitySection.Components -> store.componentFeed
        CommunitySection.Skills -> store.skillFeed
        else -> store.postFeed
    }
    val query = if (section == CommunitySection.Mine) "" else store.query.trim()
    LaunchedEffect(Unit) { store.loadMe() }
    LaunchedEffect(section, query, store.category) {
        if (query.isNotEmpty() && query != feed.shownQuery) delay(350)
        feed.load(query)
    }
    Column(Modifier.fillMaxSize()) {
        LargeTitle(stringResource(R.string.ui_community)) {
            when (section) {
                CommunitySection.Posts -> SortMenu(store)
                CommunitySection.Components -> CategoryMenu(store)
                CommunitySection.Mine -> IconAction(Icons.Rounded.Add, stringResource(R.string.community_share_project)) { nav.push("community/publish", "") }
                CommunitySection.Skills -> {}
            }
        }
        val refreshing = feed.loading && feed.keys != null
        PullToRefreshBox(isRefreshing = refreshing, onRefresh = { feed.load(query, force = true); store.loadMe() }, modifier = Modifier.fillMaxSize()) {
            Box(Modifier.fillMaxSize(), contentAlignment = Alignment.TopCenter) {
                val grid = remember(section) { LazyGridState() }
                LazyVerticalGrid(CommunityColumns, Modifier.widthIn(max = 1040.dp).fillMaxSize(), grid,
                    contentPadding = PaddingValues(start = Space.l, end = Space.l, bottom = Space.xl),
                    horizontalArrangement = Arrangement.spacedBy(Space.l), verticalArrangement = Arrangement.spacedBy(Space.l)) {
                    full("controls") { Controls(store) }
                    content(store, section, query)
                }
            }
        }
    }
}

private fun LazyGridScope.full(key: String, content: @Composable () -> Unit) =
    item(key, { GridItemSpan(maxLineSpan) }) { content() }

@Composable private fun Controls(store: CommunityStore) {
    Column(Modifier.fillMaxWidth(), horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(Space.m)) {
        SectionPicker(store.section, Modifier.widthIn(max = 560.dp)) { store.section = it; store.query = "" }
        if (store.section != CommunitySection.Mine) SearchField(store.query, { store.query = it }, stringResource(when (store.section) {
            CommunitySection.Components -> R.string.community_search_components
            CommunitySection.Skills -> R.string.community_search_skills
            else -> R.string.community_search_posts
        }), Modifier.widthIn(max = 560.dp))
    }
}

/** Like `Segmented`, with room shared by label length: four names do not fit four equal parts. */
@Composable private fun SectionPicker(selected: CommunitySection, modifier: Modifier = Modifier, select: (CommunitySection) -> Unit) {
    val c = MaterialTheme.colorScheme
    val options = listOf(
        CommunitySection.Posts to stringResource(R.string.community_posts),
        CommunitySection.Components to stringResource(R.string.community_components),
        CommunitySection.Skills to stringResource(R.string.community_skills),
        CommunitySection.Mine to stringResource(R.string.community_mine),
    )
    Row(modifier.fillMaxWidth().background(c.surfaceContainer, CircleShape).padding(3.dp)) {
        options.forEach { (id, label) ->
            val on = id == selected
            // A wide character takes about the room of two narrow ones.
            val width = label.fold(24) { sum, ch -> sum + if (ch.code > 0x2E7F) 18 else 10 }
            Surface(selected = on, onClick = { select(id) }, modifier = Modifier.weight(width.toFloat()).semantics { role = Role.RadioButton }, shape = CircleShape,
                color = if (on) if (LocalDark.current) c.surfaceContainerHighest else c.surfaceContainerLowest else Color.Transparent,
                contentColor = if (on) c.onSurface else c.onSurfaceVariant, shadowElevation = if (on && !LocalDark.current) 1.dp else 0.dp) {
                Text(label, Modifier.heightIn(min = 42.dp).wrapContentHeight().padding(horizontal = 2.dp),
                    style = MaterialTheme.typography.labelLarge.copy(fontSize = 13.sp), textAlign = TextAlign.Center, maxLines = 1, overflow = TextOverflow.Ellipsis)
            }
        }
    }
}

private fun LazyGridScope.content(store: CommunityStore, section: CommunitySection, query: String) {
    val feed = when (section) {
        CommunitySection.Components -> store.componentFeed
        CommunitySection.Skills -> store.skillFeed
        else -> store.postFeed
    }
    val mine = section == CommunitySection.Mine
    val posts = if (section == CommunitySection.Posts || mine) store.visiblePosts(mine) else null
    val keys = feed.keys
    val error = feed.error ?: store.meError.takeIf { mine && store.myId.isEmpty() }
    // Until the account is known, nothing can be said to be the user's own.
    val waiting = keys == null || mine && store.myId.isEmpty()
    val retry = { feed.load(query, force = true); store.loadMe() }
    if (waiting) {
        if (error != null) full("failed") { FailedState(failure(error), retry) }
        else items(4, key = { "skeleton$it" }) { CardSkeleton(section != CommunitySection.Skills) }
        return
    }
    if (error != null) full("stale") {
        Banner(stringResource(failure(error)), Tone.Danger, action = stringResource(R.string.ui_retry), onAction = { retry() })
    }
    val count = posts?.size ?: keys!!.size
    when (section) {
        CommunitySection.Posts, CommunitySection.Mine -> items(posts!!, key = { "post${it.id}" }) { PostItem(store, it) }
        CommunitySection.Components -> items(keys!!.filterIsInstance<String>(), key = { "component$it" }) { id ->
            val component = store.components[id] ?: return@items
            val context = LocalContext.current
            val shell = LocalShell.current
            CommunityComponentCard(component, { store.like(component) { shell.say(communityError(context, it)) } }) { shell.nav.push("community/component", id) }
        }
        CommunitySection.Skills -> items(keys!!.filterIsInstance<String>(), key = { "skill$it" }) { id ->
            val nav = LocalShell.current.nav
            store.skills[id]?.let { CommunitySkillCard(it) { nav.push("community/skill", id) } }
        }
    }
    when {
        feed.moreError != null -> full("moreError") {
            Banner(stringResource(failure(feed.moreError!!)), Tone.Danger, action = stringResource(R.string.ui_retry), onAction = feed::retryMore)
        }
        // Reaching this row asks for the next page.
        !feed.end && feed.error == null -> full("more${keys!!.size}") {
            LaunchedEffect(feed.loading, feed.loadingMore) { feed.more() }
            Progress()
        }
        count == 0 -> full("empty") { Empty(section, query) }
    }
}

@Composable private fun PostItem(store: CommunityStore, post: CommunityPost) {
    val context = LocalContext.current
    val shell = LocalShell.current
    CommunityPostCard(post, { store.like(post) { shell.say(communityError(context, it)) } }) { shell.nav.push("community/post", post.slug) }
}

@Composable private fun Empty(section: CommunitySection, query: String) {
    val nav = LocalShell.current.nav
    if (query.isNotEmpty()) {
        EmptyState(Icons.Rounded.SearchOff, stringResource(R.string.community_no_results, query), stringResource(R.string.community_no_results_detail))
        return
    }
    when (section) {
        CommunitySection.Posts -> EmptyState(Icons.Rounded.People, stringResource(R.string.community_no_posts), stringResource(R.string.community_no_posts_detail))
        CommunitySection.Components -> EmptyState(Icons.Rounded.Widgets, stringResource(R.string.community_no_components), stringResource(R.string.community_no_components_detail))
        CommunitySection.Skills -> EmptyState(Icons.Rounded.AutoFixHigh, stringResource(R.string.community_no_skills), stringResource(R.string.community_no_skills_detail))
        CommunitySection.Mine -> EmptyState(Icons.Rounded.IosShare, stringResource(R.string.community_nothing_shared), stringResource(R.string.community_nothing_shared_detail),
            action = stringResource(R.string.community_share_project)) { nav.push("community/publish", "") }
    }
}

@Composable private fun CardSkeleton(cover: Boolean) {
    val label = stringResource(R.string.ui_loading)
    Card(Modifier.clearAndSetSemantics { contentDescription = label }) {
        if (cover) Skeleton(Modifier.fillMaxWidth().aspectRatio(16f / 9f))
        Column(Modifier.padding(Space.l), verticalArrangement = Arrangement.spacedBy(10.dp)) {
            Skeleton(Modifier.fillMaxWidth(0.45f).height(16.dp))
            Skeleton(Modifier.fillMaxWidth().height(12.dp))
            Skeleton(Modifier.fillMaxWidth(0.7f).height(12.dp))
        }
    }
}

@Composable private fun SortMenu(store: CommunityStore) {
    var open by remember { mutableStateOf(false) }
    Box {
        IconAction(Icons.Rounded.SwapVert, stringResource(R.string.community_sort)) { open = true }
        DropdownMenu(open, { open = false }) {
            Choice(stringResource(R.string.community_newest), !store.mostLiked) { store.mostLiked = false; open = false }
            Choice(stringResource(R.string.community_most_liked), store.mostLiked) { store.mostLiked = true; open = false }
        }
    }
}

@Composable private fun CategoryMenu(store: CommunityStore) {
    var open by remember { mutableStateOf(false) }
    Box {
        IconAction(Icons.Rounded.FilterList, stringResource(R.string.community_category),
            tint = if (store.category.isEmpty()) MaterialTheme.colorScheme.onSurface else MaterialTheme.colorScheme.primary) { open = true }
        DropdownMenu(open, { open = false }) {
            (listOf("") + store.categories).forEach { category ->
                Choice(if (category.isEmpty()) stringResource(R.string.community_all_categories) else communityLabel(category), store.category == category) {
                    open = false
                    if (store.category != category) { store.category = category; store.componentFeed.invalidate() }
                }
            }
        }
    }
}

@Composable private fun Choice(text: String, chosen: Boolean, pick: () -> Unit) {
    DropdownMenuItem({ Text(text) }, pick, Modifier.semantics { selected = chosen },
        trailingIcon = { if (chosen) Icon(Icons.Rounded.Check, null, Modifier.size(18.dp)) else Spacer(Modifier.size(18.dp)) })
}
