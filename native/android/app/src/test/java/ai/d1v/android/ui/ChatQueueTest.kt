package ai.d1v.android.ui

import ai.d1v.android.data.*
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.flow.receiveAsFlow
import kotlinx.coroutines.test.TestScope
import kotlinx.coroutines.test.runCurrent
import kotlinx.coroutines.test.runTest
import org.junit.Assert.*
import org.junit.Test
import java.io.IOException

@OptIn(ExperimentalCoroutinesApi::class)
class ChatQueueTest {
    /** Each run gets its own channel; `fail` makes the next execute throw. */
    private class Fake(val proxy: WorkspaceApi = java.lang.reflect.Proxy.newProxyInstance(WorkspaceApi::class.java.classLoader,
        arrayOf(WorkspaceApi::class.java)) { _, method, _ -> error("Unexpected: ${method.name}") } as WorkspaceApi) : WorkspaceApi by proxy {
        val sent = mutableListOf<String>()
        val runs = mutableListOf<Channel<ChatRow>>()
        var fail: Exception? = null
        var cancels = 0
        override suspend fun history(projectId: String, before: ChatRow?) = emptyList<ChatRow>()
        override suspend fun activeSession(projectId: String): Run? = null
        override suspend fun execute(projectId: String, prompt: String, sessionId: String?, model: String?, engine: String): Run {
            sent.add(prompt)
            fail?.let { fail = null; throw it }
            runs.add(Channel(Channel.UNLIMITED))
            return Run("s")
        }
        override suspend fun cancel(sessionId: String) { cancels++ }
        override fun chatFrames(run: Run) = runs.last().receiveAsFlow()
    }

    private fun end(id: String, part: ChatPart = ChatPart.Result("", false, null)) =
        ChatParts.row(id, "assistant", listOf(part), sessionId = "s", terminal = true)
    private fun late(id: String, part: ChatPart) = ChatParts.row(id, "assistant", listOf(part), sessionId = "s")

    private fun TestScope.started(api: Fake): ChatController {
        val c = ChatController(api, "p", this)
        c.refresh(); runCurrent()
        c.send("first", "codex", null) {}; runCurrent()
        return c
    }
    private val ChatController.queued get() = state.value.queue.map { it.text }

    @Test fun queuedPromptsGoOutOneAtATimeInOrderAfterEachTerminalFrame() = runTest {
        val api = Fake()
        val c = started(api)
        assertTrue(c.queue("second", emptyList()))
        assertTrue(c.queue("third", emptyList()))
        runCurrent()
        assertEquals(listOf("first"), api.sent)
        api.runs[0].trySend(end("r1")); runCurrent()
        assertEquals(listOf("first", "second"), api.sent)
        assertEquals(listOf("third"), c.queued)
        api.runs[1].trySend(end("r2", ChatPart.Failure("model error"))); runCurrent()
        assertEquals(listOf("first", "second", "third"), api.sent)
        api.runs[2].trySend(end("r3")); runCurrent()
        assertTrue(c.queued.isEmpty())
        assertFalse(c.queue("idle", emptyList()))
        c.close()
    }

    @Test fun aLostConnectionHoldsTheQueueUntilTheUserResumes() = runTest {
        val api = Fake()
        val c = started(api)
        c.queue("second", emptyList())
        api.runs[0].close(IOException("gone")); runCurrent()
        assertTrue(c.state.value.interrupted)
        assertTrue(c.state.value.held)
        c.resume(); runCurrent()
        assertEquals(listOf("first"), api.sent)
        c.refresh(); runCurrent()
        assertEquals("Reconnecting alone sends nothing", listOf("first"), api.sent)
        c.resume(); runCurrent()
        assertEquals(listOf("first", "second"), api.sent)
        c.close()
    }

    @Test fun aSocketThatClosesWithoutATerminalFrameDoesNotDrain() = runTest {
        val api = Fake()
        val c = started(api)
        c.queue("second", emptyList())
        api.runs[0].close(); runCurrent()
        assertTrue(c.state.value.interrupted)
        assertEquals(listOf("first"), api.sent)
        c.close()
    }

