package ai.d1v.android.data

import kotlinx.coroutines.runBlocking
import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test
import java.io.IOException

class ProjectsCatalogTest {
    private class Fake(val answer: (String, String) -> Any?) : AccountHttp {
        val calls = mutableListOf<String>()
        var query = emptyMap<String, String>()
        var body: JSONObject? = null
        override suspend fun call(method: String, path: String, query: Map<String, String>, body: Any?): Any? {
            calls += "$method $path"
            if (query.isNotEmpty()) this.query = query
            this.body = body as? JSONObject ?: this.body
            return answer(method, path)
        }
    }

    @Test fun projectsAreNewestFirstAndSurviveMissingFields() {
        val list = ProjectsWire.projects(JSONArray("""[
            {"id":"a","project_name":"Old","updated_at":"2026-01-02T03:04:05","status":"active"},
            {"id":"b","updated_at":"2026-05-02T03:04:05Z","vercel_prod_domain":"b.example.com"},
            {"project_name":"no id"},
            {"id":"c","project_name":"Dated not","status":null,"project_description":null,"emoji":null,"tags":["Maps"]}]"""))
        assertEquals(listOf("b", "a", "c"), list.map { it.id })
        assertEquals("b", list[0].name)
        assertEquals(ProjectState.Live, list[0].state)
        assertEquals(ProjectState.Draft, list[1].state)
        assertNull(list[2].updatedAt)
        assertNull(list[2].emoji)
        assertTrue(list[2].matches("map"))
        assertFalse(list[2].matches("shop"))
    }

    @Test fun statesFollowTheAppleRules() {
        fun state(extra: String) = ProjectsWire.projects(JSONArray("""[{"id":"x",$extra}]"""))[0].state
        assertEquals(ProjectState.SettingUp, state(""""status":"Provisioning""""))
        assertEquals(ProjectState.Failed, state(""""status":"error""""))
        assertEquals(ProjectState.Archived, state(""""status":"archived","vercel_prod_domain":"a.com""""))
        assertEquals(ProjectState.Preview, state(""""latest_dev_deployment_url":"https://x""""))
        assertEquals(ProjectState.Other, state(""""status":"paused""""))
    }

    @Test fun timesWithAndWithoutZoneAreUtc() {
        val utc = ProjectsWire.time("2026-06-16T08:03:43Z")
        assertEquals(utc, ProjectsWire.time("2026-06-16T08:03:43"))
        assertEquals(utc, ProjectsWire.time("2026-06-16 16:03:43+08:00"))
        assertNull(ProjectsWire.time("soon"))
    }

    @Test fun planKeepsUnlimitedApartFromZero() {
        val plan = ProjectsWire.plan(JSONObject("""{"plan":"Launch","limits":{"max_projects":"2000","workspace_seconds_per_month":null},"usage":{"projects":42}}"""))
        assertNull(plan.hoursFraction)
        assertEquals("launch", plan.plan)
        assertEquals(0.021f, plan.projectsFraction, 0.001f)
        assertTrue(plan.canCreateProject)
        val none = ProjectsWire.plan(JSONObject("{}"))
        assertEquals("free", none.plan)
        assertEquals(0f, none.projectsFraction, 0f)
    }

    @Test fun createSendsTheAppleFields() = runBlocking {
        val fake = Fake { _, _ -> JSONObject("""{"project":{"id":"p1","project_name":"Bakery"},"session":null}""") }
        assertEquals(CreatedProject("p1", "Bakery"), ProjectsCatalog(fake).create("  A bakery  ", "org/template", "7"))
        assertEquals("POST /api/projects/create-with-integrations", fake.calls.single())
        val body = fake.body!!
        assertEquals("A bakery", body.getString("prompt"))
        assertEquals("org/template", body.getString("template_repo"))
        assertEquals(120, body.getInt("max_desc_len"))
        assertTrue(body.getBoolean("enable_database"))
        assertFalse(body.getBoolean("enable_pay"))
        assertEquals(7L, body.getLong("organization_id"))
        assertFalse(ProjectsWire.createBody("abc", "", null).has("template_repo"))
    }

    @Test fun aReplyWithoutAProjectIsAnError() {
        assertThrows(IOException::class.java) { ProjectsWire.created(JSONObject("{}")) }
        assertThrows(IOException::class.java) { ProjectsWire.projects("nope") }
    }

    @Test fun gitHubShapes() {
        val status = ProjectsWire.githubStatus(JSONObject("""{"configured":true,"connected":true,"token_valid":false,"github_login":null}"""))
        assertFalse(status.usable)
        assertNull(status.login)
        val page = ProjectsWire.repositories(JSONObject("""{"items":[{"id":3,"name":"a","description":null,"language":null},{"name":"no id"}],"page":1,"total_pages":2}"""))
        assertEquals(listOf("a"), page.items.map { it.fullName })
        assertEquals("", page.items[0].description)
        assertEquals(2, page.totalPages)
        assertEquals("abc-1", ProjectsWire.existingProject(ApiFailure(409, null, "Already imported. Project ID: abc-1")))
        assertNull(ProjectsWire.existingProject(ApiFailure(400, null, "Project ID: abc")))
    }

    @Test fun importStartsTheWorkspaceFirst() = runBlocking {
        val fake = Fake { _, path ->
            when (path) {
                "/api/workspace/status" -> JSONObject("""{"status":"STANDBY"}""")
                "/api/workspace/discover" -> JSONObject("""{"ip":"10.0.0.1","port":80}""")
                else -> JSONObject("""{"data":1,"id":"p9"}""")
            }
        }
        val repo = GitHubRepo(11, "r", "a/r", "", "", true)
        assertEquals("p9", ProjectsCatalog(fake).importRepository(1, repo, " Name ", null).id)
        assertEquals(listOf("GET /api/workspace/status", "POST /api/workspace/discover", "POST /api/github-app/import"), fake.calls)
        assertEquals("Name", fake.body!!.getString("project_name"))
        assertFalse(fake.body!!.has("project_description"))
    }
}
