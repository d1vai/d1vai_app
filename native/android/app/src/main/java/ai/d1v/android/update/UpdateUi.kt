package ai.d1v.android.update

import android.content.Context
import android.content.Intent
import android.net.Uri
import android.provider.Settings
import androidx.activity.compose.BackHandler
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.NewReleases
import androidx.compose.material.icons.outlined.SystemUpdate
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalWindowInfo
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextDirection
import androidx.compose.ui.unit.dp
import androidx.core.content.FileProvider
import ai.d1v.android.R
import ai.d1v.android.ui.*
import java.io.File

/** Null where the app does not update itself: tests and the demo, unless they give their own. */
internal val LocalUpdates = staticCompositionLocalOf<UpdateCenter?> { null }

private fun canInstall(context: Context) = context.packageManager.canRequestPackageInstalls()

private fun openInstaller(context: Context, file: File): Boolean = runCatching {
    val uri = FileProvider.getUriForFile(context, "${context.packageName}.updates", file)
    context.startActivity(Intent(Intent.ACTION_VIEW).setDataAndType(uri, "application/vnd.android.package-archive")
        .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_ACTIVITY_NEW_TASK))
}.isSuccess

/**
 * Around the whole app. A required update replaces everything, signed in or not; this is also where
 * the system installer and the permission for it are opened.
 */
@Composable internal fun UpdateGate(content: @Composable () -> Unit) {
    val updates = LocalUpdates.current ?: return content()
    val context = LocalContext.current
    val settings = rememberLauncherForActivityResult(ActivityResultContracts.StartActivityForResult()) {
        updates.permissionResult(canInstall(context))
    }
    val openSettings = {
        val own = Uri.fromParts("package", context.packageName, null)
        if (runCatching { settings.launch(Intent(Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES, own)) }.isFailure) updates.dismissPermission()
    }
    updates.installer?.let { file -> LaunchedEffect(file) { updates.installerOpened(openInstaller(context, file)) } }
    if (updates.required) {
        BackHandler {}
        RequiredUpdate(updates, openSettings)
    } else {
        content()
        if (updates.needsPermission) Sheet(null, updates::dismissPermission) {
            Column(Modifier.padding(horizontal = Space.xl).padding(bottom = Space.xl), verticalArrangement = Arrangement.spacedBy(Space.l)) {
                Text(stringResource(R.string.update_permission), style = MaterialTheme.typography.bodyLarge)
                PrimaryButton(stringResource(R.string.update_permission_open), onClick = openSettings)
            }
        }
    }
}

@Composable private fun RequiredUpdate(updates: UpdateCenter, openSettings: () -> Unit) {
    val release = updates.release ?: return
    val context = LocalContext.current
    val colors = MaterialTheme.colorScheme
    val busy = updates.checking || updates.phase == UpdatePhase.Downloading
    Readable(Modifier.fillMaxSize().background(colors.background).safeDrawingPadding()) {
        Column(Modifier.fillMaxSize().padding(Space.xl), verticalArrangement = Arrangement.spacedBy(Space.l)) {
            Column(Modifier.weight(1f).fillMaxWidth().verticalScroll(rememberScrollState()), horizontalAlignment = Alignment.CenterHorizontally,
                verticalArrangement = Arrangement.spacedBy(Space.m)) {
                Spacer(Modifier.height(Space.xxl))
                BrandMark(72.dp)
                Text(stringResource(R.string.update_required_title), Modifier.semantics { heading() }, style = MaterialTheme.typography.headlineSmall, textAlign = TextAlign.Center)
                Text(stringResource(R.string.update_version, release.version), style = MaterialTheme.typography.titleMedium, color = colors.onSurfaceVariant)
                Text(stringResource(R.string.update_required_body), style = MaterialTheme.typography.bodyLarge, textAlign = TextAlign.Center)
                NotesCard(release.notes, Modifier.padding(top = Space.s))
            }
            val problem = when {
                updates.needsPermission -> R.string.update_permission
                updates.installFailed -> R.string.update_install_failed
                updates.phase == UpdatePhase.Failed && !busy -> R.string.update_failed
                else -> null
            }
            if (problem != null) Text(stringResource(problem), Modifier.fillMaxWidth(), style = MaterialTheme.typography.bodyMedium,
                color = if (updates.needsPermission) colors.onSurface else colors.error, textAlign = TextAlign.Center)
            when {
                updates.needsPermission -> PrimaryButton(stringResource(R.string.update_permission_open), onClick = openSettings)
                updates.phase == UpdatePhase.Ready -> PrimaryButton(stringResource(R.string.update_install)) { updates.install(canInstall(context)) }
                busy -> Column(verticalArrangement = Arrangement.spacedBy(Space.s), horizontalAlignment = Alignment.CenterHorizontally) {
                    if (updates.phase == UpdatePhase.Downloading) LinearProgressIndicator({ updates.progress }, Modifier.fillMaxWidth())
                    else LinearProgressIndicator(Modifier.fillMaxWidth())
                    Text(if (updates.phase == UpdatePhase.Downloading) stringResource(R.string.update_downloading, release.version) else stringResource(R.string.update_checking),
                        style = MaterialTheme.typography.bodyMedium, color = colors.onSurfaceVariant, textAlign = TextAlign.Center)
                }
                else -> PrimaryButton(stringResource(R.string.ui_retry), onClick = updates::check)
            }
        }
    }
}

