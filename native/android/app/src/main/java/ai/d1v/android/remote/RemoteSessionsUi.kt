package ai.d1v.android.remote

import ai.d1v.android.R
import ai.d1v.android.ui.*
import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.background
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.*
import androidx.compose.material.icons.rounded.*
import androidx.compose.material3.*
import androidx.compose.material3.pulltorefresh.PullToRefreshBox
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import kotlinx.coroutines.delay

/** One computer: its sessions, and in a wide window the conversation beside them. */
@Composable internal fun OpenComputer(c: RemoteController, positions: MutableMap<Pair<String, String>, ScrollAnchor>) {
    var creating by remember(c.computer?.id) { mutableStateOf(false) }
    var access by remember(c.computer?.id) { mutableStateOf(false) }
    BoxWithConstraints(Modifier.fillMaxSize()) {
        val wide = maxWidth >= 680.dp
        val listWidth = minOf(360.dp, maxWidth * 0.4f)
        val selected = c.selected
        val conversation: @Composable () -> Unit = {
            val location = requireNotNull(c.computer).id to requireNotNull(c.selected)
            key(location) {
                Conversation(c, embedded = wide, anchor = positions[location]) { anchor ->
                    positions[location] = anchor
                    if (positions.size > 100) positions.remove(positions.keys.first())
                }
            }
        }
        val list: @Composable () -> Unit = { Sessions(c, selected.takeIf { wide }, info = { access = true }, create = { creating = true }) }
        if (wide) Row(Modifier.fillMaxSize()) {
            Box(Modifier.width(listWidth).fillMaxHeight()) { list() }
            VerticalDivider(color = MaterialTheme.colorScheme.outlineVariant)
            Box(Modifier.weight(1f).fillMaxHeight()) {
                if (selected != null) conversation()
                else EmptyState(Icons.Outlined.Forum, stringResource(R.string.remote_select_session), modifier = Modifier.align(Alignment.Center))
            }
        } else if (selected != null) conversation() else list()
    }
    if (creating) NewSession(c) { creating = false }
    if (access) AccessSheet(c) { access = false }
}

