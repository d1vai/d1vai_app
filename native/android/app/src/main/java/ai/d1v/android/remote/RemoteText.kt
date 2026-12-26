package ai.d1v.android.remote

import ai.d1v.android.R
import ai.d1v.android.ui.Space
import android.icu.text.RelativeDateTimeFormatter
import android.icu.text.RelativeDateTimeFormatter.AbsoluteUnit
import android.icu.text.RelativeDateTimeFormatter.Direction
import android.icu.text.RelativeDateTimeFormatter.RelativeUnit
import androidx.annotation.StringRes
import androidx.compose.foundation.layout.*
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.*
import androidx.compose.material.icons.rounded.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.unit.dp
import java.util.Locale

@Composable internal fun Note.string(): String = text ?: stringResource(res)

@StringRes internal fun Grant.label() = when (this) {
    Grant.VIEW -> R.string.remote_grant_view
    Grant.CONTROL -> R.string.remote_grant_control
    Grant.FULL -> R.string.remote_grant_full
}

/** The modes a session can be put in, least to most free. */
internal val presets = listOf("read_only", "ask", "accept_edits", "full_access")

@StringRes internal fun presetLabel(preset: String) = when (preset) {
    "read_only" -> R.string.remote_perm_read_only
    "ask" -> R.string.remote_perm_ask
    "accept_edits" -> R.string.remote_perm_accept_edits
    "full_access" -> R.string.remote_perm_full_access
    else -> R.string.remote_perm_custom
}
@StringRes internal fun presetDetail(preset: String) = when (preset) {
    "read_only" -> R.string.remote_detail_read_only
    "ask" -> R.string.remote_detail_ask
    "accept_edits" -> R.string.remote_detail_accept_edits
    else -> R.string.remote_detail_full_access
}
internal fun presetIcon(preset: String): ImageVector = when (preset) {
    "read_only" -> Icons.Outlined.Visibility
    "ask" -> Icons.Outlined.PanTool
    "accept_edits" -> Icons.Outlined.Edit
    "full_access" -> Icons.Outlined.GppMaybe
    else -> Icons.Outlined.HelpOutline
}

/** Why this device may not act in a session with `preset`; null when it may. */
@StringRes internal fun writeReason(ready: Boolean, grant: Grant?, preset: String): Int? = when {
    !ready || grant == null -> R.string.remote_r_connect
    grant == Grant.VIEW -> R.string.remote_r_view
    !grant.mayWrite(preset) -> R.string.remote_r_bypass_session
    else -> null
}

internal fun computerIcon(name: String, platform: String): ImageVector {
    if (platform.lowercase() != "macos") return Icons.Rounded.DesktopWindows
    val lower = name.lowercase()
    return when {
        "macbook" in lower -> Icons.Rounded.LaptopMac
        "mini" in lower || "studio" in lower -> Icons.Rounded.Dns
        else -> Icons.Rounded.DesktopMac
    }
}

/** "3 hours ago", "yesterday", in the screen's language. */
internal fun relativeTime(at: Long, now: Long, locale: Locale): String {
    val format = RelativeDateTimeFormatter.getInstance(locale)
    val minutes = ((now - at) / 60_000).coerceAtLeast(0)
    return when {
        minutes < 1 -> format.format(Direction.PLAIN, AbsoluteUnit.NOW)
        minutes < 60 -> format.format(minutes.toDouble(), Direction.LAST, RelativeUnit.MINUTES)
        minutes < 24 * 60 -> format.format((minutes / 60).toDouble(), Direction.LAST, RelativeUnit.HOURS)
        minutes < 48 * 60 -> format.format(Direction.LAST, AbsoluteUnit.DAY)
        else -> format.format((minutes / (24 * 60)).toDouble(), Direction.LAST, RelativeUnit.DAYS)
    }
}
@Composable internal fun relativeTime(at: Long): String = relativeTime(at, System.currentTimeMillis(), LocalConfiguration.current.locales[0])

/** A small grey line with its symbol. */
@Composable internal fun Hint(text: String, icon: ImageVector = Icons.Rounded.Lock, modifier: Modifier = Modifier) {
    val color = MaterialTheme.colorScheme.onSurfaceVariant
    Row(modifier, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
        Icon(icon, null, Modifier.padding(top = 2.dp).size(14.dp), tint = color)
        Text(text, style = MaterialTheme.typography.bodySmall, color = color)
    }
}
