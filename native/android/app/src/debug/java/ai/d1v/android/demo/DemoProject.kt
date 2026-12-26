package ai.d1v.android.demo

import ai.d1v.android.data.DotEnv
import java.time.Instant
import java.time.temporal.ChronoUnit
import org.json.JSONArray
import org.json.JSONObject

/**
 * The same made-up projects as the Apple demo, with their deployments, releases, variables and
 * domains. State is kept, so adding, editing and deleting behave as against the server.
 * `demo-4` has nothing yet, `demo-3`'s first release fails, `broken` answers with something unreadable.
 */
internal fun Demo.projectDemo() {
    fun ago(hours: Double) = Instant.now().minusSeconds((hours * 3600).toLong()).truncatedTo(ChronoUnit.SECONDS).toString()
    fun json(vararg pairs: Pair<String, Any?>) = JSONObject().apply { pairs.forEach { (k, v) -> put(k, v ?: JSONObject.NULL) } }
    fun array(items: Collection<Any>) = JSONArray().apply { items.forEach(::put) }

    fun project(id: String, name: String, summary: String, emoji: String, created: Double, updated: Double, vararg extra: Pair<String, Any?>) =
        json("id" to id, "project_name" to name, "project_description" to summary, "emoji" to emoji, "status" to "active",
            "created_at" to ago(created), "updated_at" to ago(updated), "repository_full_name" to "d1v-apps/" + name.lowercase().replace(' ', '-'),
            "repository_default_branch" to "main", "workspace_current_branch" to "dev", *extra)

    val projects = listOf(
        project("demo-1", "Bloom Florist", "Online shop for a neighborhood florist with same-day delivery slots.", "💐", 900.0, 0.4,
            "latest_preview_url" to "https://bloom-preview.d1v.app", "latest_prod_deployment_url" to "https://bloomflorist.example.com",
            "vercel_prod_domain" to "bloomflorist.example.com", "project_database_id" to 41, "project_pay_id" to "pay_demo", "analytics_id" to "site-demo-1"),
        project("demo-2", "Trailhead", "Hiking route planner with offline maps and elevation profiles.", "🥾", 600.0, 5.0,
            "latest_preview_url" to "https://trailhead-preview.d1v.app", "project_database_id" to 42),
        project("demo-3", "Ledgerly", "Invoicing dashboard for freelancers, with Stripe payouts.", "📒", 480.0, 26.0,
            "latest_prod_deployment_url" to "https://ledgerly.example.com", "vercel_prod_domain" to "ledgerly.example.com", "project_database_id" to 43),
        project("demo-4", "Studio Notes", "Shared practice journal for a music school.", "🎹", 300.0, 52.0),
        project("demo-5", "Pantry Pal", "Scan receipts, track what's in the kitchen, get recipe ideas.", "🥫", 200.0, 120.0).put("status", "creating"),
        project("demo-6", "Launch Countdown", "Landing page with a waitlist for a product launch.", "🚀", 1500.0, 700.0).put("status", "archived"),
    ).associateBy { it.getString("id") }.toMutableMap()

    fun empty(id: String) = id == "demo-4"
    fun live(id: String) = projects[id]?.has("vercel_prod_domain") == true

    projects.keys.toList().forEach { id ->
        on("GET", "/api/projects/$id") { projects[id]?.toString() ?: "null" }
        on("PUT", "/api/projects/$id") { call ->
            val body = JSONObject(call.body)
            val value = projects.getValue(id)
            listOf("project_name", "project_description", "emoji").forEach { if (body.has(it)) value.put(it, body.get(it)) }
            value.put("updated_at", ago(0.0)).toString()
        }
        on("DELETE", "/api/projects/$id") { projects.remove(id); "null" }
    }
    on("GET", "/api/projects/broken") { "<" }
    on("POST", "/api/projects/{id}/transfer") { call ->
        json("transfer_request" to json("status" to "pending", "target_email" to JSONObject(call.body).optString("target_email"))).toString()
    }
    on("GET", "/api/projects/{id}/integrations/storage-status") { call ->
        val on = call.params[0] in listOf("demo-1", "demo-3")
        json("enabled" to on, "provisioned" to on, "writable" to on).toString()
    }

    // Deployments

    fun deployment(id: String, status: String, environment: String, hours: Double, branch: String, sha: String, message: String,
        vercel: String? = null, url: String? = null, seconds: Int? = null, error: String? = null) =
        json("id" to id, "status" to status, "environment" to environment, "created_at" to ago(hours), "git_branch" to branch,
            "git_commit_sha" to sha, "git_commit_message" to message, "vercel_deployment_id" to vercel, "vercel_deployment_url" to url,
            "deployment_duration_seconds" to seconds, "error_message" to error)

    val histories = mutableMapOf<String, MutableList<JSONObject>>()
    fun history(id: String) = histories.getOrPut(id) {
        if (empty(id)) mutableListOf() else mutableListOf(
            deployment("dep-1", "success", "preview", 0.5, "dev", "c71e55d0b3f2", "Show same-day delivery slots on product page", "dpl_a1", "https://bloom-preview.d1v.app", 47),
            deployment("dep-2", "success", "production", 26.0, "main", "4b1d9e07aa21", "Fix total rounding for mixed bouquets", "dpl_b2", "https://bloomflorist.example.com", 52),
            deployment("dep-3", "failed", "preview", 27.0, "dev", "77aa01c2d9e3", "Try new bundle splitting config", "dpl_c3_failed", error = "Build failed: Cannot find module './slots'"),
            deployment("dep-4", "success", "preview", 49.0, "dev", "0a9e3f1c77d4", "Add order confirmation email", "dpl_d4", "https://bloom-preview.d1v.app", 44),
            deployment("dep-5", "cancelled", "preview", 120.0, "dev", "5d2f8e1b6c90", "Experiment with hero video"),
            deployment("dep-6", "success", "production", 300.0, "main", "e2d4c6a8b0f1", "Initial storefront from template", "dpl_e6", "https://bloomflorist.example.com", 61),
        )
    }
    on("GET", "/api/deployment/{id}/deployments") { call ->
        val list = history(call.params[0])
        json("deployments" to array(list), "total" to list.size).toString()
    }
    on("GET", "/api/deployment/logs/{id}") { call ->
        val failed = call.params[0].endsWith("failed")
        json("build_log" to if (failed) FAILED_LOG else BUILD_LOG, "from_cache" to false, "build_duration_seconds" to if (failed) 21 else 47).toString()
    }
    val polls = mutableMapOf<String, Int>()
    on("POST", "/api/deployment/{id}/preview") { call ->
        val id = call.params[0]
        polls[id] = 0
        history(id).add(0, deployment("dep-new", "building", "preview", 0.0, "dev", "9f3c2ab41d7e", "Add gift message field to checkout", "dpl_new"))
        json("success" to true, "message" to "Preview deployment accepted").toString()
    }
    on("GET", "/api/deployment/{id}/preview/status") { call ->
        val id = call.params[0]
        val poll = (polls[id] ?: 99) + 1
        polls[id] = poll
        if (poll <= 3) json("success" to false, "message" to if (poll == 1) "deployment state: QUEUED" else "deployment state: BUILDING").toString()
        else {
            history(id).firstOrNull()?.takeIf { it.optString("status") == "building" }
                ?.put("status", "success")?.put("vercel_deployment_url", "https://bloom-preview.d1v.app")
            json("success" to true, "message" to "deployment state: READY", "production_url" to "https://bloom-preview.d1v.app").toString()
        }
    }

    // Production release

    on("GET", "/api/deployment/{id}/release-preflight") { call ->
        val live = live(call.params[0])
        fun variable(key: String, description: String?, sensitive: Boolean, source: String, preview: String, configured: Boolean, action: String) =
            json("key" to key, "description" to description, "is_sensitive" to sensitive, "source" to source, "value_preview" to preview,
                "prod_configured" to configured, "recommended_action" to action)
        json("first_release" to !live, "mode" to "isolated",
            "database" to json("dev_status" to "ready", "prod_status" to if (live) "ready" else "not_created",
                "prod_project_name" to "bloom-florist-prod", "can_copy_development_data" to !live),
            "variables" to array(listOf(
                variable("STRIPE_SECRET_KEY", "Stripe API key for checkout", true, "user", "sk_***Nabc", live, "set_prod"),
                variable("RESEND_API_KEY", "Order confirmation emails", true, "platform", "re_***9xYz", false, "reuse_dev"),
                variable("PUBLIC_SITE_URL", null, false, "user", "htt***app", false, "set_prod"),
            ))).toString()
    }
    var ticks = 0
    var copies = false
    var first = true
    var fails = false
    fun release(): String {
        val phases = listOf("preflight", "provisioning_database", "validating_schema", "copying_development_data",
            "merging_code", "syncing_environment", "deploying", "verifying", "completed")
            .filter { (copies || it != "copying_development_data") && (first || it != "provisioning_database") }
        val failAt = phases.indexOf("validating_schema")
        // Ledgerly's first attempt stops at the schema check, until it is retried.
        if (fails && ticks >= failAt) return json("release_id" to "rel-demo", "status" to "failed", "phase" to "validating_schema",
            "error_code" to "schema_migration_required", "error_message" to "production schema is behind").toString()
        val done = ticks >= phases.lastIndex
        return json("release_id" to "rel-demo", "first_release" to first, "copy_development_data" to copies,
            "status" to if (done) "succeeded" else "running", "phase" to if (done) "completed" else phases[ticks],
            "production_url" to if (done) "https://bloomflorist.example.com" else null).toString()
    }
    on("POST", "/api/deployment/{id}/releases") { call ->
        ticks = 0; copies = JSONObject(call.body).optBoolean("copy_development_data"); first = !live(call.params[0]); fails = call.params[0] == "demo-3"; release()
    }
    on("GET", "/api/deployment/{id}/releases/{release}") { ticks += 1; release() }
    on("POST", "/api/deployment/{id}/releases/{release}/retry") { fails = false; release() }

    // Environment variables

    var nextId = 500
    fun variable(id: Int, key: String, value: String, description: String?, sensitive: Boolean, scope: String, hours: Double, managed: Boolean = false) =
        json("id" to id, "key" to key, "value" to value, "description" to description, "is_sensitive" to sensitive, "environment" to scope,
            "source" to if (managed) "platform" else "user", "is_locked" to managed, "updated_at" to ago(hours))
    val environments = mutableMapOf<String, MutableList<JSONObject>>()
    fun variables(id: String, scope: String) = environments.getOrPut("$id/$scope") {
        if (empty(id)) mutableListOf() else if (scope == "dev") mutableListOf(
            variable(1, "DATABASE_URL", "postgres://demo:demo@db.example.com/bloom_dev", "Connection string for the project database", true, "dev", 900.0, true),
            variable(2, "STRIPE_SECRET_KEY", "sk_demo_development_value", "Stripe API key for checkout", true, "dev", 120.0),
            variable(3, "RESEND_API_KEY", "re_demo_9xYz12345", "Order confirmation emails", true, "dev", 49.0),
            variable(4, "PUBLIC_SITE_URL", "https://bloom-preview.d1v.app", null, false, "dev", 48.0),
            variable(5, "DELIVERY_CUTOFF_HOUR", "14", "Last hour for same-day delivery", false, "dev", 5.0),
        ) else mutableListOf(
            variable(101, "DATABASE_URL", "postgres://demo:demo@db.example.com/bloom", "Connection string for the production database", true, "prod", 300.0, true),
            variable(102, "STRIPE_SECRET_KEY", "sk_demo_production_value", "Stripe API key for checkout", true, "prod", 300.0),
        )
    }
    fun scope(call: Demo.Call) = if (call.query("environment") == "prod") "prod" else "dev"
    fun preview(value: String) = if (value.length > 6) "${value.take(3)}***${value.takeLast(3)}" else "***"
    fun masked(v: JSONObject) = JSONObject(v.toString()).put("value_preview", preview(v.optString("value"))).put("value", "***")
    on("GET", "/api/projects/{id}/env-vars") { call ->
        val scope = scope(call)
        val list = variables(call.params[0], scope)
        val clear = call.query("show_values") == "true" && scope == "dev"
        array(list.map { if (clear) it else masked(it) }).toString()
    }
    on("POST", "/api/projects/{id}/env-vars") { call ->
        val body = JSONObject(call.body)
        val created = variable(nextId++, body.getString("key"), body.getString("value"), body.optString("description").ifEmpty { null },
            body.optBoolean("is_sensitive", true), scope(call), 0.0)
        variables(call.params[0], scope(call)).add(created)
        masked(created).toString()
    }
    on("PATCH", "/api/projects/{id}/env-vars/{variable}") { call ->
        val body = JSONObject(call.body)
        val found = variables(call.params[0], scope(call)).first { it.getInt("id").toString() == call.params[1] }
        listOf("value", "description", "is_sensitive").forEach { if (body.has(it)) found.put(it, body.get(it)) }
        masked(found).toString()
    }
    on("DELETE", "/api/projects/{id}/env-vars/{variable}") { call ->
        variables(call.params[0], scope(call)).removeAll { it.getInt("id").toString() == call.params[1] }
        json("message" to "deleted").toString()
    }
    on("GET", "/api/projects/{id}/env-vars/export") { call ->
        json("content" to variables(call.params[0], "dev").joinToString("\n", postfix = "\n") { "${it.getString("key")}=${it.getString("value")}" },
            "filename" to "${call.params[0]}.env").toString()
    }
    on("POST", "/api/projects/{id}/env-vars/batch-import") { call ->
        val body = JSONObject(call.body)
        val list = variables(call.params[0], scope(call))
        var created = 0; var updated = 0; var skipped = 0
        for ((key, value) in DotEnv.parse(body.getString("env_content"))) {
            val found = list.firstOrNull { it.getString("key") == key }
            when {
                found == null -> { list.add(variable(nextId++, key, value, null, true, scope(call), 0.0)); created++ }
                body.optBoolean("overwrite") -> { found.put("value", value); updated++ }
                else -> skipped++
            }
        }
        json("created" to created, "updated" to updated, "skipped" to skipped, "total" to created + updated + skipped).toString()
    }
    on("POST", "/api/projects/{id}/env-vars/sync-vercel") { json("dev_up_to_date" to true, "prod_up_to_date" to true).toString() }

    // Domains

    fun record(type: String, name: String, value: String) = json("type" to type, "domain" to name, "value" to value)
    val domains = mutableListOf(
        json("id" to 11, "domain" to "bloomflorist.example.com", "status" to "verified", "is_primary" to true,
            "verification" to array(listOf(record("A", "bloomflorist.example.com", "76.76.21.21")))),
        json("id" to 12, "domain" to "shop.bloomflorist.example.com", "status" to "pending_dns", "is_primary" to false,
            "error_message" to "DNS record not found yet",
            "verification" to array(listOf(record("CNAME", "shop.bloomflorist.example.com", "cname.d1v-dns.com"),
                record("TXT", "_verify.bloomflorist.example.com", "d1v-domain-verify=8c1f0e2a")))),
    )
    on("GET", "/api/deployment/{id}/domains") { call ->
        val id = call.params[0]
        json("platform_domain" to (projects[id]?.optString("project_name").orEmpty().lowercase().replace(' ', '-') + ".d1v.app"),
            "domains" to array(if (live(id)) domains else emptyList())).toString()
    }
    on("POST", "/api/deployment/{id}/domains") { call ->
        val name = JSONObject(call.body).getString("domain")
        val created = json("id" to nextId++, "domain" to name, "status" to "pending_dns", "is_primary" to false,
            "verification" to array(listOf(record("CNAME", name, "cname.d1v-dns.com"))))
        domains.add(created)
        created.toString()
    }
    on("POST", "/api/deployment/{id}/domains/{domain}/verify") { call ->
        domains.first { it.getInt("id").toString() == call.params[1] }.put("status", "verified").put("error_message", JSONObject.NULL).toString()
    }
    on("DELETE", "/api/deployment/{id}/domains/{domain}") { call -> domains.removeAll { it.getInt("id").toString() == call.params[1] }; "null" }
}

