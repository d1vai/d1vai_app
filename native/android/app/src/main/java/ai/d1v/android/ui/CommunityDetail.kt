package ai.d1v.android.ui

import android.annotation.SuppressLint
import android.graphics.Bitmap
import android.webkit.*
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.OpenInNew
import androidx.compose.material.icons.rounded.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.platform.LocalClipboardManager
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.*
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.viewinterop.AndroidView
import ai.d1v.android.R
import ai.d1v.android.data.*
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.launch
import java.time.ZoneId
import java.time.format.DateTimeFormatter
import java.time.format.FormatStyle

/** A scrolling column that stays at reading width. */
@Composable internal fun CommunityColumn(content: @Composable ColumnScope.() -> Unit) {
    Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState()), horizontalAlignment = Alignment.CenterHorizontally) {
        Column(Modifier.widthIn(max = Space.readable).fillMaxWidth().padding(start = Space.l, end = Space.l, top = Space.s, bottom = Space.xxl),
            verticalArrangement = Arrangement.spacedBy(Space.l), content = content)
    }
}

/** Opens a web link and says so when no app can. */
@Composable private fun rememberCommunityOpener(): (String) -> Unit {
    val open = rememberLinkOpener()
    val shell = LocalShell.current
    val failed = stringResource(R.string.ui_error_browser)
    return { url -> if (!open(url)) shell.say(failed) }
}

@Composable internal fun CommunityPostScreen(slug: String) {
    val store = communityStore()
    val shell = LocalShell.current
    val context = LocalContext.current
    val detail = rememberLoadable(slug) { store.put(store.service.post(slug)) }
    LaunchedEffect(Unit) { store.loadMe() }
    // The list's copy shows at once, and stays when the server no longer serves an unpublished post.
    val post = store.post(slug)
    val mine = post != null && store.myId.isNotEmpty() && post.userId == store.myId
    var menu by remember { mutableStateOf(false) }
    var ask by remember { mutableStateOf<Boolean?>(null) }
    var busy by remember { mutableStateOf(false) }
    var problem by remember { mutableStateOf<String?>(null) }
    val publishedText = stringResource(R.string.community_published)
    val unpublishedText = stringResource(R.string.community_unpublished)

    Page(post?.title ?: stringResource(R.string.community_post), { shell.nav.pop() }, actions = {
        if (post != null && post.published) IconAction(Icons.Rounded.Share, stringResource(R.string.community_share)) { communityShare(context, post.shareUrl, post.title) }
        if (mine && post != null) Box {
            if (busy) Box(Modifier.size(48.dp), contentAlignment = Alignment.Center) { CircularProgressIndicator(Modifier.size(20.dp), strokeWidth = 2.dp) }
            else IconAction(Icons.Rounded.MoreVert, stringResource(R.string.community_more)) { menu = true }
            DropdownMenu(menu, { menu = false }) {
                post.projectId?.let { project ->
                    DropdownMenuItem({ Text(stringResource(R.string.community_edit_post)) }, { menu = false; shell.nav.push("community/publish", project) },
                        leadingIcon = { Icon(Icons.Rounded.Edit, null) })
                }
                DropdownMenuItem({ Text(stringResource(if (post.published) R.string.community_unpublish else R.string.community_publish)) },
                    { menu = false; ask = !post.published },
                    leadingIcon = { Icon(if (post.published) Icons.Rounded.VisibilityOff else Icons.Rounded.Visibility, null) })
            }
        }
    }) {
        if (post == null) {
            if (detail.error != 0 && !detail.loading) FailedState(detail.error, detail::reload) else SkeletonRows(3)
        } else CommunityColumn {
            problem?.let { Banner(it, Tone.Danger) }
            if (detail.error != 0 && post.published) Banner(stringResource(detail.error), Tone.Danger, action = stringResource(R.string.ui_retry), onAction = detail::reload)
            if (!post.published && post.status.isNotEmpty()) Banner(stringResource(R.string.community_draft_notice), Tone.Info)
            PostBody(store, post)
        }
    }
    ask?.let { publish ->
        Confirm(
            stringResource(if (publish) R.string.community_publish_title else R.string.community_unpublish_title),
            stringResource(if (publish) R.string.community_publish_message else R.string.community_unpublish_message, post?.title.orEmpty()),
            stringResource(if (publish) R.string.community_publish else R.string.community_unpublish), danger = !publish,
            close = { ask = null },
        ) {
            ask = null
            val target = post ?: return@Confirm
            if (busy) return@Confirm
            busy = true; problem = null
            store.scope.launch {
                try {
                    store.setPublished(target, publish)
                    shell.say(if (publish) publishedText else unpublishedText)
                } catch (e: CancellationException) { throw e } catch (e: Exception) { problem = communityError(context, e) }
                busy = false
            }
        }
    }
}

