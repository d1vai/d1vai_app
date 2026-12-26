package ai.d1v.android.ui

import android.annotation.SuppressLint
import android.graphics.Bitmap
import android.net.Uri
import android.view.ViewGroup
import android.webkit.WebResourceError
import android.webkit.WebResourceRequest
import android.webkit.WebSettings
import android.webkit.WebView
import android.webkit.WebViewClient
import androidx.activity.compose.BackHandler
import androidx.annotation.StringRes
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.*
import androidx.compose.material.icons.rounded.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clipToBounds
import androidx.compose.ui.platform.LocalClipboardManager
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.viewinterop.AndroidView
import ai.d1v.android.R

/** Viewport widths for checking a responsive layout. */
private enum class PreviewWidth(val points: Dp?, @StringRes val title: Int) {
    Phone(390.dp, R.string.chat_phone), Tablet(820.dp, R.string.chat_tablet), Desktop(null, R.string.chat_desktop)
}

/** The deployed preview with a read-only address bar. */
@Composable internal fun ChatPreview(url: String?, loading: Boolean, @StringRes error: Int, retry: () -> Unit, revision: String?,
    canAsk: Boolean, modifier: Modifier = Modifier, ask: (String) -> Unit) {
    if (url == null) {
        Box(modifier, contentAlignment = Alignment.Center) {
            val prompt = stringResource(R.string.chat_deploy_prompt)
            when {
                loading -> Progress()
                error != 0 -> FailedState(error, retry)
                else -> EmptyState(Icons.Outlined.Explore, stringResource(R.string.chat_no_preview), stringResource(R.string.chat_no_preview_body),
                    action = if (canAsk) stringResource(R.string.chat_ask_deploy) else null) { ask(prompt) }
            }
        }
        return
    }
    val context = LocalContext.current
    val open = rememberLinkOpener()
    val clipboard = LocalClipboardManager.current
    val shell = LocalShell.current
    var pageLoading by remember { mutableStateOf(true) }
    var failure by remember { mutableStateOf<String?>(null) }
    var canGoBack by remember { mutableStateOf(false) }
    var width by rememberSaveable { mutableStateOf(PreviewWidth.Desktop) }
    val web = remember(context) {
        previewWebView(context, onStart = { pageLoading = true; failure = null }, onFinish = { pageLoading = false; canGoBack = it },
            onFail = { failure = it; pageLoading = false })
    }
    DisposableEffect(web) { onDispose { web.stopLoading(); web.destroy() } }
    LaunchedEffect(web, url, revision) { failure = null; web.loadUrl(url) }
    BackHandler(canGoBack) { web.goBack() }

    BoxWithConstraints(modifier) {
        val available = maxWidth
        val c = MaterialTheme.colorScheme
        Column(Modifier.fillMaxSize()) {
            Row(Modifier.fillMaxWidth().padding(start = Space.m, end = Space.xs, top = 2.dp, bottom = 2.dp), verticalAlignment = Alignment.CenterVertically) {
                Row(Modifier.weight(1f).background(c.surfaceContainer, CircleShape).height(36.dp).padding(horizontal = Space.m),
                    verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(Space.s, Alignment.CenterHorizontally)) {
                    if (pageLoading) CircularProgressIndicator(Modifier.size(12.dp), strokeWidth = 1.5.dp)
                    else Icon(Icons.Rounded.Lock, null, Modifier.size(12.dp), tint = c.onSurfaceVariant)
                    val parsed = Uri.parse(url)
                    Text(parsed.host.orEmpty() + parsed.path.orEmpty().takeUnless { it == "/" }.orEmpty(), style = MaterialTheme.typography.bodyMedium,
                        maxLines = 1, overflow = TextOverflow.Ellipsis)
                }
                if (available >= 560.dp) PreviewWidth.entries.forEach { option ->
                    val icon = when (option) {
                        PreviewWidth.Phone -> Icons.Outlined.PhoneAndroid
                        PreviewWidth.Tablet -> Icons.Outlined.TabletAndroid
                        PreviewWidth.Desktop -> Icons.Outlined.DesktopWindows
                    }
                    IconAction(icon, stringResource(option.title), tint = if (width == option) c.primary else c.onSurfaceVariant) { width = option }
                }
                IconAction(Icons.Rounded.Refresh, stringResource(R.string.chat_reload)) { failure = null; web.reload() }
                Box {
                    var menu by remember { mutableStateOf(false) }
                    IconAction(Icons.Rounded.MoreVert, stringResource(R.string.chat_more)) { menu = true }
                    val copied = stringResource(R.string.ui_copied)
                    DropdownMenu(menu, { menu = false }, containerColor = c.surfaceContainerLowest) {
                        DropdownMenuItem({ Text(stringResource(R.string.chat_open_browser)) }, { menu = false; open(web.url ?: url) },
                            leadingIcon = { Icon(Icons.Rounded.OpenInBrowser, null) })
                        DropdownMenuItem({ Text(stringResource(R.string.chat_copy_link)) }, {
                            menu = false; clipboard.setText(AnnotatedString(url)); shell.say(copied)
                        }, leadingIcon = { Icon(Icons.Rounded.Link, null) })
                    }
                }
            }
            HorizontalDivider(color = c.outlineVariant)
            Box(Modifier.weight(1f).fillMaxWidth().background(c.background).clipToBounds(), contentAlignment = Alignment.TopCenter) {
                val target = width.points?.takeIf { it < available }
                AndroidView({ web }, (if (target != null) Modifier.width(target) else Modifier.fillMaxWidth()).fillMaxHeight())
                failure?.let {
                    Box(Modifier.fillMaxSize().background(c.background), contentAlignment = Alignment.Center) {
                        EmptyState(Icons.Rounded.CloudOff, stringResource(R.string.chat_preview_failed), it,
                            action = stringResource(R.string.ui_retry)) { failure = null; web.loadUrl(url) }
                    }
                }
            }
        }
    }
}

/** A page of the user's own project: it may run scripts, and gets no files, no bridge and no plain http. */
@SuppressLint("SetJavaScriptEnabled")
private fun previewWebView(context: android.content.Context, onStart: () -> Unit, onFinish: (Boolean) -> Unit, onFail: (String) -> Unit) =
    WebView(context).apply {
        layoutParams = ViewGroup.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT)
        settings.javaScriptEnabled = true
        settings.domStorageEnabled = true
        settings.allowFileAccess = false
        settings.allowContentAccess = false
        settings.mixedContentMode = WebSettings.MIXED_CONTENT_NEVER_ALLOW
        settings.useWideViewPort = true
        webViewClient = object : WebViewClient() {
            override fun shouldOverrideUrlLoading(view: WebView, request: WebResourceRequest) = request.url.scheme?.lowercase() != "https"
            override fun onPageStarted(view: WebView, url: String?, favicon: Bitmap?) = onStart()
            override fun onPageFinished(view: WebView, url: String?) = onFinish(view.canGoBack())
            override fun onReceivedError(view: WebView, request: WebResourceRequest, error: WebResourceError) {
                if (request.isForMainFrame) onFail(error.description?.toString().orEmpty())
            }
        }
    }
