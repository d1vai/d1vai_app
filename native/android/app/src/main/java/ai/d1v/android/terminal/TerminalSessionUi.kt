package ai.d1v.android.terminal

import ai.d1v.android.ui.LeftToRight
import android.content.Context
import android.view.inputmethod.InputMethodManager
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.viewinterop.AndroidView
import ai.d1v.android.R
import ai.d1v.android.ui.*

/** Terminal chrome. The emulator is always dark, in both app themes, like the iPhone terminal. */
internal object TerminalPalette {
    val screen = Color(0xFF101216)
    val chrome = Color(0xFF1A1D24)
    val ink = Color(0xFFE6E8EE)
    val muted = Color(0xFF8D93A0)
    val keyFill = Color(0xFF2A2F3A)
    val live = Color(0xFF55CC78)
    val warn = Color(0xFFE6A23C)
    val bad = Color(0xFFFF7A73)
}

/** Connected: status line, the emulator and the key row. Notices replace the emulator when it is not live. */
@Composable internal fun TerminalLiveView(
    phase: ShellState, path: String, surface: TerminalSurface?, sticky: StickyControl,
    onKey: (String) -> Unit, onReopen: () -> Unit, onClear: () -> Unit, onPaste: () -> Unit,
    onInterrupt: () -> Unit, onEnd: () -> Unit,
) {
    val context = LocalContext.current
    val view = LocalView.current
    Column(Modifier.fillMaxSize().background(TerminalPalette.screen)) {
        TerminalStatusLine(phase, path, onReopen, onClear, onPaste, onInterrupt, onEnd)
        if (phase == ShellState.Ready) {
            if (surface != null) AndroidView(factory = { surface.view }, modifier = Modifier.fillMaxWidth().weight(1f))
            else Spacer(Modifier.fillMaxWidth().weight(1f))
            TerminalKeyBar(sticky, onKey, onHide = {
                context.getSystemService(InputMethodManager::class.java)?.hideSoftInputFromWindow(view.windowToken, 0)
            })
        } else {
            Box(Modifier.fillMaxWidth().weight(1f), contentAlignment = Alignment.Center) {
                when (phase) {
                    ShellState.Connecting -> Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(Space.s)) {
                        CircularProgressIndicator(Modifier.size(18.dp), color = TerminalPalette.ink, strokeWidth = 2.dp)
                        Text(stringResource(R.string.terminal_status_connecting), style = MaterialTheme.typography.bodyMedium, color = TerminalPalette.ink)
                    }
                    ShellState.Detached -> TerminalNotice(Icons.Rounded.Terminal, stringResource(R.string.terminal_title_detached),
                        stringResource(R.string.terminal_message_detached), stringResource(R.string.terminal_reconnect), onReopen)
                    ShellState.Lost -> TerminalNotice(Icons.Rounded.CloudOff, stringResource(R.string.terminal_title_lost),
                        stringResource(R.string.terminal_message_lost), stringResource(R.string.terminal_reconnect), onReopen)
                    ShellState.Ended -> TerminalNotice(Icons.Rounded.Terminal, stringResource(R.string.terminal_title_ended),
                        stringResource(R.string.terminal_message_ended), stringResource(R.string.terminal_new_session), onReopen)
                    else -> TerminalNotice(Icons.Rounded.CloudOff, stringResource(R.string.terminal_title_failed),
                        stringResource(R.string.terminal_message_failed), stringResource(R.string.terminal_new_session), onReopen)
                }
            }
        }
    }
}

