package ai.d1v.android.ui

import android.content.ClipData
import android.content.ClipDescription
import android.content.ClipboardManager
import android.content.Context
import android.icu.text.CompactDecimalFormat
import android.icu.text.RelativeDateTimeFormatter
import android.icu.util.ULocale
import android.os.Build
import android.os.PersistableBundle
import androidx.annotation.StringRes
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.OpenInNew
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import ai.d1v.android.R
import ai.d1v.android.data.AccountService
import ai.d1v.android.data.ApiFailure
import ai.d1v.android.data.BillingService
import coil.compose.AsyncImage
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.launch
import java.text.NumberFormat
import java.time.Duration
import java.time.Instant
import java.time.ZoneId
import java.time.format.DateTimeFormatter
import java.time.format.FormatStyle
import java.util.Currency
import java.util.Locale

internal const val PRICING_URL = "https://www.d1v.ai/pricing"

@Composable internal fun accountService(): AccountService = LocalShell.current.api.let { api -> remember(api) { AccountService(api) } }
@Composable internal fun billingService(): BillingService = LocalShell.current.api.let { api -> remember(api) { BillingService(api) } }

// ---- Actions that change something ---------------------------------------------------------

/** A failed action: the server's own words when it sent some. */
internal data class AccountProblem(@StringRes val res: Int, val text: String? = null)

internal fun accountProblem(e: Exception): AccountProblem {
    val res = failure(e)
    val text = (e as? ApiFailure)?.takeUnless { it.status == 401 }?.message
        ?.takeUnless { it.isBlank() || it.startsWith("Request failed") }
    return AccountProblem(res, text)
}

@Composable internal fun AccountProblem.message() = text ?: stringResource(res)

/** One request at a time. It belongs to the screen, so it stays busy while the screen is covered. */
@Stable internal class AccountAction(private val scope: CoroutineScope) {
    var busy by mutableStateOf(false); private set
    var problem by mutableStateOf<AccountProblem?>(null)
    fun run(block: suspend () -> Unit) {
        if (busy) return
        busy = true
        problem = null
        scope.launch {
            try { block() }
            catch (e: CancellationException) { throw e }
            catch (e: Exception) { problem = accountProblem(e) }
            finally { busy = false }
        }
    }
}

/** Held in memory with the screen; never written to saved state. */
@Composable internal fun <T : Any> rememberKept(name: String, create: (CoroutineScope) -> T): T {
    val entry = LocalEntry.current
    val here = rememberCoroutineScope()
    @Suppress("UNCHECKED_CAST")
    return remember(entry, name) { entry?.kept?.getOrPut("kept:$name") { create(entry.scope) } as T? ?: create(here) }
}

@Composable internal fun rememberAccountAction(name: String): AccountAction = rememberKept(name) { AccountAction(it) }

// ---- Formatting ----------------------------------------------------------------------------

@Composable internal fun accountLocale(): Locale = LocalConfiguration.current.locales[0]

internal fun formatUsd(value: Double, locale: Locale, digits: Int = 2): String = formatMoney(value, "USD", locale, digits)

internal fun formatMoney(value: Double, currency: String, locale: Locale, digits: Int = 2): String =
    NumberFormat.getCurrencyInstance(locale).apply {
        runCatching { this.currency = Currency.getInstance(currency) }
        minimumFractionDigits = digits
        maximumFractionDigits = digits
    }.format(value)

/** Prices drop the cents when there are none. */
internal fun formatPrice(cents: Long, locale: Locale) = formatUsd(cents / 100.0, locale, if (cents % 100 == 0L) 0 else 2)

internal fun formatDay(at: Instant, locale: Locale, zone: ZoneId = ZoneId.systemDefault()): String =
    DateTimeFormatter.ofLocalizedDate(FormatStyle.MEDIUM).withLocale(locale).format(at.atZone(zone))

internal fun formatHours(seconds: Long, locale: Locale): String =
    NumberFormat.getNumberInstance(locale).apply { maximumFractionDigits = 1 }.format(seconds / 3600.0)

internal fun formatCount(value: Long, locale: Locale): String = NumberFormat.getIntegerInstance(locale).format(value)

internal fun formatTokens(value: Long, locale: Locale): String =
    CompactDecimalFormat.getInstance(ULocale.forLocale(locale), CompactDecimalFormat.CompactStyle.SHORT)
        .apply { maximumFractionDigits = 1 }.format(value)

