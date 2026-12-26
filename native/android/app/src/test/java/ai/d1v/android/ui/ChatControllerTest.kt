package ai.d1v.android.ui

import ai.d1v.android.data.*
import kotlinx.coroutines.*
import kotlinx.coroutines.flow.*
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.test.advanceTimeBy
import kotlinx.coroutines.test.advanceUntilIdle
import kotlinx.coroutines.test.runCurrent
import kotlinx.coroutines.test.runTest
import org.junit.Assert.*
import org.junit.Test
import java.io.IOException

class ChatControllerTest {
    // Fail any unexpected API call (including an automatic retransmission).
    private fun fake():WorkspaceApi = java.lang.reflect.Proxy.newProxyInstance(WorkspaceApi::class.java.classLoader,
        arrayOf(WorkspaceApi::class.java)) { _, method, _ -> error("Unexpected: ${method.name}") } as WorkspaceApi

    private suspend fun ChatController.until(condition:(Conversation)->Boolean) =
        withTimeout(3000) { state.first(condition) }

    @OptIn(ExperimentalCoroutinesApi::class)
    @Test fun firstDeltaIsImmediateAndPendingTextFlushesWithinWindowEvenWhenStreamPauses() = runTest {
        val input = Channel<ChatRow>(Channel.UNLIMITED)
        val api = object : WorkspaceApi by fake() {
            override suspend fun history(projectId: String, before: ChatRow?) = emptyList<ChatRow>()
            override suspend fun activeSession(projectId: String): Run? = null
            override suspend fun execute(projectId: String,prompt: String,sessionId: String?,model: String?,engine: String) = Run("a")
            override fun chatFrames(run: Run) = input.receiveAsFlow()
        }
        val c = ChatController(api, "A", this)
        c.refresh(); runCurrent()
        c.send("question", "codex", null) {}; runCurrent()
        fun tail() = c.state.value.rows.last().text
        input.send(ChatRow("d1","assistant","First",delta=true)); runCurrent()
        assertEquals("First", tail())
        input.send(ChatRow("d2","assistant"," second",delta=true)); runCurrent()
        assertEquals("First", tail())
        advanceTimeBy(31); runCurrent()
        assertEquals("First", tail())
        advanceTimeBy(1); runCurrent()
        assertEquals("First second", tail())
        // This final suffix must be visible before a new timer could fire.
        input.send(ChatRow("d3","assistant"," done",delta=true))
        input.send(ChatRow("end","assistant","",terminal=true))
        input.close()
        runCurrent()
        assertEquals("First second done", tail())
        assertNull(c.state.value.active)
        assertFalse(c.state.value.interrupted)
        c.close()
    }

    @OptIn(ExperimentalCoroutinesApi::class)
    @Test fun mixedFramesAndCanonicalSnapshotsKeepOrderIdentityAndFinalText() = runTest {
        val api = object : WorkspaceApi by fake() {
            override suspend fun history(projectId: String,before: ChatRow?) = emptyList<ChatRow>()
            override suspend fun activeSession(projectId: String): Run? = null
            override suspend fun execute(projectId: String,prompt: String,sessionId: String?,model: String?,engine: String) = Run("a")
            override fun chatFrames(run: Run) = flowOf(
                ChatRow("ack","user","question",sessionId="a"),
                ChatRow("d1","assistant","A",delta=true),
                ChatRow("d2","assistant"," B",delta=true),
                ChatRow("foreign","assistant","BAD",sessionId="other",delta=true),
                ChatRow("tool","tool","Command"),
                ChatRow("d3","assistant","C",delta=true),
                ChatRow("d4","assistant","D",delta=true),
                ChatRow("canonical","assistant","CD"),
                ChatRow("d5","assistant","E",delta=true),
                ChatRow("d6","assistant","F",delta=true),
                ChatRow("result","assistant","EF!",terminal=true),
            )
        }
        val c=ChatController(api,"A",this)
        c.refresh(); runCurrent()
        c.send("question","codex",null) {}
        advanceUntilIdle()
        assertEquals(listOf("ack" to "question","d1" to "A B","tool" to "Command",
            "canonical" to "CD","result" to "EF!"),c.state.value.rows.map { it.id to it.text })
        assertFalse(c.state.value.interrupted)
        assertNull(c.state.value.active)
        c.close()
    }

