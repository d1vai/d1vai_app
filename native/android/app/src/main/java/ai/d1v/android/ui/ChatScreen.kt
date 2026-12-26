package ai.d1v.android.ui

import android.content.Context
import android.content.Intent
import androidx.compose.foundation.background
import androidx.compose.foundation.interaction.DragInteraction
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyListState
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.ArrowBack
import androidx.compose.material.icons.rounded.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.input.nestedscroll.NestedScrollConnection
import androidx.compose.ui.input.nestedscroll.NestedScrollSource
import androidx.compose.ui.input.nestedscroll.nestedScroll
import androidx.compose.ui.platform.LocalClipboardManager
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleEventObserver
import androidx.lifecycle.compose.LocalLifecycleOwner
import androidx.lifecycle.repeatOnLifecycle
import ai.d1v.android.R
import ai.d1v.android.data.*
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.collect

internal enum class ChatArea { Chat, Preview }

/** Routes: chat(id, name) */
@Composable internal fun ChatRoutes(route: Route) {
    val shell = LocalShell.current
    ChatScreen(shell.api, route.arg(0), route.arg(1))
}

/** What outlives the composition while the screen is on the stack: the live run and the chosen images. */
internal class ChatHold(val controller: ChatController) {
    val images = mutableStateListOf<ChatImage>()
    private var composer: ComposerState? = null
    fun composer(context: Context, project: String): ComposerState = composer ?: ChatPrefs(context.applicationContext).let { prefs ->
        ComposerState(prefs.draft(project)) { prefs.saveDraft(project, it) }.also { composer = it }
    }
}

/** The choices the iPhone app remembers, under the same names. */
internal class ChatPrefs(context: Context) {
    private val store = context.getSharedPreferences("d1v_chat", Context.MODE_PRIVATE)
    var engine: String
        get() = if (store.getString(ENGINE, null) in listOf("fast", "claude")) "claude" else "codex"
        set(value) = store.edit().putString(ENGINE, if (value == "claude") "fast" else "think_hard").apply()
    var model: String?
        get() = store.getString(MODEL, null)
        set(value) = store.edit().putString(MODEL, value).apply()
    fun draft(project: String) = store.getString("$DRAFT$project", "").orEmpty()
    fun saveDraft(project: String, text: String) =
        store.edit().apply { if (text.isEmpty()) remove("$DRAFT$project") else putString("$DRAFT$project", text) }.apply()
    private companion object {
        const val ENGINE = "project_chat_engine_mode"
        const val MODEL = "d1v_selected_model"
        const val DRAFT = "project_chat_draft:"
    }
}

/** Chat beside the preview from this width on. */
private val SplitWidth = 840.dp

