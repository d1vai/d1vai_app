package ai.d1v.android.terminal

import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.asStateFlow
import ai.d1v.android.data.ApiFailure
import ai.d1v.android.data.D1vClient
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicInteger
import kotlinx.coroutines.*
import okhttp3.*
import okio.ByteString
import org.json.JSONObject

internal enum class ShellState { Idle, Connecting, Ready, Detached, Lost, Ended, Quota, Failed }

internal interface TerminalBackend {
    val accountKey: String?
    fun segment(id: String): String
    suspend fun request(account: String, method: String, path: String, body: JSONObject? = null): Any?
    fun open(request: Request, listener: WebSocketListener): WebSocket
    fun shutdown()
}

private class WorkspaceShellBackend(private val client: D1vClient) : TerminalBackend {
    private val network = OkHttpClient.Builder().followRedirects(false).followSslRedirects(false)
        .retryOnConnectionFailure(false).readTimeout(0,TimeUnit.SECONDS).connectTimeout(15,TimeUnit.SECONDS).build()
    override val accountKey: String? get() = client.accountKey
    override fun segment(id: String) = client.segment(id)
    override suspend fun request(account:String,method:String,path:String,body:JSONObject?):Any? =
        client.accountRequest(account,method,path,body)
    override fun open(request:Request, listener:WebSocketListener):WebSocket = network.newWebSocket(request,listener)
    override fun shutdown() {network.dispatcher.cancelAll();network.connectionPool.evictAll()}
}

