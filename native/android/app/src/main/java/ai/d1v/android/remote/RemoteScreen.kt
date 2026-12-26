package ai.d1v.android.remote

import ai.d1v.android.data.D1vClient
import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import android.content.ContextWrapper
import android.os.Build
import android.os.PersistableBundle
import androidx.activity.ComponentActivity
import androidx.activity.compose.BackHandler
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleEventObserver
import kotlinx.coroutines.launch

/** The remote daemon is selected explicitly. No messages enter the cloud project transcript. */
@Composable
fun RemoteScreen(client: D1vClient, hideTabs: (Boolean) -> Unit) {
    val account by client.accountIdentity.collectAsState()
    if (account == null) { Text(tr("Sign in to see your computers.")); return }
    val context = LocalContext.current
    val c = remember(client, account) { RemoteController(context.applicationContext, client, requireNotNull(account)) }
    // Account-lifetime only. Never store a remote conversation or scroll history on disk.
    val positions = remember(c) { linkedMapOf<Pair<String, String>, ScrollAnchor>() }
    DisposableEffect(c) {
        var base: Context? = context
        while (base is ContextWrapper && base !is ComponentActivity) base = base.baseContext
        val life = (base as? ComponentActivity)?.lifecycle
        val observer = LifecycleEventObserver { _, event ->
            if (event == Lifecycle.Event.ON_STOP) c.suspendScreen()
            if (event == Lifecycle.Event.ON_START) c.resumeScreen()
        }
        life?.addObserver(observer)
        c.refresh()
        onDispose { life?.removeObserver(observer); c.close(); positions.clear() }
    }
    val back = {
        when { c.selected != null -> c.leaveSession(); c.computer != null -> c.leaveHost(); }
    }
    val inside = c.computer != null
    LaunchedEffect(inside) { hideTabs(inside) }
    DisposableEffect(Unit) { onDispose { hideTabs(false) } }
    BackHandler(inside, back)
    Column(Modifier.fillMaxSize().padding(horizontal = 16.dp, vertical = 8.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            OutlinedButton(onClick = back, contentPadding = PaddingValues(horizontal = 12.dp, vertical = 8.dp)) { Text(tr("Back")) }
            Column(Modifier.weight(1f)) {
                val title = c.sessions.firstOrNull { it.id == c.selected }?.title?.takeIf(String::isNotBlank)
                    ?: c.computer?.name ?: tr("Computers")
                Text(title, Modifier.semantics { heading() }, style = MaterialTheme.typography.titleLarge, maxLines = 1, overflow = TextOverflow.Ellipsis)
                val subtitle = if (c.selected == null) tr("Paired coding sessions") else c.computer?.name.orEmpty()
                Text(subtitle, style = MaterialTheme.typography.bodySmall, maxLines = 1, overflow = TextOverflow.Ellipsis)
            }
        }
        Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            StatusBadge(tr(c.status), emphasized = c.ready, announce = true)
            c.grant?.let { StatusBadge(tr(it.wire), emphasized = it == Grant.FULL) }
        }
        if (c.failure != null || (c.deliveryUnconfirmed && !c.busy)) {
            Surface(shape = RoundedCornerShape(14.dp), color = MaterialTheme.colorScheme.errorContainer) {
                Column(Modifier.fillMaxWidth().padding(12.dp)) {
                    c.failure?.let { Text(tr(it), color = MaterialTheme.colorScheme.onErrorContainer, style = MaterialTheme.typography.bodyMedium, maxLines = 3) }
                    if (c.deliveryUnconfirmed && !c.busy) Text(tr("Delivery is not confirmed. Check this conversation before sending again."), color = MaterialTheme.colorScheme.onErrorContainer, style = MaterialTheme.typography.bodyMedium)
                    Row(horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                        if (!c.ready) TextButton(onClick = c::retry) { Text(tr("Reconnect")) }
                        else if (c.selected != null && !c.loaded) TextButton(onClick = c::retrySession) { Text(tr("Retry session")) }
                        TextButton(onClick = c::dismissFailure) { Text(tr("Dismiss")) }
                    }
                }
            }
        }
        when {
            c.computer == null -> {
                if (c.status == "Loading computers…") LinearProgressIndicator(Modifier.fillMaxWidth())
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Text(tr("Your computers"), Modifier.weight(1f), style = MaterialTheme.typography.titleMedium)
                    TextButton(onClick = c::refresh) { Text(tr("Refresh")) }
                }
                LazyColumn(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(10.dp)) {
                    if (c.hosts.isEmpty() && c.status != "Loading computers…") item {
                        if (c.failure != null) EmptyPanel(tr("Computers unavailable"), tr("Refresh to try again."))
                        else EmptyPanel(tr("No computers found"), tr("Enable Cloud Computer on D1V for desktop. Only your registered computers appear here."))
                    }
                    items(c.hosts.sortedWith(compareBy<Computer> { !it.online }.thenBy { it.name.lowercase() }), key = { it.id }) { host ->
                        ComputerCard(host) { c.open(host) }
                    }
                }
            }
            c.code != null || c.status == "Waiting for confirmation on the computer…" -> {
                Column(Modifier.weight(1f).verticalScroll(rememberScrollState())) {
                    PairingPanel(c.code, c::leaveHost)
                }
            }
            c.selected != null -> {
                val location = requireNotNull(c.computer).id to requireNotNull(c.selected)
                key(location) { Conversation(c, positions[location]) { anchor ->
                    positions[location] = anchor
                    if (positions.size > 100) positions.remove(positions.keys.first())
                } }
            }
            c.ready -> Sessions(c)
            else -> {
                Spacer(Modifier.height(12.dp))
                EmptyPanel(tr(if (c.status == "Opening encrypted connection…") "Securing connection" else "Connecting to computer"),
                    tr("This connection must be verified before coding sessions are available."))
                if (c.failure == null || c.status == "Reconnecting…") LinearProgressIndicator(Modifier.fillMaxWidth())
                OutlinedButton(onClick = c::leaveHost) { Text(tr("Cancel")) }
            }
        }
    }
}