@Composable private fun TerminalStatusLine(
    phase: ShellState, path: String, onReopen: () -> Unit, onClear: () -> Unit, onPaste: () -> Unit,
    onInterrupt: () -> Unit, onEnd: () -> Unit,
) {
    var menuOpen by remember { mutableStateOf(false) }
    val ready = phase == ShellState.Ready
    val error = MaterialTheme.colorScheme.error
    val (dot, label) = when (phase) {
        ShellState.Idle -> TerminalPalette.muted to R.string.terminal_status_idle
        ShellState.Connecting -> TerminalPalette.warn to R.string.terminal_status_connecting
        ShellState.Ready -> TerminalPalette.live to R.string.terminal_status_connected
        ShellState.Detached -> TerminalPalette.muted to R.string.terminal_title_detached
        ShellState.Lost, ShellState.Failed -> TerminalPalette.bad to R.string.terminal_status_disconnected
        ShellState.Ended -> TerminalPalette.muted to R.string.terminal_status_ended
        ShellState.Quota -> TerminalPalette.bad to R.string.terminal_status_quota
    }
    Row(Modifier.fillMaxWidth().background(TerminalPalette.chrome).padding(start = Space.l, end = Space.xs).heightIn(min = 48.dp),
        verticalAlignment = Alignment.CenterVertically) {
        Box(Modifier.size(8.dp).background(dot, CircleShape))
        Text(stringResource(label), Modifier.padding(start = Space.s), style = MaterialTheme.typography.labelLarge,
            color = TerminalPalette.ink, maxLines = 1)
        if (path.isNotBlank()) Text(path, Modifier.weight(1f).padding(start = Space.m),
            style = MaterialTheme.typography.labelMedium.copy(fontFamily = FontFamily.Monospace), color = TerminalPalette.muted,
            maxLines = 1, overflow = TextOverflow.Ellipsis)
        else Spacer(Modifier.weight(1f))
        Box {
            IconAction(Icons.Rounded.MoreHoriz, stringResource(R.string.terminal_more), tint = TerminalPalette.ink) { menuOpen = true }
            DropdownMenu(expanded = menuOpen, onDismissRequest = { menuOpen = false }) {
                if (!ready && phase != ShellState.Connecting) {
                    DropdownMenuItem(text = { Text(stringResource(R.string.terminal_reconnect)) },
                        leadingIcon = { Icon(Icons.Rounded.Refresh, null) }, onClick = { menuOpen = false; onReopen() })
                }
                DropdownMenuItem(text = { Text(stringResource(R.string.terminal_ctrl_c)) }, enabled = ready,
                    leadingIcon = { Icon(Icons.Rounded.StopCircle, null) }, onClick = { menuOpen = false; onInterrupt() })
                DropdownMenuItem(text = { Text(stringResource(R.string.terminal_clear)) }, enabled = ready,
                    leadingIcon = { Icon(Icons.Rounded.ClearAll, null) }, onClick = { menuOpen = false; onClear() })
                DropdownMenuItem(text = { Text(stringResource(R.string.terminal_paste)) }, enabled = ready,
                    leadingIcon = { Icon(Icons.Rounded.ContentPaste, null) }, onClick = { menuOpen = false; onPaste() })
                HorizontalDivider()
                DropdownMenuItem(text = { Text(stringResource(R.string.terminal_end)) }, enabled = phase != ShellState.Connecting,
                    colors = MenuDefaults.itemColors(textColor = error, leadingIconColor = error),
                    leadingIcon = { Icon(Icons.Rounded.Cancel, null) }, onClick = { menuOpen = false; onEnd() })
            }
        }
    }
}

/** The keys a touch keyboard lacks, in a row above it. Ctrl is sticky; arrows follow normal cursor mode. */
@Composable private fun TerminalKeyBar(sticky: StickyControl, onKey: (String) -> Unit, onHide: () -> Unit) = LeftToRight {
    Row(Modifier.fillMaxWidth().background(TerminalPalette.chrome).padding(start = Space.s, top = 6.dp, bottom = 6.dp),
        verticalAlignment = Alignment.CenterVertically) {
        Row(Modifier.weight(1f).horizontalScroll(rememberScrollState()), verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(6.dp)) {
            TerminalKey(stringResource(R.string.terminal_key_esc), "esc") { onKey(TerminalKeys.ESC) }
            TerminalKey(stringResource(R.string.terminal_key_tab), "tab") { onKey(TerminalKeys.TAB) }
            TerminalKey(stringResource(R.string.terminal_key_control), "ctrl", active = sticky.armed) { sticky.toggle() }
            TerminalKey(stringResource(R.string.terminal_key_left), icon = Icons.Rounded.KeyboardArrowLeft) { onKey(TerminalKeys.LEFT) }
            TerminalKey(stringResource(R.string.terminal_key_down), icon = Icons.Rounded.KeyboardArrowDown) { onKey(TerminalKeys.DOWN) }
            TerminalKey(stringResource(R.string.terminal_key_up), icon = Icons.Rounded.KeyboardArrowUp) { onKey(TerminalKeys.UP) }
            TerminalKey(stringResource(R.string.terminal_key_right), icon = Icons.Rounded.KeyboardArrowRight) { onKey(TerminalKeys.RIGHT) }
            TerminalKeys.symbols.forEach { symbol -> TerminalKey(symbol, symbol) { onKey(symbol) } }
            Spacer(Modifier.width(Space.s))
        }
        IconAction(Icons.Rounded.KeyboardHide, stringResource(R.string.terminal_hide_keyboard), tint = TerminalPalette.ink, onClick = onHide)
    }
}