/** A screen owns one scoped socket; switching identity/target permanently invalidates its callbacks. */
internal class CloudTerminal(
    private val backend: TerminalBackend, private val account: String, private val project: String?,
    dispatcher: CoroutineDispatcher = Dispatchers.Main.immediate,
    private val output: (ByteArray) -> Unit,
) {
    constructor(client:D1vClient, account:String, project:String?, output:(ByteArray)->Unit):
        this(WorkspaceShellBackend(client),account,project,output = output)
    private val scope = CoroutineScope(SupervisorJob() + dispatcher)
    private var ws: WebSocket? = null
    private var phaseJob: Job? = null
    private var heart: Job? = null
    private var epoch = 0
    private var closed = false
    private var selected = Slots.get(account,project)
    private var cols = 80
    private var rows = 24
    private var pong: Long? = null
    private val queued = AtomicInteger()
    private val phase = MutableStateFlow(if(selected == null) ShellState.Idle else ShellState.Detached)
    private val directory = MutableStateFlow("")
    val states = phase.asStateFlow()
    val paths = directory.asStateFlow()
    var state: ShellState
        get() = phase.value
        private set(value) { phase.value = value }
    private var path: String
        get() = directory.value
        set(value) { directory.value = value }
    private fun same(n:Int) = !closed && epoch==n && backend.accountKey==account

    fun connect() {
        if (closed || state in listOf(ShellState.Connecting, ShellState.Ready) || backend.accountKey!=account) return
        val n=++epoch
        phaseJob?.cancel(); heart?.cancel(); ws?.cancel(); ws=null
        state=ShellState.Connecting
        val id=selected
        phaseJob=scope.launch {
            try {
                val endpoint = when {
                    id!=null -> "/api/shell-sessions/${backend.segment(id)}/ticket"
                    project!=null -> "/api/projects/${backend.segment(project)}/shell-sessions"
                    else -> "/api/workspace/shell-sessions"
                }
                val body=if(id!=null) JSONObject() else JSONObject().put("target", if(project==null) "workspace" else "project")
                    .put("cols",cols).put("rows",rows).put("shell","auto")
                val reply=backend.request(account,"POST",endpoint,body) as? JSONObject ?: error("No ticket")
                if (!same(n)) return@launch
                val assigned = reply.getString("session_id").also { backend.segment(it) }
                require(id==null || id==assigned)
                val actualProject=if (reply.isNull("project_id")) null else reply.optString("project_id").takeIf { it.isNotEmpty() }
                require(actualProject == project) { "Shell target mismatch" }
                selected=assigned; Slots.put(account,project,assigned)
                path=reply.optString("cwd")
                val url=TerminalWire.ticketUrl(reply.getString("websocket_url"),reply.getString("connection_ticket"))
                val request=Request.Builder().url(url).header("Sec-WebSocket-Protocol",TerminalWire.protocol).build()
                ws=backend.open(request,listener(n,assigned))
                delay(20_000)
                if(same(n) && state==ShellState.Connecting) lost(n)
            } catch (e: CancellationException) { throw e }
            catch(e: Exception) {
                if (same(n)) {
                    if (e is ApiFailure && e.status in setOf(403,404) && e.code != 40302) forget()
                    state=when {e is ApiFailure && e.code == 40302 -> ShellState.Quota
                        selected!=null -> ShellState.Lost; else -> ShellState.Failed}
                }
            }
        }
    }

    private fun listener(n:Int,id:String)=object:WebSocketListener() {
        private val overwhelmed=AtomicBoolean(false)
        private fun deliver(action:()->Unit) {
            if(overwhelmed.get())return
            // Backpressure: do not buffer an unbounded volume of terminal output on the UI thread.
            val pending=queued.incrementAndGet()
            if(pending>128) {
                queued.decrementAndGet()
                if(overwhelmed.compareAndSet(false,true)) scope.launch { if(same(n)) lost(n) }
                return
            }
            scope.launch { try { if(same(n)) action() } finally { queued.decrementAndGet() } }
        }
        override fun onOpen(webSocket:WebSocket,response:Response)=deliver {
            if (response.header("Sec-WebSocket-Protocol")!=TerminalWire.protocol ||
                !webSocket.send(TerminalWire.size("open",cols,rows))) lost(n)
        }
        override fun onMessage(webSocket:WebSocket,text:String)=deliver {
            try {
                require(text.length <= 8192 && text.toByteArray().size<=8192)
                val event=JSONObject(text)
                when(event.getString("type")) {
                    "ready" -> {
                        require(state==ShellState.Connecting && event.getString("session_id")==id)
                        path=event.getString("cwd"); state=ShellState.Ready
                        heart?.cancel()
                        heart=scope.launch {
                            while(same(n) && state==ShellState.Ready) {
                                delay(20_000); if(!same(n)) break
                                val stamp=System.currentTimeMillis(); pong=stamp
                                if(!webSocket.send(TerminalWire.control("ping","timestamp" to stamp))) {lost(n);break}
                                delay(10_000)
                                if(pong!=null && same(n)){lost(n);break}
                            }
                        }
                    }
                    "pong" -> if(event.getLong("timestamp")==pong) pong=null
                    "cwd" -> path=event.getString("path")
                    "exit" -> { forget(); detach(); state=ShellState.Ended }
                    "error" -> if(event.optBoolean("retryable")) lost(n) else {forget(); detach(); state=ShellState.Failed}
                    else -> error("Unsupported terminal event")
                }
            } catch(_:Exception){ lost(n) }
        }
        override fun onMessage(webSocket:WebSocket,bytes:ByteString)=deliver {
            try { require(state==ShellState.Ready); output(TerminalWire.output(bytes)) } catch(_:Exception){ lost(n) }
        }
        override fun onFailure(webSocket:WebSocket,t:Throwable,response:Response?)=deliver { lost(n) }
        override fun onClosing(webSocket:WebSocket,code:Int,reason:String)=deliver { lost(n) }
    }

    private fun lost(n:Int) { if(same(n)) { detach(); state=if(selected==null) ShellState.Failed else ShellState.Lost } }
    fun resize(c:Int,r:Int) {
        if(c !in 1..1000 || r !in 1..500 || (c==cols && r==rows)) return
        cols=c;rows=r
        if(state==ShellState.Ready && same(epoch) && ws?.send(TerminalWire.size("resize",c,r))!=true) lost(epoch)
    }
    fun input(s:String) {
        if(s.isEmpty() || s.length>256*1024 || !same(epoch) || state!=ShellState.Ready)return
        for(frame in TerminalWire.input(s.toByteArray(Charsets.UTF_8))) if(ws?.send(frame)!=true){lost(epoch);return}
    }
    fun detach() {
        epoch++; phaseJob?.cancel(); heart?.cancel(); pong=null
        ws?.run {send(TerminalWire.control("detach"));close(1000,null)};ws=null
        state=if(selected==null) ShellState.Idle else ShellState.Detached
    }
    private fun forget() {selected=null; Slots.put(account,project,null)}
    fun end() {
        val id=selected ?: return
        if(closed || backend.accountKey!=account) return
        detach(); val n=epoch; state=ShellState.Connecting
        phaseJob=scope.launch {
            try {
                backend.request(account,"DELETE","/api/shell-sessions/${backend.segment(id)}")
                if(same(n)){forget();state=ShellState.Ended}
            } catch(e:CancellationException){throw e}
            catch(e:Exception){if(same(n)){ if(e is ApiFailure && e.status==404){forget();state=ShellState.Ended}
                else state=ShellState.Lost } }
        }
    }
    fun close() { if(!closed){detach();closed=true;scope.cancel();backend.shutdown()} }

    // Remember only the ID, never output or a ticket. The account fingerprint/target must match.
    private object Slots {
        private val ids=LinkedHashMap<Pair<String,String?>,String>()
        fun get(a:String,p:String?)=ids[a to p]
        fun put(a:String,p:String?,id:String?) {
            if(id==null) ids.remove(a to p) else {ids[a to p]=id; if(ids.size>16)ids.remove(ids.keys.first())}
        }
    }
}
