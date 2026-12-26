package ai.d1v.android.ui

import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import android.content.Intent
import android.icu.text.RelativeDateTimeFormatter
import android.icu.util.ULocale
import android.os.PersistableBundle
import androidx.annotation.StringRes
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.MoreHoriz
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.unit.dp
import ai.d1v.android.R
import ai.d1v.android.data.ApiFailure
import ai.d1v.android.data.ProjectAdmin
import java.time.Duration
import java.time.Instant
import java.time.ZoneId
import java.time.format.DateTimeFormatter
import java.time.format.FormatStyle
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.launch

/** An error to show: the server's own sentence when it sent one, otherwise the app's. */
internal data class Msg(@StringRes val res: Int, val text: String? = null) {
    @Composable fun string() = text ?: stringResource(res)
}

internal fun message(e: Exception): Msg {
    val res = failure(e)
    val own = (e as? ApiFailure)?.takeIf { it.status != 401 && it.code != 401 }?.message
        ?.takeUnless { it.isBlank() || it.startsWith("Request failed (HTTP") }
    return Msg(res, own)
}

@Composable internal fun rememberAdmin(projectId: String): ProjectAdmin {
    val api = LocalShell.current.api
    return remember(api, projectId) { ProjectAdmin(api, projectId) }
}

/** One state-changing request at a time, on the screen's scope so leaving a sheet does not cancel it. */
@Stable internal class Action(private val scope: CoroutineScope) {
    var busy by mutableStateOf(false); private set
    var error by mutableStateOf<Msg?>(null)
    fun run(block: suspend () -> Unit) {
        if (busy) return
        busy = true; error = null
        scope.launch {
            try { block() } catch (e: CancellationException) { throw e } catch (e: Exception) { error = message(e) } finally { busy = false }
        }
    }
}

@Composable internal fun rememberAction(): Action {
    val entry = LocalEntry.current
    val here = rememberCoroutineScope()
    return remember(entry) { Action(entry?.scope ?: here) }
}

// ---- Formatting ----------------------------------------------------------------------------

@Composable internal fun relativeTime(at: Instant?): String? {
    if (at == null) return null
    val locale = LocalConfiguration.current.locales[0]
    val now = stringResource(R.string.project_just_now)
    val seconds = Duration.between(at, Instant.now()).seconds
    if (seconds < 60) return now
    val (amount, unit) = when {
        seconds < 3_600 -> seconds / 60 to RelativeDateTimeFormatter.RelativeUnit.MINUTES
        seconds < 86_400 -> seconds / 3_600 to RelativeDateTimeFormatter.RelativeUnit.HOURS
        seconds < 2_592_000 -> seconds / 86_400 to RelativeDateTimeFormatter.RelativeUnit.DAYS
        seconds < 31_536_000 -> seconds / 2_592_000 to RelativeDateTimeFormatter.RelativeUnit.MONTHS
        else -> seconds / 31_536_000 to RelativeDateTimeFormatter.RelativeUnit.YEARS
    }
    return RelativeDateTimeFormatter.getInstance(ULocale.forLocale(locale))
        .format(amount.toDouble(), RelativeDateTimeFormatter.Direction.LAST, unit)
}

@Composable internal fun mediumDate(at: Instant): String =
    DateTimeFormatter.ofLocalizedDate(FormatStyle.MEDIUM).withLocale(LocalConfiguration.current.locales[0])
        .format(at.atZone(ZoneId.systemDefault()))

@Composable internal fun duration(seconds: Int): String =
    if (seconds < 60) stringResource(R.string.project_seconds, seconds)
    else stringResource(R.string.project_minutes_seconds, seconds / 60, seconds % 60)

// ---- Clipboard and sharing -----------------------------------------------------------------

/** `secret` keeps the value out of the clipboard preview. */
internal fun copyText(context: Context, text: String, secret: Boolean = false) {
    val clip = ClipData.newPlainText("D1V", text)
    if (secret) clip.description.extras = PersistableBundle().apply { putBoolean("android.content.extra.IS_SENSITIVE", true) }
    (context.getSystemService(Context.CLIPBOARD_SERVICE) as ClipboardManager).setPrimaryClip(clip)
}

@Composable internal fun rememberCopier(): (String, Boolean) -> Unit {
    val context = LocalContext.current
    val shell by rememberUpdatedState(LocalShell.current)
    val copied = stringResource(R.string.ui_copied)
    return remember(context, copied) { { text, secret -> copyText(context, text, secret); shell.say(copied) } }
}

internal fun shareText(context: Context, text: String) {
    runCatching {
        context.startActivity(Intent.createChooser(Intent(Intent.ACTION_SEND).setType("text/plain").putExtra(Intent.EXTRA_TEXT, text), null))
    }
}

// ---- Small parts ---------------------------------------------------------------------------

internal data class MenuItem(val label: String, val icon: ImageVector, val danger: Boolean = false, val enabled: Boolean = true, val onClick: () -> Unit)

@Composable internal fun OverflowMenu(items: List<MenuItem>, icon: ImageVector = Icons.Rounded.MoreHoriz,
    label: String = stringResource(R.string.project_more), busy: Boolean = false) {
    var open by remember { mutableStateOf(false) }
    Box {
        if (busy) Box(Modifier.size(48.dp), contentAlignment = androidx.compose.ui.Alignment.Center) { CircularProgressIndicator(Modifier.size(20.dp), strokeWidth = 2.dp) }
        else IconAction(icon, label) { open = true }
        DropdownMenu(open, { open = false }, containerColor = MaterialTheme.colorScheme.surfaceContainerLowest) {
            items.forEach { item ->
                val color = if (item.danger) MaterialTheme.colorScheme.error else MaterialTheme.colorScheme.onSurface
                DropdownMenuItem({ Text(item.label, style = MaterialTheme.typography.bodyLarge) }, { open = false; item.onClick() },
                    enabled = item.enabled, leadingIcon = { Icon(item.icon, null, Modifier.size(20.dp)) },
                    colors = MenuDefaults.itemColors(textColor = color, leadingIconColor = color))
            }
        }
    }
}

/** The scrolling body of a sheet, with its buttons kept in view below. */
@Composable internal fun ColumnScope.SheetBody(bottom: (@Composable ColumnScope.() -> Unit)? = null, content: @Composable ColumnScope.() -> Unit) {
    Column(Modifier.weight(1f, fill = false).verticalScroll(rememberScrollState()).padding(horizontal = Space.l),
        verticalArrangement = Arrangement.spacedBy(Space.m), content = content)
    Column(Modifier.padding(horizontal = Space.l).padding(top = Space.m, bottom = Space.l),
        verticalArrangement = Arrangement.spacedBy(Space.s)) { bottom?.invoke(this) }
}

/** A centred, readable scrolling column for a pushed screen. */
@Composable internal fun ScrollBody(content: @Composable ColumnScope.() -> Unit) {
    Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState())) {
        Readable {
            Column(Modifier.fillMaxWidth().padding(horizontal = Space.l).padding(top = Space.s, bottom = Space.xl),
                verticalArrangement = Arrangement.spacedBy(Space.m), content = content)
        }
    }
}