/** Under the title while the computer is not connected. */
@Composable internal fun ConnectionBar(c: RemoteController) {
    val phase = c.phase
    if (phase == Phase.CONNECTED || phase == Phase.IDLE) return
    val fault = c.fault
    val working = phase == Phase.CONNECTING || phase == Phase.SECURING || phase == Phase.SUSPENDED ||
        (phase == Phase.RECONNECTING && fault != "offline")
    val message = when {
        phase == Phase.RECONNECTING && fault == "network" -> stringResource(R.string.remote_reconnecting)
        fault != null -> stringResource(reasonText(fault))
        else -> stringResource(R.string.remote_connecting)
    }
    val canRetry = phase == Phase.RECONNECTING || (phase == Phase.STOPPED && fault !in setOf("removed", "not_paired", "unauthorized"))
    val colors = MaterialTheme.colorScheme
    Row(Modifier.fillMaxWidth().background(colors.surfaceContainer).heightIn(min = 44.dp).padding(start = Space.l, end = Space.xs)
        .semantics { liveRegion = LiveRegionMode.Polite }, verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(Space.m)) {
        if (working) CircularProgressIndicator(Modifier.size(16.dp), strokeWidth = 2.dp)
        else Icon(Icons.Rounded.Warning, null, Modifier.size(18.dp), tint = Tone.Warning.colors().content)
        Text(message, Modifier.weight(1f).padding(vertical = Space.s), style = MaterialTheme.typography.bodyMedium)
        if (canRetry) TextButton(c::retry) { Text(stringResource(R.string.ui_retry)) }
        else Spacer(Modifier.width(Space.m))
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable private fun Sessions(c: RemoteController, highlighted: String?, info: () -> Unit, create: () -> Unit) {
    var search by remember(c.computer?.id) { mutableStateOf("") }
    var pulled by remember { mutableStateOf(false) }
    var archiving by remember { mutableStateOf<AgentSession?>(null) }
    LaunchedEffect(pulled) { if (pulled) { delay(1_000); pulled = false } }
    val pending = c.timeline.approvals.values.map { it.session }.toSet()
    val sections = remember(c.sessions, search, pending) { sessionSections(c.sessions, search, pending) }
    Column(Modifier.fillMaxSize()) {
        TopBar(c.computer?.name.orEmpty(), c::leaveHost) {
            IconAction(Icons.Outlined.Info, stringResource(R.string.remote_access), enabled = c.grant != null, onClick = info)
            IconAction(Icons.Rounded.Add, stringResource(R.string.remote_new_session), enabled = c.mayCreate, onClick = create)
        }
        ConnectionBar(c)
        c.createError?.takeIf { !c.creating }?.let {
            Banner(it.string(), Tone.Danger, Modifier.padding(horizontal = Space.l, vertical = Space.xs),
                action = stringResource(R.string.remote_dismiss), onAction = { c.createError = null })
        }
        PullToRefreshBox(pulled, onRefresh = { pulled = true; c.retry() }, Modifier.weight(1f).fillMaxWidth()) {
            Readable(Modifier.fillMaxSize()) {
                LazyColumn(Modifier.fillMaxSize(), contentPadding = PaddingValues(horizontal = Space.l, vertical = Space.s),
                    verticalArrangement = Arrangement.spacedBy(Space.s)) {
                    if (c.sessions.isNotEmpty()) item("search") { SearchField(search, { search = it }, stringResource(R.string.remote_search)) }
                    sections.forEach { (folder, sessions) ->
                        item("header:$folder") {
                            Text(if (folder.isEmpty()) stringResource(R.string.remote_needs_answer) else sessions.first().folderName,
                                Modifier.padding(start = Space.xs, top = Space.m).semantics { heading() }, style = MaterialTheme.typography.titleSmall,
                                color = if (folder.isEmpty()) Tone.Warning.colors().content else MaterialTheme.colorScheme.onSurfaceVariant)
                        }
                        item(folder.ifEmpty { "waiting" }) {
                            Card {
                                sessions.forEachIndexed { index, session ->
                                    if (index > 0) RowDivider(IconRowInset)
                                    SessionRow(session, session.id in pending, folder.isEmpty(), session.id == highlighted, c.ready,
                                        open = { c.openSession(session.id) }, archive = { archiving = session }.takeIf { c.mayWrite(session) })
                                }
                            }
                        }
                    }
                    if (sections.isEmpty()) item("none") {
                        when {
                            c.sessions.isNotEmpty() -> EmptyState(Icons.Rounded.Search, stringResource(R.string.remote_no_match),
                                stringResource(R.string.remote_no_match_detail))
                            c.ready && c.sessionsListed -> EmptyState(Icons.Outlined.Forum, stringResource(R.string.remote_no_sessions),
                                stringResource(R.string.remote_no_sessions_detail))
                            c.phase == Phase.CONNECTING || c.phase == Phase.SECURING -> Progress()
                            else -> EmptyState(Icons.Rounded.DesktopAccessDisabled, stringResource(R.string.remote_not_connected),
                                stringResource(R.string.remote_not_connected_detail))
                        }
                    }
                }
            }
        }
    }
    archiving?.let { session ->
        ArchiveConfirm({ archiving = null }) { archiving = null; c.archive(session) }
    }
}

@Composable internal fun ArchiveConfirm(close: () -> Unit, confirm: () -> Unit) =
    Confirm(stringResource(R.string.remote_archive_confirm), stringResource(R.string.remote_archive_note), stringResource(R.string.remote_archive),
        close = close, confirm = confirm)

@OptIn(ExperimentalFoundationApi::class, ExperimentalLayoutApi::class)
@Composable private fun SessionRow(session: AgentSession, pending: Boolean, showFolder: Boolean, selected: Boolean, enabled: Boolean,
    open: () -> Unit, archive: (() -> Unit)?) {
    var menu by remember { mutableStateOf(false) }
    val colors = MaterialTheme.colorScheme
    val state = if (pending) "waiting" else session.state
    val (icon, label, tint) = when {
        state == "waiting" -> Triple(Icons.Rounded.PanTool, R.string.remote_status_waiting, Tone.Warning.colors().content)
        state == "running" -> Triple(Icons.Rounded.MotionPhotosOn, R.string.remote_status_running, colors.primary)
        state == "interrupted" -> Triple(Icons.Rounded.ErrorOutline, R.string.remote_status_interrupted, colors.error)
        session.lastSeq == 0L -> Triple(Icons.Outlined.Circle, R.string.remote_status_new, colors.onSurfaceVariant)
        else -> Triple(Icons.Rounded.CheckCircleOutline, R.string.remote_status_done, colors.onSurfaceVariant)
    }
    Box {
        Row(Modifier.fillMaxWidth().background(if (selected) colors.primaryContainer else colors.surfaceContainerLowest)
            .combinedClickable(enabled = enabled, role = Role.Button, onClick = open,
                onLongClick = archive?.let { { menu = true } }, onLongClickLabel = stringResource(R.string.remote_more))
            .padding(horizontal = Space.l, vertical = Space.m), horizontalArrangement = Arrangement.spacedBy(Space.m),
            verticalAlignment = Alignment.CenterVertically) {
            Text(session.emoji.ifBlank { "💬" }, Modifier.width(24.dp), style = MaterialTheme.typography.titleLarge)
            Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(3.dp)) {
                Text(session.title.ifBlank { stringResource(R.string.remote_untitled) }, style = MaterialTheme.typography.bodyLarge,
                    maxLines = 2, overflow = TextOverflow.Ellipsis)
                FlowRow(horizontalArrangement = Arrangement.spacedBy(Space.s)) {
                    Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(Space.xs)) {
                        Icon(icon, null, Modifier.size(13.dp), tint = tint)
                        Text(stringResource(label), style = MaterialTheme.typography.bodySmall, color = tint)
                    }
                    if (session.updatedAt > 0) Text(relativeTime(session.updatedAt), style = MaterialTheme.typography.bodySmall, color = colors.onSurfaceVariant)
                    if (showFolder) Text(session.folderName, style = MaterialTheme.typography.bodySmall, color = colors.onSurfaceVariant,
                        maxLines = 1, overflow = TextOverflow.Ellipsis)
                }
            }
            Chevron()
        }
        DropdownMenu(menu, { menu = false }) {
            DropdownMenuItem({ Text(stringResource(R.string.remote_archive)) }, { menu = false; archive?.invoke() },
                leadingIcon = { Icon(Icons.Outlined.Archive, null) })
        }
    }
}

