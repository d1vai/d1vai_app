package ai.d1v.android.data

import ai.d1v.android.demo.Demo
import java.io.IOException
import kotlinx.coroutines.runBlocking
import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test

class ProjectAdminTest {
    private fun obj(text: String) = JSONObject(text)

    @Test fun projectFromSparseReply() {
        val p = ProjectInfo.parse(obj("""{"id":"p1","project_name":"Atlas","emoji":null,"project_database_id":0}"""))
        assertEquals("Atlas", p.name); assertNull(p.emoji); assertFalse(p.hasDatabase)
        assertEquals(ProjectState.Draft, p.state); assertNull(p.previewUrl); assertNull(p.createdAt)
    }

    @Test fun projectAddressesAndState() {
        val p = ProjectInfo.parse(obj("""{"id":"p","latest_preview_url":"a.d1v.app","vercel_prod_domain":"shop.example.com",
            "created_at":"2026-01-02T03:04:05","updated_at":"2026-01-02T03:04:05.123456+08:00"}"""))
        assertEquals("https://a.d1v.app", p.previewUrl); assertEquals("https://shop.example.com", p.productionUrl)
        assertEquals(ProjectState.Live, p.state)
        assertNotNull(p.createdAt); assertNotNull(p.updatedAt)
    }

    @Test fun onlyWebAddressesPass() {
        assertNull(webAddress("intent://open")); assertNull(webAddress("javascript://x")); assertNull(webAddress("a b"))
        assertEquals("https://x.dev", webAddress(" x.dev "))
    }

    @Test fun deploymentsWrappedOrBare() {
        val one = """{"id":"d","status":"READY","environment":"prod","git_commit_message":"Fix\nmore","git_commit_sha":"abcdef123456"}"""
        for (raw in listOf<Any>(obj("""{"deployments":[$one]}"""), obj("""{"items":[$one]}"""), org.json.JSONArray("[$one]"))) {
            val d = Deployment.parseList(raw).single()
            assertEquals(DeployState.READY, d.state); assertTrue(d.production); assertEquals("Fix", d.title); assertEquals("abcdef1", d.shortSha)
        }
        assertTrue(Deployment.parseList(null).isEmpty())
        assertEquals(DeployState.UNKNOWN, Deployment.parse(obj("""{"id":"x","status":"odd"}""")).state)
    }

    @Test fun previewWaitsForTheNewDeployment() {
        val tracker = PreviewTracker(0)
        val old = DeployReply(true, "deployment state: READY", null, "https://old.d1v.app")
        // Right after the request the status still describes the previous deployment.
        assertEquals(PreviewStep.Building(null), tracker.read(old, 1_000))
        assertEquals(PreviewStep.Building("BUILDING"), tracker.read(DeployReply(false, "deployment state: BUILDING", null, null), 4_000))
        assertEquals(PreviewStep.Ready("https://old.d1v.app"), tracker.read(old, 7_000))
    }

    @Test fun previewFailuresAndTimeout() {
        val tracker = PreviewTracker(0)
        val error = DeployReply(false, "deployment state: ERROR", "Build failed", null)
        assertEquals(PreviewStep.Building(null), tracker.read(error, 1_000))
        assertEquals(PreviewStep.Failed("Build failed"), tracker.read(error, 21_000))
        assertEquals(PreviewStep.Failed("slow"), PreviewTracker(0).read(DeployReply(false, "slow", null, null), 600_000))
    }

    @Test fun releaseDraftDefaultsAndRules() {
        val preflight = Preflight.parse(obj("""{"first_release":true,"variables":[
            {"key":"A","prod_configured":true,"recommended_action":"set_prod"},
            {"key":"B","recommended_action":"set_prod"},{"key":"C","recommended_action":"reuse_dev"},
            {"key":"D","recommended_action":"use_prod_existing"},{"description":"no key"}]}"""))
        assertEquals("not_configured", preflight.devDatabase); assertEquals(4, preflight.variables.size)
        var draft = ReleaseDraft.from(preflight)
        assertEquals(listOf(EnvAction.KEEP_PROD, EnvAction.SET_PROD, EnvAction.REUSE_DEV, EnvAction.OMIT), draft.actions.values.toList())
        assertFalse(EnvAction.KEEP_PROD in draft.choices("B"))
        assertFalse(draft.canSubmit)
        draft = draft.copy(values = mapOf("B" to "v", "A" to "ignored"))
        assertFalse(draft.canSubmit)
        draft = draft.copy(confirmedReuse = true)
        assertTrue(draft.canSubmit)
        val body = draft.body("p", 7)
        assertEquals("app-p-7", body.getString("idempotency_key")); assertTrue(body.getBoolean("confirm_managed_reuse"))
        val decisions = body.getJSONArray("environment_decisions")
        assertFalse(decisions.getJSONObject(0).has("value"))
        assertEquals("v", decisions.getJSONObject(1).getString("value"))
    }

