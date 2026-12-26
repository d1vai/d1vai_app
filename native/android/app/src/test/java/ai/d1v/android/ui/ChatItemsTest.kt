package ai.d1v.android.ui

import ai.d1v.android.data.*
import kotlinx.coroutines.*
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.flow.flowOf
import org.junit.Assert.*
import org.junit.Test

class ChatItemsTest {
    private var serial = 0
    private fun row(vararg parts: ChatPart) = ChatParts.row("r${serial++}", "assistant", parts.toList())
    private fun user(text: String) = ChatRow("u${serial++}", "user", text)
    private fun call(id: String, status: ToolStatus = ToolStatus.Processing, output: String? = null) =
        ChatPart.Tool(id, "Bash", """{"command":"npm test"}""", status, output)
    private fun tools(items: List<ChatItem>) = (items.filterIsInstance<ChatItem.Activity>().flatMap { it.steps }).map { it.part as ChatPart.Tool }

    @Test fun resultsJoinTheirCallsAndNeighboursFoldIntoOneGroup() {
        val items = chatItems(listOf(user("go"), row(call("a")), row(ChatPart.ToolResult("a", "fine", false)),
            row(call("b")), row(ChatPart.ToolResult("b", "bad", true))), running = false)
        assertEquals(2, items.size)
        assertEquals(listOf("fine", "bad"), tools(items).map { it.output })
        assertEquals(listOf(ToolStatus.Done, ToolStatus.Error), tools(items).map { it.status })
    }

    @Test fun streamedOutputAccumulatesAndOnlyTheNewestCallRuns() {
        val items = chatItems(listOf(row(call("a")), row(call("b")), row(call("b", output = "one\n")), row(call("b", output = "two\n"))), running = true)
        assertEquals(listOf(ToolStatus.Done, ToolStatus.Processing), tools(items).map { it.status })
        assertEquals("one\ntwo\n", tools(items)[1].output)
        assertEquals(ToolStatus.Done, tools(chatItems(listOf(row(call("a"))), running = false)).single().status)
    }

    @Test fun repeatedProseAndSummaryAppearOnce() {
        val items = chatItems(listOf(user("go"), row(ChatPart.Text("Done.")), row(ChatPart.Text("Done.")),
            row(ChatPart.Commit("c", emptyList())), row(ChatPart.Result("Done.", false, 1000))), running = false)
        assertEquals(1, items.filterIsInstance<ChatItem.Answer>().size)
        val result = items[2] as ChatItem.Result
        assertEquals("", result.summary)
        assertEquals("Done.", result.copy)
        // The closing line sits above the cards of what changed.
        assertTrue(items[3] is ChatItem.Commit)
    }

    @Test fun oneDeploymentCardPerTurnKeepsItsAddress() {
        val items = chatItems(listOf(row(ChatPart.Deployment(DeployPhase.Started)), row(ChatPart.Deployment(DeployPhase.Succeeded, "https://a.d1v.app"))), false)
        assertEquals(ChatPart.Deployment(DeployPhase.Succeeded, "https://a.d1v.app"), (items.single() as ChatItem.Deployment).part)
    }

    @Test fun copyWaitsForTheTurnToEndAndKeysStayUnique() {
        val rows = listOf(user("q"), ChatRow("same", "assistant", "First"), ChatRow("same", "assistant", "Second"))
        assertNull(chatItems(rows, running = true).filterIsInstance<ChatItem.Answer>().last().copy)
        val done = chatItems(rows, running = false)
        assertEquals("First\n\nSecond", done.filterIsInstance<ChatItem.Answer>().last().copy)
        assertEquals(done.size, done.map { it.id }.distinct().size)
    }

    @Test fun cancelledAndFailedRunsSettleTheirCalls() {
        val stopped = chatItems(listOf(row(call("a")), row(ChatPart.Cancelled)), running = false)
        assertEquals(ToolStatus.Stopped, tools(stopped).single().status)
        assertTrue(stopped.last() is ChatItem.Stopped)
        val failed = chatItems(listOf(row(call("a")), ChatRow("e", "error", "No key")), running = false)
        assertEquals(ToolStatus.Error, tools(failed).single().status)
        assertEquals("No key", (failed.last() as ChatItem.Failure).message)
    }

    @Test fun attachedImagesLeaveTheText() {
        assertEquals("Look" to listOf("https://d1v.ai/a.png"), splitAttachments("Look\n\n![image](https://d1v.ai/a.png)"))
        assertEquals("![x](not a link)" to emptyList<String>(), splitAttachments("![x](not a link)"))
    }

    private fun fake(): WorkspaceApi = java.lang.reflect.Proxy.newProxyInstance(WorkspaceApi::class.java.classLoader,
        arrayOf(WorkspaceApi::class.java)) { _, method, _ -> error("Unexpected: ${method.name}") } as WorkspaceApi

    @Test fun wholeMessageWithACallReplacesTheStreamedText() = runBlocking(Dispatchers.Unconfined) {
        val api = object : WorkspaceApi by fake() {
            override suspend fun history(projectId: String, before: ChatRow?) = emptyList<ChatRow>()
            override suspend fun activeSession(projectId: String): Run? = null
            override suspend fun execute(projectId: String, prompt: String, sessionId: String?, model: String?, engine: String) = Run("s")
            override fun chatFrames(run: Run) = flowOf(
                ChatRow("d", "assistant", "I'll look", delta = true),
                ChatParts.row("m", "assistant", listOf(ChatPart.Text("I'll look first."), call("a"))),
                ChatRow("end", "assistant", "", terminal = true))
        }
        val controller = ChatController(api, "p", this)
        controller.refresh(); controller.state.first { !it.loading }
        controller.send("go", "codex", null) {}
        controller.state.first { it.rows.size > 1 && it.active == null && !it.sending }
        assertEquals(listOf("out:1", "m"), controller.state.value.rows.map { it.id })
        controller.close()
    }

    @Test fun runningOutOfHoursIsNotALostConnection() = runBlocking(Dispatchers.Unconfined) {
        var code: Int? = 40302
        val api = object : WorkspaceApi by fake() {
            override suspend fun history(projectId: String, before: ChatRow?) = emptyList<ChatRow>()
            override suspend fun activeSession(projectId: String): Run? = null
            override suspend fun execute(projectId: String, prompt: String, sessionId: String?, model: String?, engine: String): Run =
                throw ApiFailure(403, code, "Server says no")
        }
        val controller = ChatController(api, "p", this)
        controller.refresh(); controller.state.first { !it.loading }
        controller.send("go", "codex", null) { error("A refused prompt keeps the draft") }
        controller.state.first { it.exhausted }
        assertFalse(controller.state.value.interrupted)
        assertNull(controller.state.value.pending)
        code = null
        controller.send("go", "codex", null) {}
        controller.state.first { it.interrupted }
        assertEquals("Server says no", controller.state.value.notice)
        controller.close()
    }
}