@Composable
internal fun ComputerCard(host: Computer, onConnect: () -> Unit) {
    OutlinedCard(shape = RoundedCornerShape(14.dp), modifier = Modifier.fillMaxWidth()) {
        Column(Modifier.padding(14.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                Surface(color = MaterialTheme.colorScheme.surfaceContainerHighest, shape = RoundedCornerShape(10.dp)) {
                    Text(when (host.platform.lowercase()) { "macos" -> "Mac"; "windows" -> "Win"; "linux" -> "Linux"; else -> "PC" },
                        Modifier.padding(horizontal = 12.dp, vertical = 14.dp), style = MaterialTheme.typography.labelMedium)
                }
                Column(Modifier.weight(1f)) {
                    Text(host.name, style = MaterialTheme.typography.titleMedium, maxLines = 2, overflow = TextOverflow.Ellipsis)
                    Text(host.platform, color = MaterialTheme.colorScheme.onSurfaceVariant, style = MaterialTheme.typography.bodySmall)
                }
                StatusBadge(tr(if (host.online) "Online" else "Offline"), emphasized = host.online)
            }
            if (host.online) Button(onClick = onConnect, modifier = Modifier.fillMaxWidth()) { Text(tr("Connect")) }
            else Text(tr("Keep D1V and Cloud Computer running on the desktop."), style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
        }
    }
}

@Composable
internal fun PairingPanel(code: String?, onCancel: () -> Unit) {
    val context = LocalContext.current
    var copied by remember(code) { mutableStateOf(false) }
    Card(shape = RoundedCornerShape(20.dp), modifier = Modifier.fillMaxWidth()) {
        Column(Modifier.padding(24.dp), horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(14.dp)) {
            Text(tr("Confirm this device"), Modifier.semantics { heading() }, style = MaterialTheme.typography.headlineSmall)
            Text(tr("Compare the numbers on both devices. Approve on the computer only if they match."), style = MaterialTheme.typography.bodyLarge)
            if (code != null) {
                Surface(color = MaterialTheme.colorScheme.surface, shape = RoundedCornerShape(14.dp)) {
                    Text(code.chunked(3).joinToString(" "), Modifier.padding(horizontal = 12.dp, vertical = 20.dp),
                        style = MaterialTheme.typography.headlineLarge, fontFamily = FontFamily.Monospace)
                }
                OutlinedButton(onClick = {
                    val clipboard = context.getSystemService(Context.CLIPBOARD_SERVICE) as? ClipboardManager
                    if (clipboard != null) {
                        val item = ClipData.newPlainText("D1V pairing code", code)
                        if (Build.VERSION.SDK_INT >= 24) item.description.extras = PersistableBundle().apply { putBoolean("android.content.extra.IS_SENSITIVE", true) }
                        clipboard.setPrimaryClip(item); copied = true
                    }
                }, modifier = Modifier.fillMaxWidth()) { Text(tr(if (copied) "Code copied" else "Copy code")) }
            }
            LinearProgressIndicator(Modifier.fillMaxWidth())
            Text(tr("Waiting for desktop approval"), style = MaterialTheme.typography.bodyMedium)
            Text(tr("Copying the code does not approve the pairing. Do not share it with anyone else."), color = MaterialTheme.colorScheme.onSurfaceVariant, style = MaterialTheme.typography.bodySmall)
            TextButton(onClick = onCancel, modifier = Modifier.fillMaxWidth()) { Text(tr("Cancel pairing")) }
        }
    }
}

@Composable
private fun StatusBadge(label: String, emphasized: Boolean = false, announce: Boolean = false) {
    Surface(modifier = if (announce) Modifier.semantics { liveRegion = LiveRegionMode.Polite } else Modifier, shape = RoundedCornerShape(9.dp), color = if (emphasized) MaterialTheme.colorScheme.primaryContainer else MaterialTheme.colorScheme.surfaceContainerHigh,
        contentColor = if (emphasized) MaterialTheme.colorScheme.onPrimaryContainer else MaterialTheme.colorScheme.onSurfaceVariant) {
        Text(label, Modifier.padding(horizontal = 9.dp, vertical = 5.dp), style = MaterialTheme.typography.labelMedium, maxLines = 2, overflow = TextOverflow.Ellipsis)
    }
}

@Composable
private fun EmptyPanel(title: String, description: String) {
    Surface(shape = RoundedCornerShape(14.dp), color = MaterialTheme.colorScheme.surfaceContainer) {
        Column(Modifier.fillMaxWidth().padding(16.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
            Text(title, style = MaterialTheme.typography.titleMedium)
            Text(description, style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
        }
    }
}

@Composable
private fun ColumnScope.Sessions(c: RemoteController) {
    var search by remember(c.computer?.id) { mutableStateOf("") }
    var creating by remember(c.computer?.id) { mutableStateOf(false) }
    var focusActive by remember(c.computer?.id) { mutableStateOf(false) }
    // Keep the unsubmitted/failed creation form local to this computer's list.
    var folder by remember(c.computer?.id) { mutableStateOf(c.folderChoices.firstOrNull().orEmpty()) }
    var title by remember(c.computer?.id) { mutableStateOf("") }
    var first by remember(c.computer?.id) { mutableStateOf("") }
    Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
        OutlinedTextField(search, { search = it }, label = { Text(tr("Find a session")) }, singleLine = true, modifier = Modifier.weight(1f))
        Button(onClick = {
            if (folder !in c.folderChoices) folder = c.folderChoices.firstOrNull().orEmpty()
            creating = true
        }, enabled = c.ready && !c.busy && c.grant in setOf(Grant.CONTROL, Grant.FULL) && c.folderChoices.isNotEmpty()) { Text(tr("New")) }
    }
    Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
        FilterChip(selected = !focusActive, onClick = { focusActive = false }, label = { Text(tr("All sessions")) })
        FilterChip(selected = focusActive, onClick = { focusActive = true }, label = { Text(tr("In progress")) })
    }
    c.operation?.let { Text(tr(it), style = MaterialTheme.typography.labelLarge); LinearProgressIndicator(Modifier.fillMaxWidth()) }
    val matches = remember(c.sessions, search, focusActive) {
        c.sessions.filter { (!focusActive || it.state in setOf("waiting", "running")) &&
            (it.title + " " + it.folder + " " + it.model).contains(search.trim(), ignoreCase = true) }
            .sortedWith(compareBy<AgentSession> { when (it.state) { "waiting" -> 0; "running" -> 1; else -> 2 } }.thenBy { it.folder }.thenBy { it.title })
    }
    LazyColumn(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(8.dp)) {
        if (matches.isEmpty()) item {
            if (c.sessions.isEmpty()) EmptyPanel(tr("No sessions"), tr("No sessions yet. Start one on this computer to make its project available here."))
            else EmptyPanel(tr("No matching sessions"), tr("Clear the search or show all sessions."))
        }
        items(matches, key = { it.id }) { item ->
            OutlinedCard(onClick = { c.openSession(item.id) }, enabled = c.ready && !c.busy, modifier = Modifier.fillMaxWidth(), shape = RoundedCornerShape(14.dp)) {
                Column(Modifier.padding(14.dp), verticalArrangement = Arrangement.spacedBy(5.dp)) {
                    Row(horizontalArrangement = Arrangement.spacedBy(8.dp), verticalAlignment = Alignment.CenterVertically) {
                        Text(item.title.ifBlank { tr("Untitled session") }, Modifier.weight(1f), style = MaterialTheme.typography.titleMedium, maxLines = 2, overflow = TextOverflow.Ellipsis)
                        StatusBadge(tr(item.state), item.state in setOf("running", "waiting"))
                    }
                    Text(item.folder, style = MaterialTheme.typography.bodySmall, maxLines = 2, overflow = TextOverflow.Ellipsis)
                    if (item.model.isNotBlank()) Text(item.model, style = MaterialTheme.typography.labelMedium, maxLines = 1, overflow = TextOverflow.Ellipsis)
                }
            }
        }
    }
    if (creating) {
        AlertDialog(onDismissRequest = { creating = false }, title = { Text(tr("New remote session")) }, text = {
            Column(Modifier.verticalScroll(rememberScrollState()), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                Text(tr("Choose an existing project folder. The computer will ask before making changes."))
                c.folderChoices.forEach { option ->
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        RadioButton(selected = folder == option, onClick = { folder = option })
                        TextButton(onClick = { folder = option }, modifier = Modifier.weight(1f)) { Text(option) }
                    }
                }
                OutlinedTextField(title, { title = it.take(300) }, label = { Text(tr("Title (optional)")) }, singleLine = true)
                OutlinedTextField(first, { first = it.take(100_000) }, label = { Text(tr("First message")) }, maxLines = 4)
            }
        }, confirmButton = { TextButton(enabled = first.isNotBlank() && folder.isNotBlank() && c.ready && c.grant in setOf(Grant.CONTROL, Grant.FULL),
            onClick = { creating = false; c.create(folder, title, first) }) { Text(tr("Create")) } },
            dismissButton = { TextButton(onClick = { creating = false }) { Text(tr("Cancel")) } })
    }
}