    @Test fun aFailedQueuedSendReturnsToTheFrontAndIsNeverResentByItself() = runTest {
        val api = Fake()
        val c = started(api)
        c.queue("second", emptyList()); c.queue("third", emptyList())
        api.fail = IOException("timeout")
        api.runs[0].trySend(end("r1")); runCurrent()
        assertEquals(listOf("first", "second"), api.sent)
        assertEquals(listOf("second", "third"), c.queued)
        assertTrue(c.state.value.held)
        c.refresh(); runCurrent()
        // A new message that succeeds does not release the doubtful one either.
        c.send("other", "codex", null) {}; runCurrent()
        api.runs[1].trySend(end("r2")); runCurrent()
        assertEquals(listOf("first", "second", "other"), api.sent)
        c.resume(); runCurrent()
        assertEquals(listOf("first", "second", "other", "second"), api.sent)
        c.close()
    }

    @Test fun exhaustedHoursStopTheQueue() = runTest {
        val api = Fake()
        val c = started(api)
        c.queue("second", emptyList()); c.queue("third", emptyList())
        api.fail = ApiFailure(403, 40302, "hours")
        api.runs[0].trySend(end("r1")); runCurrent()
        assertTrue(c.state.value.exhausted)
        assertEquals(listOf("second", "third"), c.queued)
        c.resume(); runCurrent()
        assertEquals(listOf("first", "second"), api.sent)
        c.close()
    }

    @Test fun stopAndACancelledFrameKeepTheQueue() = runTest {
        val api = Fake()
        val c = started(api)
        c.queue("second", emptyList())
        c.stop(); runCurrent()
        assertEquals(1, api.cancels)
        assertEquals(listOf("first"), api.sent)
        assertEquals(listOf("second"), c.queued)
        c.resume(); runCurrent()
        assertEquals(listOf("first", "second"), api.sent)
        c.queue("third", emptyList())
        api.runs[1].trySend(end("x", ChatPart.Cancelled)); runCurrent()
        assertEquals(listOf("first", "second"), api.sent)
        assertTrue(c.state.value.held)
        c.close()
    }

    @Test fun editAndRemoveTakeExactlyThatPrompt() = runTest {
        val api = Fake()
        val c = started(api)
        c.queue("a", emptyList()); c.queue("b", emptyList()); c.queue("c", emptyList())
        val b = c.state.value.queue[1]
        assertEquals("b", c.unqueue(b.id)?.text)
        assertNull(c.unqueue(b.id))
        assertEquals(listOf("a", "c"), c.queued)
        api.runs[0].trySend(end("r1")); runCurrent()
        assertEquals(listOf("first", "a"), api.sent)
        c.close()
    }

    @Test fun lateRowsShowWithoutRestartingTheRunAndALateCloseIsNormal() = runTest {
        val api = Fake()
        val c = started(api)
        api.runs[0].trySend(end("r1")); runCurrent()
        assertNull(c.state.value.active)
        api.runs[0].trySend(late("g", ChatPart.Commit("Fix", listOf("a"))))
        api.runs[0].trySend(late("d", ChatPart.Deployment(DeployPhase.Succeeded, "https://x.d1v.app"))); runCurrent()
        assertEquals(listOf("out:1", "r1", "g", "d"), c.state.value.rows.map { it.id })
        assertNull(c.state.value.active)
        api.runs[0].close(IOException("dropped")); runCurrent()
        assertFalse(c.state.value.interrupted)
        assertEquals(0, c.state.value.error)
        c.close()
    }

    @Test fun aNewRunOrLeavingEndsTheOldTail() = runTest {
        val api = Fake()
        val c = started(api)
        api.runs[0].trySend(end("r1")); runCurrent()
        c.send("again", "codex", null) {}; runCurrent()
        api.runs[0].trySend(late("stale", ChatPart.Commit("Old", emptyList()))); runCurrent()
        assertFalse(c.state.value.rows.any { it.id == "stale" })
        api.runs[1].trySend(end("r2")); runCurrent()
        c.endTail(); runCurrent()
        api.runs[1].trySend(late("gone", ChatPart.Commit("Later", emptyList()))); runCurrent()
        assertFalse(c.state.value.rows.any { it.id == "gone" })
        assertFalse(c.state.value.interrupted)
        c.close()
    }
}
