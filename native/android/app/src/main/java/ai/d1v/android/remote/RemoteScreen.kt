package ai.d1v.android.remote

import ai.d1v.android.data.D1vClient
import androidx.activity.ComponentActivity
import androidx.activity.compose.BackHandler
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.unit.dp
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleEventObserver
import android.content.ContextWrapper

/** The remote daemon is selected explicitly. No messages enter the cloud project transcript. */
@Composable
fun RemoteScreen(client: D1vClient, onBack: () -> Unit) {
    val account = client.accountKey
    if (account == null) { Text(tr("Sign in to see your computers.")); return }
    val context = LocalContext.current
    val c = remember(client, account) { RemoteController(context.applicationContext, client, account) }
    DisposableEffect(c) {
        var base: android.content.Context? = context
        while (base is ContextWrapper && base !is ComponentActivity) base = base.baseContext
        val life = (base as? ComponentActivity)?.lifecycle
        val observer = LifecycleEventObserver { _, event ->
            if (event == Lifecycle.Event.ON_STOP) c.suspendScreen()
            if (event == Lifecycle.Event.ON_START) c.resumeScreen()
        }
        life?.addObserver(observer)
        c.refresh()
        onDispose { life?.removeObserver(observer); c.close() }
    }
    val back = {
        when { c.selected != null -> c.leaveSession(); c.computer != null -> c.leaveHost(); else -> onBack() }
    }
    BackHandler(onBack = back)
    Column(Modifier.fillMaxSize().padding(16.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
        Row(horizontalArrangement = Arrangement.spacedBy(6.dp)) {
            TextButton(onClick = back) { Text(tr("Back")) }
            Column(Modifier.weight(1f)) {
                Text(c.sessions.firstOrNull { it.id == c.selected }?.title ?: c.computer?.name ?: tr("Computers"), style = MaterialTheme.typography.titleLarge)
                Text(listOfNotNull(tr(c.status), c.grant?.wire?.let { tr(it) }).joinToString(" · "), style = MaterialTheme.typography.bodySmall)
            }
        }
        c.failure?.let { warning ->
            Text(tr(warning), color = MaterialTheme.colorScheme.error)
            TextButton(onClick = c::retry) { Text(tr("Reconnect")) }
        }
        when {
            c.computer == null -> {
                OutlinedButton(onClick = c::refresh) { Text(tr("Refresh computers")) }
                LazyColumn { items(c.hosts, key = { it.id }) { host ->
                    ListItem(headlineContent = { Text(host.name) },
                        supportingContent = { Text("${host.platform} · ${tr(if (host.online) "Online" else "Offline")}") },
                        trailingContent = { TextButton(onClick = { c.open(host) }, enabled = host.online) { Text(tr("Connect")) } })
                } }
            }
            c.code != null -> {
                Text(tr("Compare the numbers on both devices. Approve on the computer only if they match."))
                Text(c.code!!.chunked(3).joinToString(" "), style = MaterialTheme.typography.displayMedium, fontFamily = FontFamily.Monospace)
                OutlinedButton(onClick = c::leaveHost) { Text(tr("Cancel pairing")) }
            }
            c.selected != null -> Conversation(c)
            c.ready -> Sessions(c)
            else -> { if (c.failure == null) LinearProgressIndicator(Modifier.fillMaxWidth()) }
        }
    }
}

@Composable
private fun ColumnScope.Sessions(c: RemoteController) {
    var search by remember { mutableStateOf("") }
    var creating by remember { mutableStateOf(false) }
    Row {
        OutlinedTextField(search, { search = it }, label = { Text(tr("Find a session")) }, singleLine = true, modifier = Modifier.weight(1f))
        TextButton(onClick = { creating = true }, enabled = c.ready && !c.busy && c.grant != Grant.VIEW && c.folderChoices.isNotEmpty()) { Text(tr("New")) }
    }
    if (c.sessions.isEmpty()) Text(tr("No sessions yet. Start one on this computer to make its project available here."))
    val matches = c.sessions.filter { (it.title + " " + it.folder).contains(search, ignoreCase = true) }
        .sortedWith(compareBy<AgentSession> { it.state != "waiting" }.thenBy { it.folder }.thenBy { it.title })
    LazyColumn(Modifier.weight(1f)) {
        items(matches, key = { it.id }) { item ->
            OutlinedButton(onClick = { c.openSession(item.id) }, modifier = Modifier.fillMaxWidth()) {
                Column(Modifier.fillMaxWidth()) {
                    Text(if (item.title.isBlank()) tr("Untitled session") else item.title, style = MaterialTheme.typography.titleSmall)
                    Text("${item.folder} · ${tr(item.state)} · ${item.model}", style = MaterialTheme.typography.bodySmall)
                }
            }
        }
    }
    if (creating) {
        var folder by remember { mutableStateOf(c.folderChoices.firstOrNull().orEmpty()) }
        var title by remember { mutableStateOf("") }
        var first by remember { mutableStateOf("") }
        AlertDialog(onDismissRequest = { creating = false }, title = { Text(tr("New remote session")) }, text = {
            Column(Modifier.verticalScroll(rememberScrollState())) {
                Text(tr("Choose an existing project folder. The computer will ask before making changes."))
                c.folderChoices.forEach { option ->
                    TextButton(onClick = { folder = option }) { Text((if (folder == option) "✓ " else "") + option) }
                }
                OutlinedTextField(title, { title = it }, label = { Text(tr("Title (optional)")) }, singleLine = true)
                OutlinedTextField(first, { first = it }, label = { Text(tr("First message")) }, maxLines = 4)
            }
        }, confirmButton = { TextButton(enabled = first.isNotBlank() && folder.isNotBlank(), onClick = { creating = false; c.create(folder, title, first) }) { Text(tr("Create")) } },
            dismissButton = { TextButton(onClick = { creating = false }) { Text(tr("Cancel")) } })
    }
}

@Composable
private fun ColumnScope.Conversation(c: RemoteController) {
    val session = c.sessions.firstOrNull { it.id == c.selected }
    var confirm by remember(c.computer?.id, c.selected) { mutableStateOf<Pair<Approval, String>?>(null) }
    if (session != null) Text("${session.folder} · ${tr(session.preset)} · ${tr(session.state)}", style = MaterialTheme.typography.bodySmall)
    val rows = c.timeline.rows.values.toList()
    LazyColumn(Modifier.fillMaxWidth().weight(1f), reverseLayout = true, verticalArrangement = Arrangement.spacedBy(6.dp)) {
        if (c.liveText.isNotBlank()) item("live") { Text(c.liveText) }
        items(rows.asReversed(), key = { it.seq }) { item ->
            Column { Text(tr(item.kind), style = MaterialTheme.typography.labelSmall, color = MaterialTheme.colorScheme.primary)
                SelectionContainer { Text(item.text) } }
        }
        if (c.hasOlder) item("history") {
            TextButton(onClick = c::older, enabled = c.loaded && !c.loadingOlder) { Text(tr("Load earlier messages")) }
        }
    }
    c.timeline.approvals.values.firstOrNull()?.let { approval ->
        Text(approval.title, style = MaterialTheme.typography.titleSmall)
        SelectionContainer { Text(approval.detail, maxLines = 3, fontFamily = FontFamily.Monospace) }
        if (approval.localOnly) Text(tr("This action must be reviewed on the computer."))
        else Row {
            TextButton(onClick = { confirm = approval to "reject" }, enabled = c.mayWrite && !c.busy) { Text(tr("Reject")) }
            TextButton(onClick = { confirm = approval to "allow_once" }, enabled = c.mayWrite && !c.busy) { Text(tr("Allow")) }
            if (c.grant == Grant.FULL && approval.canGrant)
                TextButton(onClick = { confirm = approval to "allow_always" }, enabled = c.mayWrite && !c.busy) { Text(tr("Always allow")) }
        }
    }
    if (c.timeline.approvals.isEmpty() && session?.state == "idle") c.timeline.question?.let { q ->
        Column(Modifier.heightIn(max = 135.dp).verticalScroll(rememberScrollState())) {
            Text(q.prompt)
            q.options.forEach { text ->
                TextButton(onClick = { c.setText(text) }, enabled = c.mayWrite) { Text(text) }
            }
        }
    }
    confirm?.let { (a, decision) ->
        AlertDialog(onDismissRequest = { confirm = null }, title = { Text(tr(if (decision == "allow_always") "Allow this rule for future requests?" else "Review this request")) },
            text = { SelectionContainer { Text(listOfNotNull(a.title, a.detail, a.diff, a.pattern.takeIf { decision == "allow_always" }).filter(String::isNotEmpty).joinToString("\n\n"),
                Modifier.heightIn(max = 320.dp).verticalScroll(rememberScrollState())) } },
            confirmButton = { TextButton(onClick = { confirm = null; c.respond(a, decision) },
                enabled = c.mayWrite && c.timeline.approvals[a.id] == a && (decision != "allow_always" || c.grant == Grant.FULL)) { Text(tr("Confirm")) } },
            dismissButton = { TextButton(onClick = { confirm = null }) { Text(tr("Cancel")) } })
    }
    if (c.ready && !c.mayWrite && c.loaded) Text(tr(if (c.grant == Grant.VIEW) "View only. Change access on the computer." else "This session needs Full Control."), style = MaterialTheme.typography.bodySmall)
    SessionOptions(c)
    if (c.draft.startsWith("/") && ' ' !in c.draft && c.mayWrite) {
        Row {
            c.commands.filter { it.startsWith(c.draft.drop(1), ignoreCase = true) }.take(3).forEach {
                TextButton(onClick = { c.setText("/$it ") }) { Text("/$it") }
            }
        }
    }
    OutlinedTextField(c.draft, c::setText, enabled = c.mayWrite, modifier = Modifier.fillMaxWidth(),
        label = { Text(tr("Message this session")) }, maxLines = 4)
    Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
        Button(onClick = c::send, enabled = c.mayWrite && !c.busy && c.draft.isNotBlank()) { Text(tr("Send")) }
        if (session?.state in setOf("running", "waiting"))
            OutlinedButton(onClick = c::interrupt, enabled = c.mayWrite && !c.busy) { Text(tr("Interrupt")) }
    }
}
