package ai.d1v.android.remote

import ai.d1v.android.demo.DemoRemote
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.test.*
import org.json.JSONObject
import org.junit.After
import org.junit.Assert.*
import org.junit.Before
import org.junit.Test

/** The parser cases mirror `LocalProposedPlanTests` of the Apple app. */
class RemotePlanParsingTest {
    @Test fun theTagsMustStandOnLinesOfTheirOwn() {
        val text = "Looked around.\n\n<proposed_plan>\n# Do it\n\n1. One\n</proposed_plan>\nBye"
        assertEquals(ProposedPlan("Looked around.", "# Do it\n\n1. One", "Bye"), ProposedPlan.parse(text))
        assertEquals("Looked around.\n\n# Do it\n\n1. One\nBye", ProposedPlan.plain(text))
        assertNull(ProposedPlan.parse("Use `<proposed_plan>` and `</proposed_plan>`."))
        assertNull(ProposedPlan.parse("<proposed_plan>\nstill writing"))
        assertNull(ProposedPlan.parse("<proposed_plan>\n\n</proposed_plan>"))
        assertEquals("still writing", ProposedPlan.plain("<proposed_plan>\nstill writing"))
        assertEquals("a", ProposedPlan.parse("  <proposed_plan>  \r\na\r\n </proposed_plan>\r")?.plan)
    }

    @Test fun aPlanIsOpenUntilTheUserSaysSomething() {
        fun said(seq: Long, kind: String, text: String) = JSONObject().put("session_id", "s").put("seq", seq).put("type", "message")
            .put("source", JSONObject().put("kind", kind)).put("text", text)
        fun reply(seq: Long, plan: String) = JSONObject().put("session_id", "s").put("seq", seq).put("type", "assistant_text")
            .put("text", "<proposed_plan>\n$plan\n</proposed_plan>")
        fun open(vararg events: JSONObject) = openPlanSeq(events.fold(Timeline()) { t, e -> t.append("s", e) }.rows.values)
        val first = reply(2, "a"); val ask = said(3, "user", "shorter")
        assertEquals(2L, open(first))
        assertNull(open(first, ask))
        assertEquals(4L, open(first, ask, reply(4, "b")))
        assertNull(open(first, said(3, "session", "from another session")))
        assertEquals(2L, open(first, said(3, "system", "a runtime notice")))
        val helper = reply(3, "b").put("agent_path", org.json.JSONArray(listOf("main", "explore#1")))
        assertEquals(2L, open(first, helper))
    }

    @Test fun anOlderDaemonLeavesPlanningOut() {
        val old = JSONObject().put("id", "s").put("preset", "full_access")
        assertFalse(AgentSession.read(old)!!.plan)
        assertTrue(AgentSession.read(old.put("plan", true))!!.plan)
        assertEquals("full_access", presetAfterPlan("full_access"))
        assertEquals("ask", presetAfterPlan("read_only"))
    }
}

@OptIn(ExperimentalCoroutinesApi::class)
class RemotePlanControllerTest {
    private val dispatcher = StandardTestDispatcher()
    @Before fun setUp() = Dispatchers.setMain(dispatcher)
    @After fun tearDown() = Dispatchers.resetMain()

    /** The demo's planning session, open. */
    private fun TestScope.planning(demo: DemoRemote = DemoRemote()): RemoteController {
        val c = RemoteController(demo)
        c.refresh(); runCurrent()
        c.open(c.hosts.first { it.name == "MacBook Pro" }); runCurrent()
        c.openSession("ses_explore"); runCurrent()
        assertTrue(c.loaded)
        demo.requests.clear()
        return c
    }

    @Test fun approvingEndsPlanningThenSendsOnce() = runTest(dispatcher) {
        val demo = DemoRemote()
        val c = planning(demo)
        assertNotNull(c.openPlan)
        c.setText("half a thought")
        c.carryOutPlan("Carry out the plan."); c.carryOutPlan("Carry out the plan.")
        // Leaving and coming back while it is under way does not allow a second approval.
        c.leaveSession(); c.openSession("ses_explore"); c.carryOutPlan("Carry out the plan.")
        runCurrent()
        assertEquals(listOf("sessions.update", "sessions.send"), demo.requests.map { it.first })
        val update = demo.requests[0].second
        assertEquals("ses_explore", update.getString("session_id"))
        assertFalse(update.getBoolean("plan"))
        // The session could only read, so it asks from now on.
        assertEquals("ask", update.getString("preset"))
        assertEquals("Carry out the plan.", demo.requests[1].second.getString("text"))
        assertEquals("queue", demo.requests[1].second.getString("delivery"))
        assertFalse(c.session!!.plan)
        assertNull(c.openPlan)
        assertFalse(c.busy)
        assertFalse(c.deliveryUnconfirmed)
        assertEquals("half a thought", c.draft)
        c.close()
    }

    @Test fun aFailedUpdateSendsNothing() = runTest(dispatcher) {
        val demo = DemoRemote()
        val c = planning(demo)
        demo.refuses = "sessions.update"
        c.carryOutPlan("Carry out the plan."); runCurrent()
        assertEquals(listOf("sessions.update"), demo.requests.map { it.first })
        assertEquals("The computer said no.", c.failure?.text)
        assertNotNull(c.openPlan)
        assertFalse(c.busy)
        assertFalse(c.deliveryUnconfirmed)
        c.close()
    }

    @Test fun aFailedSendIsReportedAndNotRepeated() = runTest(dispatcher) {
        val demo = DemoRemote()
        val c = planning(demo)
        demo.refuses = "sessions.send"
        c.carryOutPlan("Carry out the plan."); runCurrent()
        c.carryOutPlan("Carry out the plan."); runCurrent()
        assertEquals(listOf("sessions.update", "sessions.send"), demo.requests.map { it.first })
        assertEquals("The computer said no.", c.failure?.text)
        assertTrue(c.deliveryUnconfirmed)
        c.close()
    }

    @Test fun viewOnlyCannotApproveOrEndPlanning() = runTest(dispatcher) {
        val demo = DemoRemote(Grant.VIEW)
        val c = planning(demo)
        assertFalse(c.mayWrite)
        c.carryOutPlan("Carry out the plan."); c.endPlanning(); runCurrent()
        assertTrue(demo.requests.isEmpty())
        assertTrue(c.session!!.plan)
        c.close()
    }

    @Test fun planningCanBeTurnedOff() = runTest(dispatcher) {
        val demo = DemoRemote()
        val c = planning(demo)
        c.endPlanning(); runCurrent()
        assertEquals(listOf("sessions.update"), demo.requests.map { it.first })
        assertFalse(demo.requests[0].second.getBoolean("plan"))
        assertFalse(demo.requests[0].second.has("preset"))
        assertFalse(c.session!!.plan)
        assertNull(c.openPlan)
        c.close()
    }
}
