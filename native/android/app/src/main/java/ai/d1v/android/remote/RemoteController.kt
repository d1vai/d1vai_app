package ai.d1v.android.remote

import android.content.Context
import android.os.Build
import ai.d1v.android.data.D1vClient
import ai.d1v.android.remote.crypto.RemoteCrypto
import androidx.compose.runtime.*
import kotlinx.coroutines.*
import org.json.JSONObject
import java.security.MessageDigest

/** All state transitions and RPCs run on Main; the generation guards also cover delayed login/switch callbacks. */
internal class RemoteController(context: Context, private val client: D1vClient, private val account: String) {
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)
    private val relay = Relay(client, account)
    private val appContext = context.applicationContext
    // Pairing belongs to an account, not to a particular expiring login token.
    private var authenticatedTrust: TrustStore? = null
    private var accessRevision = 0L
    private var sessionRevision = 0L
    private var attempt: Job? = null
    private var listing: Job? = null
    private var detail: Job? = null
    private var rpc: Rpc? = null
    private var epoch = 0L
    private val slot = Selection()
    private var active = true
    private var pendingEvents: MutableMap<Long, JSONObject>? = null
    private val drafts = mutableMapOf<Pair<String, String>, String>()
    var hosts by mutableStateOf(emptyList<Computer>()); private set
    var computer by mutableStateOf<Computer?>(null); private set
    var code by mutableStateOf<String?>(null); private set
    var grant by mutableStateOf<Grant?>(null); private set
    var status by mutableStateOf("Loading computers…"); private set
    var failure by mutableStateOf<String?>(null); private set
    var ready by mutableStateOf(false); private set
    var busy by mutableStateOf(false); private set
    var sessions by mutableStateOf(emptyList<AgentSession>()); private set
    var selected by mutableStateOf<String?>(null); private set
    var timeline by mutableStateOf(Timeline()); private set
    var liveText by mutableStateOf(""); private set
    var draft by mutableStateOf(""); private set
    var loaded by mutableStateOf(false); private set
    private var oldest = 0L
    var hasOlder by mutableStateOf(false); private set
    var loadingOlder by mutableStateOf(false); private set
    var options by mutableStateOf(emptyList<ModelOption>()); private set
    var commands by mutableStateOf(emptyList<String>()); private set
    private val session get() = sessions.firstOrNull { it.id == selected }
    val mayWrite get() = ready && validAccount() && loaded && session?.let { grant?.mayWrite(it.preset) } == true
    val folderChoices get() = sessions.map { it.folder }.filter(String::isNotBlank).distinct()
    private fun validAccount() = active && account == client.accountKey
    private fun current(e: Long) = validAccount() && epoch == e
    fun setText(text: String) {
        val host = computer?.id ?: return; val id = selected ?: return
        draft = text; drafts[host to id] = text
    }
    fun refresh() {
        if (!validAccount() || computer != null) return
        listing?.cancel(); status = "Loading computers…"; failure = null
        val e = epoch
        listing = scope.launch {
            try {
                val list = relay.hosts()
                if (current(e)) { hosts = list; status = if (list.isEmpty()) "No computers. Enable Cloud Computer on your desktop." else "Choose a computer." }
            } catch (err: Exception) { if (err !is CancellationException && current(e)) { status = "Computers unavailable"; failure = err.message } }
        }
    }

    fun open(host: Computer) {
        if (!validAccount() || hosts.none { it == host && it.online }) return
        disconnect(clear = true); computer = host; connect(host)
    }
    fun retry() { val h = computer; if (h == null) refresh() else { disconnect(clear = false); connect(h) } }
    fun suspendScreen() { active = false; disconnect(clear = false); status = "Paused" }
    fun resumeScreen() { if (active) return; active = true; retry() }

    private fun connect(host: Computer) {
        val e = ++epoch
        if (!current(e)) return
        failure = null; status = "Connecting…"
        attempt = scope.launch {
            var delayMs = 500L
            while (current(e)) {
                try {
                    establish(host, e)
                    return@launch
                } catch (err: CancellationException) { throw err }
                catch (err: Exception) {
                    if (!current(e)) return@launch
                    val fault = err as? RemoteFailure
                    if (fault?.reason in setOf("removed", "not_paired")) withContext(Dispatchers.IO) { authenticatedTrust?.forget(host.id) }
                    if (!current(e)) return@launch
                    code = null; ready = false; grant = null; loaded = false; busy = false
                    if (fault?.retryable != true) { status = "Disconnected"; failure = err.message ?: "Connection failed."; return@launch }
                    status = "Reconnecting…"; failure = fault.message
                    delay(delayMs); delayMs = (delayMs * 2).coerceAtMost(15_000)
                }
            }
        }
    }

    private suspend fun establish(host: Computer, e: Long) = coroutineScope {
        val trust = authenticatedTrust ?: client.me().id.let { userId ->
            require(userId.isNotBlank()); check(current(e))
            TrustStore(appContext, userId).also { authenticatedTrust = it }
        }
        val key = withContext(Dispatchers.IO) { trust.identity() }
        var wire: Wire? = null
        var daemon: Daemon? = null
        try {
            val device = RemoteCrypto.id(RemoteCrypto.publicKey(key))
            relay.register(device)
            check(current(e))
            val socket = relay.connect(host.id, device, this); wire = socket
            var pinned = withContext(Dispatchers.IO) { trust.pin(host.id) }
            val newPair = pinned == null
            if (pinned == null) {
                status = "Waiting for confirmation on the computer…"
                val paired = pair(socket, key, host, Build.MODEL.orEmpty()) { if (current(e)) code = it }
                check(current(e))
                pinned = paired
            }
            check(current(e))
            if (!MessageDigest.isEqual(host.key.bytes64(), pinned)) throw RemoteFailure("changed_key")
            code = null; status = "Opening encrypted connection…"
            val verified = requireNotNull(pinned)
            val sessionRpc = Daemon(socket, secure(socket, key, verified, host.id)); daemon = sessionRpc
            // An unauthenticated approval on the relay alone is not evidence of host key possession.
            check(current(e))
            if (newPair) withContext(Dispatchers.IO) { trust.remember(host.id, verified) }
            val reader = launch { sessionRpc.read { method, params -> if (current(e) && rpc === sessionRpc) notification(method, params) } }
            rpc = sessionRpc
            val hello = sessionRpc.call("hello", obj("protocol" to 1, "client" to "android", "client_version" to "1"))
            if (hello.getInt("protocol") != 1) throw RemoteFailure("version")
            val revision = accessRevision
            val initial = Grant.parse(sessionRpc.call("remote.self").getString("access"))
            if (revision == accessRevision) grant = initial
            val items = sessionRpc.call("sessions.list", obj("include_archived" to false)).getJSONArray("sessions")
            check(current(e))
            sessions = items.objects().filter { it.isNull("side_of") }.map(AgentSession::read)
            sessionRpc.call("events.subscribe", obj("after_seq" to 0))
            check(current(e)); ready = true; failure = null; status = "Connected"
            selected?.let { if (sessions.any { s -> s.id == it }) openSession(it) else leaveSession() }
            reader.join()
        } finally {
            key.fill(0); daemon?.close(); wire?.close()
            if (epoch == e && rpc === daemon) { rpc = null; grant = null; ready = false; loaded = false }
        }
    }

    fun openSession(id: String) {
        val conn = rpc ?: return
        if (!ready || !validAccount() || sessions.none { it.id == id }) return
        detail?.cancel(); val generation = slot.advance(); val e = epoch; selected = id; hasOlder = false; oldest = 0L; loadingOlder = false
        timeline = Timeline(); liveText = ""; loaded = false; options = emptyList(); commands = emptyList(); draft = computer?.id?.let { drafts[it to id] }.orEmpty()
        busy = false; failure = null
        val buffer = sortedMapOf<Long, JSONObject>(); pendingEvents = buffer
        detail = scope.launch {
            try {
                val history = conn.call("events.list", obj("session_id" to id, "before_seq" to 0, "after_seq" to 0, "limit" to 160))
                if (!current(e) || !slot.accept(generation)) return@launch
                val events = history.getJSONArray("events").objects()
                oldest = events.filter { it.optString("session_id") == id }.minOfOrNull { it.getLong("seq") } ?: 0L
                hasOlder = oldest > 0 && history.optBoolean("has_more")
                events.forEach { ev -> if (ev.optString("session_id") == id) buffer[ev.getLong("seq")] = ev }
                timeline = buffer.values.fold(Timeline()) { t, ev -> t.append(id, ev) }
                pendingEvents = null
                conn.call("events.subscribe", obj("session_id" to id, "after_seq" to timeline.seen))
                val seq = timeline.seen; val snapshotText = liveText; val revision = sessionRevision
                val snapshot = conn.call("sessions.get", obj("session_id" to id))
                if (!current(e) || !slot.accept(generation)) return@launch
                val session = AgentSession.read(snapshot.getJSONObject("session"))
                require(session.id == id); if (revision == sessionRevision) updateSession(session)
                if (seq == timeline.seen && liveText == snapshotText) liveText = snapshot.optString("live_text")
                loaded = true
                val choices = runCatching { models(conn.call("models.list", obj("cwd" to session.cwd))) }.getOrNull()
                if (!current(e) || !slot.accept(generation)) return@launch
                options = choices.orEmpty()
                if (mayWrite) {
                    val names = runCatching { conn.call("commands.list", obj("cwd" to session.cwd))
                        .optJSONArray("commands")?.objects()?.map { it.getString("name") }.orEmpty() }.getOrNull()
                    if (current(e) && slot.accept(generation)) commands = names.orEmpty()
                }
            } catch (err: Exception) {
                if (err !is CancellationException && current(e) && slot.accept(generation)) {
                    pendingEvents = null; failure = err.message ?: "Could not load this session."
                }
            }
        }
    }

    fun older() {
        val id = selected ?: return; val conn = rpc ?: return
        if (!validAccount() || !ready || !loaded || loadingOlder || !hasOlder) return
        val e = epoch; val g = slot.value; val before = oldest; loadingOlder = true
        scope.launch {
            val here = { current(e) && slot.accept(g) && rpc === conn && selected == id }
            try {
                val page = conn.call("events.list", obj("session_id" to id, "before_seq" to before, "after_seq" to 0, "limit" to 160))
                if (!here()) return@launch
                val events = page.getJSONArray("events").objects().filter { it.optString("session_id") == id && it.getLong("seq") < before }
                timeline = timeline.prepend(id, events)
                oldest = events.minOfOrNull { it.getLong("seq") } ?: before
                hasOlder = events.isNotEmpty() && page.optBoolean("has_more") && timeline.rows.size < 2_000
            } catch (err: Exception) { if (err !is CancellationException && here()) failure = err.message }
            finally { if (here()) loadingOlder = false }
        }
    }

    private fun updateSession(item: AgentSession) {
        sessions = (sessions.filterNot { it.id == item.id } + listOfNotNull(item.takeIf { it.state != "archived" }))
        if (selected == item.id && item.state == "archived") leaveSession()
    }
    private fun notification(method: String, j: JSONObject) {
        when (method) {
            "remote.access_changed" -> { accessRevision++; grant = Grant.parse(j.getString("access")); failure = null }
            "session.changed" -> if (j.isNull("side_of")) { sessionRevision++; updateSession(AgentSession.read(j)) }
            "stream.delta" -> if (j.optString("session_id") == selected && j.optString("channel", "text") == "text")
                liveText = (liveText + j.optString("text")).takeLast(64_000)
            "event" -> if (j.optString("session_id") == selected) {
                val buffer = pendingEvents
                if (buffer != null) { check(buffer.size < 8_000); buffer[j.getLong("seq")] = j }
                else timeline = timeline.append(j.getString("session_id"), j)
                if (j.optString("type") in setOf("assistant_text", "turn_finished", "turn_started")) liveText = ""
            }
        }
    }
    fun changeModel(option: ModelOption, effort: String?) {
        if (option !in options || (effort != null && (!option.effort || effort !in setOf("low", "medium", "high")))) return
        act("sessions.update", obj("provider" to option.provider, "model" to option.model, "effort" to effort))
    }
    fun changePreset(preset: String, ownerConfirmed: Boolean = false) {
        if (preset !in setOf("ask", "read_only", "accept_edits") &&
            !(preset == "full_access" && ownerConfirmed && grant == Grant.FULL)) return
        act("sessions.update", obj("preset" to preset))
    }
    fun send() {
        val text = draft.trim(); if (text.isEmpty() || !mayWrite) return
        val command = text.removePrefix("/").substringBefore(' ')
        if (text.startsWith('/') && command in commands) {
            val conn = rpc ?: return; val id = selected ?: return; val g = slot.value; val e = epoch
            val cwd = session?.cwd ?: return
            if (busy) return
            busy = true
            scope.launch {
                val here = { current(e) && slot.accept(g) && rpc === conn && selected == id }
                try {
                    val expanded = conn.call("commands.expand", obj("cwd" to cwd, "name" to command,
                        "arguments" to text.substringAfter(' ', ""))).getString("text")
                    if (!here() || !mayWrite) return@launch
                    conn.call("sessions.send", obj("session_id" to id, "text" to expanded, "delivery" to "queue"))
                    if (here() && draft.trim() == text) setText("")
                } catch (err: Exception) { if (err !is CancellationException && here()) failure = err.message }
                finally { if (here()) busy = false }
            }
        } else act("sessions.send", obj("text" to text, "delivery" to "queue")) { if (draft.trim() == text) setText("") }
    }
    fun archive() {
        if (!mayWrite) return
        val id = selected ?: return
        act("sessions.archive") { sessions = sessions.filterNot { it.id == id }; leaveSession() }
    }
    fun interrupt() { if (mayWrite && session?.state in setOf("running", "waiting")) act("sessions.interrupt") }
    fun respond(a: Approval, choice: String) {
        if (!mayWrite || a.session != selected || timeline.approvals[a.id] != a || a.localOnly) return
        if (choice !in setOf("allow_once", "reject") && !(choice == "allow_always" && grant == Grant.FULL && a.canGrant)) return
        act("approvals.respond", obj("approval_id" to a.id, "decision" to choice)) {
            timeline = timeline.copy(approvals = timeline.approvals - a.id)
        }
    }
    private fun act(method: String, params: JSONObject = JSONObject(), done: () -> Unit = {}) {
        val conn = rpc ?: return; val id = selected ?: return
        if (!mayWrite || busy) return
        val e = epoch; val g = slot.value; busy = true
        scope.launch {
            val stillHere = { current(e) && slot.accept(g) && rpc === conn && selected == id }
            try {
                if (!stillHere() || !mayWrite) return@launch
                conn.call(method, params.put("session_id", id))
                if (stillHere()) done()
            } catch (err: Exception) { if (err !is CancellationException && stillHere()) failure = err.message }
            finally { if (stillHere()) busy = false }
        }
    }
    fun create(folder: String, title: String, firstMessage: String) {
        val conn = rpc ?: return
        if (!validAccount() || !ready || grant !in setOf(Grant.CONTROL, Grant.FULL) || folder !in folderChoices || selected != null || busy || firstMessage.isBlank()) return
        val e = epoch; val g = slot.value; busy = true
        scope.launch {
            val current = { current(e) && rpc === conn && slot.accept(g) }
            try {
                if (!current() || grant !in setOf(Grant.CONTROL, Grant.FULL)) return@launch
                val result = conn.call("sessions.create", obj("cwd" to folder, "title" to title.trim().takeIf(String::isNotEmpty),
                    "preset" to "ask", "engine" to "native"))
                if (!current()) return@launch
                val info = result.optJSONObject("session") ?: if (result.has("cwd")) result else
                    conn.call("sessions.get", obj("session_id" to result.getString("session_id"))).getJSONObject("session")
                if (!current()) return@launch
                val session = AgentSession.read(info)
                updateSession(session)
                // Never automatically repeat an ambiguous send. Preserve the draft for the owner.
                val deliveryError = try {
                    if (grant?.mayWrite(session.preset) != true) throw RemoteFailure("removed")
                    conn.call("sessions.send", obj("session_id" to session.id, "text" to firstMessage.trim(), "delivery" to "queue"))
                    null
                } catch (err: Exception) {
                    if (err is CancellationException) throw err
                    err.message ?: "Could not send the first message."
                }
                if (!current()) return@launch
                if (deliveryError != null) computer?.id?.let { drafts[it to session.id] = firstMessage }
                openSession(session.id)
                if (deliveryError != null) failure = deliveryError
            } catch (err: Exception) { if (err !is CancellationException && current()) failure = err.message }
            finally { if (current()) busy = false }
        }
    }

    fun leaveSession() { detail?.cancel(); slot.advance(); selected = null; loaded = false; busy = false
        draft = ""; pendingEvents = null; timeline = Timeline(); liveText = ""; failure = null }
    fun leaveHost() { disconnect(clear = true); refresh() }
    private fun disconnect(clear: Boolean) {
        epoch++; slot.advance(); detail?.cancel(); listing?.cancel(); attempt?.cancel()
        rpc = null; grant = null; ready = false; busy = false; loaded = false; code = null; pendingEvents = null
        if (clear) { leaveSession(); sessions = emptyList(); computer = null; status = "" }
    }
    fun close() { active = false; disconnect(clear = true); hosts = emptyList(); authenticatedTrust = null; drafts.clear(); scope.cancel() }
}