@Composable private fun ColumnScope.PostBody(store: CommunityStore, post: CommunityPost) {
    val shell = LocalShell.current
    val context = LocalContext.current
    val open = rememberCommunityOpener()
    val live = CommunityLinks.web(post.embedUrl)
    CommunityCover(post.coverUrl, post.slug, Modifier.clip(MaterialTheme.shapes.medium))
    Column(verticalArrangement = Arrangement.spacedBy(Space.xs)) {
        Text(post.title, Modifier.semantics { heading() }, style = MaterialTheme.typography.headlineMedium)
        AuthorRow(post)
    }
    Row(horizontalArrangement = Arrangement.spacedBy(Space.m), verticalAlignment = Alignment.CenterVertically) {
        CommunityLikeButton(post.likes, post.liked, filled = true) { store.like(post) { shell.say(communityError(context, it)) } }
        if (live != null) PrimaryButton(stringResource(R.string.community_open_live), Modifier.weight(1f, fill = false).widthIn(min = 200.dp),
            icon = Icons.AutoMirrored.Rounded.OpenInNew) { open(live) }
    }
    if (post.tags.isNotEmpty()) CommunityTags(post.tags)
    if (post.summary.isNotBlank()) MarkdownText(post.summary)
    if (post.content.isNotBlank() && post.content != post.summary) {
        HorizontalDivider(color = MaterialTheme.colorScheme.outlineVariant)
        MarkdownText(post.content)
    }
    CommunityLinks.secure(post.embedUrl)?.let { url ->
        Column(verticalArrangement = Arrangement.spacedBy(Space.s)) {
            SectionLabel(R.string.community_live_preview)
            Card {
                ListRow(CommunityLinks.host(url), icon = Icons.Rounded.Language) { shell.nav.push("community/preview", post.slug) }
            }
        }
    }
}

@Composable private fun AuthorRow(post: CommunityPost) {
    val nav = LocalShell.current.nav
    val locale = LocalConfiguration.current.locales[0]
    val date = post.date?.let { DateTimeFormatter.ofLocalizedDate(FormatStyle.MEDIUM).withLocale(locale).withZone(ZoneId.systemDefault()).format(it) }
    val hint = stringResource(R.string.community_open_author)
    Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(Space.s)) {
        if (post.authorName.isNotEmpty()) Row(
            Modifier.clip(MaterialTheme.shapes.small)
                .then(if (post.authorSlug.isNotEmpty()) Modifier.clickable(onClickLabel = hint, role = Role.Button) { nav.push("community/user", post.authorSlug) } else Modifier)
                .heightIn(min = 48.dp).padding(end = Space.xs),
            verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(Space.s),
        ) {
            CommunityAvatar(post.authorPicture, post.authorName, 28.dp)
            Text(post.authorName, style = MaterialTheme.typography.titleSmall, maxLines = 1, overflow = TextOverflow.Ellipsis)
        }
        if (date != null) Text("· $date", style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.onSurfaceVariant, maxLines = 1)
    }
}

// ---- Web preview ---------------------------------------------------------------------------

/** Drawn instead of the web view when set: the demo app fetches no pages. */
internal var communityDemoPreview: (@Composable (title: String, subtitle: String) -> Unit)? = null

/**
 * A page of someone else's making: https only, no access to files or content providers, no bridge
 * into the app, no third-party cookies.
 */
