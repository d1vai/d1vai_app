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
    /** Prompts typed while the agent was busy, oldest first. */
    val queue:List<Queued> = emptyList(),
    /** The queue waits for the user to say it may go on. */
    val held:Boolean=false,
)

/** A prompt waiting in the outbox. Only in memory: leaving the project drops it. */
internal data class Queued(val id:Long, val text:String, val images:List<ChatImage> = emptyList())

/**
 * A controller belongs to exactly one project. Leaving cancels its jobs, not the server's run.
 * The local generation also rejects results from transports that complete despite cancellation.
 * Reconnect fetches history and the active session; it never automatically resends a prompt.
 *
 * Prompts typed during a run wait in an in-memory outbox. Each is submitted at most once, and only
 * after the run before it ended with a terminal frame. Anything doubtful (stop, cancellation, lost
 * connection, refused or failed send) holds the queue until the user says to go on. A prompt whose
 * submission failed goes back to the front and is never sent again on its own, because execute is
 * not idempotent and the server may have received it.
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
    private var engine="codex"
    private var model:String?=null
    /** The collector of a finished run that is still listening for commits and deployments. */
    private var tail:Job?=null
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
            } catch(e:Exception) { if(valid(gen)) mutable.update { it.copy(loading=false,error=failure(e),notice=words(e),interrupted=true,held=true) } }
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

    /** The engine and model the next queued prompt is sent with, as the composer shows them. */
    fun choose(engine:String,model:String?) { this.engine=engine; this.model=model }

    /** Sends now. `rejected` runs when a prompt that was taken could not be submitted. */
    fun send(text:String,engine:String,model:String?, prepare: (suspend (String)->String)?=null,
             rejected:()->Unit = {}, accepted:()->Unit) {
        val s=mutable.value
        if(closed || s.loading || s.sending || s.active!=null || s.interrupted || (text.isBlank() && prepare==null)) return
        choose(engine,model)
        if(s.queue.isEmpty()) mutable.update { it.copy(held=false) }
        submit(text.trim(),prepare,accepted,rejected)
    }

    /** Keeps a prompt for after the current run. False when nothing is running: send it instead. */
    fun queue(text:String,images:List<ChatImage>):Boolean {
        val s=mutable.value
        if(closed || (s.active==null && !s.sending) || (text.isBlank() && images.isEmpty())) return false
        val item=Queued(++serial,text.trim(),images)
        mutable.update { it.copy(queue=it.queue+item) }
        return true
    }

    /** A prompt that could not be submitted and no longer fits the composer: first in line, held. */
    fun keep(text:String,images:List<ChatImage>) {
        val item=Queued(++serial,text.trim(),images)
        mutable.update { it.copy(queue=listOf(item)+it.queue,held=true) }
    }

    /** Takes a queued prompt out, to remove it or to put it back into the composer. */
    fun unqueue(id:Long):Queued? {
        val item=mutable.value.queue.firstOrNull { it.id==id } ?: return null
        mutable.update { val rest=it.queue.filterNot { q->q.id==id }; it.copy(queue=rest,held=it.held && rest.isNotEmpty()) }
        return item
    }

    /** The user's word that a held queue may go on. */
    fun resume() {
        if(closed) return
        mutable.update { it.copy(held=false) }
        drain()
    }

    /** Stops listening for what follows a finished run. */
    fun endTail() { tail?.cancel(); tail=null }

    private fun drain() {
        val s=mutable.value
        val next=s.queue.firstOrNull() ?: return
        if(closed || s.held || s.loading || s.sending || s.active!=null || s.interrupted || s.exhausted) return
        mutable.update { it.copy(queue=it.queue.drop(1)) }
        val upload=api as? ImageUploadApi
        val prepare:(suspend (String)->String)? = if(next.images.isEmpty()) null else ({ text->
            ChatImage.prompt(text,next.images,upload ?: throw IllegalStateException("Images cannot be uploaded")) })
        submit(next.text,prepare,{}) { mutable.update { it.copy(queue=listOf(next)+it.queue) } }
    }

    private fun submit(prompt:String, prepare: (suspend (String)->String)?, accepted:()->Unit, rejected:()->Unit) {
        val s=mutable.value
        val gen=generation; val engine=engine; val model=model
        // A completed turn may still be reconciling with persisted history.
        ++watchEpoch; watcher?.cancel(); tail=null
        mutable.update { it.copy(sending=true,error=0,notice=null,handoff=null,pending=prompt) }
        scope.launch {
            try {
                val prepared=try { prepare?.invoke(prompt) ?: prompt }
                catch(e:Exception) {
                    // Upload failed before execute: keep the prompt and permit explicit retry.
                    if(valid(gen)) {
                        mutable.update { it.copy(sending=false,pending=null,error=failure(e),notice=words(e),held=true) }
                        rejected()
                    }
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
                if(valid(gen)) {
                    mutable.update { it.copy(sending=false,pending=null,exhausted=exhausted,held=true,
                        error=if(exhausted) 0 else failure(e),notice=if(exhausted) null else words(e),interrupted=!exhausted) }
                    rejected()
                }
            }
        }
    }

    /** The run's terminal frame arrived: the run is over, whether or not the socket stays open. */
    private fun finished(run:Run,gen:Int,ticket:Long,last:ChatRow) {
        val cancelled=ChatParts.of(last).any { it is ChatPart.Cancelled }
        mutable.update { it.copy(active=null,interrupted=false,held=it.held || cancelled) }
        drain()
        if(ticket!=watchEpoch) return
        scope.launch {
            try {
                // Prefer canonical persisted rows; never discard a just-completed turn during replication lag.
                val rows=api.history(project)
                // Rows that arrived after the result may not be persisted yet: then keep what is shown.
                if(valid(gen) && ticket==watchEpoch && mutable.value.active==null && !mutable.value.sending &&
                    rows.any{it.sessionId==run.id && it.role=="assistant"} &&
                    rows.lastOrNull()?.text == mutable.value.rows.lastOrNull()?.text)
                    mutable.update { it.copy(rows=rows) }
            } catch(e:CancellationException) { throw e }
            catch(_:Exception) { /* The streamed rows stay; the next visit reads history again. */ }
        }
    }

    private fun watch(run:Run,gen:Int) {
        val ticket=++watchEpoch
        fun ownsStream() = valid(gen) && ticket==watchEpoch
        watcher?.cancel()
        watcher=scope.launch {
            val self=coroutineContext[Job]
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
                                val last=mutable.value.rows.lastOrNull()
                                // A duplicate optimistic user echo takes precedence over partial merging
                                // in the legacy reducer. Only append assistant/tool/etc. text here.
                                if(row.role!="user" && row.delta && !row.terminal && row.text.isNotEmpty() &&
                                    isPartial && last?.role==row.role) {
                                    val batch=pending?:StringBuilder().also {
                                        pending=it
                                        pendingTailId=last.id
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
                                if(row.terminal) {
                                    terminal=true
                                    tail=self
                                    finished(run,gen,ticket,row)
                                }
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
                // After a terminal frame the run is already settled, however the socket ends.
                if(!terminal && ownsStream()) mutable.update { it.copy(active=null,interrupted=true,held=true) }
            } catch(e:CancellationException) { throw e }
            catch(e:Exception) {
                if(!terminal && ownsStream()) mutable.update { it.copy(active=null,interrupted=true,held=true,error=failure(e),notice=words(e)) }
            }
        }
    }

    fun stop() {
        val run=mutable.value.active?:return
        if(closed || mutable.value.sending) return
        val gen=generation
        // A stopped run is never followed by the next queued prompt on its own.
        mutable.update { it.copy(sending=true,error=0,notice=null,held=true) }
        scope.launch {
            try {
                api.cancel(run.id)
                if(valid(gen)) { mutable.update { it.copy(sending=false) }; refresh() }
            } catch(e:Exception){ if(valid(gen)) mutable.update { it.copy(sending=false,error=failure(e),notice=words(e)) } }
        }
    }
}