@Composable internal fun ChatScreen(api: WorkspaceApi, project: String, name: String) {
    val shell = LocalShell.current
    val entry = LocalEntry.current
    val here = rememberCoroutineScope()
    val hold = remember(api, project, entry) {
        fun create(scope: CoroutineScope) = ChatHold(ChatController(api, project, scope))
        if (entry == null) create(here) else entry.kept.getOrPut("chat:$project") { create(entry.scope) } as ChatHold
    }
    val controller = hold.controller
    val owner = LocalLifecycleOwner.current
    DisposableEffect(controller, owner) {
        // On returning to the app, read server state; a fresh subscription does not submit a new turn.
        val observer = LifecycleEventObserver { _, ev ->
            if (ev == Lifecycle.Event.ON_START) controller.refresh()
            if (ev == Lifecycle.Event.ON_STOP) controller.endTail()
        }
        owner.lifecycle.addObserver(observer)
        onDispose { owner.lifecycle.removeObserver(observer); controller.endTail(); if (entry == null) controller.close() }
    }
    val state by controller.state.collectAsState()
    val service = remember(api) { ChatService(api) }

    var phase by remember { mutableStateOf(WorkspacePhase.Unknown) }
    val busy = state.sending || state.active != null
    LaunchedEffect(service, project, busy) {
        owner.lifecycle.repeatOnLifecycle(Lifecycle.State.STARTED) {
            while (true) {
                try { phase = service.workspace(project) }
                catch (e: CancellationException) { throw e }
                catch (_: Exception) { /* The strip keeps what it last knew; sending reports real failures. */ }
                delay(when { busy -> 10_000L; phase == WorkspacePhase.Ready -> 600_000L; phase == WorkspacePhase.Sleeping -> 60_000L; else -> 20_000L })
            }
        }
    }
    val exhausted = state.exhausted || phase == WorkspacePhase.Exhausted

    val preview = rememberLoadable(project) { service.previewUrl(project) }
    var area by rememberSaveable(project) { mutableStateOf(ChatArea.Chat) }
    var sidePane by rememberSaveable(project) { mutableStateOf(true) }
    val context = LocalContext.current
    val composer = remember(hold) { hold.composer(context, project) }
    val deployed = remember(state.rows) {
        state.rows.asReversed().firstNotNullOfOrNull { row ->
            if (row.role != ChatParts.ROLE) null else ChatParts.of(row).filterIsInstance<ChatPart.Deployment>()
                .lastOrNull { it.phase == DeployPhase.Succeeded }?.let { row.id to it.url?.let(ChatService::secureUrl) }
        }
    }
    val previewPane: @Composable (Modifier) -> Unit = { modifier ->
        val url = deployed?.second ?: preview.value
        ChatPreview(url, loading = url == null && preview.loading, error = if (url == null) preview.error else 0, retry = preview::reload,
            revision = deployed?.first, canAsk = !exhausted, modifier = modifier) {
            composer.draft = it
            area = ChatArea.Chat
        }
    }
    val openCode = { shell.nav.push("files", project, name) }
    val chat: @Composable (Modifier) -> Unit = { modifier ->
        ChatPane(api, service, hold, project, name, state, composer, exhausted, modifier) { area = ChatArea.Preview; sidePane = true }
    }
    val status: @Composable () -> Unit = {
        StatusStrip(if (exhausted) WorkspacePhase.Exhausted else if (state.sending && state.pending != null && phase != WorkspacePhase.Ready) WorkspacePhase.Starting else phase)
    }

    BoxWithConstraints(Modifier.fillMaxSize().testTag("chat:$project")) {
        val wide = maxWidth >= SplitWidth
        val short = maxHeight < 420.dp
        Column(Modifier.fillMaxSize()) {
            if (wide) {
                TopBar(name.ifBlank { stringResource(R.string.ui_chat) }, { shell.nav.pop() }) {
                    IconAction(Icons.Rounded.Code, stringResource(R.string.chat_code), onClick = openCode)
                    IconAction(Icons.Rounded.VerticalSplit, stringResource(if (sidePane) R.string.chat_hide_preview else R.string.chat_show_preview),
                        tint = if (sidePane) MaterialTheme.colorScheme.primary else MaterialTheme.colorScheme.onSurface) { sidePane = !sidePane }
                }
            } else {
                Row(Modifier.fillMaxWidth().heightIn(min = 56.dp).padding(horizontal = Space.xs), verticalAlignment = Alignment.CenterVertically) {
                    IconAction(Icons.AutoMirrored.Rounded.ArrowBack, stringResource(R.string.ui_back)) { shell.nav.pop() }
                    Box(Modifier.weight(1f).padding(horizontal = Space.xs), contentAlignment = Alignment.Center) {
                        // The third segment opens the files screen; it is never the selected one here.
                        Segmented(listOf(0 to stringResource(R.string.chat_chat), 1 to stringResource(R.string.chat_preview), 2 to stringResource(R.string.chat_code)),
                            area.ordinal, Modifier.widthIn(max = 300.dp)) { if (it == 2) openCode() else area = ChatArea.entries[it] }
                    }
                    if (this@BoxWithConstraints.maxWidth >= 380.dp) Spacer(Modifier.width(48.dp))
                }
            }
            if (!short) status()
            if (wide) Row(Modifier.weight(1f).fillMaxWidth()) {
                chat(if (sidePane) Modifier.width((this@BoxWithConstraints.maxWidth * 0.44f).coerceIn(360.dp, 520.dp)).fillMaxHeight()
                    else Modifier.weight(1f).fillMaxHeight())
                if (sidePane) {
                    VerticalDivider(color = MaterialTheme.colorScheme.outlineVariant)
                    previewPane(Modifier.weight(1f).fillMaxHeight())
                }
            } else {
                val pane = Modifier.weight(1f).fillMaxWidth()
                if (area == ChatArea.Chat) chat(pane) else previewPane(pane)
            }
        }
    }
}

