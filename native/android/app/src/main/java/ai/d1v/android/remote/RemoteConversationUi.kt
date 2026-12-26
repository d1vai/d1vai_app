package ai.d1v.android.remote

import ai.d1v.android.R
import ai.d1v.android.ui.*
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.*
import androidx.compose.material.icons.rounded.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.platform.LocalSoftwareKeyboardController
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import kotlinx.coroutines.launch

/** One session: the transcript, what it is asking, and the composer. */
@Composable internal fun Conversation(c: RemoteController, embedded: Boolean, anchor: ScrollAnchor?, onAnchor: (ScrollAnchor) -> Unit) {
    val session = c.session
    var diff by remember { mutableStateOf<FileDiff?>(null) }
    var menu by remember { mutableStateOf(false) }
    var archiving by remember { mutableStateOf(false) }
    var dismissed by remember { mutableStateOf<String?>(null) }
    var sent by remember { mutableIntStateOf(0) }
    val field = remember { FocusRequester() }
    val keyboard = LocalSoftwareKeyboardController.current
    /** The plan the user chose to change: the message field says what to write. */
    var changing by remember(c.selected) { mutableStateOf<Long?>(null) }
    Column(Modifier.fillMaxSize()) {
        val title = listOfNotNull(session?.emoji?.ifBlank { null }, session?.title?.ifBlank { null } ?: stringResource(R.string.remote_untitled)).joinToString(" ")
        TopBar(title, if (embedded) null else c::leaveSession, if (embedded) session?.folderName else c.computer?.name) {
            Box {
                IconAction(Icons.Rounded.MoreHoriz, stringResource(R.string.remote_more), enabled = c.mayWrite && !c.busy) { menu = true }
                DropdownMenu(menu, { menu = false }) {
                    DropdownMenuItem({ Text(stringResource(R.string.remote_archive)) }, { menu = false; archiving = true },
                        leadingIcon = { Icon(Icons.Outlined.Archive, null) })
                }
            }
        }
        ConnectionBar(c)
        BoxWithConstraints(Modifier.weight(1f).fillMaxWidth()) {
            val height = maxHeight
            Column(Modifier.fillMaxSize()) {
                Box(Modifier.weight(1f).fillMaxWidth()) { Transcript(c, anchor, onAnchor, sent) { diff = it } }
                Readable {
                    Column(Modifier.fillMaxWidth().padding(horizontal = Space.m), verticalArrangement = Arrangement.spacedBy(Space.s)) {
                        c.failure?.takeIf { !c.loadFailed }?.let {
                            Banner(it.string(), Tone.Danger, action = stringResource(R.string.remote_dismiss), onAction = c::dismissFailure)
                        }
                        if (c.deliveryUnconfirmed && !c.busy) Banner(stringResource(R.string.remote_delivery_uncertain), Tone.Warning,
                            action = stringResource(R.string.remote_dismiss), onAction = c::dismissFailure)
                        // An approval first; else an open plan; else the question the last turn ended with.
                        val approval = c.timeline.approvals.values.firstOrNull()
                        val question = c.timeline.question
                        val plan = c.openPlan
                        if (approval != null) PinnedCard(height * 0.62f) {
                            ApprovalCard(approval, c.timeline.approvals.size - 1, c.computer?.name.orEmpty(),
                                full = c.grant == Grant.FULL,
                                enabled = c.mayWrite && !c.busy, openDiff = { diff = it }) { c.respond(approval, it) }
                        } else if (plan != null) PinnedCard(height * 0.62f, border = false) {
                            val message = stringResource(R.string.remote_plan_carry_out)
                            val preset = session?.preset.orEmpty()
                            PlanActions(preset, c.mayWrite && !c.busy, writeReason(c.ready, c.grant, preset),
                                change = { changing = plan; field.requestFocus(); keyboard?.show() }) { sent++; c.carryOutPlan(message) }
                        } else if (question != null && session?.state == "idle" && question.prompt != dismissed) PinnedCard(height * 0.5f, border = false) {
                            QuestionCard(question, c.mayWrite && !c.busy,
                                dismiss = { dismissed = question.prompt }) { sent++; c.send(it) }
                        }
                    }
                }
            }
        }
        Composer(c, field, changing = changing != null && changing == c.openPlan) { sent++ }
    }
    diff?.let { DiffSheet(it) { diff = null } }
    if (archiving) ArchiveConfirm({ archiving = false }) { archiving = false; c.archive() }
}

