package ai.d1v.android.remote

import ai.d1v.android.R
import ai.d1v.android.data.ApiFailure
import android.os.SystemClock
import androidx.annotation.StringRes
import androidx.compose.runtime.*
import kotlinx.coroutines.*
import org.json.JSONObject

internal enum class Phase { IDLE, CONNECTING, SECURING, CONNECTED, RECONNECTING, STOPPED, SUSPENDED }

/** Words for the screen: ours, or the computer's own. */
internal data class Note(@StringRes val res: Int = 0, val text: String? = null)

/** Letting a computer know this device. */
internal sealed interface Pairing {
    data object Connecting : Pairing
    data class Code(val code: String) : Pairing
    data class Approved(val access: Grant) : Pairing
    data class Failed(val reason: String) : Pairing
}

@StringRes internal fun reasonText(reason: String?): Int = when (reason) {
    "unauthorized" -> R.string.remote_e_login
    "removed", "not_paired" -> R.string.remote_e_removed
    "turned_off" -> R.string.remote_e_turned_off
    "offline" -> R.string.remote_e_offline
    "paused" -> R.string.remote_e_paused
    "too_many" -> R.string.remote_e_too_many
    "unavailable" -> R.string.remote_e_relay
    "replaced" -> R.string.remote_e_replaced
    "changed_key" -> R.string.remote_e_key
    "version" -> R.string.remote_e_update
    "declined" -> R.string.remote_e_declined
    "expired" -> R.string.remote_e_expired
    "busy" -> R.string.remote_e_busy
    "timeout" -> R.string.remote_e_timeout
    "crypto", "protocol", "bad_handshake" -> R.string.remote_e_crypto
    "locked" -> R.string.remote_e_unlock
    else -> R.string.remote_e_failed
}

/** After these nothing already shown from the computer may stay on screen. */
private val distrust = setOf("unauthorized", "removed", "not_paired", "changed_key", "crypto", "protocol", "bad_handshake")

private fun noteOf(error: Throwable, @StringRes fallback: Int = R.string.remote_e_failed): Note = when {
    error is RemoteFailure -> Note(reasonText(error.reason))
    error is RemoteRejected && !error.message.isNullOrBlank() -> Note(text = error.message)
    error is ApiFailure -> Note(if (error.status == 401) R.string.remote_e_login else fallback)
    else -> Note(fallback)
}

