package ai.d1v.android.data

import kotlinx.coroutines.runBlocking
import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test

class FilesWireTest {
    private val reply = JSONObject("""{"name":"app","is_directory":true,"children":[
        {"name":"z.ts","is_directory":false,"size":12},
        {"name":"lib","is_directory":true,"children":[{"name":"step10.ts"},{"name":"step2.ts"}]},
        {"name":"..","is_directory":true},
        {"is_directory":false},
        {"name":"empty","is_directory":true},
        {"name":"A.md"}]}""")

    @Test fun foldersComeFirstAndUnsafeNamesAreLeftOut() {
        val root = FilesWire.tree(reply)
        assertEquals(listOf("empty", "lib", "A.md", "z.ts"), root.children.map { it.name })
        assertEquals(listOf("lib/step2.ts", "lib/step10.ts"), root.children[1].children.map { it.path })
    }

    @Test fun onlyOpenFoldersShowTheirChildren() {
        val root = FilesWire.tree(reply)
        assertEquals(4, root.visible(emptySet()).size)
        val open = root.visible(setOf("lib"))
        assertEquals("lib/step2.ts" to 1, open[2].first.path to open[2].second)
        assertEquals(listOf("lib/step2.ts", "lib/step10.ts"), root.search("LIB/").map { it.path })
        assertTrue(root.search("  ").isEmpty())
    }

    @Test fun contentShapesAndLimits() {
        val text = FilesWire.content(JSONObject("""{"content":"héllo"}"""))
        assertEquals(6, text.size)
        assertTrue(text.editable)
        assertFalse(FilesWire.content(JSONObject("""{"content":"x","size":2000000}""")).editable)
        assertFalse(FilesWire.content(JSONObject("""{"content":"eA==","encoding":"base64"}""")).editable)
        assertEquals("", FilesWire.content(JSONObject("""{"content":null}""")).content)
    }

    @Test fun savingUploadsOverTheFile() = runBlocking {
        var seen = emptyList<Any>()
        val http = object : AccountHttp {
            override suspend fun upload(path: String, bytes: ByteArray, mime: String, filename: String, fields: Map<String, String>): Any? {
                seen = listOf(path, String(bytes), filename, fields)
                return null
            }
        }
        ProjectFiles(http, "p 1").save("app/a b/page.tsx", "new")
        assertEquals(listOf("/api/projects/storage/p%201/upload", "new", "page.tsx", mapOf("target_dir" to "app/a b")), seen)
        ProjectFiles(http, "p").save("README.md", "x")
        assertEquals(mapOf("target_dir" to ""), seen[3])
        assertEquals("a%20b/c%23.ts", FilesWire.encodedPath("a b/c#.ts"))
    }
}