/** A thin line under the bar with the workspace state. */
@Composable private fun StatusStrip(phase: WorkspacePhase) {
    val c = MaterialTheme.colorScheme
    val state = when (phase) {
        WorkspacePhase.Ready -> R.string.chat_ws_ready to Tone.Success
        WorkspacePhase.Starting -> R.string.chat_ws_starting to Tone.Warning
        WorkspacePhase.Sleeping -> R.string.chat_ws_sleeping to Tone.Neutral
        WorkspacePhase.Offline -> R.string.chat_ws_offline to Tone.Danger
        WorkspacePhase.Exhausted -> R.string.chat_ws_paused to Tone.Warning
        WorkspacePhase.Unknown -> null
    }
    if (state != null) Row(Modifier.fillMaxWidth().padding(horizontal = Space.l, vertical = 6.dp).semantics(mergeDescendants = true) {},
        verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
        val dot = when (state.second) {
            Tone.Success -> c.tertiary; Tone.Danger -> c.error; Tone.Warning -> Tone.Warning.colors().content; else -> c.outline
        }
        Box(Modifier.size(7.dp).background(dot, CircleShape))
        Text(stringResource(R.string.chat_workspace), style = MaterialTheme.typography.labelMedium, color = c.onSurfaceVariant, maxLines = 1)
        Text(stringResource(state.first), style = MaterialTheme.typography.labelMedium, color = c.onSurface, maxLines = 1,
            overflow = TextOverflow.Ellipsis)
    }
    HorizontalDivider(color = c.outlineVariant)
}

