package ai.d1v.android.data

import kotlinx.coroutines.flow.toList
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import okhttp3.OkHttpClient
import okhttp3.Response
import okhttp3.WebSocket
import okhttp3.WebSocketListener
import okhttp3.mockwebserver.MockResponse
import okhttp3.mockwebserver.MockWebServer
import org.junit.Assert.*
import org.junit.Test

class ChatTailTest {
    private val result = """{"type":"result","result":"Done"}"""
    private val commit = """{"type":"git_commit","message":"Fix","files":["a"]}"""
    private fun deployment(type: String) = """{"type":"$type","payload":{"vercel_url":"https://x.d1v.app"}}"""

    @Test fun onlyCommitPushAndDeploymentFramesFollowAResult() {
        val stream = ChatWire.Stream("s")
        stream.parse(result)
        assertTrue(stream.tailing)
        assertNull(stream.parse("""{"type":"assistant_message","content":[{"type":"text","text":"late"}]}"""))
        assertNull(stream.parse(result))
        assertFalse(stream.parse(commit)!!.terminal)
        assertNotNull(stream.parse("""{"type":"git_push","branch":"main","success":true}"""))
        stream.parse(deployment("deployment_start"))
        assertTrue(stream.deploying)
        stream.parse(deployment("deployment_success"))
        assertFalse(stream.deploying)
        assertNull(ChatWire.Stream("other").apply { parse(result) }.parse("""{"type":"git_commit","session_id":"s","message":"x"}"""))
    }

    @Test fun otherEndingsAcceptNothingMoreAndRunsNeverShareIds() {
        val stopped = ChatWire.Stream("s")
        stopped.parse("""{"type":"cancelled"}""")
        assertFalse(stopped.tailing)
        assertNull(stopped.parse(commit))
        assertNotEquals(ChatWire.Stream("s").parse(commit)!!.id, ChatWire.Stream("s").parse(commit)!!.id)
    }

    @Test fun theSocketStaysOpenAfterTheResultAndItsCloseEndsTheFlowNormally() = runBlocking {
        val server = MockWebServer().apply { start() }
        val secrets = mutableMapOf<String, String>()
        val client = D1vClient(object : Secrets {
            override fun get(name: String) = secrets[name]
            override fun set(name: String, value: String?) { if (value == null) secrets.remove(name) else secrets[name] = value }
        }, server.url("/"), OkHttpClient.Builder().build(), { 10_000 })
        try {
            server.enqueue(MockResponse().setBody("""{"code":0,"msg":"ok","data":"fixture-token"}"""))
            client.loginCode("d@example.test", "654321")
            server.enqueue(MockResponse().withWebSocketUpgrade(object : WebSocketListener() {
                override fun onOpen(webSocket: WebSocket, response: Response) {
                    webSocket.send(result); webSocket.send(commit); webSocket.send(deployment("deployment_success"))
                    webSocket.close(1000, null)
                }
            }))
            val rows = withTimeout(4_000) { client.chatFrames(Run("demo")).toList() }
            assertEquals(3, rows.size)
            assertTrue(rows.first().terminal)
            assertEquals(ChatPart.Commit("Fix", listOf("a")), ChatParts.of(rows[1]).single())
        } finally {
            client.close(); server.shutdown()
        }
    }
}