/** What this device may do on the computer, and removing it. */
@Composable internal fun AccessSheet(c: RemoteController, close: () -> Unit) {
    val host = c.computer ?: return
    val level = c.grant ?: return
    var forgetting by remember { mutableStateOf(false) }
    Sheet(stringResource(R.string.remote_access), close) {
        Column(Modifier.verticalScroll(rememberScrollState()).padding(horizontal = Space.l).padding(bottom = Space.xl),
            verticalArrangement = Arrangement.spacedBy(Space.m)) {
            Card {
                ListRow(stringResource(level.label()), subtitle = host.name, icon = Icons.Rounded.VerifiedUser)
                RowDivider()
                Text(stringResource(when (level) {
                    Grant.VIEW -> R.string.remote_explain_view
                    Grant.CONTROL -> R.string.remote_explain_control
                    Grant.FULL -> R.string.remote_explain_full
                }) + " " + stringResource(R.string.remote_change_on_mac), Modifier.padding(Space.l),
                    style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
            }
            Card { ListRow(stringResource(R.string.remote_forget), danger = true, onClick = { forgetting = true }) }
        }
    }
    if (forgetting) Confirm(stringResource(R.string.remote_forget_title, host.name), stringResource(R.string.remote_forget_detail),
        stringResource(R.string.remote_forget_action), danger = true, close = { forgetting = false }) { forgetting = false; close(); c.forgetComputer() }
}
