package ai.d1v.android.ui

import ai.d1v.android.R
import ai.d1v.android.data.*
import kotlinx.coroutines.*
import kotlinx.coroutines.flow.*
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock

internal data class Conversation(
    val rows:List<ChatRow> = emptyList(), val session:String?=null, val active:Run?=null,
    val loading:Boolean=true,val sending:Boolean=false,val interrupted:Boolean=false,val error:Int=0,
    val hasEarlier:Boolean=false,val paging:Boolean=false,val handoff:String?=null,
    /** The server's own words for `error`, when it said any. */
    val notice:String?=null,
    /** This month's cloud workspace hours are used up. */
    val exhausted:Boolean=false,
    /** The prompt on its way, shown before the server accepts it. */
    val pending:String?=null,
)

/**
 * A controller belongs to exactly one project. Leaving cancels its jobs, not the server's run.
 * The local generation also rejects results from transports that complete despite cancellation.
 * Reconnect fetches history and the active session; it never automatically resends a prompt.
 */
internal class ChatController(private val api:WorkspaceApi, private val project:String, parent:CoroutineScope) {
    private companion object {
        const val STREAM_BATCH_MS=32L
        const val STREAM_BATCH_FRAMES=128
        const val STREAM_BATCH_CHARS=4096
        const val HOURS_EXHAUSTED=40302
    }
    private val scope=CoroutineScope(parent.coroutineContext + SupervisorJob(parent.coroutineContext[Job]))
    private val mutable=MutableStateFlow(Conversation())
    val state=mutable.asStateFlow()
    private var generation=0
    private var watcher:Job?=null
    private var refreshJob:Job?=null
    private var earlierJob:Job?=null
    private var watchEpoch=0L
    private var serial=0L
    private var closed=false
    private fun words(e:Exception)=(e as? ApiFailure)?.message?.takeIf(String::isNotBlank)
    private fun valid(version:Int)=!closed && version==generation
    fun close() { closed=true; ++generation; scope.cancel() }

    fun refresh() {
        // Lifecycle and retry callbacks can arrive together. Share an already-running history read
        // instead of issuing a second one. An explicit retry after completion still hits the server.
        if(closed || mutable.value.sending || refreshJob?.isActive==true) return
        val gen=++generation
        watcher?.cancel()
        earlierJob?.cancel()
        mutable.update { it.copy(loading=true,error=0,notice=null,exhausted=false,interrupted=false,active=null,paging=false) }
        refreshJob=scope.launch {
            try {
                val history=api.history(project)
                if(!valid(gen)) return@launch
                mutable.update { it.copy(rows=history,session=history.lastOrNull { r->r.sessionId!=null }?.sessionId ?: it.session,
                    hasEarlier=history.firstOrNull()?.createdAt?.isNotBlank()==true) }
                val running=api.activeSession(project)
                if(!valid(gen)) return@launch
                mutable.update { it.copy(loading=false,active=running,session=running?.id ?: it.session) }
                running?.let { watch(it,gen) }
            } catch(e:Exception) { if(valid(gen)) mutable.update { it.copy(loading=false,error=failure(e),notice=words(e),interrupted=true) } }
        }
    }

    fun earlier() {
        val s=mutable.value; val oldest=s.rows.firstOrNull()?:return
        if(closed || !s.hasEarlier || s.paging || s.loading) return
        val gen=generation
        mutable.update { it.copy(paging=true,error=0,notice=null) }
        earlierJob=scope.launch {
            try {
                val page=api.history(project,oldest)
                if(valid(gen)) mutable.update { now ->
                    val known=now.rows.mapTo(mutableSetOf()) { it.id }
                    val older=page.filter { known.add(it.id) }
                    now.copy(rows=older+now.rows,paging=false,hasEarlier=older.isNotEmpty() && older.first().createdAt.isNotBlank())
                }
            } catch(e:Exception) { if(valid(gen)) mutable.update { it.copy(paging=false,error=failure(e),notice=words(e)) } }
        }
    }

    fun send(text:String,engine:String,model:String?, prepare: (suspend (String)->String)?=null, accepted:()->Unit) {
        val s=mutable.value
        if(closed || s.loading || s.sending || s.active!=null || s.interrupted || (text.isBlank() && prepare==null)) return
        val gen=generation; val prompt=text.trim()
        // A completed turn may still be reconciling with persisted history.
        ++watchEpoch; watcher?.cancel()
        mutable.update { it.copy(sending=true,error=0,notice=null,handoff=null,pending=prompt) }
        scope.launch {
            try {
                val prepared=try { prepare?.invoke(prompt) ?: prompt }
                catch(e:Exception) {
                    // Upload failed before execute: leave the draft intact and permit explicit retry.
                    if(valid(gen)) mutable.update { it.copy(sending=false,pending=null,error=failure(e),notice=words(e)) }
                    return@launch
                }
                if(!valid(gen)) return@launch
                val run=api.execute(project,prepared,s.session,model,engine)
                if(!valid(gen)) return@launch
                mutable.update { it.copy(sending=false,pending=null,exhausted=false,session=run.id,active=run,
                    rows=it.rows + ChatRow("out:${++serial}","user",prepared,sessionId=run.id), handoff=run.handoff) }
                accepted(); watch(run,gen)
            } catch(e:Exception){
                // Out of hours is refused before anything is submitted, so there is nothing to reconnect to.
                val exhausted=e is ApiFailure && e.code==HOURS_EXHAUSTED
                if(valid(gen)) mutable.update { it.copy(sending=false,pending=null,exhausted=exhausted,
                    error=if(exhausted) 0 else failure(e),notice=if(exhausted) null else words(e),interrupted=!exhausted) }
            }
        }
    }