@Composable
private fun ColumnScope.Conversation(c: RemoteController, anchor: ScrollAnchor?, onAnchor: (ScrollAnchor) -> Unit) {
    val session = c.sessions.firstOrNull { it.id == c.selected }
    var confirm by remember(c.computer?.id, c.selected) { mutableStateOf<Pair<Approval, String>?>(null) }
    var approvalsOpen by remember { mutableStateOf(false) }
    var interruptCheck by remember { mutableStateOf(false) }
    val running = session?.state in setOf("running", "waiting")
    if (session != null) {
        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            Column(Modifier.weight(1f)) {
                Text(session.folder, maxLines = 1, overflow = TextOverflow.Ellipsis, style = MaterialTheme.typography.bodySmall)
                Text(tr(session.preset), style = MaterialTheme.typography.labelMedium)
            }
            StatusBadge(tr(session.state), emphasized = running)
        }
    }
    if (!c.ready) Text(tr("Connection unavailable. Drafts stay here; nothing is sent automatically."), style = MaterialTheme.typography.bodySmall)
    else if (!c.loaded) { LinearProgressIndicator(Modifier.fillMaxWidth()); Text(tr("Loading session history…"), style = MaterialTheme.typography.bodySmall) }
    val rows = remember(c.timeline.rows) { c.timeline.rows.values.toList() }
    val list = rememberLazyListState()
    val scrollScope = rememberCoroutineScope()
    var restored by remember { mutableStateOf(false) }
    var follow by remember { mutableStateOf(anchor?.newest != false) }
    val latest = remember(list) { derivedStateOf { list.firstVisibleItemIndex == 0 && list.firstVisibleItemScrollOffset <= 12 } }
    LaunchedEffect(c.loaded, rows.size) {
        if (c.loaded && !restored) {
            anchor?.let { scrollIndex(it, rows, c.liveText.isNotBlank()) }?.let { (i, off) -> list.scrollToItem(i, off) }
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
    LaunchedEffect(if (rows.isEmpty()) null else rows.last().seq, c.liveText.isNotBlank(), restored) {
        if (restored && follow) list.scrollToItem(0)
    }
    Box(Modifier.weight(1f).fillMaxWidth()) {
        LazyColumn(Modifier.fillMaxSize(), state = list, reverseLayout = true, verticalArrangement = Arrangement.spacedBy(8.dp)) {
            if (c.liveText.isNotBlank()) item("live") { ChatEntry(tr("Responding…"), c.liveText, false, true) }
            items(rows.asReversed(), key = { it.seq }) { entry ->
                ChatEntry(tr(entry.kind), entry.text, entry.kind in setOf("Tool", "Result"), entry.kind == "Assistant")
            }
            if (c.hasOlder) item("history") {
                TextButton(onClick = c::older, enabled = c.loaded && !c.loadingOlder) { Text(tr(if (c.loadingOlder) "Loading earlier messages…" else "Load earlier messages")) }
            }
            if (rows.isEmpty() && c.loaded && c.liveText.isBlank()) item("empty") {
                EmptyPanel(tr("Ready for your next message"), tr("Messages are sent to this coding session on the paired computer."))
            }
        }
        if (!latest.value && rows.isNotEmpty()) FilledTonalButton(onClick = { follow = true; scrollScope.launch { list.animateScrollToItem(0) } },
            modifier = Modifier.align(Alignment.BottomEnd)) { Text(tr("Latest")) }
    }
    val approval = c.timeline.approvals.values.firstOrNull()
    if (approval != null) {
        Surface(color = MaterialTheme.colorScheme.secondaryContainer, shape = RoundedCornerShape(14.dp)) {
            Column(Modifier.fillMaxWidth().padding(10.dp), verticalArrangement = Arrangement.spacedBy(4.dp)) {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Text(tr("Approval required"), Modifier.weight(1f), style = MaterialTheme.typography.titleSmall)
                    StatusBadge(c.timeline.approvals.size.toString())
                }
                Text(approval.title, style = MaterialTheme.typography.bodyMedium, maxLines = 2, overflow = TextOverflow.Ellipsis)
                if (approval.localOnly) Text(tr("This action must be reviewed on the computer."), style = MaterialTheme.typography.bodySmall)
                TextButton(onClick = { approvalsOpen = true }) { Text(tr("Review pending requests")) }
            }
        }
    }
    if (approvalsOpen) {
        val current = c.timeline.approvals.values.toList()
        AlertDialog(onDismissRequest = { approvalsOpen = false }, title = { Text(tr("Review pending requests")) }, text = {
            Column(Modifier.heightIn(max = 380.dp).verticalScroll(rememberScrollState()), verticalArrangement = Arrangement.spacedBy(12.dp)) {
                if (current.isEmpty()) Text(tr("No pending requests"))
                current.forEach { request ->
                    Text(request.title, style = MaterialTheme.typography.titleSmall)
                    SelectionContainer { Text(request.detail, fontFamily = FontFamily.Monospace, maxLines = 4, overflow = TextOverflow.Ellipsis) }
                    if (request.localOnly) Text(tr("This action must be reviewed on the computer."))
                    else Column {
                        TextButton(onClick = { approvalsOpen = false; confirm = request to "reject" }, enabled = c.mayWrite && !c.busy) { Text(tr("Reject")) }
                        Button(onClick = { approvalsOpen = false; confirm = request to "allow_once" }, enabled = c.mayWrite && !c.busy) { Text(tr("Allow once")) }
                        if (c.grant == Grant.FULL && request.canGrant) TextButton(onClick = { approvalsOpen = false; confirm = request to "allow_always" },
                            enabled = c.mayWrite && !c.busy) { Text(tr("Always allow")) }
                    }
                    HorizontalDivider()
                }
            }
        }, confirmButton = { TextButton(onClick = { approvalsOpen = false }) { Text(tr("Close")) } })
    }
    if (approval == null && session?.state == "idle") c.timeline.question?.let { q ->
        Column(Modifier.heightIn(max = 118.dp).verticalScroll(rememberScrollState())) {
            Text(q.prompt, maxLines = 2)
            q.options.forEach { value -> TextButton(onClick = { c.setText(value) }, enabled = c.mayWrite) { Text(value) } }
        }
    }
    confirm?.let { (a, decision) ->
        AlertDialog(onDismissRequest = { confirm = null }, title = { Text(tr(when (decision) {
            "allow_always" -> "Allow this rule for future requests?"; "reject" -> "Reject this request?"; else -> "Allow this request once?"
        })) },
            text = { SelectionContainer { Text(listOfNotNull(a.title, a.detail, a.diff, a.pattern.takeIf { decision == "allow_always" }).filter(String::isNotEmpty).joinToString("\n\n"),
                Modifier.heightIn(max = 320.dp).verticalScroll(rememberScrollState())) } },
            confirmButton = { TextButton(onClick = { confirm = null; c.respond(a, decision) },
                enabled = c.mayWrite && !c.busy && c.timeline.approvals[a.id] == a && (decision != "allow_always" || c.grant == Grant.FULL)) {
                Text(tr(when (decision) { "allow_always" -> "Always allow"; "reject" -> "Reject"; else -> "Allow once" }))
            } },
            dismissButton = { TextButton(onClick = { confirm = null }) { Text(tr("Cancel")) } })
    }
    if (interruptCheck) AlertDialog(onDismissRequest = { interruptCheck = false }, title = { Text(tr("Interrupt this run?")) },
        text = { Text(tr("Ask the paired computer to stop the current run. Previous changes are not rolled back.")) },
        confirmButton = { TextButton(enabled = c.mayWrite && !c.busy && running, onClick = { interruptCheck = false; c.interrupt() }) { Text(tr("Interrupt")) } },
        dismissButton = { TextButton(onClick = { interruptCheck = false }) { Text(tr("Cancel")) } })
    if (c.ready && !c.mayWrite && c.loaded) Text(tr(if (c.grant == Grant.VIEW) "View only. Change access on the computer." else "This session needs Full Control."), style = MaterialTheme.typography.bodySmall)
    c.operation?.let { Text(tr(it), style = MaterialTheme.typography.labelLarge); LinearProgressIndicator(Modifier.fillMaxWidth()) }
    Row(verticalAlignment = Alignment.CenterVertically) {
        SessionOptions(c)
        Spacer(Modifier.weight(1f))
        if (running) OutlinedButton(onClick = { interruptCheck = true }, enabled = c.mayWrite && !c.busy) { Text(tr("Interrupt")) }
    }
    if (c.draft.startsWith("/") && ' ' !in c.draft && c.mayWrite) {
        val suggestions = c.commands.filter { it.startsWith(c.draft.drop(1), ignoreCase = true) }.take(3)
        if (suggestions.isNotEmpty()) Row(horizontalArrangement = Arrangement.spacedBy(2.dp)) {
            suggestions.forEach { value -> TextButton(onClick = { c.setText("/$value ") }, modifier = Modifier.weight(1f)) { Text("/$value", maxLines = 1, overflow = TextOverflow.Ellipsis) } }
        }
    }
    // A disconnected composer remains useful as a local draft, but sending is not enabled.
    Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(8.dp), verticalAlignment = Alignment.Bottom) {
        OutlinedTextField(c.draft, c::setText, enabled = c.canDraft, modifier = Modifier.weight(1f),
            label = { Text(tr("Message this session")) }, maxLines = 3)
        Button(onClick = c::send, enabled = c.mayWrite && !c.busy && c.draft.isNotBlank(), contentPadding = PaddingValues(horizontal = 14.dp, vertical = 12.dp)) {
            Text(tr(if (running) "Queue" else "Send"))
        }
    }
}

@Composable
private fun ChatEntry(label: String, content: String, code: Boolean, assistant: Boolean) {
    Surface(shape = RoundedCornerShape(14.dp), color = if (assistant) MaterialTheme.colorScheme.surfaceContainerLow else MaterialTheme.colorScheme.surfaceContainerHigh) {
        Column(Modifier.fillMaxWidth().padding(12.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
            Text(label, style = MaterialTheme.typography.labelMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
            SelectionContainer { Text(content, style = if (code) MaterialTheme.typography.bodySmall else MaterialTheme.typography.bodyLarge,
                fontFamily = if (code) FontFamily.Monospace else FontFamily.Default) }
        }
    }
}
