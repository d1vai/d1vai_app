package ai.d1v.android.remote

import ai.d1v.android.R
import ai.d1v.android.ui.*
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.*
import androidx.compose.material3.*
import androidx.compose.material3.pulltorefresh.PullToRefreshBox
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.res.pluralStringResource
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp

/** The account's computers with Cloud Computer on. */
@OptIn(ExperimentalMaterial3Api::class)
@Composable internal fun Computers(c: RemoteController, upgrade: () -> Unit) {
    var offline by remember { mutableStateOf<Computer?>(null) }
    var paused by remember { mutableStateOf<Computer?>(null) }
    var pulled by remember { mutableStateOf(false) }
    LaunchedEffect(c.loading) { if (!c.loading) pulled = false }
    fun tap(host: Computer) = when {
        host.paused -> paused = host
        !host.online -> offline = host
        else -> c.open(host)
    }
    Column(Modifier.fillMaxSize()) {
        Readable { LargeTitle(stringResource(R.string.ui_computers)) }
        PullToRefreshBox(isRefreshing = pulled && c.loading, onRefresh = { pulled = true; c.refresh() }, modifier = Modifier.weight(1f).fillMaxWidth()) {
            val error = c.listError
            when {
                c.hosts.isNotEmpty() -> Readable(Modifier.fillMaxSize()) {
                    LazyColumn(Modifier.fillMaxSize(), contentPadding = PaddingValues(horizontal = Space.l, vertical = Space.s),
                        verticalArrangement = Arrangement.spacedBy(Space.m)) {
                        if (error != null) item { Banner(error.string(), Tone.Danger, action = stringResource(R.string.ui_retry), onAction = c::refresh) }
                        item {
                            Card {
                                c.hosts.forEachIndexed { index, host ->
                                    if (index > 0) RowDivider(68.dp)
                                    ComputerRow(host) { tap(host) }
                                }
                            }
                        }
                        item {
                            Column(Modifier.padding(horizontal = Space.l), verticalArrangement = Arrangement.spacedBy(Space.xs)) {
                                c.limit?.covered?.let { Footnote(pluralStringResource(R.plurals.remote_coverage, it, it)) }
                                Footnote(stringResource(R.string.remote_encrypted))
                            }
                        }
                    }
                }
                c.hasListed -> LazyColumn(Modifier.fillMaxSize()) { item { Readable { NoComputers(c.account) } } }
                error != null -> LazyColumn(Modifier.fillMaxSize()) { item { FailedState(error.res, c::refresh) } }
                else -> SkeletonRows(3)
            }
        }
    }
    offline?.let { host ->
        AlertDialog({ offline = null }, title = { Text(stringResource(R.string.remote_is_offline, host.name), style = MaterialTheme.typography.titleLarge) },
            text = { Text(stringResource(R.string.remote_offline_detail)) }, containerColor = MaterialTheme.colorScheme.surfaceContainerLowest,
            confirmButton = { TextButton({ offline = null }) { Text(stringResource(R.string.remote_ok)) } })
    }
    paused?.let { host ->
        PausedDialog(host, c.limit, close = { paused = null }, use = { paused = null; c.use(host) { if (it.online) c.open(it) } },
            upgrade = { paused = null; upgrade() })
    }
    c.switchError?.let { note ->
        AlertDialog({ c.switchError = null }, title = { Text(stringResource(R.string.remote_went_wrong), style = MaterialTheme.typography.titleLarge) },
            text = { Text(note.string()) }, containerColor = MaterialTheme.colorScheme.surfaceContainerLowest,
            confirmButton = { TextButton({ c.switchError = null }) { Text(stringResource(R.string.remote_ok)) } })
    }
}

/** The plan does not cover this computer: take it in place of another one, or upgrade. */
@Composable internal fun PausedDialog(host: Computer, limit: HostLimit?, close: () -> Unit, use: () -> Unit, upgrade: () -> Unit) {
    val choice = stringResource(R.string.remote_paused_choice)
    val message = limit?.covered?.let { pluralStringResource(R.plurals.remote_coverage, it, it) + " " + choice } ?: choice
    AlertDialog(close, containerColor = MaterialTheme.colorScheme.surfaceContainerLowest,
        title = { Text(stringResource(R.string.remote_is_paused, host.name), style = MaterialTheme.typography.titleLarge) },
        text = { Text(message) },
        confirmButton = {
            Column(Modifier.fillMaxWidth(), horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(Space.s)) {
                PrimaryButton(stringResource(R.string.remote_use_instead), onClick = use)
                SecondaryButton(stringResource(R.string.remote_upgrade), onClick = upgrade)
                TextButton(close) { Text(stringResource(R.string.ui_cancel)) }
            }
        })
}