@SuppressLint("SetJavaScriptEnabled")
@Composable internal fun CommunityWebPreview(url: String, title: String, subtitle: String, modifier: Modifier = Modifier) {
    communityDemoPreview?.let { demo -> Box(modifier) { demo(title, subtitle) }; return }
    val safe = CommunityLinks.secure(url)
    var loading by remember(url) { mutableStateOf(true) }
    var failed by remember(url) { mutableStateOf(safe == null) }
    var attempt by remember(url) { mutableIntStateOf(0) }
    Box(modifier, contentAlignment = Alignment.Center) {
        if (safe != null && !failed) key(safe, attempt) {
            AndroidView(modifier = Modifier.fillMaxSize(), factory = { context ->
                WebView(context).apply {
                    layoutParams = android.view.ViewGroup.LayoutParams(-1, -1)
                    settings.apply {
                        javaScriptEnabled = true
                        domStorageEnabled = true
                        allowFileAccess = false
                        allowContentAccess = false
                        mixedContentMode = WebSettings.MIXED_CONTENT_NEVER_ALLOW
                        useWideViewPort = true
                        loadWithOverviewMode = true
                    }
                    CookieManager.getInstance().setAcceptThirdPartyCookies(this, false)
                    webViewClient = object : WebViewClient() {
                        override fun shouldOverrideUrlLoading(view: WebView, request: WebResourceRequest) =
                            CommunityLinks.secure(request.url.toString()) == null
                        override fun onPageStarted(view: WebView, url: String, favicon: Bitmap?) { loading = true }
                        override fun onPageFinished(view: WebView, url: String) { loading = false }
                        override fun onReceivedError(view: WebView, request: WebResourceRequest, error: WebResourceError) {
                            if (request.isForMainFrame) failed = true
                        }
                        override fun onRenderProcessGone(view: WebView, detail: RenderProcessGoneDetail): Boolean { failed = true; return true }
                    }
                    loadUrl(safe)
                }
            }, onRelease = { it.destroy() })
        }
        if (failed) EmptyState(Icons.Rounded.VisibilityOff, stringResource(R.string.community_preview_unavailable),
            stringResource(R.string.community_preview_unavailable_detail), action = safe?.let { stringResource(R.string.ui_retry) }) {
            failed = false; loading = true; attempt++
        } else if (loading) CircularProgressIndicator(Modifier.size(28.dp), strokeWidth = 2.5.dp)
    }
}

@Composable internal fun CommunityPreviewScreen(slug: String) {
    val store = communityStore()
    val nav = LocalShell.current.nav
    val open = rememberCommunityOpener()
    val detail = rememberLoadable(slug) { store.put(store.service.post(slug)) }
    val post = store.post(slug)
    val url = post?.embedUrl
    Page(post?.title ?: stringResource(R.string.community_live_preview), { nav.pop() }, url?.let(CommunityLinks::host), actions = {
        if (url != null) IconAction(Icons.AutoMirrored.Rounded.OpenInNew, stringResource(R.string.community_open_browser)) { open(url) }
    }) {
        when {
            url != null -> CommunityWebPreview(url, post.title, post.summary, Modifier.fillMaxSize())
            detail.error != 0 -> FailedState(detail.error, detail::reload)
            detail.loading -> Progress()
            else -> EmptyState(Icons.Rounded.VisibilityOff, stringResource(R.string.community_preview_unavailable))
        }
    }
}

// ---- Component -----------------------------------------------------------------------------

@Composable internal fun CommunityComponentScreen(id: String) {
    val store = communityStore()
    val shell = LocalShell.current
    val context = LocalContext.current
    val open = rememberCommunityOpener()
    // There is no endpoint for one component: after a restart it is found in the list again.
    val lookup = rememberLoadable(id) {
        store.components[id] ?: store.service.components("", 0, "", 100).items.firstOrNull { it.id == id }
            .also { found -> if (found != null) store.components[id] = found }
        true
    }
    val component = store.components[id]
    Page(component?.title ?: stringResource(R.string.community_components), { shell.nav.pop() }, actions = {
        if (component != null) {
            IconAction(Icons.Rounded.Share, stringResource(R.string.community_share)) { communityShare(context, component.previewUrl, component.title) }
            IconAction(Icons.AutoMirrored.Rounded.OpenInNew, stringResource(R.string.community_open_browser)) { open(component.previewUrl) }
        }
    }) {
        if (component == null) when {
            lookup.error != 0 -> FailedState(lookup.error, lookup::reload)
            lookup.loading -> Progress()
            else -> EmptyState(Icons.Rounded.Widgets, stringResource(R.string.community_not_found))
        } else BoxWithConstraints(Modifier.fillMaxSize()) {
            val panel = maxHeight * 0.55f
            Column(Modifier.fillMaxSize()) {
                CommunityWebPreview(component.previewUrl, component.title, component.summary, Modifier.weight(1f).fillMaxWidth())
                Surface(Modifier.fillMaxWidth(), shape = androidx.compose.foundation.shape.RoundedCornerShape(topStart = 22.dp, topEnd = 22.dp),
                    color = MaterialTheme.colorScheme.surfaceContainerLowest) {
                    Column(Modifier.heightIn(max = panel).verticalScroll(rememberScrollState()), horizontalAlignment = Alignment.CenterHorizontally) {
                        Column(Modifier.widthIn(max = Space.readable).fillMaxWidth().padding(Space.l), verticalArrangement = Arrangement.spacedBy(Space.m)) {
                            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(Space.m)) {
                                Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(Space.xs)) {
                                    Text(component.title, Modifier.semantics { heading() }, style = MaterialTheme.typography.titleLarge)
                                    if (component.category.isNotBlank()) StatusPill(communityLabel(component.category))
                                }
                                CommunityLikeButton(component.likes, component.liked, filled = true) {
                                    store.like(component) { shell.say(communityError(context, it)) }
                                }
                            }
                            if (component.summary.isNotBlank()) SelectionContainer {
                                Text(component.summary, style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
                            }
                            val install = component.installCommand
                            if (install != null) CodeCard(install, stringResource(R.string.community_dependencies))
                            else if (component.dependencies.isNotEmpty()) Text(
                                stringResource(R.string.community_dependencies) + ": " + component.dependencies.joinToString(", "),
                                style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                        }
                    }
                }
            }
        }
    }
}