    @OptIn(ExperimentalCoroutinesApi::class)
    @Test fun disconnectFlushesReceivedSuffixButClosingViewCancelsPendingPublication() = runTest {
        val input=Channel<ChatRow>(Channel.UNLIMITED)
        var runs=0
        val api = object : WorkspaceApi by fake() {
            override suspend fun history(projectId: String,before: ChatRow?) = emptyList<ChatRow>()
            override suspend fun activeSession(projectId: String):Run?=null
            override suspend fun execute(projectId: String,prompt: String,sessionId: String?,model: String?,engine: String) = Run("a")
            override fun chatFrames(run: Run):Flow<ChatRow> {
                runs++
                return if(runs==1) flow {
                    emit(ChatRow("d1","assistant","Partial",delta=true))
                    emit(ChatRow("d2","assistant"," text",delta=true))
                    throw IOException("Connection lost")
                } else input.receiveAsFlow()
            }
        }
        val first=ChatController(api,"A",this)
        first.refresh();runCurrent();first.send("q","codex",null){};runCurrent()
        assertEquals("Partial text",first.state.value.rows.last().text)
        assertTrue(first.state.value.interrupted)
        first.close()
        val second=ChatController(api,"A",this)
        second.refresh();runCurrent();second.send("q","codex",null){};runCurrent()
        input.send(ChatRow("d1","assistant","Visible",delta=true));runCurrent()
        input.send(ChatRow("d2","assistant"," stale",delta=true));runCurrent()
        assertEquals("Visible",second.state.value.rows.last().text)
        second.close()
        advanceTimeBy(100);runCurrent()
        assertEquals("Visible",second.state.value.rows.last().text)
    }

    @OptIn(ExperimentalCoroutinesApi::class)
    @Test fun duplicateLifecycleRefreshUsesOneReadAndNewRefreshCancelsObsoletePaging() = runTest {
        val firstRead=CompletableDeferred<Unit>()
        val cancelPage=CompletableDeferred<Unit>()
        var historyReads=0
        var activeReads=0
        val api = object : WorkspaceApi by fake() {
            override suspend fun history(projectId:String,before:ChatRow?):List<ChatRow> {
                if(before!=null) {
                    try { awaitCancellation() } finally { cancelPage.complete(Unit) }
                }
                historyReads++
                if(historyReads==1) firstRead.await()
                return listOf(ChatRow("id","assistant","message","2026"))
            }
            override suspend fun activeSession(projectId:String):Run? { activeReads++;return null }
        }
        val c=ChatController(api,"A",this)
        c.refresh();runCurrent()
        c.refresh();c.refresh();runCurrent()
        assertEquals(1,historyReads)
        assertEquals(0,activeReads)
        firstRead.complete(Unit);runCurrent()
        assertFalse(c.state.value.loading)
        assertEquals(1,activeReads)
        c.earlier();runCurrent()
        assertTrue(c.state.value.paging)
        c.refresh();runCurrent()
        assertTrue(cancelPage.isCompleted)
        assertFalse(c.state.value.paging)
        assertEquals(2,historyReads)
        assertEquals(2,activeReads)
        c.close()
    }

    @OptIn(ExperimentalCoroutinesApi::class)
    @Test fun pendingTextUsesLatestListWhenAnEarlierPageArrives() = runTest {
        val input=Channel<ChatRow>(Channel.UNLIMITED)
        val api=object:WorkspaceApi by fake(){
            override suspend fun history(projectId:String,before:ChatRow?) =
                if(before!=null) listOf(ChatRow("older","user","old message","2026-01-01"))
                else listOf(ChatRow("recent","assistant","recent message","2026-01-02"))
            override suspend fun activeSession(projectId:String):Run?=null
            override suspend fun execute(projectId:String,prompt:String,sessionId:String?,model:String?,engine:String)=Run("a")
            override fun chatFrames(run:Run)=input.receiveAsFlow()
        }
        val c=ChatController(api,"A",this)
        c.refresh();runCurrent();c.send("q","codex",null){};runCurrent()
        input.send(ChatRow("d1","assistant","A",delta=true));runCurrent()
        input.send(ChatRow("d2","assistant","B",delta=true));runCurrent()
        c.earlier();runCurrent()
        assertEquals("older",c.state.value.rows.first().id)
        advanceTimeBy(32);runCurrent()
        assertEquals("older",c.state.value.rows.first().id)
        assertEquals("AB",c.state.value.rows.last().text)
        c.close()
    }