@Composable private fun TerminalKey(description: String, label: String? = null, icon: ImageVector? = null, active: Boolean = false, onClick: () -> Unit) {
    val fill = if (active) MaterialTheme.colorScheme.primary else TerminalPalette.keyFill
    val ink = if (active) MaterialTheme.colorScheme.onPrimary else TerminalPalette.ink
    Box(Modifier.defaultMinSize(minWidth = 40.dp, minHeight = 40.dp).clip(RoundedCornerShape(8.dp)).background(fill)
        .clickable(role = Role.Button, onClick = onClick).semantics { contentDescription = description }
        .padding(horizontal = 10.dp), contentAlignment = Alignment.Center) {
        if (icon != null) Icon(icon, null, Modifier.size(20.dp), tint = ink)
        else Text(label.orEmpty(), style = MaterialTheme.typography.labelLarge.copy(fontFamily = FontFamily.Monospace, fontSize = 15.sp), color = ink)
    }
}

@Composable private fun TerminalNotice(icon: ImageVector, title: String, message: String, action: String, onAction: () -> Unit) {
    Column(Modifier.widthIn(max = 340.dp).padding(horizontal = Space.xl), horizontalAlignment = Alignment.CenterHorizontally,
        verticalArrangement = Arrangement.spacedBy(Space.m)) {
        Icon(icon, null, Modifier.size(40.dp), tint = TerminalPalette.muted)
        Text(title, Modifier.semantics { heading() }, style = MaterialTheme.typography.titleLarge, color = TerminalPalette.ink, textAlign = TextAlign.Center)
        Text(message, style = MaterialTheme.typography.bodyMedium, color = TerminalPalette.muted, textAlign = TextAlign.Center)
        PrimaryButton(action, Modifier.padding(top = Space.s), onClick = onAction)
    }
}

/** Before the first connection, or after the shell was left running: what it is, and one way to start. */
@Composable internal fun TerminalStartState(heading: String, phase: ShellState, onOpen: () -> Unit) {
    val detached = phase == ShellState.Detached
    Box(Modifier.fillMaxSize(), contentAlignment = Alignment.Center) {
        if (detached) EmptyState(Icons.Rounded.Terminal, stringResource(R.string.terminal_title_detached),
            stringResource(R.string.terminal_message_detached), action = stringResource(R.string.terminal_reconnect), onAction = onOpen)
        else EmptyState(Icons.Rounded.Terminal, heading, stringResource(R.string.terminal_start_message),
            action = stringResource(R.string.terminal_open), onAction = onOpen)
    }
}

/** Shown instead of a terminal when this month's cloud workspace hours are used up. */
@Composable internal fun TerminalQuotaState(onPlans: () -> Unit) {
    Readable(Modifier.fillMaxSize()) {
        Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(Space.xl),
            horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(Space.l)) {
            Icon(Icons.Rounded.Schedule, null, Modifier.size(48.dp).padding(top = Space.l), tint = Tone.Warning.colors().content)
            Text(stringResource(R.string.terminal_quota_title), Modifier.semantics { heading() },
                style = MaterialTheme.typography.headlineSmall, textAlign = TextAlign.Center)
            Text(stringResource(R.string.terminal_quota_message), style = MaterialTheme.typography.bodyLarge,
                color = MaterialTheme.colorScheme.onSurfaceVariant, textAlign = TextAlign.Center)
            PrimaryButton(stringResource(R.string.terminal_view_plans), onClick = onPlans)
            Text(stringResource(R.string.terminal_quota_cli), style = MaterialTheme.typography.bodySmall,
                color = MaterialTheme.colorScheme.onSurfaceVariant, textAlign = TextAlign.Center)
        }
    }
}
