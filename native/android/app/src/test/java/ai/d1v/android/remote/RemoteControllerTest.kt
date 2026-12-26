package ai.d1v.android.remote

import ai.d1v.android.R
import ai.d1v.android.demo.DemoRemote
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.test.*
import org.junit.After
import org.junit.Assert.*
import org.junit.Before
import org.junit.Test

@OptIn(ExperimentalCoroutinesApi::class)
class RemoteControllerTest {
    private val dispatcher = StandardTestDispatcher()
    @Before fun setUp() = Dispatchers.setMain(dispatcher)
    @After fun tearDown() = Dispatchers.resetMain()

    /** A backend whose connections all fail with one reason. */
    private class Refusing(private val reason: String) : RemoteBackend {
        var attempts = 0
        val forgotten = mutableListOf<String>()
        override fun signedIn() = true
        override suspend fun computers() = ComputerList(listOf(Computer("h1", "Mac", "macos", "", true, allowed = true)), null, "a@example.com")
        override suspend fun use(hostId: String) = Unit
        override suspend fun connect(host: Computer, events: LinkEvents) { attempts++; throw RemoteFailure(reason) }
        override suspend fun forget(hostId: String) { forgotten += hostId }
        override fun remember(hostId: String, access: Grant) = Unit
    }

    private fun TestScope.refused(reason: String): Pair<Refusing, RemoteController> {
        val backend = Refusing(reason)
        val c = RemoteController(backend)
        c.refresh(); runCurrent()
        c.open(c.hosts.first())
        advanceTimeBy(4_000); runCurrent()
        return backend to c
    }

    private fun TestScope.assertStops(reason: String, keepsPin: Boolean) {
        val (backend, c) = refused(reason)
        assertEquals("$reason is not retried", 1, backend.attempts)
        assertEquals(if (keepsPin) emptyList<String>() else listOf("h1"), backend.forgotten)
        assertEquals(Phase.STOPPED, c.phase)
        assertEquals(reason, c.fault)
        c.close()
    }

    @Test fun relayStatusesAndCloseCodesMapLikeTheAppleClient() {
        assertEquals("paused", RemoteFailure.ofStatus(402).reason)
        assertEquals("paused", RemoteFailure.ofClose(4402).reason)
        assertEquals("turned_off", RemoteFailure.ofStatus(404).reason)
        assertEquals("unavailable", RemoteFailure.ofStatus(502).reason)
        assertEquals("offline", RemoteFailure.ofStatus(503).reason)
        assertEquals("removed", RemoteFailure.ofClose(4403).reason)
        assertEquals("not_paired", RemoteFailure.ofFrame("not_paired").reason)
        assertEquals(R.string.remote_e_turned_off, reasonText("turned_off"))
    }

    @Test fun aPausedComputerIsNotRetriedAndKeepsItsKey() = runTest(dispatcher) {
        val (backend, c) = refused("paused")
        assertEquals(1, backend.attempts)
        assertTrue(backend.forgotten.isEmpty())
        assertTrue(c.hosts.first().paused)
        assertEquals(Phase.STOPPED, c.phase)
        c.close()
    }

    @Test fun cloudComputerTurnedOffKeepsThePin() = runTest(dispatcher) { assertStops("turned_off", keepsPin = true) }
    @Test fun removalByTheRelayForgetsThePin() = runTest(dispatcher) { assertStops("removed", keepsPin = false) }
    @Test fun removalByTheComputerForgetsThePin() = runTest(dispatcher) { assertStops("not_paired", keepsPin = false) }
    @Test fun aChangedKeyStopsButIsNeverForgottenSilently() = runTest(dispatcher) { assertStops("changed_key", keepsPin = true) }

    @Test fun aLostNetworkIsRetriedAndKeepsThePin() = runTest(dispatcher) {
        val (backend, c) = refused("network")
        assertTrue(backend.attempts > 1)
        assertTrue(backend.forgotten.isEmpty())
        assertEquals(Phase.RECONNECTING, c.phase)
        c.close()
    }

    private fun TestScope.opened(backend: DemoRemote): RemoteController {
        val c = RemoteController(backend)
        c.refresh(); runCurrent()
        c.open(c.hosts.first { it.id == "demo-macbook" }); runCurrent()
        return c
    }

    @Test fun approvalsAreAnsweredOnceAndAlwaysAllowNeedsFullControl() = runTest(dispatcher) {
        val backend = DemoRemote()
        val c = opened(backend)
        assertEquals(Phase.CONNECTED, c.phase)
        c.openSession("ses_checkout"); runCurrent()
        val approval = c.timeline.approvals.getValue("ap_1")
        c.respond(approval, "allow_always")
        c.respond(approval, "allow_once")
        c.respond(approval, "allow_once")
        runCurrent()
        assertEquals(1, backend.calls.count { it == "approvals.respond" })
        assertTrue(c.timeline.approvals.isEmpty())
        c.close()
    }

    @Test fun bypassNeedsFullControlAndTheOwnerCheck() = runTest(dispatcher) {
        for ((level, confirmed, sent) in listOf(Triple(Grant.CONTROL, true, 0), Triple(Grant.FULL, false, 0), Triple(Grant.FULL, true, 1))) {
            val backend = DemoRemote(level)
            val c = opened(backend)
            c.openSession("ses_docs"); runCurrent()
            c.changePreset("full_access", confirmed); runCurrent()
            assertEquals("$level $confirmed", sent, backend.calls.count { it == "sessions.update" })
            c.close()
        }
    }

    @Test fun viewOnlyAccessSendsNothing() = runTest(dispatcher) {
        val backend = DemoRemote(Grant.VIEW)
        val c = opened(backend)
        c.openSession("ses_docs"); runCurrent()
        c.send("hello"); c.interrupt(); c.archive(); runCurrent()
        assertFalse(backend.calls.any { it in setOf("sessions.send", "sessions.interrupt", "sessions.archive") })
        assertFalse(c.mayCreate)
        c.close()
    }

    @Test fun theModelListAsksForTheComputersAgents() = runTest(dispatcher) {
        val c = opened(DemoRemote())
        c.openSession("ses_docs"); runCurrent()
        val ids = c.catalog?.providers?.map { it.id }.orEmpty()
        assertTrue("$ids", ids.containsAll(listOf("agent:codex", "agent:claude")))
        c.close()
    }

    @Test fun aNewSessionSendsItsFirstMessageOnce() = runTest(dispatcher) {
        val backend = DemoRemote()
        val c = opened(backend)
        var done = false
        c.create(c.folderChoices.first(), "ask", null, "Do it") { done = true }
        c.create(c.folderChoices.first(), "ask", null, "Do it")
        runCurrent()
        assertTrue(done)
        assertEquals(1, backend.calls.count { it == "sessions.create" })
        assertEquals(1, backend.calls.count { it == "sessions.send" })
        assertEquals("ses_new", c.selected)
        c.close()
    }

    @Test fun switchingAPausedComputerOpensIt() = runTest(dispatcher) {
        val c = RemoteController(DemoRemote(showsPaused = true))
        c.refresh(); runCurrent()
        val air = c.hosts.first { it.paused }
        c.open(air)
        assertNull(c.computer)
        c.use(air) { c.open(it) }; runCurrent()
        assertEquals("demo-air", c.computer?.id)
        assertEquals(Phase.CONNECTED, c.phase)
        c.close()
    }
}