/** "2 hours ago" in the given language. */
internal fun formatAgo(at: Instant, locale: Locale, now: Instant = Instant.now()): String {
    val seconds = Duration.between(at, now).seconds.coerceAtLeast(0)
    val (amount, unit) = when {
        seconds < 3600 -> (seconds / 60).coerceAtLeast(1) to RelativeDateTimeFormatter.RelativeUnit.MINUTES
        seconds < 86_400 -> seconds / 3600 to RelativeDateTimeFormatter.RelativeUnit.HOURS
        seconds < 30 * 86_400 -> seconds / 86_400 to RelativeDateTimeFormatter.RelativeUnit.DAYS
        seconds < 365 * 86_400 -> seconds / (30 * 86_400) to RelativeDateTimeFormatter.RelativeUnit.MONTHS
        else -> seconds / (365 * 86_400) to RelativeDateTimeFormatter.RelativeUnit.YEARS
    }
    return RelativeDateTimeFormatter.getInstance(ULocale.forLocale(locale))
        .format(amount.toDouble(), RelativeDateTimeFormatter.Direction.LAST, unit)
}

internal fun copyText(context: Context, text: String, secret: Boolean = false) {
    val clip = ClipData.newPlainText("D1V", text)
    if (secret && Build.VERSION.SDK_INT >= 24) clip.description.extras = PersistableBundle().apply {
        putBoolean(if (Build.VERSION.SDK_INT >= 33) ClipDescription.EXTRA_IS_SENSITIVE else "android.content.extra.IS_SENSITIVE", true)
    }
    (context.getSystemService(Context.CLIPBOARD_SERVICE) as ClipboardManager).setPrimaryClip(clip)
}

// ---- Pieces --------------------------------------------------------------------------------

/** The scrolling column of an account screen, no wider than [width]. */
@Composable internal fun AccountScroll(width: Dp, content: @Composable ColumnScope.() -> Unit) {
    Box(Modifier.fillMaxSize().verticalScroll(rememberScrollState()), contentAlignment = Alignment.TopCenter) {
        Column(Modifier.widthIn(max = width).fillMaxWidth().padding(start = Space.l, end = Space.l, top = Space.s, bottom = Space.xxl),
            verticalArrangement = Arrangement.spacedBy(Space.m), content = content)
    }
}

@Composable internal fun AccountColumn(content: @Composable ColumnScope.() -> Unit) = AccountScroll(Space.readable, content)

/** A label over its card, kept closer to it than to the card above. */
@Composable internal fun Section(title: String? = null, footer: String? = null, content: @Composable ColumnScope.() -> Unit) {
    Column(Modifier.fillMaxWidth(), verticalArrangement = Arrangement.spacedBy(Space.s)) {
        if (title != null) SectionLabel(title, Modifier.padding(top = Space.s))
        content()
        if (footer != null) Footnote(footer)
    }
}

@Composable internal fun Footnote(text: String, color: Color = MaterialTheme.colorScheme.onSurfaceVariant) =
    Text(text, Modifier.padding(horizontal = Space.xs), style = MaterialTheme.typography.bodySmall, color = color)

/** A row that leaves the app. */
@Composable internal fun ExternalRow(title: String, icon: ImageVector, value: String? = null, onClick: () -> Unit) =
    ListRow(title, icon = icon, value = value, onClick = onClick,
        trailing = { Icon(Icons.AutoMirrored.Rounded.OpenInNew, null, Modifier.size(18.dp), tint = MaterialTheme.colorScheme.outline) })

/** The picture, or the first letter of the name on a tinted circle. */
@Composable internal fun Avatar(url: String, name: String, size: Dp) {
    val c = MaterialTheme.colorScheme
    Box(Modifier.size(size).clip(CircleShape).background(c.primaryContainer).clearAndSetSemantics {}, contentAlignment = Alignment.Center) {
        Text(name.trim('#', '@', ' ').take(1).uppercase(), color = c.primary, fontSize = (size.value * 0.4f).sp,
            lineHeight = (size.value * 0.5f).sp, style = MaterialTheme.typography.titleMedium)
        if (url.startsWith("https://")) AsyncImage(url, null, Modifier.fillMaxSize(), contentScale = ContentScale.Crop)
    }
}

@Composable internal fun rememberWebPricing(): () -> Unit {
    val shell = LocalShell.current
    return { shell.openWeb(PRICING_URL) }
}

@Composable internal fun copiedMessage() = stringResource(R.string.ui_copied)