private val BUILD_LOG = """
    Cloning github.com/d1v-apps/bloom-florist (Branch: dev, Commit: c71e55d)
    Cloning completed: 412.000ms
    Restored build cache from previous deployment
    Running "vercel build"
    Detected Next.js version: 15.1.0
    Installing dependencies...
    added 3 packages in 2s
    Running "npm run build"
    > bloom-florist@0.1.0 build
    > next build
       ▲ Next.js 15.1.0
       Creating an optimized production build ...
     ✓ Compiled successfully
       Linting and checking validity of types ...
    warn  - ./app/routes/checkout.tsx:41:9  'unused' is assigned a value but never used.
       Collecting page data ...
     ✓ Generating static pages (12/12)
       Finalizing page optimization ...
    Build Completed in /vercel/output [39s]
    Deploying outputs...
    Deployment completed
""".trimIndent()

private val FAILED_LOG = """
    Cloning github.com/d1v-apps/bloom-florist (Branch: dev, Commit: 77aa01c)
    Running "vercel build"
    Installing dependencies...
    Running "npm run build"
    > next build
       Creating an optimized production build ...
    Failed to compile.
    ./app/routes/product.tsx
    Module not found: Error: Cannot find module './slots'
    > Build failed because of webpack errors
    Error: Command "npm run build" exited with 1
""".trimIndent()
