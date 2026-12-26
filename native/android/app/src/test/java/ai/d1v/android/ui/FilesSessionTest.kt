package ai.d1v.android.ui

import ai.d1v.android.data.AccountHttp
import ai.d1v.android.data.ApiFailure
import ai.d1v.android.data.ProjectFiles
import ai.d1v.android.data.ProjectsCatalog
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test

class FilesSessionTest {
    private class Server : AccountHttp {
        var saves = 0
        var creates = 0
        var gate = CompletableDeferred<Unit>()
        var fail: Exception? = null
        override suspend fun call(method: String, path: String, query: Map<String, String>, body: Any?): Any? {
            if (method == "POST") { creates++; gate.await() }
            fail?.let { throw it }
            return if (method == "POST") JSONObject("""{"project":{"id":"p"}}""") else JSONObject("""{"content":"old"}""")
        }
        override suspend fun upload(path: String, bytes: ByteArray, mime: String, filename: String, fields: Map<String, String>): Any? {
            saves++
            gate.await()
            fail?.let { throw it }
            return null
        }
    }
    private val server = Server()
    private val scope = CoroutineScope(Dispatchers.Unconfined)
    private fun open() = FileSession(ProjectFiles(server, "p"), scope).apply { open("a.ts"); edit(); draft = "new" }

    @Test fun savesOnceAndKeepsTheNewText() {
        val session = open()
        assertTrue(session.dirty)
        session.save()
        session.save()
        session.cancel()
        assertTrue(session.editing && session.saving)
        server.gate.complete(Unit)
        assertEquals(1, server.saves)
        assertEquals("new", session.content!!.content)
        assertFalse(session.editing || session.dirty || session.saving)
    }

    @Test fun aFailedSaveKeepsTheDraft() {
        val session = open()
        server.gate.complete(Unit)
        server.fail = ApiFailure(200, 500, "Disk is full")
        session.save()
        assertTrue(session.editing && session.dirty)
        assertEquals("Disk is full", session.saveError!!.server)
        assertEquals("new", session.draft)
    }

    @Test fun unchangedTextIsNotUploaded() {
        val session = open()
        session.draft = "old"
        session.save()
        assertFalse(session.editing)
        assertEquals(0, server.saves)
    }

    @Test fun exhaustedHoursAreRemembered() {
        server.fail = ApiFailure(403, 40302, "Used up")
        val session = FileSession(ProjectFiles(server, "p"), scope)
        session.open("a.ts")
        assertTrue(session.hoursExhausted)
        assertNull(session.content)
    }

    @Test fun creationRunsOnceAndTellsTheTwoLimitsApart() {
        val creation = ProjectCreation(ProjectsCatalog(server), scope)
        creation.start("ab", null, null)
        assertEquals(0, server.creates)
        creation.start("a shop", null, null)
        creation.start("a shop", null, null)
        assertEquals(1, server.creates)
        assertTrue(creation.busy)
        server.fail = ApiFailure(200, 40301, "limit")
        server.gate.complete(Unit)
        assertEquals(false, creation.limit)
        assertNull(creation.error)
        assertFalse(creation.busy)
        server.fail = ApiFailure(500, null, "Request failed (HTTP 500)")
        creation.start("a shop", null, null)
        assertNull(creation.error!!.server)
        server.fail = null
        creation.start("a shop", null, null)
        assertEquals("p", creation.created!!.id)
    }

    @Test fun highlightingMarksCommentsStringsAndKeywords() {
        val lines = Syntax.lines("const a = \"x // y\" // note\n/* one\ntwo */ let B\nurl: https://d1v.ai", "ts")
        fun inks(i: Int) = lines[i].spans.map { it.ink to lines[i].text.substring(it.start, it.end) }
        assertEquals(listOf(CodeInk.Keyword to "const", CodeInk.Text to "\"x // y\"", CodeInk.Comment to "// note"), inks(0))
        assertEquals(listOf(CodeInk.Comment to "/* one"), inks(1))
        assertEquals(CodeInk.Comment to "two */", inks(2)[0])
        assertTrue(inks(3).none { it.first == CodeInk.Comment })
        assertTrue(Syntax.lines("x".repeat(5000), "txt").map { it.number } == listOf(1, 0, 0))
        assertEquals(1, Syntax.lines("a\n", "md").size)
    }
}
