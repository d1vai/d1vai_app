package ai.d1v.android.demo

import org.json.JSONArray
import org.json.JSONObject
import java.time.Instant
import java.time.temporal.ChronoUnit

private fun ago(minutes: Long) = Instant.now().minus(minutes, ChronoUnit.MINUTES).truncatedTo(ChronoUnit.SECONDS).toString()

private fun project(id: String, name: String, summary: String, emoji: String, minutes: Long, status: String = "active",
    preview: String? = null, domain: String? = null) = JSONObject()
    .put("id", id).put("project_name", name).put("project_description", summary).put("emoji", emoji)
    .put("status", status).put("updated_at", ago(minutes)).put("created_at", ago(minutes + 60_000))
    .putOpt("latest_preview_url", preview).putOpt("vercel_prod_domain", domain)

internal fun Demo.projectsDemo() {
    val projects = mutableListOf(
        project("demo-1", "Bloom Florist", "Online shop for a neighborhood florist with same-day delivery slots.", "💐", 24,
            preview = "https://bloom-preview.d1v.app", domain = "bloomflorist.example.com"),
        project("demo-2", "Trailhead", "Hiking route planner with offline maps and elevation profiles.", "🥾", 300,
            preview = "https://trailhead-preview.d1v.app"),
        project("demo-3", "Ledgerly", "Invoicing dashboard for freelancers, with Stripe payouts.", "📒", 26 * 60,
            domain = "ledgerly.example.com"),
        project("demo-4", "Studio Notes", "Shared practice journal for a music school.", "🎹", 52 * 60),
        project("demo-5", "Pantry Pal", "Scan receipts, track what's in the kitchen, get recipe ideas.", "🥫", 120 * 60, "creating"),
        project("demo-6", "Launch Countdown", "Landing page with a waitlist for a product launch.", "🚀", 700 * 60, "archived"),
    )
    var created = 0
    on("GET", "/api/projects") { synchronized(projects) { JSONArray(projects).toString() } }
    on("GET", "/api/user/membership") {
        """{"plan":"build","source":"subscription","limits":{"max_projects":200,"workspace_seconds_per_month":180000},
            "usage":{"projects":${projects.size},"workspace_seconds":64800},"can_create_project":true}"""
    }
    on("GET", "/api/projects/templates") {
        """[{"template_repo":"d1v-community/next-saas-template","name":"SaaS Starter","description":"Auth, database and billing wired up.","category":"saas","featured":true,"rank":1},
            {"template_repo":"d1v-community/storefront-template","name":"Storefront","description":"Product catalog, cart and checkout.","category":"commerce","featured":true,"rank":2},
            {"template_repo":"d1v-community/landing-template","name":"Landing Page","description":"A fast marketing page with a waitlist form.","category":"marketing","rank":3},
            {"template_repo":"d1v-community/foundation-template","name":"Blank App","description":"Next.js with TypeScript and nothing else.","category":"foundation","rank":4}]"""
    }
    on("POST", "/api/projects/create-with-integrations") { call ->
        val prompt = JSONObject(call.body).optString("prompt")
        val item = project("demo-new-${++created}", prompt.split(' ').take(3).joinToString(" "), prompt, "✨", 0, "creating")
        synchronized(projects) { projects.add(0, item) }
        JSONObject().put("project", item).toString()
    }
    on("DELETE", "/api/projects/{id}") { call ->
        synchronized(projects) { projects.removeAll { it.getString("id") == call.params[0] } }
        "null"
    }

    on("GET", "/api/github-app/status") { """{"configured":true,"connected":true,"token_valid":true,"github_login":"avery-dev"}""" }
    on("GET", "/api/github-app/installations") { """[{"id":1,"account_login":"avery-dev"},{"id":2,"account_login":"studio-team"}]""" }
    on("GET", "/api/github-app/repositories") {
        """{"page":1,"page_size":100,"total":4,"total_pages":1,"items":[
            {"id":11,"name":"recipe-box","full_name":"avery-dev/recipe-box","language":"TypeScript","description":"Family recipes with shopping lists","is_private":true,"default_branch":"main"},
            {"id":12,"name":"portfolio","full_name":"avery-dev/portfolio","language":"Astro","description":"Personal site","is_private":false,"default_branch":"main"},
            {"id":13,"name":"habit-tracker","full_name":"avery-dev/habit-tracker","language":"TypeScript","description":null,"is_private":true,"default_branch":"main"},
            {"id":14,"name":"club-signup","full_name":"avery-dev/club-signup","language":null,"description":"Sign-up form for the running club","is_private":false,"default_branch":"main"}]}"""
    }
    on("GET", "/api/workspace/status") { """{"status":"ACTIVE","workspace_ready":true}""" }
    on("POST", "/api/github-app/import") { """{"project":{"id":"demo-import","project_name":"recipe-box"}}""" }
    on("POST", "/api/github-ops/{id}/pull") { """{"success":true}""" }
    filesDemo()
}