    @Test fun historySendSwitchModelAndReattachUseOriginalProjectAndSession() = runBlocking(Dispatchers.Unconfined) {
        val calls=mutableListOf<String>()
        val answer=Run("session")
        val api=object:WorkspaceApi by fake(){
            override suspend fun history(projectId:String,before:ChatRow?)=listOf(ChatRow("15","assistant","previous","2026", "session"))
            override suspend fun activeSession(projectId:String):Run?=null
            override suspend fun execute(projectId:String,prompt:String,sessionId:String?,model:String?,engine:String):Run {
                calls.add("$projectId/$sessionId/$engine/$model/$prompt"); return answer.copy(handoff="condensed")
            }
            override fun chatFrames(run:Run):Flow<ChatRow> = flowOf(
                ChatRow("d1","assistant","New",delta=true),ChatRow("d2","assistant"," reply",delta=true),
                ChatRow("done","assistant","",terminal=true))
        }
        val c=ChatController(api,"repo",this)
        c.refresh();c.until { !it.loading }
        assertEquals("previous",c.state.value.rows.single().text)
        c.send("question","claude","m1"){}
        c.until { it.rows.any { row -> row.text=="New reply" } && it.active==null }
        assertEquals("condensed",c.state.value.handoff)
        assertTrue(c.state.value.rows.any{it.text=="New reply"})
        c.send("follow-up","codex",null){}
        c.until { it.rows.any { row -> row.text=="follow-up" } && it.active==null }
        assertEquals(listOf("repo/session/claude/m1/question","repo/session/codex/null/follow-up"),calls)
        c.close()
    }

    @Test fun switchingProjectDropsUncancellableOldResponse() = runBlocking(Dispatchers.Unconfined) {
        val gate=CompletableDeferred<Unit>()
        val entered=CompletableDeferred<Unit>()
        val api=object:WorkspaceApi by fake(){
            override suspend fun history(projectId:String,before:ChatRow?):List<ChatRow> {
                if(projectId=="A") withContext(NonCancellable){entered.complete(Unit);gate.await()}
                return listOf(ChatRow(projectId,"assistant","$projectId response"))
            }
            override suspend fun activeSession(projectId:String):Run?=null
        }
        val old=ChatController(api,"A",this)
        old.refresh(); entered.await(); old.close()
        val fresh=ChatController(api,"B",this)
        fresh.refresh();fresh.until { !it.loading }
        gate.complete(Unit);yield()
        assertTrue(old.state.value.rows.isEmpty())
        assertEquals("B response",fresh.state.value.rows.single().text)
        fresh.close()
    }

    @Test fun interruptedSocketRechecksServerWithoutResubmitting()=runBlocking(Dispatchers.Unconfined) {
        var starts=0; var reconnects=0
        val api=object:WorkspaceApi by fake(){
            override suspend fun history(projectId:String,before:ChatRow?)=emptyList<ChatRow>()
            override suspend fun activeSession(projectId:String):Run? {
                reconnects++; return if(reconnects==1) null else Run("only")
            }
            override suspend fun execute(projectId:String,prompt:String,sessionId:String?,model:String?,engine:String):Run {
                starts++; return Run("only")
            }
            override fun chatFrames(run:Run):Flow<ChatRow> = flow { throw IOException("offline") }
        }
        val c=ChatController(api,"A",this)
        c.refresh();c.until { !it.loading }
        c.send("once","codex",null){};c.until { it.interrupted }
        assertTrue(c.state.value.interrupted)
        c.send("accidental duplicate","codex",null){}; c.refresh();c.until { it.interrupted }
        assertEquals(1,starts);assertEquals(2,reconnects);c.close()
    }

    @Test fun selectingOrFailingAnAttachmentDoesNotSendAPrompt()=runBlocking(Dispatchers.Unconfined) {
        var submitted=0; var prepares=0
        val api=object:WorkspaceApi by fake(){
            override suspend fun history(projectId:String,before:ChatRow?)=emptyList<ChatRow>()
            override suspend fun activeSession(projectId:String):Run?=null
            override suspend fun execute(projectId:String,prompt:String,sessionId:String?,model:String?,engine:String):Run {
                submitted++;return Run("sent")
            }
            override fun chatFrames(run:Run)=flowOf(ChatRow("done","assistant","",terminal=true))
        }
        val c=ChatController(api,"B",this)
        c.refresh();c.until { !it.loading }
        val prepare:suspend(String)->String={ prepares++;throw IOException("upload failed") }
        assertEquals(0,prepares)
        c.send("draft","codex",null,prepare) { error("Failed upload must not clear a draft") }
        c.until { it.error!=0 }
        assertFalse(c.state.value.interrupted)
        assertEquals(1,prepares);assertEquals(0,submitted)
        c.send("draft","codex",null,{ "$it /uploaded" }){}
        c.until { it.rows.any { r->r.text=="draft /uploaded" } && it.active==null }
        assertEquals(1,submitted)
        c.close()
    }
}
