package ai.d1v.android.ui

import ai.d1v.android.R
import ai.d1v.android.data.ApiFailure
import android.icu.text.RelativeDateTimeFormatter
import android.icu.text.RelativeDateTimeFormatter.AbsoluteUnit
import android.icu.text.RelativeDateTimeFormatter.Direction
import android.icu.text.RelativeDateTimeFormatter.RelativeUnit
import android.icu.util.ULocale
import androidx.annotation.StringRes
import androidx.compose.runtime.Composable
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.res.stringResource
import kotlinx.coroutines.CancellationException
import java.text.NumberFormat
import java.util.Locale

/** The server's own words when it gave any, otherwise the app's. */
internal data class ErrorText(@StringRes val resource: Int, val server: String? = null) {
    @Composable fun text(): String = server ?: stringResource(resource)
}

internal fun errorText(e: Exception): ErrorText {
    val resource = failure(e)
    val server = (e as? ApiFailure)?.takeIf { it.status != 401 }?.message?.takeUnless { it.startsWith("Request failed (") }
    return ErrorText(resource, server)
}

internal suspend fun <T> optional(block: suspend () -> T): T? = try { block() }
catch (e: CancellationException) { throw e }
catch (_: Exception) { null }

@Composable internal fun appLocale(): Locale = LocalConfiguration.current.locales[0]

/** "3 hours ago", "yesterday". Null within the last minute. */
internal fun relativeTime(time: Long, now: Long, locale: Locale): String? {
    val seconds = (now - time) / 1000
    if (seconds < 60) return null
    val format = RelativeDateTimeFormatter.getInstance(ULocale.forLocale(locale))
    val days = seconds / 86_400
    fun ago(count: Long, unit: RelativeUnit) = format.format(count.toDouble(), Direction.LAST, unit)
    return when {
        seconds < 3600 -> ago(seconds / 60, RelativeUnit.MINUTES)
        seconds < 86_400 -> ago(seconds / 3600, RelativeUnit.HOURS)
        days == 1L -> format.format(Direction.LAST, AbsoluteUnit.DAY)
        days < 30 -> ago(days, RelativeUnit.DAYS)
        days < 365 -> ago(days / 30, RelativeUnit.MONTHS)
        else -> ago(days / 365, RelativeUnit.YEARS)
    }
}

@Composable internal fun updatedText(time: Long): String =
    relativeTime(time, System.currentTimeMillis(), appLocale())?.let { stringResource(R.string.projects_updated, it) }
        ?: stringResource(R.string.projects_updated_now)

/** Workspace hours with at most one decimal. */
@Composable internal fun hoursText(seconds: Long): String =
    NumberFormat.getNumberInstance(appLocale()).apply { maximumFractionDigits = 1 }.format(seconds / 3600.0)
