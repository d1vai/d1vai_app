package ai.d1v.android.ui

import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.grid.*
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.Business
import androidx.compose.material.icons.rounded.Share
import androidx.compose.material3.*
import androidx.compose.material3.pulltorefresh.PullToRefreshBox
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.*
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import ai.d1v.android.R
import ai.d1v.android.data.*
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.async
import kotlinx.coroutines.coroutineScope
import java.text.NumberFormat

private data class Profile(val user: CommunityUser, val activity: CommunityActivity?, val posts: List<Long>)

/** What a profile can do without: its failure leaves that part out. */
private suspend fun <T> optional(block: suspend () -> T): T? =
    try { block() } catch (e: CancellationException) { throw e } catch (_: Exception) { null }

@OptIn(ExperimentalMaterial3Api::class)
@Composable internal fun CommunityUserScreen(slug: String) {
    val store = communityStore()
    val shell = LocalShell.current
    val context = LocalContext.current
    val profile = rememberLoadable(slug) {
        val user = store.service.user(slug)
        coroutineScope {
            val activity = async { optional { store.service.activity(slug) } }
            val posts = async { optional { store.service.posts("", 0, 100).items } }
            Profile(user, activity.await(), posts.await().orEmpty().filter { it.authorSlug == user.slug }.map { store.put(it).id })
        }
    }
    Page("@$slug", { shell.nav.pop() }, actions = {
        IconAction(Icons.Rounded.Share, stringResource(R.string.community_share)) { communityShare(context, CommunityLinks.user(slug), "@$slug") }
    }) {
        val value = profile.value
        PullToRefreshBox(isRefreshing = profile.loading && value != null, onRefresh = profile::reload, modifier = Modifier.fillMaxSize()) {
            when {
                value == null && profile.loading -> SkeletonRows(3)
                value == null -> FailedState(profile.error, profile::reload)
                else -> Box(Modifier.fillMaxSize(), contentAlignment = Alignment.TopCenter) {
                    val posts = value.posts.mapNotNull(store.posts::get).filter { it.published }
                    LazyVerticalGrid(CommunityColumns, Modifier.widthIn(max = 920.dp).fillMaxSize(),
                        contentPadding = PaddingValues(start = Space.l, end = Space.l, top = Space.s, bottom = Space.xxl),
                        horizontalArrangement = Arrangement.spacedBy(Space.l), verticalArrangement = Arrangement.spacedBy(Space.l)) {
                        if (profile.error != 0) item(span = { GridItemSpan(maxLineSpan) }) {
                            Banner(stringResource(profile.error), Tone.Danger, action = stringResource(R.string.ui_retry), onAction = profile::reload)
                        }
                        item(span = { GridItemSpan(maxLineSpan) }) { Header(value.user) }
                        value.activity?.takeIf { it.days.isNotEmpty() }?.let { activity ->
                            item(span = { GridItemSpan(maxLineSpan) }) { ActivityCard(activity) }
                        }
                        if (posts.isNotEmpty()) {
                            item(span = { GridItemSpan(maxLineSpan) }) {
                                Text(stringResource(R.string.community_shared_projects), Modifier.padding(top = Space.s).semantics { heading() },
                                    style = MaterialTheme.typography.titleMedium)
                            }
                            items(posts, key = { it.id }) { post ->
                                CommunityPostCard(post, { store.like(post) { shell.say(communityError(context, it)) } }) { shell.nav.push("community/post", post.slug) }
                            }
                        }
                    }
                }
            }
        }
    }
}

@Composable private fun Header(user: CommunityUser) {
    val open = rememberLinkOpener()
    val shell = LocalShell.current
    val noBrowser = stringResource(R.string.ui_error_browser)
    Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(Space.l)) {
        CommunityAvatar(user.picture, user.slug, 76.dp)
        Column(Modifier.weight(1f)) {
            Text("@${user.slug}", Modifier.semantics { heading() }, style = MaterialTheme.typography.headlineSmall, maxLines = 1, overflow = TextOverflow.Ellipsis)
            if (user.company.isNotBlank()) Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                Icon(Icons.Rounded.Business, null, Modifier.size(16.dp), tint = MaterialTheme.colorScheme.onSurfaceVariant)
                Text(user.company, style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
            }
            user.website?.let { site ->
                Text(CommunityLinks.host(site), Modifier.clip(MaterialTheme.shapes.extraSmall)
                    .clickable(role = Role.Button) { if (!open(site)) shell.say(noBrowser) }.heightIn(min = 36.dp).wrapContentHeight(),
                    style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.primary, maxLines = 1, overflow = TextOverflow.Ellipsis)
            }
        }
    }
}

@Composable private fun ActivityCard(activity: CommunityActivity) {
    val numbers = NumberFormat.getIntegerInstance()
    val summary = stringResource(R.string.community_activity_summary, numbers.format(activity.total), numbers.format(activity.activeDays))
    Card {
        Column(Modifier.padding(Space.l), verticalArrangement = Arrangement.spacedBy(Space.m)) {
            Column(verticalArrangement = Arrangement.spacedBy(Space.xs)) {
                Text(stringResource(R.string.community_activity), Modifier.semantics { heading() }, style = MaterialTheme.typography.titleMedium)
                Text(summary, style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
            }
            CommunityHeatmap(activity, summary)
        }
    }
}
