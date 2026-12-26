package ai.d1v.android.ui

import ai.d1v.android.data.*
import kotlinx.coroutines.*
import kotlinx.coroutines.flow.*
import org.junit.Assert.*
import org.junit.Test
import java.io.IOException

class ChatControllerTest {
    // Fail any unexpected API call (including an automatic retransmission).
    private fun fake():WorkspaceApi = java.lang.reflect.Proxy.newProxyInstance(WorkspaceApi::class.java.classLoader,
        arrayOf(WorkspaceApi::class.java)) { _, method, _ -> error("Unexpected: ${method.name}") } as WorkspaceApi

    private suspend fun ChatController.until(condition:(Conversation)->Boolean) =
        withTimeout(3000) { state.first(condition) }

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