@Composable private fun Transcript(c: RemoteController, anchor: ScrollAnchor?, onAnchor: (ScrollAnchor) -> Unit, sent: Int, openDiff: (FileDiff) -> Unit) {
    val session = c.session
    if (!c.loaded && c.timeline.rows.isEmpty()) {
        when {
            c.loadFailed -> FailedState(R.string.remote_load_failed, c::retrySession)
            c.ready || c.phase == Phase.CONNECTING || c.phase == Phase.SECURING -> Progress()
            else -> EmptyState(Icons.Rounded.DesktopAccessDisabled, stringResource(R.string.remote_not_connected),
                stringResource(R.string.remote_not_connected_detail))
        }
        return
    }
    val rows = remember(c.timeline.rows) { segments(c.timeline.rows.values) }
    val working = session?.state == "running" && c.timeline.approvals.isEmpty()
    // The last group of steps already says what is happening.
    val liveSteps = working && c.liveText.isBlank() && (rows.lastOrNull() as? Segment.Steps)?.rows?.any { it.tool?.running == true } == true
    val below = listOfNotNull("working".takeIf { working && !liveSteps }, "live".takeIf { c.liveText.isNotBlank() })
    val list = rememberLazyListState()
    val scope = rememberCoroutineScope()
    var restored by remember { mutableStateOf(false) }
    var follow by remember { mutableStateOf(anchor?.newest != false) }
    val latest = remember(list) { derivedStateOf { list.firstVisibleItemIndex == 0 && list.firstVisibleItemScrollOffset <= 12 } }
    LaunchedEffect(c.loaded, rows.size) {
        if (c.loaded && !restored) {
            anchor?.let { scrollIndex(it, rows.map(Segment::key), below) }?.let { (i, off) -> list.scrollToItem(i, off) }
            restored = true
        }
    }
    LaunchedEffect(restored, list) {
        if (restored) snapshotFlow {
            val index = list.firstVisibleItemIndex
            val item = list.layoutInfo.visibleItemsInfo.firstOrNull { it.index == index }
            ScrollAnchor(item?.key, list.firstVisibleItemScrollOffset, latest.value) to list.isScrollInProgress
        }.collect { (position, scrolling) ->
            // Inserting a new row can shift a formerly visible key to index 1 even if the
            // user never scrolled. Preserve auto-follow until the user actually scrolls.
            if (scrolling || position.newest) follow = position.newest
            onAnchor(position)
        }
    }
    // Keyed list retains older content while the agent is writing; follow only when already at latest.
    LaunchedEffect(c.timeline.seen, below.size, restored) { if (restored && follow) list.scrollToItem(0) }
    LaunchedEffect(sent) { if (sent > 0) { follow = true; list.scrollToItem(0) } }
    Box(Modifier.fillMaxSize()) {
        Readable(Modifier.fillMaxSize()) {
            LazyColumn(Modifier.fillMaxSize(), state = list, reverseLayout = true, contentPadding = PaddingValues(Space.l),
                verticalArrangement = Arrangement.spacedBy(Space.l, Alignment.Top)) {
                items(below, key = { it }) { item ->
                    if (item == "live") MarkdownText(c.liveText)
                    else RunningLine(stringResource(R.string.remote_working), c.timeline.runningSince)
                }
                items(rows.asReversed(), key = { it.key }) { segment ->
                    val isLast = segment === rows.last()
                    TranscriptSegment(segment, live = isLast && session?.state == "running", isLast = isLast,
                        send = if (c.mayWrite && !c.busy) { text -> c.send(text) } else null,
                        waiting = c.timeline.approvals.isNotEmpty(), openDiff = openDiff)
                }
                if (c.hasOlder) item("history") {
                    Box(Modifier.fillMaxWidth(), contentAlignment = Alignment.Center) {
                        if (c.loadingOlder) CircularProgressIndicator(Modifier.size(20.dp), strokeWidth = 2.dp)
                        else TextButton(c::older, enabled = c.loaded) { Text(stringResource(R.string.remote_load_earlier)) }
                    }
                }
                if (rows.isEmpty() && c.loaded && below.isEmpty()) item("empty") {
                    Text(stringResource(R.string.remote_empty_chat), Modifier.fillMaxWidth().padding(Space.xxl), textAlign = TextAlign.Center,
                        color = MaterialTheme.colorScheme.onSurfaceVariant)
                }
            }
        }
        if (!latest.value && rows.isNotEmpty()) FilledTonalIconButton({ follow = true; scope.launch { list.animateScrollToItem(0) } },
            Modifier.align(Alignment.BottomCenter).padding(bottom = Space.s)) {
            Icon(Icons.Rounded.ArrowDownward, stringResource(R.string.remote_latest))
        }
    }
}
