package ai.d1v.android.ui

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.BarChart
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.compose.LocalLifecycleOwner
import androidx.lifecycle.repeatOnLifecycle
import ai.d1v.android.R
import ai.d1v.android.data.AnalyticsPoint
import ai.d1v.android.data.AnalyticsRange
import ai.d1v.android.data.AnalyticsSnapshot
import java.text.NumberFormat
import java.time.Instant
import java.time.ZoneId
import java.time.format.DateTimeFormatter
import java.util.Locale
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.delay

private val AnalyticsRange.label get() = when (this) {
    AnalyticsRange.Day -> R.string.data_range_day
    AnalyticsRange.Week -> R.string.data_range_week
    AnalyticsRange.Month -> R.string.data_range_month
    AnalyticsRange.Quarter -> R.string.data_range_quarter
}

@Composable internal fun AnalyticsScreen(projectId: String) {
    val service = rememberProjectData()
    var enabledId by rememberKept("analyticsId") { mutableStateOf("") }
    ProjectGate(projectId, stringResource(R.string.data_analytics)) { project, loadable ->
        if (!project.hasAnalytics && enabledId.isEmpty()) {
            val action = rememberAction()
            Activation(Icons.Rounded.BarChart, stringResource(R.string.data_analytics_off), stringResource(R.string.data_analytics_off_detail),
                stringResource(R.string.data_enable_analytics), action) {
                action.run { enabledId = service.enableAnalytics(projectId).orEmpty(); loadable.reload() }
            }
        } else AnalyticsContent(projectId)
    }
}

@Composable private fun AnalyticsContent(projectId: String) {
    val service = rememberProjectData()
    var range by rememberKept("range") { mutableStateOf(AnalyticsRange.Week) }
    var online by rememberKept("online") { mutableStateOf<Long?>(null) }
    // Live visitor count, refreshed while the screen is in front.
    val owner = LocalLifecycleOwner.current
    LaunchedEffect(projectId, owner) {
        owner.lifecycle.repeatOnLifecycle(Lifecycle.State.STARTED) {
            while (true) {
                try { online = service.activeVisitors(projectId) } catch (e: CancellationException) { throw e } catch (_: Exception) { }
                delay(15_000)
            }
        }
    }
    Column {
        Readable {
            Segmented(AnalyticsRange.entries.map { it to stringResource(it.label) }, range,
                Modifier.padding(horizontal = Space.l, vertical = Space.s)) { range = it }
        }
        val chosen = range
        val data = rememberLoadable(projectId, chosen) { service.analytics(projectId, chosen) }
        Refreshable(data) { snapshot -> AnalyticsBody(snapshot, online) }
    }
}

@Composable private fun AnalyticsBody(data: AnalyticsSnapshot, online: Long?) {
    val locale = currentLocale()
    val ratio = data.viewsPerVisit?.let { NumberFormat.getNumberInstance(locale).apply { maximumFractionDigits = 1; minimumFractionDigits = 1 }.format(it) }
    LazyColumn(Modifier.fillMaxSize(), contentPadding = PaddingValues(Space.l), verticalArrangement = Arrangement.spacedBy(Space.m)) {
        item { Readable { Metrics(listOf(
            stringResource(R.string.data_online_now) to (online?.let { compact(it, locale) } ?: "–"),
            stringResource(R.string.data_page_views) to compact(data.totalViews, locale),
            stringResource(R.string.data_visits) to compact(data.totalVisits, locale),
            stringResource(R.string.data_views_per_visit) to (ratio ?: "–"),
        )) } }
        item { Readable { Trend(data) } }
        item { Readable { Breakdown(stringResource(R.string.data_top_pages), data.pages) { it.ifEmpty { "/" } } } }
        item {
            val direct = stringResource(R.string.data_direct)
            Readable { Breakdown(stringResource(R.string.data_top_referrers), data.referrers) { it.ifEmpty { direct } } }
        }
        item {
            val unknown = stringResource(R.string.data_unknown)
            Readable { Breakdown(stringResource(R.string.data_top_countries), data.countries) { countryName(it, locale) ?: unknown } }
        }
    }
}

@Composable private fun Trend(data: AnalyticsSnapshot) {
    val locale = currentLocale()
    val views = stringResource(R.string.data_page_views)
    val visits = stringResource(R.string.data_visits)
    val points = remember(data, locale) {
        val pattern = android.text.format.DateFormat.getBestDateTimePattern(locale, if (data.range == AnalyticsRange.Day) "Hm" else "MMMd")
        val format = DateTimeFormatter.ofPattern(pattern, locale)
        data.trend(Instant.now(), ZoneId.systemDefault()).map {
            ChartPoint(format.format(it.start), it.views, it.visits,
                "$views ${compact(it.views.toLong(), locale)} · $visits ${compact(it.visits.toLong(), locale)}")
        }
    }
    Card {
        Column(Modifier.padding(Space.l), verticalArrangement = Arrangement.spacedBy(Space.m)) {
            if (points.isEmpty()) {
                Text(views, style = MaterialTheme.typography.titleMedium)
                Box(Modifier.fillMaxWidth().height(120.dp), contentAlignment = Alignment.Center) {
                    Text(stringResource(R.string.data_no_visits), style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
                }
            } else {
                ChartLegend(views, visits)
                BarChart(points, compact(points.maxOf { it.value }.toLong(), locale), stringResource(R.string.data_trend_chart))
            }
        }
    }
}

/** The top values of one dimension, each with a bar as long as its share of the largest. */
@Composable private fun Breakdown(title: String, points: List<AnalyticsPoint>, name: (String) -> String) {
    val c = MaterialTheme.colorScheme
    val locale = currentLocale()
    Card {
        Column(Modifier.padding(Space.l), verticalArrangement = Arrangement.spacedBy(6.dp)) {
            Text(title, Modifier.padding(bottom = 6.dp), style = MaterialTheme.typography.titleMedium)
            if (points.isEmpty()) Text(stringResource(R.string.data_no_data), style = MaterialTheme.typography.bodyMedium, color = c.onSurfaceVariant)
            val top = points.maxOfOrNull { it.y } ?: 0.0
            points.forEach { point ->
                Box(Modifier.fillMaxWidth().semantics(mergeDescendants = true) {}.height(IntrinsicSize.Min)) {
                    Box(Modifier.fillMaxWidth(if (top > 0) (point.y / top).toFloat().coerceIn(0.02f, 1f) else 0.02f).fillMaxHeight()
                        .background(c.primary.copy(alpha = 0.13f), RoundedCornerShape(6.dp)))
                    Row(Modifier.padding(horizontal = Space.s, vertical = 6.dp), horizontalArrangement = Arrangement.spacedBy(Space.s)) {
                        Text(name(point.x), Modifier.weight(1f), style = MaterialTheme.typography.bodyMedium, maxLines = 1, overflow = TextOverflow.Ellipsis)
                        Text(compact(point.y.toLong(), locale), style = MaterialTheme.typography.bodyMedium, color = c.onSurfaceVariant)
                    }
                }
            }
        }
    }
}

/** A flag and the country's name for a region code; the raw value otherwise, null when empty. */
internal fun countryName(code: String, locale: Locale): String? {
    val upper = code.uppercase(Locale.ROOT)
    if (upper.length != 2 || upper.any { it !in 'A'..'Z' }) return code.ifEmpty { null }
    val flag = upper.map { String(Character.toChars(127_397 + it.code)) }.joinToString("")
    return "$flag ${Locale("", upper).getDisplayCountry(locale).ifEmpty { upper }}"
}
