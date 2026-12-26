package ai.d1v.android.terminal

import android.annotation.SuppressLint
import android.content.ClipboardManager
import android.content.Context
import android.net.Uri
import android.os.Handler
import android.os.Looper
import android.util.Base64
import android.webkit.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.stringResource
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleEventObserver
import androidx.lifecycle.compose.LocalLifecycleOwner
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import ai.d1v.android.R
import ai.d1v.android.data.D1vClient
import ai.d1v.android.ui.Confirm
import ai.d1v.android.ui.LocalShell
import java.io.ByteArrayInputStream

/** A shell target: the cloud workspace when `projectId` is null, otherwise one project. */
internal data class TerminalTarget(val projectId: String?, val name: String)

/** Only an explicitly opened, authenticated D1V cloud workspace shell; never executes on Android. */
@Composable
fun TerminalScreen(client: D1vClient, projectId: String? = null) {
    val account = client.accountKey ?: return
    key(account, projectId) {
        if (projectId == null) TerminalPicker(client)
        else TerminalSessionScreen(client, account, TerminalTarget(projectId, ""))
    }
}

/** One shell: starts it on request, keeps it while the app is in the background, and reconnects it. */
@Composable internal fun TerminalSessionScreen(client: D1vClient, account: String, target: TerminalTarget) {
    val context = LocalContext.current
    val nav = LocalShell.current.nav
    val display = remember { DeferredTerminalDisplay({ TerminalSurface(context) }, TerminalSurface::close) }
    val sticky = remember { StickyControl() }
    val term = remember { CloudTerminal(client, account, target.projectId) { bytes ->
        checkNotNull(display.current) { "Terminal display unavailable" }.output(bytes)
    } }
    val panel by display.values.collectAsStateWithLifecycle()
    val phase by term.states.collectAsStateWithLifecycle()
    val path by term.paths.collectAsStateWithLifecycle()
    val owner = LocalLifecycleOwner.current
    var autoResume by remember { mutableStateOf(false) }
    var confirmEnd by remember { mutableStateOf(false) }

    fun send(text: String) = term.input(sticky.apply(text))

    fun connect(reset: Boolean) {
        val surface = display.open()
        surface.onInput = { send(it) }
        surface.onResize = term::resize
        if (reset) surface.reset()
        term.connect()
    }

    DisposableEffect(term, owner) {
        val observer = LifecycleEventObserver { _, event ->
            if (event == Lifecycle.Event.ON_STOP) {
                autoResume = term.state == ShellState.Ready
                if (term.state == ShellState.Ready || term.state == ShellState.Connecting) term.detach()
            }
            if (event == Lifecycle.Event.ON_START && autoResume) {
                autoResume = false
                connect(false)
            }
        }
        owner.lifecycle.addObserver(observer)
        onDispose {
            owner.lifecycle.removeObserver(observer)
            term.close()
            display.close()
        }
    }

    val heading = if (target.projectId == null) stringResource(R.string.terminal_workspace_title)
        else target.name.ifBlank { stringResource(R.string.terminal_project_workspace) }
    val surface = panel
    when {
        phase == ShellState.Quota -> TerminalQuotaState(onPlans = { nav.push("account/pricing") })
        surface == null -> TerminalStartState(heading, phase, onOpen = { connect(reset = phase != ShellState.Detached) })
        else -> TerminalLiveView(
            phase = phase, path = path, surface = surface, sticky = sticky, onKey = ::send,
            onReopen = { connect(reset = phase == ShellState.Failed || phase == ShellState.Ended) },
            onClear = surface::reset,
            onPaste = {
                val text = context.getSystemService(ClipboardManager::class.java)?.primaryClip?.takeIf { it.itemCount > 0 }
                    ?.getItemAt(0)?.coerceToText(context)?.toString()
                if (!text.isNullOrEmpty()) send(text)
            },
            onInterrupt = { term.input(TerminalKeys.CTRL_C) },
            onEnd = { confirmEnd = true },
        )
    }
    if (confirmEnd) Confirm(
        title = stringResource(R.string.terminal_end_title), message = stringResource(R.string.terminal_end_message),
        action = stringResource(R.string.terminal_end), danger = true,
        close = { confirmEnd = false }, confirm = { confirmEnd = false; term.end() },
    )
}

