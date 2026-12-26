package ai.d1v.android.data

import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test

class ChatWireTest {
    private fun history(row: String) = ChatWire.history(JSONObject(row))
    private fun parts(row: ChatRow?) = ChatParts.of(row!!)

    @Test fun historyPromptStaysPlainUserText() {
        val row = history("""{"id":101,"direction":"user","message_type":"prompt","message_text":"Add a picker",
            "payload":{"prompt":"Add a picker","session_id":"s"},"created_at":"2026-01-01T00:00:00"}""")!!
        assertEquals(listOf("101", "user", "Add a picker", "s"), listOf(row.id, row.role, row.text, row.sessionId))
    }

    @Test fun assistantBlocksKeepThinkingTextAndCallsApart() {
        val row = history("""{"id":1,"message_type":"assistant","payload":{"type":"assistant","message":{"role":"assistant","content":[
            {"type":"thinking","thinking":"Plan"},{"type":"text","text":"Looking."},
            {"type":"tool_use","id":"t1","name":"Read","input":{"file_path":"a/b.ts"}}]}}}""")
        assertEquals(ChatParts.ROLE, row!!.role)
        val found = parts(row)
        assertEquals(ChatPart.Thinking("Plan"), found[0])
        assertEquals(ChatPart.Text("Looking."), found[1])
        val call = found[2] as ChatPart.Tool
        assertEquals("t1", call.id)
        assertEquals(ToolStatus.Done, call.status)
        assertTrue(call.input!!.contains("b.ts"))
    }

    @Test fun toolResultFromTheUserRoleIsNotABubble() {
        val row = history("""{"id":2,"message_type":"user","direction":"user","payload":{"type":"user","message":{"role":"user","content":[
            {"type":"tool_result","tool_use_id":"t1","content":[{"type":"text","text":"line"}],"is_error":true}]}}}""")!!
        assertNotEquals("user", row.role)
        assertEquals(ChatPart.ToolResult("t1", "line", true), parts(row).single())
    }

    @Test fun gitResultAndDeploymentRows() {
        assertEquals(ChatPart.Commit("Fix", listOf("a", "b")),
            parts(history("""{"id":3,"message_type":"git_commit","payload":{"type":"git_commit","message":"Fix","files":["a","b"]}}""")).single())
        assertEquals(ChatPart.Push("main", true, null),
            parts(history("""{"id":4,"message_type":"git_push","payload":{"type":"git_push","branch":"main","success":true}}""")).single())
        assertEquals(ChatPart.Result("Done it", false, 74200),
            parts(history("""{"id":5,"message_type":"result","payload":{"type":"result","subtype":"success","result":"Done it","duration_ms":74200}}""")).single())
        assertEquals(ChatPart.Deployment(DeployPhase.Succeeded, "https://x.d1v.app"),
            parts(history("""{"id":6,"message_type":"deployment_success","payload":{"type":"deployment_success","payload":{"vercel_url":"https://x.d1v.app"}}}""")).single())
    }

    @Test fun bookkeepingAndEmptyRowsAreSkipped() {
        assertNull(history("""{"id":1,"message_type":"deployment_start","payload":{"type":"deployment_start"}}"""))
        assertNull(history("""{"id":2,"message_type":"complete","payload":{}}"""))
        assertNull(history("""{"id":3,"message_type":"assistant","payload":{"type":"assistant","message":{"role":"assistant","content":[]}}}"""))
        assertNull(history("""{"message_text":"no id"}"""))
    }

    @Test fun payloadAsTextAndMissingFieldsAreTolerated() {
        val row = history("""{"id":7,"message_type":"git_commit","payload":"{\"type\":\"git_commit\"}"}""")
        assertEquals(ChatPart.Commit("", emptyList()), parts(row).single())
        assertEquals("error", history("""{"id":8,"message_type":"error","message_text":"Broke"}""")!!.role)
    }

    @Test fun streamedToolFramesStayStructured() {
        val stream = ChatWire.Stream("s")
        val start = parts(stream.parse("""{"type":"tool_start","tool_call_id":"c","tool_name":"Bash","input":{"command":"npm test"},"uuid":"same"}""")).single() as ChatPart.Tool
        val delta = stream.parse("""{"type":"tool_output_delta","tool_call_id":"c","tool_name":"Bash","delta":"ok\n","uuid":"same"}""")
        val end = parts(stream.parse("""{"type":"tool_end","tool_call_id":"c","tool_name":"Bash","success":false,"uuid":"same"}""")).single() as ChatPart.Tool
        assertEquals(ToolStatus.Processing, start.status)
        assertEquals("ok\n", (parts(delta).single() as ChatPart.Tool).output)
        assertNotEquals("same", delta!!.id)
        assertEquals(ToolStatus.Error, end.status)
    }

    @Test fun spacesBetweenDeltasSurviveAndThinkingDeltasAreNotProse() {
        val stream = ChatWire.Stream("s")
        assertEquals(" ", stream.parse("""{"type":"content_block_delta","delta":{"type":"text_delta","text":" "}}""")?.text)
        assertNull(stream.parse("""{"type":"content_block_delta","delta":{"type":"thinking_delta","thinking":"hmm"}}"""))
    }

    @Test fun resultAndErrorEndTheRun() {
        val done = ChatWire.Stream("s").parse("""{"type":"result","result":"All set","duration_ms":10}""")!!
        assertTrue(done.terminal)
        assertEquals(ChatPart.Result("All set", false, 10), parts(done).single())
        val failed = ChatWire.Stream("s").parse("""{"type":"error","message":"No key"}""")!!
        assertEquals(listOf("error", "No key", true), listOf(failed.role, failed.text, failed.terminal))
        assertTrue(ChatWire.Stream("s").parse("""{"type":"cancelled"}""")!!.terminal)
    }

    @Test fun modelsWorkspaceAndPreviewReplies() {
        val config = ChatService.parseModels(JSONObject("""{"model":"a/b-pro","available_models":[{"id":"a/b-pro"},{"name":"no id"},{"id":"z/glm-free","name":"GLM"}]}"""))
        assertEquals(listOf("b-pro", "glm"), config.models.map { it.displayName })
        assertEquals(listOf(false, true), config.models.map { it.free })
        assertEquals("z/glm-free", config.selected("z/glm-free")?.id)
        assertEquals("a/b-pro", config.selected("gone")?.id)
        assertTrue(ChatService.parseModels(JSONObject("{}")).models.isEmpty())
        fun phase(json: String) = ChatService.phase(JSONObject(json))
        assertEquals(WorkspacePhase.Ready, phase("""{"ip":"1.2.3.4","port":80}"""))
        assertEquals(WorkspacePhase.Sleeping, phase("""{"status":"STANDBY"}"""))
        assertEquals(WorkspacePhase.Exhausted, phase("""{"status":"ARCHIVED","error_code":"workspace_hours_exhausted"}"""))
        assertEquals(WorkspacePhase.Unknown, phase("{}"))
        assertEquals("https://dev.d1v.app", ChatService.previewUrl(JSONObject("""{"latest_dev_deployment_url":"dev.d1v.app","latest_preview_url":"https://p.d1v.app"}""")))
        assertNull(ChatService.previewUrl(JSONObject("""{"latest_preview_url":"http://plain.example"}""")))
        assertNull(ChatService.previewUrl(JSONObject("{}")))
    }
}
