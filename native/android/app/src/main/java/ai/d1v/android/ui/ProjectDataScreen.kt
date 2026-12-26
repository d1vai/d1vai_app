package ai.d1v.android.ui

import android.icu.text.CompactDecimalFormat
import android.icu.text.RelativeDateTimeFormatter
import android.icu.util.ULocale
import android.text.format.Formatter
import androidx.annotation.StringRes
import androidx.compose.foundation.layout.*
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.OpenInNew
import androidx.compose.material.icons.rounded.Inbox
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.platform.LocalClipboardManager
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import ai.d1v.android.R
import ai.d1v.android.data.ApiFailure
import ai.d1v.android.data.DataProject
import ai.d1v.android.data.ProjectData
import ai.d1v.android.data.Wire
import ai.d1v.android.data.parseDate
import java.text.NumberFormat
import java.time.Instant
import java.time.ZoneId
import java.time.format.DateTimeFormatter
import java.time.format.FormatStyle
import java.util.Currency
import java.util.Locale
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.launch

/** Routes: data/repository, data/commit, data/database, data/table, data/storage, data/payments, data/analytics. */
@Composable internal fun ProjectDataRoutes(route: Route) {
    val id = route.arg(0)
    when (route.name) {
        "data/repository" -> RepositoryScreen(id)
        "data/commit" -> CommitScreen(id, route.arg(1), route.arg(2), route.arg(3))
        "data/database" -> DatabaseScreen(id)
        // The environment is an optional fourth argument; development when left out.
        "data/table" -> TableScreen(id, route.arg(1), route.arg(2), if (route.arg(3) == "prod") "prod" else "dev")
        "data/storage" -> StorageScreen(id)
        "data/payments" -> PaymentsScreen(id)
        "data/analytics" -> AnalyticsScreen(id)
        else -> EmptyState(Icons.Rounded.Inbox, route.name)
    }
}

@Composable internal fun rememberProjectData(): ProjectData {
    val api = LocalShell.current.api
    return remember(api) { ProjectData(api) }
}

/** State of the screen that must outlive its composition: choices, a running action. */
@Composable internal fun <T : Any> rememberKept(key: String, create: () -> T): T {
    val entry = LocalEntry.current
    @Suppress("UNCHECKED_CAST")
    return remember(entry, key) { entry?.kept?.getOrPut("data:$key", create) as T? ?: create() }
}

/** The project behind a screen: a skeleton until it is read, then `content`. */
@Composable internal fun ProjectGate(
    projectId: String, title: String, actions: @Composable RowScope.(DataProject) -> Unit = {},
    content: @Composable ColumnScope.(DataProject, Loadable<DataProject>) -> Unit,
) {
    val service = rememberProjectData()
    val nav = LocalShell.current.nav
    val project = rememberLoadable(projectId) { service.project(projectId) }
    val value = project.value
    Page(title, { nav.pop() }, value?.name, actions = { if (value != null) actions(value) }) {
        when {
            value != null -> content(value, project)
            project.loading -> SkeletonRows()
            else -> FailedState(project.error, project::reload)
        }
    }
}

// ---- Actions -------------------------------------------------------------------------------

/** What went wrong with an action: the server's words when it sent some. */
internal data class Problem(val text: String?, @StringRes val res: Int) {
    companion object {
        fun of(e: Exception) = Problem((e as? ApiFailure)?.message?.takeUnless { it.startsWith("Request failed") }, failure(e))
    }
}
@Composable internal fun Problem.message() = text ?: stringResource(res)

/** A change sent once: busy until it answers, further taps ignored. */
@Stable internal class Action(private val scope: CoroutineScope) {
    var busy by mutableStateOf(false); private set
    var problem by mutableStateOf<Problem?>(null)
    fun run(block: suspend () -> Unit) {
        if (busy) return
        busy = true
        problem = null
        scope.launch {
            try { block() } catch (e: CancellationException) { throw e } catch (e: Exception) { problem = Problem.of(e) }
            finally { busy = false }
        }
    }
}

@Composable internal fun rememberAction(key: String = "action"): Action {
    val here = rememberCoroutineScope()
    val scope = LocalEntry.current?.scope ?: here
    return rememberKept(key) { Action(scope) }
}

@Composable internal fun ProblemBanner(problem: Problem?, modifier: Modifier = Modifier) {
    if (problem != null) Banner(problem.message(), Tone.Danger, modifier)
}

// ---- Parts ---------------------------------------------------------------------------------

/** An integration that is not switched on yet, with the button that does it. */
@Composable internal fun Activation(icon: ImageVector, title: String, message: String, button: String, action: Action, activate: () -> Unit) {
    Column(Modifier.fillMaxSize(), horizontalAlignment = Alignment.CenterHorizontally) {
        Spacer(Modifier.weight(0.6f))
        EmptyState(icon, title, message)
        Column(Modifier.widthIn(max = 360.dp).fillMaxWidth().padding(horizontal = Space.xl), verticalArrangement = Arrangement.spacedBy(Space.m)) {
            ProblemBanner(action.problem)
            PrimaryButton(button, busy = action.busy, onClick = activate)
        }
        Spacer(Modifier.weight(1f))
    }
}

