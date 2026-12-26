package ai.d1v.android.demo

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import ai.d1v.android.ui.communityDemoPreview
import org.json.JSONArray
import org.json.JSONObject
import java.time.Instant
import java.time.LocalDate
import java.time.ZoneOffset

/** The signed-in demo account of `DemoAccount.kt`. */
private const val ME = 1

internal fun Demo.communityDemo() {
    communityDemoPreview = { title, subtitle -> DemoPreview(title, subtitle) }
    val posts = demoPosts()
    val components = demoComponents()
    val skills = demoSkills()

    fun matching(list: List<JSONObject>, needle: String?, vararg fields: String) =
        list.filter { item -> needle.isNullOrBlank() || fields.joinToString(" ") { item.optString(it) }.contains(needle, true) }
    fun page(list: List<JSONObject>, call: Demo.Call) =
        JSONArray(list.drop(call.query("offset")?.toInt() ?: 0).take(call.query("limit")?.toInt() ?: 100))
    fun post(field: String, value: String) = posts.firstOrNull { it.optString(field) == value }

    on("GET", "/api/community/posts") { call ->
        page(matching(posts.filter { it.getString("status") == "published" }, call.query("q"), "title", "summary"), call).toString()
    }
    on("GET", "/api/community/posts/{slug}") { call -> post("slug", call.params[0])?.toString() ?: "null" }
    on("GET", "/api/community/projects/{id}/post") { call -> post("project_id", call.params[0])?.toString() ?: "null" }
    on("POST", "/api/community/posts") { call ->
        val body = JSONObject(call.body)
        val item = post("project_id", body.getString("project_id")) ?: JSONObject()
            .put("id", posts.maxOf { it.getInt("id") } + 1).put("slug", body.getString("project_id")).put("project_id", body.getString("project_id"))
            .put("user_id", ME).put("status", "draft").put("created_at", Instant.now().toString()).put("published_at", Instant.now().toString())
            .put("author", JSONObject().put("slug", "alex")).also { posts.add(0, it) }
        item.put("title", body.getString("title")).put("summary", body.getString("summary"))
        if (body.has("cover_url")) item.put("cover_url", body.getString("cover_url"))
        if (body.getBoolean("publish")) item.put("status", "published")
        item.toString()
    }
    for ((action, status) in listOf("publish" to "published", "unpublish" to "draft")) {
        on("POST", "/api/community/posts/{id}/$action") { call -> post("id", call.params[0])?.put("status", status)?.toString() ?: "null" }
    }
    on("POST", "/api/upload/pic") { "\"https://static.d1v.ai/demo/cover.png\"" }
    on("POST", "/api/likes/toggle") { call ->
        val body = JSONObject(call.body)
        val list = if (body.getString("content_type") == "community_post") posts else components
        val item = list.first { it.optString("id") == body.getString("content_id") }
        val liked = !item.optBoolean("is_liked")
        item.put("is_liked", liked).put("like_count", item.getInt("like_count") + if (liked) 1 else -1)
        """{"liked":$liked,"like_count":${item.getInt("like_count")}}"""
    }
    on("GET", "/api/community-components") { call ->
        val category = call.query("category")
        val found = matching(components, call.query("q"), "title", "description").filter { category.isNullOrBlank() || it.getString("category") == category }
        JSONObject().put("items", page(found, call)).put("total", found.size).toString()
    }
    on("GET", "/api/likes/stats") {
        JSONArray(components.map {
            JSONObject().put("content_id", it.getString("id")).put("like_count", it.getInt("like_count")).put("is_liked", it.optBoolean("is_liked"))
        }).toString()
    }
    on("GET", "/api/community-skills") { call -> page(matching(skills, call.query("q"), "name", "description"), call).toString() }
    on("GET", "/api/user/public/slug/{slug}") { call ->
        val mika = call.params[0] == "mika"
        JSONObject().put("id", 2001).put("slug", call.params[0]).put("picture", "").put("is_company", mika)
            .put("company_name", if (mika) "Northwind Studio" else "").put("company_website", if (mika) "https://northwind.example.com" else "").toString()
    }
    on("GET", "/api/user/activity/prompt-daily/slug/{slug}") { call ->
        val days = call.query("days")?.toInt() ?: 182
        val seed = call.params[0].fold(7) { h, c -> (h * 31 + c.code) % 9973 }
        val today = LocalDate.now(ZoneOffset.UTC)
        val counts = JSONArray((days - 1 downTo 0).map { offset ->
            val date = today.minusDays(offset.toLong())
            val noise = (seed + offset * 37 + (offset * offset) % 11) % 13
            val weekend = date.dayOfWeek.value >= 6
            val count = if (weekend) (if (noise > 10) noise - 8 else 0) else if (noise < 4) 0 else noise * 2 - 5
            JSONObject().put("date", date.toString()).put("count", count)
        })
        JSONObject().put("days", days).put("counts", counts).toString()
    }
}

