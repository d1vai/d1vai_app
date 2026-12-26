package ai.d1v.android.ui

import ai.d1v.android.data.*
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.launch
import kotlinx.coroutines.flow.collect
import kotlinx.coroutines.flow.flow
import kotlinx.coroutines.test.TestScope
import kotlinx.coroutines.test.UnconfinedTestDispatcher
import kotlinx.coroutines.test.advanceUntilIdle
import kotlinx.coroutines.test.runCurrent
import kotlinx.coroutines.test.runTest
import org.junit.Assert.*
import org.junit.Test
import kotlin.math.ceil
import kotlin.system.measureNanoTime

/**
 * Deterministic controller-level burst, not an Android renderer or network latency benchmark.
 * Every transition is observed without StateFlow's usual conflation by an eager test collector.
 */
@OptIn(ExperimentalCoroutinesApi::class)
class ChatStreamingFixtureTest {
    private val history = (0 until 1000).map { i ->
        ChatRow("history:$i", if (i % 2 == 0) "user" else "assistant", "Prior message $i", "2027-01-01", "run")
    }
    private val incoming = (0 until 4096).map { i ->
        ChatRow("delta:$i", "assistant", "abcdefgh", sessionId = "run", delta = true)
    }
    private val expectedAnswer = "abcdefgh".repeat(incoming.size)
    private data class Trial(val rows: Int, val states: Int, val nanos: Long)

    private suspend fun TestScope.trial(): Trial {
        var historyReads = 0
        var executes = 0
        val unexpected = java.lang.reflect.Proxy.newProxyInstance(WorkspaceApi::class.java.classLoader,
            arrayOf(WorkspaceApi::class.java)) { _, method, _ -> error("Unexpected: ${method.name}") } as WorkspaceApi
        val api = object : WorkspaceApi by unexpected {
            override suspend fun history(projectId: String, before: ChatRow?): List<ChatRow> {
                assertEquals("benchmark", projectId)
                assertNull(before)
                historyReads++
                return history
            }
            override suspend fun activeSession(projectId: String): Run? = null
            override suspend fun execute(projectId: String, prompt: String, sessionId: String?, model: String?, engine: String): Run {
                executes++
                return Run("run")
            }
            override fun chatFrames(run: Run) = flow {
                incoming.forEach { emit(it) }
                emit(ChatRow("terminal", "assistant", "", sessionId = run.id, terminal = true))
            }
        }
        val controller = ChatController(api, "benchmark", this)
        controller.refresh()
        advanceUntilIdle()
        var states = 0
        var listWrites = 0
        var previous = controller.state.value.rows
        val observer = launch(UnconfinedTestDispatcher(testScheduler), start = CoroutineStart.UNDISPATCHED) {
            controller.state.collect { value ->
                states++
                if (previous !== value.rows) {
                    previous = value.rows
                    listWrites++
                }
            }
        }
        states = 0 // don't count observer's initial value
        val nanos = try {
            measureNanoTime {
                controller.send("One prompt", "codex", "model") {}
                advanceUntilIdle()
            }
        } finally {
            observer.cancel()
            controller.close()
            runCurrent()
        }
        val final = controller.state.value
        assertFalse(final.interrupted)
        assertNull(final.active)
        assertEquals(history, final.rows.take(history.size))
        assertEquals(history.size + 2, final.rows.size)
        assertEquals(expectedAnswer, final.rows.last().text)
        assertEquals("delta:0", final.rows.last().id)
        assertEquals("One prompt", final.rows[history.size].text)
        assertEquals(1, executes)
        assertEquals(2, historyReads)
        return Trial(listWrites, states, nanos)
    }

    @Test fun burstPublishesBoundedSnapshotsAndPreservesEveryByte() = runTest {
        // Warm compiler/runtime paths before timing seven identical workloads.
        repeat(2) { trial() }
        val samples = List(7) { trial() }
        val sorted = samples.map { it.nanos / 1e6 }.sorted()
        val p50 = sorted[sorted.size / 2]
        val p95 = sorted[ceil(sorted.size * .95).toInt() - 1]
        println("stream_fixture history=1000 deltas=4096 chars=32768 repetitions=7 row_snapshots=${samples.map { it.rows }} state_snapshots=${samples.map { it.states }} elapsed_ms_trials=${samples.map { it.nanos / 1e6 }} elapsed_ms_p50=$p50 elapsed_ms_p95=$p95")
        // The gate is a deterministic work-count bound, not a hardware-dependent timing threshold.
        assertTrue("Too many transcript publications: ${samples.map { it.rows }}", samples.all { it.rows <= 40 })
    }
}
