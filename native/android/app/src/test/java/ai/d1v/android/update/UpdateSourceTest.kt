package ai.d1v.android.update

import kotlinx.coroutines.runBlocking
import okhttp3.mockwebserver.MockResponse
import okhttp3.mockwebserver.MockWebServer
import org.junit.Assert.*
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder

class UpdateSourceTest {
    @get:Rule val folder = TemporaryFolder()
    @get:Rule val server = MockWebServer()
    private fun source() = HttpUpdateSource(server.url("/feed").toString())

    @Test fun readsTheFeedWithoutSayingWhoAsks() = runBlocking {
        server.enqueue(MockResponse().setBody("{}"))
        server.enqueue(MockResponse().setResponseCode(204))
        assertEquals("{}", source().feed())
        assertNull(source().feed())
        val request = server.takeRequest()
        assertNull(request.getHeader("Authorization"))
        assertNull(request.requestUrl?.query)
    }

    @Test fun refusesErrorsAndTooMuch() = runBlocking {
        server.enqueue(MockResponse().setResponseCode(500))
        server.enqueue(MockResponse().setBody("x".repeat(MAX_FEED.toInt() + 1)))
        server.enqueue(MockResponse().setBody("too long"))
        assertTrue(runCatching { source().feed() }.isFailure)
        assertTrue(runCatching { source().feed() }.isFailure)
        assertTrue(runCatching { source().download(server.url("/apk").toString(), folder.newFile(), 3) {} }.isFailure)
    }

    @Test fun downloadsWithProgress() = runBlocking {
        server.enqueue(MockResponse().setBody("new D1V"))
        val file = folder.newFile()
        var last = 0f
        source().download(server.url("/apk").toString(), file, 7) { last = it }
        assertEquals("new D1V", file.readText())
        assertEquals(1f, last)
    }
}
