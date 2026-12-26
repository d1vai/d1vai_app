package ai.d1v.android.update

import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test
import java.util.Locale

class UpdateFeedTest {
    private fun rejected(body: String) = assertTrue(body, runCatching { Release.parse(body) }.isFailure)

    @Test fun readsAFeed() {
        val release = Release.parse(feed(required = 1150) { put("added later", true) })
        assertEquals("2.3.0", release.version)
        assertEquals(1193L, release.code)
        assertEquals(1150L, release.requiredCode)
        assertEquals(1, release.urls.size)
    }

    @Test fun rejectsEachBadField() {
        rejected("not json")
        rejected(feed { put("schema", 2) })
        rejected(feed { put("schema", "1") })
        rejected(feed { put("product", "d1v-macos") })
        rejected(feed { put("version", "../2") })
        rejected(feed { remove("code") })
        rejected(feed { put("code", "1193") })
        rejected(feed { put("requiredCode", -1) })
        rejected(feed { put("installers", JSONArray()) })
        rejected(feed(apk = { put("arch", "arm64") }))
        rejected(feed(apk = { put("size", 0) }))
        rejected(feed(apk = { put("size", 200L * 1024 * 1024 + 1) }))
        rejected(feed(apk = { put("sha256", "ab".repeat(31)) }))
        rejected(feed(apk = { put("sha256", "zz".repeat(32)) }))
    }

    @Test fun acceptsOnlyOurTwoPlaces() {
        val path = "/d1vai/d1v-app/releases/download/android-v2.3.0-build.1193/D1V.apk"
        listOf("http://github.com$path", "https://evil.example$path", "https://github.com.evil.example$path",
            "https://user@github.com$path", "https://github.com:444$path", "https://github.com$path?x=1",
            "https://github.com/someone/d1v-app/releases/download/android-v2.3.0-build.1193/D1V.apk",
            "https://github.com/d1vai/d1v-app/releases/download/android-v2.3.0-build.1192/D1V.apk",
            "https://storage.d1v.ai/public/files/not-a-uuid", "https://storage.d1v.ai/private/files/6f1b2c3d-1111-2222-3333-444455556666",
            "file:///data/D1V.apk",
        ).forEach { url -> rejected(feed(apk = { put("url", url) })) }
        val stored = "https://storage.d1v.ai/public/files/6f1b2c3d-1111-2222-3333-444455556666"
        val release = Release.parse(feed(apk = { put("url", stored).put("github", "https://github.com$path") }))
        assertEquals(listOf(stored, "https://github.com$path"), release.urls)
        assertEquals(listOf(stored), Release.parse(feed(apk = { put("url", stored).put("github", "https://evil.example/D1V.apk") })).urls)
    }

    @Test fun notesFollowTheLanguageAndStayShort() {
        val notes = parseNotes(JSONObject().put("en", JSONArray(List(20) { "x".repeat(400) })).put("zh-Hans", JSONArray(listOf("好", 7, " "))))
        assertEquals(12, notes.lines(Locale.FRANCE).size)
        assertEquals(300, notes.lines(Locale.US).first().length)
        assertEquals(listOf("好"), notes.lines(Locale.TRADITIONAL_CHINESE))
        assertTrue(parseNotes(null).lines(Locale.US).isEmpty())
    }
}