/** Stands in for a shared page, which the demo does not load. */
@Composable private fun DemoPreview(title: String, subtitle: String) {
    val c = MaterialTheme.colorScheme
    Column(Modifier.fillMaxSize().background(Brush.linearGradient(listOf(Color(0x337C5CFF), Color.Transparent, Color(0x2E00C2A8)))).padding(24.dp),
        horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(12.dp, Alignment.CenterVertically)) {
        Text("Demo preview", Modifier.background(c.surfaceContainer, CircleShape).padding(horizontal = 12.dp, vertical = 4.dp), style = MaterialTheme.typography.labelMedium)
        Text(title, style = MaterialTheme.typography.headlineMedium, textAlign = TextAlign.Center)
        Text(subtitle, style = MaterialTheme.typography.bodyMedium, color = c.onSurfaceVariant, textAlign = TextAlign.Center, maxLines = 3)
    }
}

private fun demoPosts(): MutableList<JSONObject> {
    fun post(id: Int, slug: String, title: String, summary: String, author: String, likes: Int, days: Long, userId: Int,
        tags: List<String>, projectId: String? = null, live: String? = null, liked: Boolean = false) = JSONObject()
        .put("id", id).put("slug", slug).put("title", title).put("summary", summary).put("status", "published")
        .put("author", JSONObject().put("slug", author).put("email", "$author@example.com")).put("user_id", userId)
        .put("project_id", projectId ?: "community-$slug").put("like_count", likes).put("is_liked", liked)
        .put("created_at", Instant.now().minusSeconds(days * 86_400).toString()).put("published_at", Instant.now().minusSeconds(days * 86_400).toString())
        .put("tags", JSONArray(tags)).apply { if (live != null) put("embed_url", live) }
    return mutableListOf(
        post(108, "bloom-florist", "Bloom Florist", "Online shop for a neighborhood florist with same-day delivery slots and a bouquet builder.",
            "alex", 42, 2, ME, listOf("shop", "stripe", "next.js"), "demo-1", "https://bloomflorist.example.com", true)
            .put("content", "Built in a weekend for my sister's shop.\n\n**What's inside**\n\n- Bouquet builder with live pricing\n- Same-day delivery slots that close automatically\n- Stripe checkout and order emails\n\nFeel free to look around the live app. Feedback welcome!"),
        post(107, "trailhead", "Trailhead", "Hiking route planner with offline maps, elevation profiles and shared trip plans.",
            "mika", 87, 4, 2001, listOf("maps", "outdoors"), live = "https://trailhead.example.com"),
        post(106, "ledgerly", "Ledgerly", "Invoicing dashboard for freelancers: recurring invoices, reminders and payouts.",
            "alex", 19, 9, ME, listOf("saas", "finance"), "demo-3", "https://ledgerly.example.com"),
        post(105, "studio-notes", "Studio Notes", "A shared practice journal for a music school. Teachers leave audio feedback on each entry.",
            "noor", 31, 12, 2002, listOf("education", "audio")),
        post(104, "pantry-pal", "Pantry Pal", "Scan receipts, track what's in the kitchen and get recipe ideas before food goes off.",
            "jonas", 64, 15, 2003, listOf("ai", "food")),
        post(103, "court-time", "Court Time", "Booking for a community tennis club with member credits and waitlists.",
            "sofia", 12, 21, 2004, listOf("booking")),
        post(102, "readwell", "Readwell", "Reading tracker for book clubs: schedules, spoiler-safe threads and a shared shelf.",
            "mika", 55, 30, 2001, listOf("social", "books")),
        post(101, "tiny-crm", "Tiny CRM", "A CRM small enough to understand: contacts, deals and a weekly digest email.",
            "jonas", 23, 44, 2003, listOf("saas", "crm")),
    )
}

