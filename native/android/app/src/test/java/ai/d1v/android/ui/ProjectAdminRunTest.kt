package ai.d1v.android.ui

import ai.d1v.android.data.AccountHttp
import ai.d1v.android.data.ApiFailure
import ai.d1v.android.data.ProjectAdmin
import ai.d1v.android.data.ReleaseDraft
import java.io.IOException
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.test.*
import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test

@OptIn(ExperimentalCoroutinesApi::class)
class ProjectAdminRunTest {
    private class Server(val reply: (String, String) -> String) : AccountHttp {
        val calls = mutableListOf<String>()
        override suspend fun call(method: String, path: String, query: Map<String, String>, body: Any?): Any {
            calls += "$method ${path.substringAfter("/api/deployment/p/")}"
            return JSONObject(reply(method, path))
        }
    }
    private fun TestScope.run(server: Server) = ProjectRun(backgroundScope, ProjectAdmin(server, "p")) { testScheduler.currentTime }

    @Test fun previewIsFollowedToReady() = runTest {
        var polls = 0
        val server = Server { _, path ->
            if (!path.endsWith("status")) "{}"
            else if (++polls < 3) """{"success":false,"message":"deployment state: BUILDING"}"""
            else """{"success":true,"production_url":"x.d1v.app"}"""
        }
        val run = run(server)
        run.deployPreview(); run.deployPreview()
        advanceTimeBy(3_100)
        assertEquals(PreviewProgress.Running("BUILDING"), run.preview)
        advanceTimeBy(10_000)
        assertEquals(PreviewProgress.Ready("https://x.d1v.app"), run.preview)
        assertEquals(1, server.calls.count { it == "POST preview" })
        assertEquals(2, run.version)
    }

    @Test fun usedUpHoursAskForAnUpgrade() = runTest {
        val run = run(Server { _, _ -> throw ApiFailure(403, 40302, "Workspace hours exhausted") })
        run.deployPreview(); runCurrent()
        assertTrue(run.hoursExhausted); assertEquals(PreviewProgress.Idle, run.preview)
    }

    @Test fun releaseIsSentOnceAndGivesUpAfterSeveralLostPolls() = runTest {
        val server = Server { method, _ -> if (method == "POST") """{"release_id":"r","status":"running"}""" else throw IOException("offline") }
        val run = run(server)
        run.start(ReleaseDraft()); run.start(ReleaseDraft())
        advanceTimeBy(60_000)
        assertEquals(1, server.calls.count { it == "POST releases" })
        assertEquals(5, server.calls.count { it == "GET releases/r" })
        assertNotNull(run.releaseError)
        assertEquals("running", run.release?.status)
    }

    @Test fun aFailedReleaseCanBeRetriedAndCleared() = runTest {
        val server = Server { _, path ->
            if (path.endsWith("retry")) """{"release_id":"r","status":"succeeded"}""" else """{"release_id":"r","status":"failed"}"""
        }
        val run = run(server)
        run.start(ReleaseDraft()); runCurrent()
        assertTrue(run.release!!.failed)
        run.retry(); runCurrent()
        assertTrue(run.release!!.succeeded)
        run.clear()
        assertNull(run.release)
    }
}