// Local VT emulator surface. The rest of the app and the entire network protocol are native.
// No navigate, launch, clipboard or filesystem operation exists on this bridge. Shell bytes
// are sent to xterm as Uint8Array data, never inserted as HTML or interpreted as JavaScript.
@SuppressLint("SetJavaScriptEnabled","JavascriptInterface")
internal class TerminalSurface(context:Context) {
    private val main=Handler(Looper.getMainLooper())
    private val allowed=setOf("index.html","screen.js","screen.css","xterm.js","xterm.css")
    private var ready=false
    private var closed=false
    private val pending=java.util.ArrayDeque<ByteArray>()
    private var bytes=0
    var onInput:(String)->Unit={}
    var onResize:(Int,Int)->Unit={_,_->}
    val view=WebView(context).apply {
        setBackgroundColor(android.graphics.Color.rgb(16,18,22))
        settings.apply {
            javaScriptEnabled=true; allowFileAccess=false;allowContentAccess=false
            domStorageEnabled=false;databaseEnabled=false
            mixedContentMode=WebSettings.MIXED_CONTENT_NEVER_ALLOW
            javaScriptCanOpenWindowsAutomatically=false;setSupportMultipleWindows(false)
            @Suppress("DEPRECATION") setAllowFileAccessFromFileURLs(false)
            @Suppress("DEPRECATION") setAllowUniversalAccessFromFileURLs(false)
        }
        webViewClient=object:WebViewClient() {
            override fun shouldOverrideUrlLoading(view:WebView,request:WebResourceRequest)=true
            override fun shouldInterceptRequest(view:WebView,request:WebResourceRequest):WebResourceResponse {
                val url:Uri=request.url; val name=url.path.orEmpty().removePrefix("/")
                if(request.method=="GET" && url.scheme=="https" && url.authority=="terminal.d1v.invalid" &&
                    name in allowed && url.query==null && url.fragment==null) {
                    val mime= when(name.substringAfterLast('.')){"html"->"text/html";"js"->"application/javascript";else->"text/css"}
                    try { return WebResourceResponse(mime,"UTF-8",context.assets.open("terminal/"+name)) }catch(_:java.io.IOException){ }
                }
                return WebResourceResponse("text/plain","UTF-8",403,"Forbidden",mapOf("Cache-Control" to "no-store"),ByteArrayInputStream(byteArrayOf()))
            }
        }
        addJavascriptInterface(object {
            @JavascriptInterface fun ready() {
                main.post { if(!closed) { this@TerminalSurface.ready=true;while(pending.isNotEmpty())push(pending.removeFirst());bytes=0 } }
            }
            @JavascriptInterface fun input(text:String) {if(text.length<=256*1024)main.post{if(!closed)onInput(text)}}
            @JavascriptInterface fun resize(cols:Int,rows:Int) {main.post{if(!closed)onResize(cols,rows)}}
        },"D1vTerm")
        loadUrl("https://terminal.d1v.invalid/index.html")
    }
    private fun push(data:ByteArray) {
        val safe=Base64.encodeToString(data,Base64.NO_WRAP)
        view.evaluateJavascript("window.d1vOutput('$safe')",null)
    }
    fun output(data:ByteArray) {
        if(closed)return
        if(ready)push(data) else {
            require(bytes+data.size<=512*1024){"Terminal display not ready"}; pending.addLast(data);bytes+=data.size
        }
    }
    fun reset(){pending.clear();bytes=0;if(ready && !closed)view.evaluateJavascript("window.d1vReset()",null)}
    fun close(){closed=true;pending.clear();onInput={};onResize={_,_->};view.removeJavascriptInterface("D1vTerm");view.stopLoading();view.destroy()}
}