@Composable private fun Footnote(text: String) =
    Text(text, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)

@Composable internal fun ComputerCard(host: Computer, onConnect: () -> Unit) = Card { ComputerRow(host, onConnect) }

/** Name, presence, and what this device may do there. */
@Composable private fun ComputerRow(host: Computer, onTap: () -> Unit) {
    val c = MaterialTheme.colorScheme
    val seen = host.lastSeen
    val level = host.access
    val detail = when {
        host.paused -> stringResource(R.string.remote_paused_by_plan)
        !host.online && seen != null -> stringResource(R.string.remote_last_seen, relativeTime(seen))
        level != null -> stringResource(R.string.remote_allowed_level, stringResource(level.label()))
        host.allowed -> stringResource(R.string.remote_allowed)
        else -> stringResource(R.string.remote_needs_approval)
    }
    Row(Modifier.fillMaxWidth().clickable(role = Role.Button, onClickLabel = stringResource(R.string.remote_connect), onClick = onTap)
        .alpha(if (host.online) 1f else 0.55f).padding(horizontal = Space.l, vertical = Space.m),
        verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(Space.l)) {
        Icon(computerIcon(host.name, host.platform), null, Modifier.size(32.dp), tint = if (host.online) c.primary else c.onSurfaceVariant)
        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
            Text(host.name, style = MaterialTheme.typography.titleMedium, maxLines = 2, overflow = TextOverflow.Ellipsis)
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                Box(Modifier.size(8.dp).background(if (host.online) Color(0xFF2FB457) else c.outline, CircleShape))
                Text(stringResource(if (host.online) R.string.remote_online else R.string.remote_offline),
                    style = MaterialTheme.typography.bodySmall, color = c.onSurfaceVariant)
            }
            Text(detail, style = MaterialTheme.typography.bodySmall,
                color = if (host.online && !host.allowed && !host.paused) c.primary else c.onSurfaceVariant)
        }
        if (host.online && !host.paused) Chevron()
    }
}

/** How to turn Cloud Computer on. */
@Composable private fun NoComputers(account: String) {
    val c = MaterialTheme.colorScheme
    Column(Modifier.fillMaxWidth().padding(horizontal = Space.xl, vertical = Space.xl), horizontalAlignment = Alignment.CenterHorizontally,
        verticalArrangement = Arrangement.spacedBy(Space.m)) {
        Icon(Icons.Rounded.DesktopMac, null, Modifier.size(52.dp), tint = c.primary)
        Text(stringResource(R.string.remote_use_mac), Modifier.semantics { heading() }, style = MaterialTheme.typography.headlineSmall, textAlign = TextAlign.Center)
        Text(stringResource(R.string.remote_use_mac_detail), style = MaterialTheme.typography.bodyMedium, color = c.onSurfaceVariant, textAlign = TextAlign.Center)
        Card(Modifier.padding(top = Space.m)) {
            Column(Modifier.padding(Space.l), verticalArrangement = Arrangement.spacedBy(Space.l)) {
                Step(1, stringResource(R.string.remote_step_sign_in, account))
                Step(2, stringResource(R.string.remote_step_turn_on))
                Step(3, stringResource(R.string.remote_step_appears))
            }
        }
    }
}

@Composable private fun Step(number: Int, text: String) {
    Row(horizontalArrangement = Arrangement.spacedBy(Space.m)) {
        Box(Modifier.size(24.dp).clip(CircleShape).background(MaterialTheme.colorScheme.primary).clearAndSetSemantics {}, contentAlignment = Alignment.Center) {
            Text("$number", style = MaterialTheme.typography.labelMedium, color = MaterialTheme.colorScheme.onPrimary)
        }
        Text(text, Modifier.weight(1f), style = MaterialTheme.typography.bodyLarge)
    }
}