@Composable private fun ChatPane(
    api: WorkspaceApi, service: ChatService, hold: ChatHold, project: String, name: String, state: Conversation,
    composer: ComposerState, exhausted: Boolean, modifier: Modifier, openPreview: () -> Unit,
) {
    val shell = LocalShell.current
    val context = LocalContext.current
    val clipboard = LocalClipboardManager.current
    val controller = hold.controller
    val copied = stringResource(R.string.ui_copied)
    val actions = remember(clipboard, context, copied) {
        ChatActions(
            copy = { clipboard.setText(AnnotatedString(it)); shell.say(copied) },
            share = { text ->
                runCatching { context.startActivity(Intent.createChooser(Intent(Intent.ACTION_SEND).setType("text/plain").putExtra(Intent.EXTRA_TEXT, text), null)) }
                Unit
            },
            openPreview = openPreview,
        )
    }

    val list = rememberLazyListState()
    val nearPx = with(LocalDensity.current) { 72.dp.roundToPx() }
    var followTail by rememberSaveable(project) { mutableStateOf(true) }
    var userScrollSeen by remember { mutableStateOf(false) }
    val hasMore by remember { derivedStateOf { list.canScrollForward } }
    val scrollConnection = remember(list) {
        object : NestedScrollConnection {
            override fun onPreScroll(available: Offset, source: NestedScrollSource): Offset {
                // A finger, mouse wheel or accessibility input must win over live output.
                if (source == NestedScrollSource.UserInput && available.y != 0f) { followTail = false; userScrollSeen = true }
                return Offset.Zero
            }
        }
    }
    LaunchedEffect(list) {
        list.interactionSource.interactions.collect {
            if (it is DragInteraction.Start) { followTail = false; userScrollSeen = true }
        }
    }
    // Follow viewport measurements, not raw character counters. Geometry also changes when the
    // keyboard opens, a code block wraps, or the last streamed row grows beyond one viewport.
    LaunchedEffect(list, nearPx) {
        snapshotFlow { Triple(list.isScrollInProgress, followTail, tailGeometry(list)) }.collect { (moving, _, geometry) ->
            if (moving) {
                if (list.isScrollInProgress) { followTail = false; userScrollSeen = true }
            } else if (followTail && geometry.count > 0 && !geometry.atEnd) {
                // A layoutInfo snapshot can be delivered while LazyColumn is measuring. Do not
                // call scrollToItem/scrollBy here: they force a nested measure and Compose throws.
                // Wait for the next frame, re-check the reading intent, and request the position
                // for the next normal remeasure (Foundation 1.7+, no forceRemeasure).
                withFrameNanos { }
                if (followTail && !list.isScrollInProgress) requestLatest(list)
            } else if (!followTail && userScrollSeen && !list.isScrollInProgress) {
                // Only a user's completed scroll may re-enable following. Paging/history updates
                // and image/IME geometry changes must not silently jump an older reading position.
                followTail = geometry.nearEnd(nearPx)
                userScrollSeen = false
            }
        }
    }

    val running = state.active != null || state.sending
    // Decoding a structured row once is enough; streaming rebuilds the list many times a second.
    val decoded = remember { HashMap<String, List<ChatPart>>() }
    val items = remember(state.rows, running) {
        chatItems(state.rows, running) { row ->
            if (row.role == ChatParts.ROLE) decoded.getOrPut(row.text) { ChatParts.of(row) } else ChatParts.of(row)
        }
    }
    val open = rememberSaveable(project, saver = OpenRows) { mutableStateMapOf<String, Boolean>() }
    val expansion = remember(open) {
        Expansion({ open[it] == true }) { followTail = false; userScrollSeen = false; open[it] = open[it] != true }
    }

    Column(modifier) {
        Box(Modifier.weight(1f).fillMaxWidth()) {
            val empty = items.isEmpty() && state.pending == null
            when {
                empty && state.loading -> ChatSkeleton()
                empty && state.interrupted && state.error != 0 -> Box(Modifier.fillMaxSize(), contentAlignment = Alignment.Center) {
                    FailedState(state.error, controller::refresh)
                }
                empty -> ChatEmpty(name, !exhausted) { composer.draft = it }
                else -> Readable(Modifier.fillMaxSize()) {
                    LazyColumn(Modifier.fillMaxSize().nestedScroll(scrollConnection), state = list,
                        contentPadding = PaddingValues(horizontal = Space.l, vertical = Space.m),
                        verticalArrangement = Arrangement.spacedBy(14.dp)) {
                        if (state.hasEarlier) item(key = "paging") {
                            Box(Modifier.fillMaxWidth(), contentAlignment = Alignment.Center) {
                                if (state.paging) CircularProgressIndicator(Modifier.padding(Space.m).size(18.dp), strokeWidth = 2.dp)
                                else TextButton(onClick = { followTail = false; userScrollSeen = false; controller.earlier() }) {
                                    Text(stringResource(R.string.chat_earlier), style = MaterialTheme.typography.bodySmall)
                                }
                            }
                        }
                        items(items, key = { "message:" + it.id }, contentType = { it::class }) { ChatItemRow(it, expansion, actions) }
                        state.pending?.let { text -> item(key = "pending") { PendingMessage(text) } }
                        // A running call already shows its own spinner.
                        if (running && !items.lastOrNull().hasRunningCall()) item(key = "working") { WorkingRow() }
                    }
                }
            }
            if (!followTail && hasMore && items.isNotEmpty()) FilledIconButton(
                onClick = { userScrollSeen = false; followTail = true },
                modifier = Modifier.align(Alignment.BottomCenter).padding(bottom = Space.s).size(40.dp).testTag("jump-latest"),
                colors = IconButtonDefaults.filledIconButtonColors(MaterialTheme.colorScheme.surfaceContainerHighest, MaterialTheme.colorScheme.onSurface),
            ) { Icon(Icons.Rounded.ArrowDownward, stringResource(R.string.chat_jump_latest), Modifier.size(20.dp)) }
        }
        ChatComposer(api, service, hold, state, composer, exhausted) {
            userScrollSeen = false; followTail = true
        }
    }
}