    @Test fun releaseSteps() {
        val release = Release.parse(obj("""{"release_id":"r","status":"failed","phase":"validating_schema","error":"boom"}"""))
        assertFalse(Phase.DATABASE in release.steps); assertFalse(Phase.DATA in release.steps)
        assertEquals(StepState.DONE, release.stateOf(Phase.PREFLIGHT))
        assertEquals(StepState.FAILED, release.stateOf(Phase.SCHEMA))
        assertEquals(StepState.PENDING, release.stateOf(Phase.DEPLOY))
        assertEquals("boom", release.errorMessage)
        assertEquals("pending", Release.parse(JSONObject()).status)
    }

    @Test fun domainNamesAndRecords() {
        assertEquals("www.example.com", DomainName.normalize(" HTTPS://WWW.Example.com./path "))
        assertTrue(DomainName.isValid("a-b.example.io"))
        for (bad in listOf("", "localhost", "a..b", "-a.com", "a b.com", "例え.jp")) assertFalse(bad, DomainName.isValid(bad))
        val list = DomainList.parse(obj("""{"domains":[{"id":"3","domain":"x.com","verification":[{"type":"txt","value":""},{"type":"cname","value":"y"}]}]}"""))
        assertNull(list.platform)
        assertEquals(3, list.domains.single().id); assertEquals("pending_dns", list.domains.single().status)
        assertEquals("CNAME", list.domains.single().records.single().type)
    }

    @Test fun variablesAndDotEnv() {
        val v = EnvVar.parse(obj("""{"id":1,"key":"K","value":"***","environment":"production","is_encrypted":true}"""))
        assertTrue(v.masked); assertTrue(v.sensitive); assertEquals(EnvScope.PROD, v.scope)
        assertFalse("secret" in v.copy(value = "secret").toString())
        assertEquals(listOf("A" to "2", "B" to "x # y", "C" to "v", "D" to ""),
            DotEnv.parse("# c\nA=1\nexport B=\"x # y\"\nC=v # note\n1BAD=z\nnoequals\nD=\na=2"))
    }

    @Test fun serviceAgainstTheDemo() = runBlocking {
        val demo = Demo.standard()
        val admin = ProjectAdmin(demo.client(), "demo-1")
        assertEquals("Bloom Florist", admin.project().name)
        admin.update("Bloom", "Flowers", "🌷")
        assertEquals("Bloom" to "🌷", admin.project().let { it.name to it.emoji })
        assertEquals(6, admin.deployments().size)
        assertTrue(admin.log("dpl_a1").text.startsWith("Cloning"))
        assertEquals(2, admin.domains().domains.size)
        val added = admin.addDomain("new.example.com")
        assertTrue(admin.verifyDomain(added.id).verified)
        admin.deleteDomain(added.id)
        assertEquals(2, admin.domains().domains.size)

        assertTrue(admin.variables(EnvScope.DEV).all { it.masked })
        assertFalse(admin.variables(EnvScope.DEV, showValues = true).any { it.masked })
        assertTrue(admin.variables(EnvScope.PROD, showValues = true).all { it.masked })
        admin.createVariable(EnvScope.DEV, "NEW", "1", "", true)
        val created = admin.variables(EnvScope.DEV).single { it.key == "NEW" }
        admin.updateVariable(EnvScope.DEV, created.id, null, "kept", false)
        assertEquals("1", admin.variables(EnvScope.DEV, showValues = true).single { it.key == "NEW" }.value)
        admin.deleteVariable(EnvScope.DEV, created.id)
        assertEquals(5, admin.variables(EnvScope.DEV).size)
        assertEquals(ImportResult(1, 0, 1), admin.import(EnvScope.DEV, "PUBLIC_SITE_URL=a\nOTHER=b", false))
        assertTrue("OTHER=b" in admin.export().content)
        assertTrue(admin.sync())
        admin.transfer("sam@example.com")
        admin.delete()
        assertEquals("Requests the demo does not answer", emptySet<String>(), demo.missing.toSet())
    }

    @Test fun unreadableReplyIsAnError() {
        assertThrows(IOException::class.java) { runBlocking { ProjectAdmin(Demo.standard().client(), "broken").project() } }
    }
}