    private fun watch(run:Run,gen:Int) {
        val ticket=++watchEpoch
        fun ownsStream() = valid(gen) && ticket==watchEpoch
        watcher?.cancel()
        watcher=scope.launch {
            var terminal=false; var isPartial=false
            try {
                coroutineScope {
                    // A token burst must not rebuild the entire LazyColumn backing list on every
                    // frame. Only merge append-only consecutive deltas into the *same existing*
                    // row; complete snapshots, tools, user echoes, and terminal events keep their
                    // original ordering/identity. The first piece is published immediately.
                    val lock=Mutex()
                    var pending:StringBuilder?=null
                    var pendingTailId:String?=null
                    var pendingCount=0
                    var flushJob:Job?=null
                    fun publishPending() {
                        flushJob?.cancel()
                        flushJob=null
                        val suffix=pending?:return
                        val target=pendingTailId
                        pending=null
                        pendingTailId=null
                        pendingCount=0
                        if(!ownsStream()) return
                        mutable.update { s ->
                            // Pagination may have prepended older rows meanwhile. Use the latest list,
                            // and never append pending data to an unrelated/replaced tail.
                            val tail=s.rows.lastOrNull()
                            if(!ownsStream() || tail==null || tail.id!=target) return@update s
                            val rows=s.rows.toMutableList()
                            rows[rows.lastIndex]=tail.copy(text=tail.text+suffix)
                            s.copy(rows=rows)
                        }
                    }
                    fun publishRow(row:ChatRow) {
                        if(row.text.isEmpty()) return
                        mutable.update { s ->
                            val rows=s.rows.toMutableList()
                            val last=rows.lastOrNull()
                            when {
                                row.role=="user" && last?.role=="user" && last.text==row.text -> rows[rows.lastIndex]=row
                                row.delta && isPartial && last?.role==row.role -> rows[rows.lastIndex]=last.copy(text=last.text+row.text)
                                else -> {
                                    val exact=rows.indexOfFirst { it.id==row.id }
                                    when {
                                        exact>=0 -> rows[exact]=row
                                        !row.delta && isPartial && last?.role==row.role && row.text.startsWith(last.text) -> rows[rows.lastIndex]=row
                                        // The whole message, now with its tool calls, replaces the prose streamed so far.
                                        !row.delta && isPartial && last?.role=="assistant" && row.role==ChatParts.ROLE &&
                                            (ChatParts.of(row).firstOrNull { it is ChatPart.Text } as ChatPart.Text?)?.text?.startsWith(last.text)==true ->
                                            rows[rows.lastIndex]=row
                                        else -> rows.add(row)
                                    }
                                }
                            }
                            s.copy(rows=rows)
                        }
                    }

                    var cancelled=false
                    try {
                        api.chatFrames(run).collect { row ->
                            if(!ownsStream() || row.sessionId!=null && row.sessionId!=run.id) return@collect
                            lock.withLock {
                                if(!ownsStream()) return@withLock
                                terminal=terminal||row.terminal
                                val tail=mutable.value.rows.lastOrNull()
                                // A duplicate optimistic user echo takes precedence over partial merging
                                // in the legacy reducer. Only append assistant/tool/etc. text here.
                                if(row.role!="user" && row.delta && !row.terminal && row.text.isNotEmpty() &&
                                    isPartial && tail?.role==row.role) {
                                    val batch=pending?:StringBuilder().also {
                                        pending=it
                                        pendingTailId=tail.id
                                    }
                                    batch.append(row.text)
                                    pendingCount++
                                    // Clock-based publication when input pauses; count/size backpressure
                                    // bounds bursts even when the main dispatcher has not yielded.
                                    if(pendingCount>=STREAM_BATCH_FRAMES || batch.length>=STREAM_BATCH_CHARS) {
                                        publishPending()
                                    } else if(flushJob==null) {
                                        flushJob=launch(start=CoroutineStart.UNDISPATCHED) {
                                            delay(STREAM_BATCH_MS)
                                            lock.withLock {
                                                flushJob=null
                                                publishPending()
                                            }
                                        }
                                    }
                                } else {
                                    publishPending()
                                    publishRow(row)
                                }
                                isPartial=row.delta && !row.terminal
                            }
                        }
                    } catch(e:CancellationException) {
                        cancelled=true
                        throw e
                    } finally {
                        // A final/failed stream exposes all received text, not a partial timer buffer.
                        // Old generations and cancelled collectors must never publish into a new view.
                        flushJob?.cancel()
                        if(!cancelled && isActive && ownsStream()) lock.withLock { publishPending() }
                    }
                }
                if(!ownsStream()) return@launch
                mutable.update { it.copy(active=null,interrupted=!terminal) }
                if(terminal) {
                    // Prefer canonical persisted rows; never discard a just-completed turn during replication lag.
                    val rows=api.history(project)
                    if(ownsStream() && mutable.value.active==null && !mutable.value.sending &&
                        rows.any{it.sessionId==run.id && it.role=="assistant"} &&
                        rows.lastOrNull()?.text == mutable.value.rows.lastOrNull()?.text)
                        mutable.update { it.copy(rows=rows) }
                }
            } catch(e:Exception) { if(ownsStream()) mutable.update { it.copy(active=null,interrupted=true,error=failure(e),notice=words(e)) } }
        }
    }

    fun stop() {
        val run=mutable.value.active?:return
        if(closed || mutable.value.sending) return
        val gen=generation
        mutable.update { it.copy(sending=true,error=0,notice=null) }
        scope.launch {
            try {
                api.cancel(run.id)
                if(valid(gen)) { mutable.update { it.copy(sending=false) }; refresh() }
            } catch(e:Exception){ if(valid(gen)) mutable.update { it.copy(sending=false,error=failure(e),notice=words(e)) } }
        }
    }
}