/** A card that sends the reader to the website for what the app does not do. */
@Composable internal fun WebCard(title: String, message: String, projectId: String, section: String) {
    val shell = LocalShell.current
    Card {
        ListRow(title, subtitle = message, subtitleLines = 4, trailing = {
            Icon(Icons.Rounded.OpenInNew, stringResource(R.string.data_opens_web), Modifier.size(18.dp), tint = MaterialTheme.colorScheme.outline)
        }) { shell.openWeb(projectWebPage(projectId, section)) }
    }
}
internal fun projectWebPage(projectId: String, section: String) = "https://www.d1v.ai/project/${Wire.segment(projectId)}/$section"

/** A label with its value at the right, inside a card. */
@Composable internal fun ValueRow(label: String, value: String) {
    Row(Modifier.fillMaxWidth().heightIn(min = 48.dp).padding(horizontal = Space.l, vertical = 10.dp), verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(Space.m)) {
        Text(label, style = MaterialTheme.typography.bodyLarge)
        Text(value, Modifier.weight(1f), style = MaterialTheme.typography.bodyLarge, color = MaterialTheme.colorScheme.onSurfaceVariant,
            textAlign = TextAlign.End, maxLines = 2, overflow = TextOverflow.Ellipsis)
    }
}

/** A grey line of text where a card has nothing to list. */
@Composable internal fun CardNote(text: String) {
    Text(text, Modifier.fillMaxWidth().padding(Space.l), style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
}

/** Key figures, two to a row on a phone and four when there is room. */
@Composable internal fun Metrics(items: List<Pair<String, String>>) {
    BoxWithConstraints(Modifier.fillMaxWidth()) {
        val columns = if (maxWidth >= 560.dp) 4 else 2
        Column(verticalArrangement = Arrangement.spacedBy(Space.m)) {
            items.chunked(columns).forEach { row ->
                Row(Modifier.height(IntrinsicSize.Max), horizontalArrangement = Arrangement.spacedBy(Space.m)) {
                    row.forEach { (label, value) ->
                        Card(Modifier.weight(1f).fillMaxHeight()) {
                            Column(Modifier.padding(Space.m), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                                Text(label, style = MaterialTheme.typography.labelMedium, color = MaterialTheme.colorScheme.onSurfaceVariant, maxLines = 2)
                                Text(value, style = MaterialTheme.typography.headlineSmall, maxLines = 1, overflow = TextOverflow.Ellipsis)
                            }
                        }
                    }
                }
            }
        }
    }
}

@Composable internal fun rememberCopy(): (String) -> Unit {
    val clipboard = LocalClipboardManager.current
    val say = LocalShell.current.say
    val copied = stringResource(R.string.ui_copied)
    return { text -> clipboard.setText(AnnotatedString(text)); say(copied) }
}

// ---- Formatting ----------------------------------------------------------------------------

@Composable internal fun currentLocale(): Locale = LocalConfiguration.current.locales[0]

@Composable internal fun relativeTime(raw: String?): String? {
    val locale = currentLocale()
    return parseDate(raw)?.let { relativeText(it, Instant.now(), locale) }
}

/** In the app's language: minutes, hours and days for a week, then the date. */
internal fun relativeText(at: Instant, now: Instant, locale: Locale): String {
    val format = RelativeDateTimeFormatter.getInstance(ULocale.forLocale(locale))
    val seconds = (now.epochSecond - at.epochSecond).coerceAtLeast(0)
    fun ago(n: Long, unit: RelativeDateTimeFormatter.RelativeUnit) = format.format(n.toDouble(), RelativeDateTimeFormatter.Direction.LAST, unit)
    return when {
        seconds < 60 -> format.format(RelativeDateTimeFormatter.Direction.PLAIN, RelativeDateTimeFormatter.AbsoluteUnit.NOW)
        seconds < 3600 -> ago(seconds / 60, RelativeDateTimeFormatter.RelativeUnit.MINUTES)
        seconds < 86_400 -> ago(seconds / 3600, RelativeDateTimeFormatter.RelativeUnit.HOURS)
        seconds < 7 * 86_400 -> ago(seconds / 86_400, RelativeDateTimeFormatter.RelativeUnit.DAYS)
        else -> DateTimeFormatter.ofLocalizedDate(FormatStyle.MEDIUM).withLocale(locale).format(at.atZone(ZoneId.systemDefault()))
    }
}

@Composable internal fun bytes(value: Long): String = Formatter.formatShortFileSize(LocalContext.current, value)

internal fun compact(value: Long, locale: Locale): String =
    CompactDecimalFormat.getInstance(locale, CompactDecimalFormat.CompactStyle.SHORT).format(value)

internal fun money(amount: Double, currency: String, locale: Locale): String = runCatching {
    NumberFormat.getCurrencyInstance(locale).apply {
        this.currency = Currency.getInstance(currency)
        // The formatter keeps the decimals of the locale's own currency (none for yen) otherwise.
        val digits = Currency.getInstance(currency).defaultFractionDigits.coerceAtLeast(0)
        minimumFractionDigits = 0
        maximumFractionDigits = digits
        minimumFractionDigits = digits
    }.format(amount)
}.getOrElse { "$currency ${NumberFormat.getNumberInstance(locale).format(amount)}" }
