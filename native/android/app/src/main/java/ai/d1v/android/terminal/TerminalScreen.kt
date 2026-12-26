package ai.d1v.android.terminal

import android.annotation.SuppressLint
import android.content.Context
import android.net.Uri
import android.os.Handler
import android.os.Looper
import android.util.Base64
import android.webkit.*
import androidx.compose.foundation.layout.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.unit.dp
import androidx.compose.ui.viewinterop.AndroidView
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleEventObserver
import androidx.lifecycle.compose.LocalLifecycleOwner
import ai.d1v.android.R
import ai.d1v.android.data.D1vClient
import java.io.ByteArrayInputStream

/** Only an explicitly opened, authenticated D1V cloud workspace shell; never executes on Android. */
@Composable
fun TerminalScreen(client: D1vClient, projectId: String? = null) {
    val account=client.accountKey ?: return
    key(account,projectId) { ShellBody(client,account,projectId) }
}

@Composable private fun ShellBody(client:D1vClient,account:String,project:String?) {
    val context= LocalContext.current
    val panel=remember { TerminalSurface(context) }
    val term=remember { CloudTerminal(client,account,project,panel::output) }
    val owner= LocalLifecycleOwner.current
    var confirmEnd by remember {mutableStateOf(false)}
    var autoResume by remember { mutableStateOf(false) }
    DisposableEffect(term,owner) {
        panel.onInput=term::input;panel.onResize=term::resize
        val observer=LifecycleEventObserver { _,event ->
            if(event==Lifecycle.Event.ON_STOP) {
                autoResume= term.state==ShellState.Ready
                if(term.state==ShellState.Ready || term.state==ShellState.Connecting) term.detach()
            }
            if(event==Lifecycle.Event.ON_START && autoResume){
                autoResume=false;term.connect()
            }
        }
        owner.lifecycle.addObserver(observer)
        onDispose { owner.lifecycle.removeObserver(observer);term.close();panel.close() }
    }
    val phase by term.states.collectAsState()
    val path by term.paths.collectAsState()
    val status=when(phase) {
        ShellState.Idle -> R.string.term_idle
        ShellState.Connecting -> R.string.term_connecting
        ShellState.Ready -> R.string.term_ready
        ShellState.Detached -> R.string.term_detached
        ShellState.Lost -> R.string.term_lost
        ShellState.Ended -> R.string.term_ended
        ShellState.Quota -> R.string.term_quota
        ShellState.Failed -> R.string.term_failed
    }
    Column(Modifier.fillMaxSize().imePadding()) {
        Text(stringResource(status),Modifier.padding(horizontal=12.dp,vertical=5.dp),style=MaterialTheme.typography.bodyMedium)
        if(path.isNotBlank())Text(path,Modifier.padding(horizontal=12.dp),style=MaterialTheme.typography.labelSmall,maxLines=1)
        Row(Modifier.fillMaxWidth().padding(horizontal=6.dp),horizontalArrangement=Arrangement.spacedBy(4.dp)) {
            when(phase) {
                ShellState.Idle,ShellState.Ended,ShellState.Failed,ShellState.Quota -> Button(
                    onClick={panel.reset();term.connect()}) {Text(stringResource(R.string.term_open))}
                ShellState.Lost,ShellState.Detached -> Button(onClick=term::connect) {Text(stringResource(R.string.term_resume))}
                ShellState.Ready -> {
                    TextButton(onClick={term.input("\u0003")}){Text("Ctrl-C")}
                    TextButton(onClick=term::detach){Text(stringResource(R.string.term_detach))}
                }
                ShellState.Connecting -> CircularProgressIndicator(Modifier.size(24.dp))
            }
            if(phase in listOf(ShellState.Ready,ShellState.Detached,ShellState.Lost))
                TextButton(onClick={confirmEnd=true}){Text(stringResource(R.string.term_end))}
        }
        AndroidView(factory={ panel.view },modifier=Modifier.fillMaxWidth().weight(1f))
    }
    if(confirmEnd)AlertDialog(onDismissRequest={confirmEnd=false},title={Text(stringResource(R.string.term_end_confirm))},
        confirmButton={TextButton(onClick={confirmEnd=false;term.end()}){Text(stringResource(R.string.term_end))}},
        dismissButton={TextButton(onClick={confirmEnd=false}){Text(stringResource(android.R.string.cancel))}})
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