/** All state transitions and RPCs run on Main; the generation guards also cover delayed login/switch callbacks. */
internal class RemoteController(private val backend: RemoteBackend) {
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)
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
    private val unconfirmed = linkedSetOf<Pair<String, String>>()
    /** Plans being approved, so that leaving and reopening a session cannot approve one twice. */
    private val approving = mutableSetOf<Pair<String, String>>()
    private val liveBuffer = LiveTextBuffer()
    private var streamFlush: Job? = null
    private var oldest = 0L

    // The computers.
    var hosts by mutableStateOf(emptyList<Computer>()); private set
    var limit by mutableStateOf<HostLimit?>(null); private set
    var account by mutableStateOf(""); private set
    var hasListed by mutableStateOf(false); private set
    var loading by mutableStateOf(false); private set
    var listError by mutableStateOf<Note?>(null); private set
    var switching by mutableStateOf(false); private set
    var switchError by mutableStateOf<Note?>(null)

    // The open computer.
    var computer by mutableStateOf<Computer?>(null); private set
    var pairing by mutableStateOf<Pairing?>(null); private set
    var grant by mutableStateOf<Grant?>(null); private set
    var phase by mutableStateOf(Phase.IDLE); private set
    /** Why the connection is not up, as a `RemoteFailure` reason. */
    var fault by mutableStateOf<String?>(null); private set
    var sessions by mutableStateOf(emptyList<AgentSession>()); private set
    var sessionsListed by mutableStateOf(false); private set
    var creating by mutableStateOf(false); private set
    var createError by mutableStateOf<Note?>(null)

    // The open session.
    var selected by mutableStateOf<String?>(null); private set
    var timeline by mutableStateOf(Timeline()); private set
    var liveText by mutableStateOf(""); private set
    var busy by mutableStateOf(false); private set
    var failure by mutableStateOf<Note?>(null); private set
    var deliveryUnconfirmed by mutableStateOf(false); private set
    var draft by mutableStateOf(""); private set
    var loaded by mutableStateOf(false); private set
    var loadFailed by mutableStateOf(false); private set
    var hasOlder by mutableStateOf(false); private set
    var loadingOlder by mutableStateOf(false); private set
    var catalog by mutableStateOf<ModelCatalog?>(null); private set
    var commands by mutableStateOf(emptyList<SlashCommand>()); private set

    val ready get() = phase == Phase.CONNECTED
    val session get() = sessions.firstOrNull { it.id == selected }
    fun mayWrite(session: AgentSession) = ready && validAccount() && grant?.mayWrite(session.preset) == true
    val mayWrite get() = loaded && session?.let(::mayWrite) == true
    val turnRunning get() = session?.working == true || timeline.runningSince != null
    /** The row of the plan that waits for an answer; null when there is nothing to act on. */
    val openPlan: Long? get() {
        val s = session ?: return null
        return if (loaded && s.plan && s.state == "idle" && !turnRunning) openPlanSeq(timeline.rows.values) else null
    }
    val mayCreate get() = ready && validAccount() && (grant == Grant.CONTROL || grant == Grant.FULL)
    /** Folders a new session may start in: those the computer already has sessions in. */
    val folderChoices get() = sessions.sortedByDescending { it.updatedAt }.map { it.folder }.filter(String::isNotBlank).distinct()
    val canDraft get() = validAccount() && selected != null && (!ready || mayWrite)
    private fun validAccount() = active && backend.signedIn()
    private fun current(e: Long) = validAccount() && epoch == e

    private fun markDelivery(host: String, id: String, uncertain: Boolean) {
        val key = host to id
        if (uncertain) {
            unconfirmed += key
            if (unconfirmed.size > 100) unconfirmed.remove(unconfirmed.first())
        } else unconfirmed.remove(key)
        if (computer?.id == host && selected == id) deliveryUnconfirmed = uncertain
    }
    fun dismissFailure() {
        failure = null
        val host = computer?.id; val id = selected
        if (!busy && host != null && id != null) markDelivery(host, id, false)
    }
    private fun replaceLive(value: String = "") {
        streamFlush?.cancel(); streamFlush = null; liveBuffer.replace(value)
        liveText = value.takeLast(64_000)
    }
    private fun appendLive(value: String) {
        if (value.isEmpty()) return
        liveBuffer.append(value)
        val now = SystemClock.elapsedRealtime()
        val wait = liveBuffer.remaining(now)
        if (wait == 0L) { streamFlush?.cancel(); streamFlush = null; liveText = liveBuffer.publish(now) }
        else if (streamFlush == null) streamFlush = scope.launch {
            delay(wait); liveText = liveBuffer.publish(SystemClock.elapsedRealtime()); streamFlush = null
        }
    }
    fun setText(text: String) {
        if (!canDraft) return
        val host = computer?.id ?: return; val id = selected ?: return
        val bounded = text.take(100_000)
        draft = bounded
        if (bounded.isEmpty()) drafts.remove(host to id) else {
            drafts[host to id] = bounded
            if (drafts.size > 100) drafts.remove(drafts.keys.first())
        }
    }

    // ---- Computers ---------------------------------------------------------------------------

    fun refresh() {
        if (!validAccount() || computer != null) return
        listing?.cancel(); loading = true
        val e = epoch
        listing = scope.launch { load(e) }
    }

    private suspend fun load(e: Long) {
        try {
            val list = backend.computers()
            if (!current(e)) return
            hosts = list.computers.ordered(); limit = list.limit; account = list.account
            hasListed = true; listError = null
        } catch (err: Exception) {
            if (err is CancellationException) throw err
            if (current(e)) listError = noteOf(err, R.string.remote_e_network)
        }
        if (current(e)) loading = false
    }

    /** Makes a paused computer one of those the plan covers; `then` runs when it no longer is. */
    fun use(host: Computer, then: (Computer) -> Unit) {
        if (!validAccount() || switching || !host.paused) return
        switching = true; switchError = null
        val e = epoch
        listing?.cancel()
        listing = scope.launch {
            try {
                backend.use(host.id)
                // A list asked for before the switch would still show it paused.
                load(e)
                if (current(e)) hosts.firstOrNull { it.id == host.id && !it.paused }?.let(then)
            } catch (err: Exception) {
                if (err is CancellationException) throw err
                if (current(e)) switchError = noteOf(err, R.string.remote_e_network)
            } finally { switching = false }
        }
    }

    // ---- The connection ----------------------------------------------------------------------

    fun open(host: Computer) {
        if (!validAccount() || host.paused || !host.online || hosts.none { it == host }) return
        disconnect(clear = true); computer = host
        pairing = if (host.allowed) null else Pairing.Connecting
        connect(host)
    }
    fun retry() {
        val host = computer ?: return refresh()
        disconnect(clear = false)
        if (pairing != null) pairing = Pairing.Connecting
        connect(host)
    }
    /** The sheet's "allowed" state has been seen: go on into the sessions. */
    fun finishPairing() { if (pairing is Pairing.Approved) pairing = null }
    fun suspendScreen() { active = false; disconnect(clear = false); phase = Phase.SUSPENDED }
    fun resumeScreen() {
        if (active) return
        active = true
        if (computer == null) { phase = Phase.IDLE; refresh() } else retry()
    }

    private fun connect(host: Computer) {
        val e = ++epoch
        if (!current(e)) return
        fault = null; phase = Phase.CONNECTING
        attempt = scope.launch {
            var delayMs = 500L
            while (current(e)) {
                try {
                    backend.connect(host, events(host, e) { delayMs = 500 })
                    return@launch
                } catch (err: CancellationException) { throw err }
                catch (err: Exception) {
                    if (!current(e)) return@launch
                    val reason = (err as? RemoteFailure)?.reason ?: "failed"
                    if (reason == "removed" || reason == "not_paired") backend.forget(host.id)
                    if (!current(e)) return@launch
                    rpc = null; grant = null; loaded = false; busy = false; creating = false; replaceLive()
                    fault = reason
                    // An attempt to be let in is not repeated by itself: each one asks the owner again.
                    if (pairing != null && pairing !is Pairing.Approved) {
                        pairing = Pairing.Failed(reason); phase = Phase.STOPPED; return@launch
                    }
                    if ((err as? RemoteFailure)?.retryable != true) {
                        if (reason in distrust) { leaveSession(); sessions = emptyList(); sessionsListed = false }
                        if (reason == "paused") hosts = hosts.map { if (it.id == host.id) it.copy(paused = true) else it }
                        phase = Phase.STOPPED; return@launch
                    }
                    phase = Phase.RECONNECTING
                    delay(delayMs); delayMs = (delayMs * 2).coerceAtMost(15_000)
                }
            }
        }
    }

    private fun events(host: Computer, e: Long, connected: () -> Unit) = object : LinkEvents {
        override fun pairing() { check(current(e)); if (pairing !is Pairing.Code) pairing = Pairing.Connecting }
        override fun code(code: String) { if (current(e)) pairing = Pairing.Code(code) }
        override fun securing() { check(current(e)); phase = Phase.SECURING }
        override fun notify(rpc: Rpc, method: String, params: JSONObject) {
            if (current(e) && this@RemoteController.rpc === rpc) notification(method, params)
        }
        override suspend fun ready(rpc: Rpc) {
            check(current(e))
            this@RemoteController.rpc = rpc
            val hello = rpc.call("hello", obj("protocol" to 1, "client" to "android", "client_version" to "1"))
            if (hello.getInt("protocol") != 1) throw RemoteFailure("version")
            val revision = accessRevision
            val initial = Grant.parse(rpc.call("remote.self").getString("access"))
            if (revision == accessRevision) access(initial)
            val items = rpc.call("sessions.list", obj("include_archived" to false)).getJSONArray("sessions")
            check(current(e))
            sessions = items.objects().filter { it.isNull("side_of") }.mapNotNull(AgentSession::read)
            sessionsListed = true
            rpc.call("events.subscribe", obj("after_seq" to 0))
            check(current(e)); fault = null; phase = Phase.CONNECTED; connected()
            if (pairing != null) pairing = grant?.let { Pairing.Approved(it) }
            selected?.let { if (sessions.any { s -> s.id == it }) openSession(it) else leaveSession() }
        }
    }

    private fun access(level: Grant) {
        grant = level
        val id = computer?.id ?: return
        backend.remember(id, level)
        hosts = hosts.map { if (it.id == id) it.copy(allowed = true, access = level) else it }
    }

    /** Removes this device's key for the open computer, after the user asked for it. */
    fun forgetComputer() {
        val id = computer?.id ?: return
        leaveHost()
        hosts = hosts.map { if (it.id == id) it.copy(allowed = false, access = null) else it }
        scope.launch { backend.forget(id); refresh() }
    }

    // ---- One session -------------------------------------------------------------------------

    fun openSession(id: String) {
        val conn = rpc ?: return
        if (!ready || !validAccount() || sessions.none { it.id == id }) return
        detail?.cancel(); val generation = slot.advance(); val e = epoch
        val again = selected == id && loaded
        selected = id; hasOlder = false; oldest = 0L; loadingOlder = false
        if (!again) timeline = Timeline()
        replaceLive(); loaded = false; loadFailed = false; catalog = null; commands = emptyList()
        draft = computer?.id?.let { drafts[it to id] }.orEmpty()
        busy = computer?.id?.let { (it to id) in approving } == true; failure = null
        deliveryUnconfirmed = computer?.id?.let { (it to id) in unconfirmed } == true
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
                val seq = timeline.seen; val streamRevision = liveBuffer.revision; val revision = sessionRevision
                val snapshot = conn.call("sessions.get", obj("session_id" to id))
                if (!current(e) || !slot.accept(generation)) return@launch
                val info = requireNotNull(AgentSession.read(snapshot.getJSONObject("session")))
                require(info.id == id); if (revision == sessionRevision) updateSession(info)
                if (seq == timeline.seen && liveBuffer.revision == streamRevision) replaceLive(snapshot.text("live_text"))
                loaded = true
                val choices = modelsFor(info.cwd)
                if (!current(e) || !slot.accept(generation)) return@launch
                catalog = choices
                if (mayWrite) {
                    val found = optional { conn.call("commands.list", obj("cwd" to info.cwd))
                        .optJSONArray("commands")?.objects()?.map { SlashCommand(it.getString("name"), it.text("description")) } }
                    if (current(e) && slot.accept(generation)) commands = found.orEmpty()
                }
            } catch (err: Exception) {
                if (err !is CancellationException && current(e) && slot.accept(generation)) {
                    pendingEvents = null; loadFailed = !loaded; failure = noteOf(err, R.string.remote_e_session)
                }
            }
        }
    }

    private suspend fun <T> optional(block: suspend () -> T): T? = try { block() }
        catch (e: CancellationException) { throw e } catch (_: Exception) { null }

    /** Null when the computer cannot say. The computer's own coding agents (Claude Code, Codex, …) are
     *  listed only when asked for, as the desktop and the iPhone app ask. */
    suspend fun modelsFor(cwd: String): ModelCatalog? {
        val conn = rpc ?: return null
        return optional { ModelCatalog.read(conn.call("models.list", obj("cwd" to cwd, "include_agents" to true))) }
    }

    fun retrySession() { selected?.let(::openSession) }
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
                hasOlder = events.isNotEmpty() && page.optBoolean("has_more") && timeline.rows.size < Timeline.MAX_ROWS
            } catch (err: Exception) { if (err !is CancellationException && here()) failure = noteOf(err) }
            finally { if (here()) loadingOlder = false }
        }
    }

    private fun updateSession(item: AgentSession) {
        sessions = (sessions.filterNot { it.id == item.id } + listOfNotNull(item.takeIf { it.state != "archived" }))
        if (selected == item.id && item.state == "archived") leaveSession()
    }
    private fun notification(method: String, j: JSONObject) {
        when (method) {
            "remote.access_changed" -> { accessRevision++; access(Grant.parse(j.getString("access"))); failure = null }
            "session.changed" -> if (j.isNull("side_of")) AgentSession.read(j)?.let { sessionRevision++; updateSession(it) }
            "stream.delta" -> if (j.optString("session_id") == selected && j.optString("channel", "text") == "text")
                appendLive(j.optString("text"))
            "event" -> if (j.optString("session_id") == selected) {
                val buffer = pendingEvents
                if (buffer != null) { check(buffer.size < 8_000); buffer[j.getLong("seq")] = j }
                else timeline = timeline.append(j.getString("session_id"), j)
                if (j.optString("type") in setOf("assistant_text", "turn_finished", "turn_started")) replaceLive()
            }
        }
    }

    // ---- Changes. Each one is sent once, on an explicit tap. ----------------------------------

    fun changeModel(choice: ModelChoice) {
        val info = catalog?.info(choice) ?: return
        if (choice.effort != null && (!info.effort || choice.effort !in EFFORTS)) return
        act("sessions.update", obj("provider" to choice.provider, "model" to choice.model, "effort" to choice.effort))
    }
    fun changePreset(preset: String, ownerConfirmed: Boolean = false) {
        if (!allowedPreset(preset, ownerConfirmed)) return
        act("sessions.update", obj("preset" to preset))
    }
    private fun allowedPreset(preset: String, ownerConfirmed: Boolean) =
        preset in setOf("ask", "read_only", "accept_edits") || (preset == "full_access" && ownerConfirmed && grant == Grant.FULL)

    /** Sends the draft, or `answer` when a suggested reply was tapped. */
    fun send(answer: String? = null) {
        val text = (answer ?: draft).trim(); if (text.isEmpty() || !mayWrite) return
        val id = selected ?: return
        val sent = { if (answer == null && draft.trim() == text) clearSentDraft(id) }
        val call = slashCall(text, commands)
        if (call == null) { act("sessions.send", obj("text" to text, "delivery" to "queue"), sent); return }
        val conn = rpc ?: return; val g = slot.value; val e = epoch
        val cwd = session?.cwd ?: return; val host = computer?.id ?: return
        if (busy) return
        busy = true; failure = null
        scope.launch {
            val here = { current(e) && slot.accept(g) && rpc === conn && selected == id }
            try {
                val expanded = conn.call("commands.expand", obj("cwd" to cwd, "name" to call.first, "arguments" to call.second)).getString("text")
                if (!here() || !mayWrite) return@launch
                markDelivery(host, id, true)
                conn.call("sessions.send", obj("session_id" to id, "text" to expanded, "delivery" to "queue"))
                if (here()) { markDelivery(host, id, false); sent() }
            } catch (err: Exception) {
                if (err !is CancellationException && here()) failure = noteOf(err, R.string.remote_e_send)
            } finally { if (here()) busy = false }
        }
    }
    private fun clearSentDraft(id: String) {
        computer?.id?.let { drafts.remove(it to id) }; draft = ""
    }
    fun archive() {
        if (!mayWrite) return
        val id = selected ?: return
        act("sessions.archive") { sessions = sessions.filterNot { it.id == id }; leaveSession() }
    }
    /** From the list, without opening the session. */
    fun archive(item: AgentSession) {
        val conn = rpc ?: return
        if (!mayWrite(item) || creating) return
        val e = epoch
        scope.launch {
            try {
                conn.call("sessions.archive", obj("session_id" to item.id))
                if (current(e)) { sessions = sessions.filterNot { it.id == item.id }; if (selected == item.id) leaveSession() }
            } catch (err: Exception) { if (err !is CancellationException && current(e)) createError = noteOf(err) }
        }
    }
    fun interrupt() { if (mayWrite && session?.working == true) act("sessions.interrupt") }
    fun respond(a: Approval, choice: String) {
        if (!mayWrite || a.session != selected || timeline.approvals[a.id] != a || a.localOnly) return
        if (choice !in setOf("allow_once", "reject") && !(choice == "allow_always" && grant == Grant.FULL && a.canGrant)) return
        act("approvals.respond", obj("approval_id" to a.id, "decision" to choice)) {
            timeline = timeline.copy(approvals = timeline.approvals - a.id)
        }
    }
    /**
     * The user approved the plan: planning ends, then `message` tells the agent to go ahead. Nothing
     * is sent if the update fails. The draft is left alone.
     */
    fun carryOutPlan(message: String) {
        val conn = rpc ?: return; val id = selected ?: return; val host = computer?.id ?: return
        val info = session ?: return
        val key = host to id
        if (openPlan == null || !mayWrite || busy || key in approving) return
        val preset = presetAfterPlan(info.preset)
        val e = epoch
        approving += key; busy = true; failure = null
        scope.launch {
            // Leaving the session does not take the approval back; losing the connection does.
            val linked = { current(e) && rpc === conn }
            var sending = false
            try {
                if (!linked()) return@launch
                conn.call("sessions.update", obj("session_id" to id, "plan" to false, "preset" to preset.takeIf { it != info.preset }))
                if (!linked()) return@launch
                patchSession(id) { it.copy(plan = false, preset = preset) }
                if (grant?.mayWrite(preset) != true) return@launch
                sending = true
                markDelivery(host, id, true)
                conn.call("sessions.send", obj("session_id" to id, "text" to message, "delivery" to "queue"))
                if (linked()) markDelivery(host, id, false)
            } catch (err: Exception) {
                if (err !is CancellationException && linked() && selected == id)
                    failure = noteOf(err, if (sending) R.string.remote_e_send else R.string.remote_e_failed)
            } finally {
                approving -= key
                if (current(e) && selected == id) busy = false
            }
        }
    }
    fun endPlanning() {
        val id = selected ?: return
        if (session?.plan != true || turnRunning) return
        act("sessions.update", obj("plan" to false)) { patchSession(id) { it.copy(plan = false) } }
    }
    private fun patchSession(id: String, change: (AgentSession) -> AgentSession) {
        sessionRevision++
        sessions = sessions.map { if (it.id == id) change(it) else it }
    }
    private fun act(method: String, params: JSONObject = JSONObject(), done: () -> Unit = {}) {
        val conn = rpc ?: return; val id = selected ?: return; val host = computer?.id ?: return
        if (!mayWrite || busy) return
        val e = epoch; val g = slot.value
        busy = true; failure = null
        scope.launch {
            val stillHere = { current(e) && slot.accept(g) && rpc === conn && selected == id }
            try {
                if (!stillHere() || !mayWrite) return@launch
                if (method == "sessions.send") markDelivery(host, id, true)
                conn.call(method, params.put("session_id", id))
                if (stillHere()) {
                    if (method == "sessions.send") markDelivery(host, id, false)
                    done()
                }
            } catch (err: Exception) {
                if (err !is CancellationException && stillHere())
                    failure = noteOf(err, if (method == "sessions.send") R.string.remote_e_send else R.string.remote_e_failed)
            } finally { if (stillHere()) busy = false }
        }
    }

    /** `opened` runs once the session exists; a first message that could not be sent stays in its composer. */
    fun create(folder: String, preset: String, choice: ModelChoice?, firstMessage: String, ownerConfirmed: Boolean = false, opened: () -> Unit = {}) {
        val conn = rpc ?: return
        if (!mayCreate || creating || folder !in folderChoices || !allowedPreset(preset, ownerConfirmed) ||
            firstMessage.isBlank() || firstMessage.length > 100_000) return
        val e = epoch; val host = computer?.id ?: return
        creating = true; createError = null
        scope.launch {
            val here = { current(e) && rpc === conn }
            try {
                val result = conn.call("sessions.create", obj("cwd" to folder, "preset" to preset, "engine" to "native",
                    "provider" to choice?.provider?.ifEmpty { null }, "model" to choice?.model, "effort" to choice?.effort))
                if (!here()) return@launch
                val info = result.optJSONObject("session") ?: if (result.has("cwd")) result else
                    conn.call("sessions.get", obj("session_id" to result.getString("session_id"))).getJSONObject("session")
                if (!here()) return@launch
                val made = requireNotNull(AgentSession.read(info))
                updateSession(made)
                // Never automatically repeat an ambiguous send. Preserve the draft for the owner.
                drafts[host to made.id] = firstMessage
                val deliveryError = try {
                    if (grant?.mayWrite(made.preset) != true) throw RemoteFailure("removed")
                    markDelivery(host, made.id, true)
                    conn.call("sessions.send", obj("session_id" to made.id, "text" to firstMessage.trim(), "delivery" to "queue"))
                    if (here()) { markDelivery(host, made.id, false); drafts.remove(host to made.id) }
                    null
                } catch (err: Exception) {
                    if (err is CancellationException) throw err
                    noteOf(err, R.string.remote_e_send)
                }
                if (!here()) return@launch
                opened(); openSession(made.id)
                if (deliveryError != null) failure = deliveryError
            } catch (err: Exception) { if (err !is CancellationException && here()) createError = noteOf(err, R.string.remote_e_create) }
            finally { if (here()) creating = false }
        }
    }

    fun leaveSession() {
        detail?.cancel(); slot.advance(); selected = null; loaded = false; loadFailed = false; busy = false
        draft = ""; pendingEvents = null; timeline = Timeline(); replaceLive(); failure = null; deliveryUnconfirmed = false
        catalog = null; commands = emptyList()
    }
    fun leaveHost() { disconnect(clear = true); refresh() }
    private fun disconnect(clear: Boolean) {
        epoch++; slot.advance(); detail?.cancel(); listing?.cancel(); attempt?.cancel()
        rpc = null; grant = null; busy = false; creating = false; switching = false; loading = false
        loaded = false; pendingEvents = null; replaceLive(); phase = Phase.IDLE; fault = null
        if (clear) {
            leaveSession(); sessions = emptyList(); sessionsListed = false; computer = null; pairing = null; createError = null
        }
    }
    fun close() { active = false; disconnect(clear = true); hosts = emptyList(); drafts.clear(); unconfirmed.clear(); scope.cancel() }

    companion object { val EFFORTS = listOf("low", "medium", "high") }
}
