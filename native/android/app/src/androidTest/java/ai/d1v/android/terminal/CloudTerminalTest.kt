package ai.d1v.android.terminal

import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import okhttp3.*
import okio.ByteString
import okio.ByteString.Companion.toByteString
import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test
import org.junit.runner.RunWith

@RunWith(AndroidJUnit4::class)
class CloudTerminalTest {
    private val instr get()=InstrumentationRegistry.getInstrumentation()
    private class Socket(private val req:Request, val listener:WebSocketListener):WebSocket {
        var closed=false
        val texts=mutableListOf<String>()
        val bytes=mutableListOf<ByteString>()
        override fun request()=req
        override fun queueSize()=0L
        override fun send(text:String):Boolean {texts+=text;return true}
        override fun send(bytes:ByteString):Boolean {this.bytes+=bytes;return true}
        override fun close(code:Int,reason:String?):Boolean{closed=true;return true}
        override fun cancel(){closed=true}
        fun ready(session:String) {
            listener.onOpen(this,Response.Builder().request(req).protocol(Protocol.HTTP_1_1).code(101).message("Open")
                .header("Sec-WebSocket-Protocol",TerminalWire.protocol).build())
            listener.onMessage(this,JSONObject().put("type","ready").put("session_id",session).put("cwd","/workspace").toString())
        }
    }
    private class Backend : TerminalBackend {
        override var accountKey:String?="terminal-test-account"
        val calls= mutableListOf<Pair<String,String>>()
        val sockets=mutableListOf<Socket>()
        override fun segment(id:String)=id
        override suspend fun request(account:String, method:String,path:String,body:JSONObject?):Any? {
            require(account==accountKey);calls+=method to path
            return if(method=="DELETE") null else JSONObject().put("session_id","s1").put("project_id","p1")
                .put("websocket_url","wss://fixture.invalid/s1").put("connection_ticket","test-ticket-"+calls.size)
        }
        override fun open(request:Request, listener:WebSocketListener):WebSocket=Socket(request,listener).also{sockets+=it}
        override fun shutdown() {}
    }

    @Test fun explicitOpenTypedInputOutputAccountAndResume() {
        val backend=Backend()
        val outputs=mutableListOf<String>()
        lateinit var shell:CloudTerminal
        try {
            instr.runOnMainSync {
                shell=CloudTerminal(backend,backend.accountKey!!,"p1"){outputs+=it.decodeToString()}
                assertTrue(backend.calls.isEmpty())
                shell.connect();backend.sockets.single().ready("s1")
            }
            instr.waitForIdleSync()
            instr.runOnMainSync {
                assertEquals(ShellState.Ready,shell.state);assertEquals("POST" to "/api/projects/p1/shell-sessions",backend.calls.single())
                val s=backend.sockets.single()
                assertNull(s.request().header("Authorization"));shell.input("hello\r")
                assertEquals("hello\r",s.bytes.single().substring(1).utf8())
                s.listener.onMessage(s, byteArrayOf(1,65).toByteString())
            }
            instr.waitForIdleSync()
            instr.runOnMainSync {
                assertEquals(listOf("A"),outputs);shell.detach();shell.input("not sent")
                assertEquals(1,backend.sockets[0].bytes.size)
                shell.connect(); assertEquals("POST" to "/api/shell-sessions/s1/ticket",backend.calls.last())
                val s=backend.sockets.last();s.ready("s1")
                // Obsolete listener cannot overwrite a newer session.
                val old=backend.sockets.first()
                old.listener.onMessage(old,byteArrayOf(1,66).toByteString())
            }
            instr.waitForIdleSync()
            instr.runOnMainSync {
                assertEquals(ShellState.Ready,shell.state);assertEquals(listOf("A"),outputs)
                backend.accountKey="different";shell.input("wrong account")
                assertTrue(backend.sockets.last().bytes.isEmpty())
                backend.accountKey="terminal-test-account";shell.end()
                assertEquals("DELETE" to "/api/shell-sessions/s1",backend.calls.last())
                assertEquals(ShellState.Ended,shell.state)
            }
        } finally { instr.runOnMainSync {shell.close()} }
    }
}