private fun demoComponents(): List<JSONObject> {
    fun component(id: String, slug: String, title: String, description: String, category: String, likes: Int,
        dependencies: List<String> = emptyList(), liked: Boolean = false) = JSONObject()
        .put("id", id).put("slug", slug).put("title", title).put("description", description).put("category", category)
        .put("dependencies", JSONArray(dependencies)).put("like_count", likes).put("is_liked", liked)
    return listOf(
        component("c1", "animated-hero", "Animated Hero", "A centered marketing hero with animated headline words and two call-to-action buttons.", "hero", 18, listOf("lucide-react"), true),
        component("c2", "pricing-table", "Pricing Table", "Three-tier pricing with a monthly and yearly switch and a highlighted plan.", "pricing", 27),
        component("c3", "dotted-globe", "Wireframe Dotted Globe", "An interactive rotating canvas globe with dotted land masses and drag rotation.", "card", 41, listOf("d3")),
        component("c4", "command-palette", "Command Palette", "Keyboard-first command menu with fuzzy search, groups and recent items.", "navigation", 33, listOf("cmdk")),
        component("c5", "testimonial-marquee", "Testimonial Marquee", "Two rows of testimonial cards scrolling in opposite directions; pauses on hover.", "social-proof", 9),
        component("c6", "bento-grid", "Bento Grid", "A responsive feature grid with mixed tile sizes and subtle hover lighting.", "feature", 22, listOf("motion")),
    )
}

private fun demoSkills(): List<JSONObject> {
    fun skill(id: Int, slug: String, name: String, description: String, category: String, tags: List<String>, version: String,
        risk: String, login: String, publisher: String, path: String? = null) = JSONObject()
        .put("id", id).put("slug", slug).put("name", name).put("description", description).put("category", category)
        .put("source_tags", JSONArray(tags)).put("repo_url", "https://github.com/aiskillstore/marketplace").put("version", version)
        .put("risk_level", risk).put("publisher", JSONObject().put("login", login).put("name", publisher))
        .apply { if (path != null) put("source_path", path) }
    return listOf(
        skill(410, "frontend-design", "Frontend Design", "Guides AI agents to design and implement distinctive, production-ready pages, components and dashboards.",
            "design", listOf("frontend", "ui-design", "react", "css"), "0715a6e09ea8", "content_only", "yyh211", "YYH211", "skills/yyh211/frontend-design"),
        skill(409, "postgres-migrations", "Postgres Migrations", "Plans and writes safe, reversible schema migrations and checks them against production data sizes.",
            "database", listOf("postgres", "sql", "migrations"), "9be1f0c3a2d4", "scripts", "dbcraft", "DB Craft"),
        skill(408, "stripe-checkout", "Stripe Checkout", "Adds subscriptions and one-time payments with webhooks, customer portal and test-mode fixtures.",
            "payments", listOf("stripe", "billing"), "51c7de20bb10", "content_only", "paykit", "Paykit"),
        skill(407, "seo-audit", "SEO Audit", "Reviews metadata, headings, sitemaps and structured data, then proposes prioritized fixes.",
            "marketing", listOf("seo", "content"), "aa02c4e87f31", "content_only", "growthlab", "Growth Lab"),
        skill(406, "playwright-e2e", "Playwright E2E", "Writes and maintains end-to-end browser tests, including auth fixtures and visual checks.",
            "testing", listOf("testing", "playwright"), "c03b11d0e9af", "executes_code", "qa-tools", "QA Tools"),
    )
}