private fun ChatItem?.hasRunningCall() =
    this is ChatItem.Activity && steps.any { (it.part as? ChatPart.Tool)?.status == ToolStatus.Processing }

private val OpenRows = androidx.compose.runtime.saveable.listSaver<androidx.compose.runtime.snapshots.SnapshotStateMap<String, Boolean>, String>(
    save = { map -> map.filterValues { it }.keys.toList() },
    restore = { keys -> mutableStateMapOf<String, Boolean>().apply { keys.forEach { put(it, true) } } },
)

@Composable private fun ChatSkeleton() {
    val label = stringResource(R.string.ui_loading)
    Readable(Modifier.fillMaxSize()) {
        Column(Modifier.padding(Space.l).clearAndSetSemantics { contentDescription = label; liveRegion = LiveRegionMode.Polite },
            verticalArrangement = Arrangement.spacedBy(Space.xl)) {
            Skeleton(Modifier.align(Alignment.End).fillMaxWidth(0.72f).height(58.dp))
            listOf(0.92f, 0.78f, 0.85f).forEach { width ->
                Column(verticalArrangement = Arrangement.spacedBy(Space.s)) {
                    Skeleton(Modifier.fillMaxWidth(width).height(14.dp))
                    Skeleton(Modifier.fillMaxWidth(width * 0.7f).height(14.dp))
                }
            }
        }
    }
}

internal data class TailGeometry(val count: Int, val lastVisible: Int, val overflow: Int) {
    val atEnd get() = count == 0 || (lastVisible == count - 1 && overflow <= 0)
    fun nearEnd(threshold: Int) = count > 0 && lastVisible == count - 1 && overflow <= threshold
}

private fun tailGeometry(list: LazyListState): TailGeometry {
    val layout = list.layoutInfo
    val last = layout.visibleItemsInfo.lastOrNull()
    return TailGeometry(layout.totalItemsCount, last?.index ?: -1,
        last?.let { it.offset + it.size + layout.afterContentPadding - layout.viewportEndOffset } ?: Int.MAX_VALUE)
}

/** Position a long final item at its actual bottom, not just its first visible line. */
internal fun tailItemOffset(itemSize: Int, viewportEnd: Int, afterPadding: Int): Int =
    (itemSize.toLong() + afterPadding.toLong() - viewportEnd.toLong()).coerceIn(0, Int.MAX_VALUE.toLong()).toInt()

private fun requestLatest(list: LazyListState) {
    val layout = list.layoutInfo
    val finalIndex = layout.totalItemsCount - 1
    if (finalIndex < 0 || !list.canScrollForward || list.isScrollInProgress) return
    val last = layout.visibleItemsInfo.lastOrNull()
    val offset = if (last?.index == finalIndex) tailItemOffset(last.size, layout.viewportEndOffset, layout.afterContentPadding) else 0
    // First request exposes a not-yet-visible final item. A subsequent normal measurement
    // supplies its height and, for oversized messages, requests just the required offset.
    list.requestScrollToItem(finalIndex, offset)
}
