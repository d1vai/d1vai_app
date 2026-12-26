package ai.d1v.android.remote

import ai.d1v.android.remote.crypto.RemoteCrypto
import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test

class RemoteParsingTest {
    @Test fun hostListReadsPauseLimitAndLastSeen() {
        val key = RemoteCrypto.publicKey(RemoteCrypto.newPrivateKey())
        val list = hostList(JSONObject().put("hosts", JSONArray().put(obj("host_id" to RemoteCrypto.id(key), "name" to "Mac", "platform" to "macos",
            "online" to false, "public_key" to key.b64(), "paused" to true, "last_seen_at" to "2026-12-25T10:00:00Z")))
            .put("limit", obj("max_computers" to 3, "enforced" to true)))
        assertTrue(list.hosts.single().paused)
        assertNotNull(list.hosts.single().lastSeen)
        assertEquals(3, list.limit?.covered)
        val bare = hostList(JSONObject().put("hosts", JSONArray()))
        assertTrue(bare.hosts.isEmpty())
        assertNull(bare.limit?.covered)
    }

    @Test fun sessionsGroupByFolderWithQuestionsFirst() {
        fun read(id: String, state: String, root: String, at: Long) =
            AgentSession.read(obj("id" to id, "state" to state, "project_root" to root, "title" to id, "updated_at" to at))!!
        val items = listOf(read("a", "idle", "/x/shop", 1), read("b", "waiting", "/x/docs", 2), read("c", "idle", "/x/docs", 3))
        val sections = sessionSections(items, "", emptySet())
        assertEquals("", sections.first().first)
        assertEquals(listOf("b"), sections.first().second.map { it.id })
        assertEquals(listOf("a"), sessionSections(items, "shop", emptySet()).flatMap { it.second }.map { it.id })
        assertNull(AgentSession.read(obj("title" to "no id")))
    }

    @Test fun modelCatalogKeepsUnavailableProvidersAndDefaultsMissingFields() {
        val catalog = ModelCatalog.read(obj("providers" to JSONArray()
            .put(obj("id" to null, "name" to "D1V PAI", "models" to JSONArray().put(obj("id" to "m1"))))
            .put(obj("id" to "p", "name" to "Other", "available" to false, "reason" to "No key", "models" to JSONArray().put(obj("id" to "m2")))),
            "default" to obj("provider" to "", "model" to "m1")))
        assertEquals(listOf("", "p"), catalog.providers.map { it.id })
        assertEquals("No key", catalog.providers[1].reason)
        assertEquals("m1", catalog.info(ModelChoice("", "m1"))?.name)
        assertEquals(listOf("p"), catalog.filtered("m2").map { it.id })
    }

    private fun timeline(vararg events: Pair<String, Array<Pair<String, Any?>>>) = events.foldIndexed(Timeline()) { index, timeline, (type, fields) ->
        timeline.append("s", obj("session_id" to "s", "seq" to index + 1, "type" to type, "turn_id" to "t", *fields))
    }

    @Test fun toolResultsMergeAndRunsFold() {
        val t = timeline(
            "tool_call" to arrayOf("call_id" to "1", "name" to "read_file", "arguments" to obj("path" to "README.md")),
            "tool_result" to arrayOf("call_id" to "1", "status" to "ok", "output" to "3 lines"),
            "tool_call" to arrayOf("call_id" to "2", "name" to "run", "arguments" to obj("command" to "pnpm test")),
            "tool_call" to arrayOf("call_id" to "3", "name" to "edit_file", "arguments" to obj("path" to "a.ts")),
        )
        assertEquals(3, t.rows.size)
        val folded = segments(t.rows.values)
        assertTrue(folded[0] is Segment.Steps)
        assertTrue(folded[1] is Segment.Edits)
        assertEquals("3 lines", folded[0].rows.first().tool?.output)
        assertTrue(folded[0].rows.last().tool!!.running)
    }

    @Test fun aWrapUpCarriesTheQuestionAndUnknownEventsAreIgnored() {
        val t = timeline(
            "something_new" to arrayOf<Pair<String, Any?>>(),
            "turn_finished" to arrayOf("outcome" to "completed", "wrap_up" to obj("recap" to "Done.", "ask" to "Ship it?",
                "actions" to JSONArray().put("Yes"))),
        )
        assertEquals(Question("Ship it?", listOf("Yes")), t.question)
        assertEquals(Kind.WRAP_UP, t.rows.values.single().kind)
    }

    @Test fun diffCountsAndSlashCommands() {
        assertEquals(2 to 1, lineChanges("--- a/x\n+++ b/x\n@@ -1 +1,2 @@\n-a\n+b\n+c"))
        val commands = listOf(SlashCommand("review", ""))
        assertEquals("review" to "the tests", slashCall("/review the tests", commands))
        assertNull(slashCall("/unknown", commands))
    }

    @Test fun aBackgroundTaskResultIsOneLineHoweverItArrives() {
        val text = "Background task \"pnpm build\" (task_9) succeeded with exit code 0 after 0.1s.\n(no output)"
        val note = "task_note" to arrayOf<Pair<String, Any?>>("text" to text)
        val message = "message" to arrayOf<Pair<String, Any?>>("text" to text, "source" to obj("kind" to "system"))
        listOf(listOf(note), listOf(message), listOf(note, message), listOf(message, note)).forEach { events ->
            val row = timeline(*events.toTypedArray()).rows.values.single()
            assertEquals(Kind.TASK_NOTE, row.kind)
            assertEquals(TaskNote("pnpm build", "succeeded with exit code 0 after 0.1s", "(no output)"), row.note)
            assertTrue("On its own line", segments(listOf(row)).single() is Segment.Single)
        }
        // The two can fall on different pages.
        val newer = Timeline().append("s", obj("session_id" to "s", "seq" to 9, "type" to "task_note", "text" to text))
        assertEquals(1, newer.prepend("s", listOf(obj("session_id" to "s", "seq" to 1, "type" to "message", "text" to text, "source" to obj("kind" to "system")))).rows.size)
        assertTrue(TaskNote.parse("Background task \"x\" (task_1) failed with exit code 2.")!!.failed)
        assertNull(TaskNote.parse("The build finished."))
        val plain = timeline("message" to arrayOf<Pair<String, Any?>>("text" to "Restarted", "source" to obj("kind" to "system")))
        assertEquals(Kind.SYSTEM, plain.rows.values.single().kind)
    }
}
