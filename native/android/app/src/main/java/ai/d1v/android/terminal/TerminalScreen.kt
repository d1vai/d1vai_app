package ai.d1v.android.terminal

import android.annotation.SuppressLint
import android.content.Context
import android.net.Uri
import android.os.Handler
import android.os.Looper
import android.util.Base64
import android.webkit.*
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.Alignment
import androidx.compose.ui.draw.clip
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.unit.dp
import androidx.compose.ui.viewinterop.AndroidView
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleEventObserver
import androidx.lifecycle.compose.LocalLifecycleOwner
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import ai.d1v.android.R
import ai.d1v.android.data.D1vClient
import java.io.ByteArrayInputStream

/** Only an explicitly opened, authenticated D1V cloud workspace shell; never executes on Android. */
@Composable
fun TerminalScreen(client: D1vClient, projectId: String? = null) {
    val account=client.accountKey ?: return
    key(account,projectId) { ShellBody(client,account,projectId) }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable private fun ShellBody(client: D1vClient, account: String, project: String?) {
    val context = LocalContext.current
    // Xterm/WebView creation is expensive and unnecessary while merely browsing the Terminal tab.
    // Allocate it only following a user's explicit open/reconnect, then keep it through detach.
    val display = remember { DeferredTerminalDisplay({ TerminalSurface(context) }, TerminalSurface::close) }
    val term = remember { CloudTerminal(client, account, project) { bytes ->
        checkNotNull(display.current) { "Terminal display unavailable" }.output(bytes)
    } }
    val panel by display.values.collectAsStateWithLifecycle()
    val owner = LocalLifecycleOwner.current
    var confirmEnd by remember { mutableStateOf(false) }
    var autoResume by remember { mutableStateOf(false) }

    fun connect(reset: Boolean) {
        val surface = display.open()
        surface.onInput = term::input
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
    val phase by term.states.collectAsStateWithLifecycle()
    val path by term.paths.collectAsStateWithLifecycle()
    val status = when (phase) {
        ShellState.Idle -> R.string.term_idle
        ShellState.Connecting -> R.string.term_connecting
        ShellState.Ready -> R.string.term_ready
        ShellState.Detached -> R.string.term_detached
        ShellState.Lost -> R.string.term_lost
        ShellState.Ended -> R.string.term_ended
        ShellState.Quota -> R.string.term_quota
        ShellState.Failed -> R.string.term_failed
    }
    val colors = MaterialTheme.colorScheme
    Column(Modifier.fillMaxSize().imePadding().padding(horizontal = 16.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
        Surface(
            modifier = Modifier.fillMaxWidth(),
            shape = RoundedCornerShape(14.dp),
            color = colors.surfaceContainerLow,
            contentColor = colors.onSurface
        ) {
            Column(Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                Text(
                    stringResource(if (project == null) R.string.term_workspace_scope else R.string.term_project_scope),
                    style = MaterialTheme.typography.labelLarge,
                    color = colors.primary
                )
                Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    if (phase == ShellState.Connecting) CircularProgressIndicator(Modifier.size(20.dp), strokeWidth = 2.dp)
                    Text(stringResource(status), Modifier.weight(1f), style = MaterialTheme.typography.bodyMedium)
                }
                if (path.isNotBlank()) Text(
                    path,
                    style = MaterialTheme.typography.bodySmall,
                    color = colors.onSurfaceVariant,
                    maxLines = 2,
                    overflow = TextOverflow.Ellipsis
                )
                FlowRow(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    when (phase) {
                        ShellState.Idle, ShellState.Ended, ShellState.Failed, ShellState.Quota ->
                            Button(onClick = { connect(true) }) { Text(stringResource(R.string.term_open)) }
                        ShellState.Lost, ShellState.Detached ->
                            Button(onClick = { connect(false) }) { Text(stringResource(R.string.term_resume)) }
                        ShellState.Ready -> {
                            OutlinedButton(onClick = { term.input("\u0003") }) { Text("Ctrl-C") }
                            TextButton(onClick = term::detach) { Text(stringResource(R.string.term_detach)) }
                        }
                        ShellState.Connecting -> Unit
                    }
                    if (phase == ShellState.Ready || phase == ShellState.Detached || phase == ShellState.Lost) {
                        TextButton(onClick = { confirmEnd = true }, colors = ButtonDefaults.textButtonColors(contentColor = colors.error)) {
                            Text(stringResource(R.string.term_end))
                        }
                    }
                }
            }
        }
        val surface = panel
        if (surface != null) {
            AndroidView(
                factory = { surface.view },
                modifier = Modifier.fillMaxWidth().weight(1f).clip(RoundedCornerShape(10.dp))
            )
        } else {
            Box(Modifier.fillMaxWidth().weight(1f).padding(16.dp), contentAlignment = Alignment.Center) {
                Text(
                    stringResource(R.string.term_waiting_display),
                    color = colors.onSurfaceVariant,
                    style = MaterialTheme.typography.bodyMedium
                )
            }
        }
        Spacer(Modifier.height(2.dp))
    }
    if (confirmEnd) AlertDialog(
        onDismissRequest = { confirmEnd = false },
        title = { Text(stringResource(R.string.term_end_confirm)) },
        confirmButton = {
            TextButton(onClick = { confirmEnd = false; term.end() },
                colors = ButtonDefaults.textButtonColors(contentColor = colors.error)) {
                Text(stringResource(R.string.term_end))
            }
        },
        dismissButton = { TextButton(onClick = { confirmEnd = false }) { Text(stringResource(android.R.string.cancel)) } }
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