// ---- Skill ---------------------------------------------------------------------------------

@Composable internal fun CommunitySkillScreen(id: String) {
    val store = communityStore()
    val shell = LocalShell.current
    val context = LocalContext.current
    val open = rememberCommunityOpener()
    val clipboard = LocalClipboardManager.current
    val copied = stringResource(R.string.ui_copied)
    val lookup = rememberLoadable(id) {
        store.skills[id] ?: store.service.skills("", 0, 100).items.firstOrNull { it.id == id }
            .also { found -> if (found != null) store.skills[id] = found }
        true
    }
    val skill = store.skills[id]
    Page(skill?.name ?: stringResource(R.string.community_skills), { shell.nav.pop() }, actions = {
        skill?.sourceUrl?.let { url -> IconAction(Icons.Rounded.Share, stringResource(R.string.community_share)) { communityShare(context, url, skill.name) } }
    }) {
        if (skill == null) when {
            lookup.error != 0 -> FailedState(lookup.error, lookup::reload)
            lookup.loading -> SkeletonRows(3)
            else -> EmptyState(Icons.Rounded.AutoFixHigh, stringResource(R.string.community_not_found))
        } else CommunityColumn {
            Card {
                Column(Modifier.padding(Space.l), verticalArrangement = Arrangement.spacedBy(Space.m)) {
                    Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(Space.m)) {
                        EmojiAvatar(null, 52.dp, Icons.Rounded.AutoFixHigh)
                        Column(Modifier.weight(1f)) {
                            Text(skill.name, Modifier.semantics { heading() }, style = MaterialTheme.typography.titleLarge)
                            if (skill.publisher.isNotBlank()) Text(stringResource(R.string.community_by, skill.publisher),
                                style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
                        }
                    }
                    SelectionContainer { Text(skill.summary, style = MaterialTheme.typography.bodyLarge) }
                }
            }
            if (skill.category.isNotBlank() || skill.version.isNotBlank() || skill.risk.isNotBlank()) Column(verticalArrangement = Arrangement.spacedBy(Space.s)) {
                SectionLabel(R.string.community_details)
                Card {
                    if (skill.category.isNotBlank()) ListRow(stringResource(R.string.community_category), value = communityLabel(skill.category))
                    if (skill.version.isNotBlank()) { RowDivider(); ListRow(stringResource(R.string.community_version), value = skill.version) }
                    if (skill.risk.isNotBlank()) { RowDivider(); ListRow(stringResource(R.string.community_security), trailing = { CommunityRisk(skill.risk) }) }
                }
            }
            if (skill.tags.isNotEmpty()) Column(verticalArrangement = Arrangement.spacedBy(Space.s)) {
                SectionLabel(R.string.community_tags)
                CommunityTags(skill.tags)
            }
            Column(verticalArrangement = Arrangement.spacedBy(Space.s)) {
                Card {
                    skill.sourceUrl?.let { url ->
                        ListRow(stringResource(R.string.community_view_source), icon = Icons.Rounded.Code) { open(url) }
                        RowDivider(IconRowInset)
                    }
                    ListRow(stringResource(R.string.community_copy_skill), subtitle = skill.slug, icon = Icons.Rounded.ContentCopy, trailing = {}) {
                        clipboard.setText(AnnotatedString(skill.slug)); shell.say(copied)
                    }
                }
                Text(stringResource(R.string.community_skill_hint), Modifier.padding(horizontal = Space.xs),
                    style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
            }
        }
    }
}
