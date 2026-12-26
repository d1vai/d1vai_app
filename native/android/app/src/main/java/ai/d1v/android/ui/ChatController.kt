package ai.d1v.android.ui

import ai.d1v.android.R
import ai.d1v.android.data.*
import kotlinx.coroutines.*
import kotlinx.coroutines.flow.*

internal data class Conversation(
    val rows:List<ChatRow> = emptyList(), val session:String?=null, val active:Run?=null,
    val loading:Boolean=true,val sending:Boolean=false,val interrupted:Boolean=false,val error:Int=0,
    val hasEarlier:Boolean=false,val paging:Boolean=false,val handoff:String?=null,
)

/**
 * A controller belongs to exactly one project. Leaving cancels its jobs, not the server's run.
 * The local generation also rejects results from transports that complete despite cancellation.
 * Reconnect fetches history and the active session; it never automatically resends a prompt.
 */
internal class ChatController(private val api:WorkspaceApi, private val project:String, parent:CoroutineScope) {
    private val scope=CoroutineScope(parent.coroutineContext + SupervisorJob(parent.coroutineContext[Job]))
    private val mutable=MutableStateFlow(Conversation())
    val state=mutable.asStateFlow()
    private var generation=0
    private var watcher:Job?=null
    private var watchEpoch=0L
    private var serial=0L
    private var closed=false
    private fun valid(version:Int)=!closed && version==generation
    fun close() { closed=true; ++generation; scope.cancel() }

    fun refresh() {
        if(closed || mutable.value.sending) return
        val gen=++generation
        watcher?.cancel()
        mutable.update { it.copy(loading=true,error=0,interrupted=false,active=null,paging=false) }
        scope.launch {
            try {
                val history=api.history(project)
                if(!valid(gen)) return@launch
                mutable.update { it.copy(rows=history,session=history.lastOrNull { r->r.sessionId!=null }?.sessionId ?: it.session,
                    hasEarlier=history.firstOrNull()?.createdAt?.isNotBlank()==true) }
                val running=api.activeSession(project)
                if(!valid(gen)) return@launch
                mutable.update { it.copy(loading=false,active=running,session=running?.id ?: it.session) }
                running?.let { watch(it,gen) }
            } catch(e:Exception) { if(valid(gen)) mutable.update { it.copy(loading=false,error=failure(e),interrupted=true) } }
        }
    }

    fun earlier() {
        val s=mutable.value; val oldest=s.rows.firstOrNull()?:return
        if(closed || !s.hasEarlier || s.paging || s.loading) return
        val gen=generation
        mutable.update { it.copy(paging=true,error=0) }
        scope.launch {
            try {
                val page=api.history(project,oldest)
                if(valid(gen)) mutable.update { now ->
                    val known=now.rows.mapTo(mutableSetOf()) { it.id }
                    val older=page.filter { known.add(it.id) }
                    now.copy(rows=older+now.rows,paging=false,hasEarlier=older.isNotEmpty() && older.first().createdAt.isNotBlank())
                }
            } catch(e:Exception) { if(valid(gen)) mutable.update { it.copy(paging=false,error=failure(e)) } }
        }
    }

    fun send(text:String,engine:String,model:String?, prepare: (suspend (String)->String)?=null, accepted:()->Unit) {
        val s=mutable.value
        if(closed || s.loading || s.sending || s.active!=null || s.interrupted || (text.isBlank() && prepare==null)) return
        val gen=generation; val prompt=text.trim()
        // A completed turn may still be reconciling with persisted history.
        ++watchEpoch; watcher?.cancel()
        mutable.update { it.copy(sending=true,error=0,handoff=null) }
        scope.launch {
            try {
                val prepared=try { prepare?.invoke(prompt) ?: prompt }
                catch(e:Exception) {
                    // Upload failed before execute: leave the draft intact and permit explicit retry.
                    if(valid(gen)) mutable.update { it.copy(sending=false,error=failure(e)) }
                    return@launch
                }
                if(!valid(gen)) return@launch
                val run=api.execute(project,prepared,s.session,model,engine)
                if(!valid(gen)) return@launch
                mutable.update { it.copy(sending=false,session=run.id,active=run,
                    rows=it.rows + ChatRow("out:${++serial}","user",prepared,sessionId=run.id), handoff=run.handoff) }
                accepted(); watch(run,gen)
            } catch(e:Exception){ if(valid(gen)) mutable.update { it.copy(sending=false,error=failure(e),interrupted=true) } }
        }
    }

    private fun watch(run:Run,gen:Int) {
        val ticket=++watchEpoch
        fun ownsStream() = valid(gen) && ticket==watchEpoch
        watcher?.cancel()
        watcher=scope.launch {
            var terminal=false; var isPartial=false
            try {
                api.chatFrames(run).collect { row ->
                    if(!ownsStream() || row.sessionId!=null && row.sessionId!=run.id) return@collect
                    terminal=terminal||row.terminal
                    if(row.text.isNotEmpty()) mutable.update { s ->
                        val rows=s.rows.toMutableList()
                        val exact=rows.indexOfFirst { it.id==row.id }
                        val last=rows.lastOrNull()
                        when {
                            row.role=="user" && last?.role=="user" && last.text==row.text -> rows[rows.lastIndex]=row
                            row.delta && isPartial && last?.role==row.role -> rows[rows.lastIndex]=last.copy(text=last.text+row.text)
                            exact>=0 -> rows[exact]=row
                            !row.delta && isPartial && last?.role==row.role && row.text.startsWith(last.text) -> rows[rows.lastIndex]=row
                            else -> rows.add(row)
                        }
                        s.copy(rows=rows)
                    }
                    isPartial=row.delta && !row.terminal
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
            } catch(e:Exception) { if(ownsStream()) mutable.update { it.copy(active=null,interrupted=true,error=failure(e)) } }
        }
    }

    fun stop() {
        val run=mutable.value.active?:return
        if(closed || mutable.value.sending) return
        val gen=generation
        mutable.update { it.copy(sending=true) }
        scope.launch {
            try {
                api.cancel(run.id)
                if(valid(gen)) { mutable.update { it.copy(sending=false) }; refresh() }
            } catch(e:Exception){ if(valid(gen)) mutable.update { it.copy(sending=false,error=failure(e)) } }
        }
    }
}