/** Nothing at all when this release has no notes. */
@Composable private fun NotesCard(notes: Notes, modifier: Modifier = Modifier) {
    val lines = notes.lines(LocalConfiguration.current.locales[0])
    if (lines.isEmpty()) return
    Column(modifier.fillMaxWidth(), verticalArrangement = Arrangement.spacedBy(Space.s)) {
        SectionLabel(R.string.update_whats_new)
        Card {
            lines.forEachIndexed { index, line ->
                if (index > 0) RowDivider()
                Text(line, Modifier.padding(horizontal = Space.l, vertical = Space.m),
                    // Each line reads in its own direction: English notes on a right-to-left phone included.
                    style = MaterialTheme.typography.bodyMedium.copy(textDirection = TextDirection.Content))
            }
        }
    }
}

/** A title, what is new, and the buttons; the notes scroll when the text is large. */
@Composable private fun NotesSheet(title: String, notes: Notes, close: () -> Unit, actions: @Composable ColumnScope.() -> Unit) {
    Sheet(title, close) {
        Column(Modifier.weight(1f, fill = false).verticalScroll(rememberScrollState()).padding(horizontal = Space.l)) { NotesCard(notes) }
        Column(Modifier.fillMaxWidth().padding(Space.l), verticalArrangement = Arrangement.spacedBy(Space.s), content = actions)
    }
}

/**
 * The sheets that come by themselves: what the last update brought, then a downloaded one. They wait
 * until [idle] (a tab's first screen) and until no other sheet or dialog has the window.
 */
@Composable internal fun UpdatePrompts(idle: Boolean) {
    val updates = LocalUpdates.current ?: return
    val context = LocalContext.current
    val locale = LocalConfiguration.current.locales[0]
    val focused = LocalWindowInfo.current.isWindowFocused
    val news = updates.whatsNewPending && updates.bundled.lines(locale).isNotEmpty()
    val offer = updates.offer
    var showing by remember { mutableStateOf<String?>(null) }
    val next = when { news -> "news"; offer != null -> "offer"; else -> null }
    // Once open, a sheet stays: it takes the window's focus itself.
    LaunchedEffect(next, idle, focused) { if (showing == null && idle && focused) showing = next }
    when {
        showing == "news" && news -> WhatsNewSheet(updates, afterUpdate = true) { updates.sawWhatsNew(); showing = null }
        showing == "offer" && offer != null -> {
            val later = { updates.putOff(); showing = null }
            NotesSheet(stringResource(R.string.update_version, offer.version), offer.notes, later) {
                PrimaryButton(stringResource(R.string.update_install)) { later(); updates.install(canInstall(context)) }
                SecondaryButton(stringResource(R.string.update_later), onClick = later)
            }
        }
        showing != null -> SideEffect { showing = null }
    }
}

@Composable private fun WhatsNewSheet(updates: UpdateCenter, afterUpdate: Boolean, close: () -> Unit) {
    NotesSheet(stringResource(if (afterUpdate) R.string.update_updated else R.string.update_version, updates.versionName), updates.bundled, close) {
        PrimaryButton(stringResource(R.string.update_done), onClick = close)
    }
}

/** The rows in About: the update itself, looking for one, and what this version brought. */
@Composable internal fun AboutUpdates() {
    val updates = LocalUpdates.current ?: return
    val context = LocalContext.current
    var news by remember { mutableStateOf(false) }
    val release = updates.release
    val ready = release != null && updates.phase == UpdatePhase.Ready
    val working = updates.checking || updates.phase == UpdatePhase.Downloading
    Card {
        if (release != null && ready) {
            Column(Modifier.fillMaxWidth().padding(Space.l), verticalArrangement = Arrangement.spacedBy(Space.m)) {
                Text(stringResource(R.string.update_ready, release.version), style = MaterialTheme.typography.bodyLarge)
                if (updates.installFailed) Text(stringResource(R.string.update_install_failed), style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.error)
                PrimaryButton(stringResource(R.string.update_install)) { updates.install(canInstall(context)) }
            }
            RowDivider()
        }
        val status = when {
            updates.phase == UpdatePhase.Downloading && release != null -> stringResource(R.string.update_downloading, release.version)
            updates.checking -> stringResource(R.string.update_checking)
            updates.installFailed && !ready -> stringResource(R.string.update_install_failed)
            updates.checkFailed -> stringResource(R.string.update_failed)
            updates.upToDate -> stringResource(R.string.update_none)
            else -> null
        }
        ListRow(stringResource(R.string.update_check), icon = Icons.Outlined.SystemUpdate, subtitle = status, subtitleLines = 4,
            trailing = { if (working) CircularProgressIndicator(Modifier.size(18.dp), strokeWidth = 2.dp) },
            onClick = if (working) null else updates::check)
        if (updates.bundled.lines(LocalConfiguration.current.locales[0]).isNotEmpty()) {
            RowDivider(IconRowInset)
            ListRow(stringResource(R.string.update_whats_new), icon = Icons.Outlined.NewReleases) { news = true }
        }
    }
    if (news) WhatsNewSheet(updates, afterUpdate = false) { news = false }
}

/** A small dot on the way to an update that is ready. */
@Composable internal fun UpdateDot() {
    if (LocalUpdates.current?.let { it.phase == UpdatePhase.Ready && it.release != null } != true) return
    val label = stringResource(R.string.update_title)
    Box(Modifier.size(8.dp).background(MaterialTheme.colorScheme.primary, CircleShape).semantics { contentDescription = label })
}
