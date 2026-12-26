package ai.d1v.android.demo

import org.json.JSONArray
import org.json.JSONObject
import java.time.Instant
import java.time.temporal.ChronoUnit

private fun ago(hours: Long) = Instant.now().minus(hours, ChronoUnit.HOURS).toString()
private fun list(vararg items: String) = items.joinToString(",", "[", "]")

internal fun Demo.accountDemo() {
    val profile = JSONObject("""{"id":1,"nickname":"Alex Chen","slug":"alex","email":"alex@example.com","picture":"",
        "invite_code":"ALEX24","referral_code":"D1VLAB","company_name":"Bloom Studio","company_website":"https://bloom.example.com","industry":"Retail"}""")
    on("GET", "/api/user/info") { profile.toString() }
    on("GET", "/api/organizations/context/current") { """{"organizations":[{"id":7,"name":"Studio team","slug":"studio"}]}""" }

    on("PUT", "/api/user/info") { call -> JSONObject(call.body).let { b -> b.keys().forEach { profile.put(it, b.get(it)) } }; "null" }
    on("POST", "/api/upload/pic") { "\"https://cdn.example.com/avatar.jpg\"" }
    listOf("/api/user/email/change/send", "/api/user/email/change/confirm", "/api/user/bind-email/send", "/api/user/bind-email/confirm",
        "/api/user/password/set", "/api/user/account/delete/send", "/api/user/invitation/accept").forEach { path -> on("POST", path) { "null" } }
    on("DELETE", "/api/user/account") { """{"deleted":true}""" }

    val keys = JSONArray(list(
        """{"id":12,"name":"MacBook CLI","key_prefix":"d1v_sk_9f2c","created_at":"${ago(960)}","last_used_at":"${ago(2)}","revoked_at":null,"origin":"user"}""",
        """{"id":9,"name":"CI deploy","key_prefix":"d1v_sk_41ab","created_at":"${ago(2880)}","last_used_at":"${ago(72)}","revoked_at":null,"origin":"user"}""",
        """{"id":7,"name":"Claude Code","key_prefix":"d1v_sk_c07e","created_at":"${ago(4800)}","last_used_at":null,"revoked_at":null,"origin":"oauth","origin_app_name":"Claude Code"}""",
    ))
    var keyId = 100
    on("GET", "/api/user/api-keys") { keys.toString() }
    on("POST", "/api/user/api-keys") { call ->
        val item = JSONObject().put("id", ++keyId).put("name", JSONObject(call.body).optString("name")).put("key_prefix", "d1v_sk_65d")
            .put("created_at", ago(0))
        keys.put(item)
        JSONObject().put("api_key", "d1v_sk_65d_demo0000000000000000000000000000").put("item", item).toString()
    }
    on("DELETE", "/api/user/api-keys/{id}") { "null" }
    on("DELETE", "/api/user/api-keys/{id}/permanent") { call ->
        (keys.length() - 1 downTo 0).forEach { if (keys.getJSONObject(it).optString("id") == call.params[0]) keys.remove(it) }
        """{"deleted":true}"""
    }

    var connected = true
    on("GET", "/api/github-app/status") {
        """{"configured":true,"connected":$connected,"token_valid":$connected,"github_login":${if (connected) "\"alex-dev\"" else "null"}}"""
    }
    on("GET", "/api/github-app/connect-url") { """{"url":"https://github.com/apps/d1v-demo/installations/new"}""" }
    on("DELETE", "/api/github-app/disconnect") { connected = false; """{"deleted":true}""" }

    on("GET", "/api/user/invitations") {
        list("""{"id":2101,"slug":"mina","email":"mina@example.com"}""", """{"id":2102,"slug":"jonas-k","email":"jonas@example.com"}""",
            """{"id":2103,"email":"priya@example.com"}""")
    }

    var cancelled = false
    on("GET", "/api/user/membership") {
        """{"is_member":true,"plan":"build","source":"subscription","expires_at":"2027-01-01T12:00:00Z","enforced":true,
            "limits":{"max_projects":200,"workspace_seconds_per_month":180000,"workspace_profile":"standard","workspace_storage_gib":15,"max_cloud_computers":3},
            "usage":{"projects":6,"workspace_seconds":64800,"period_start":"2026-12-01T12:00:00Z","period_end":"2027-01-01T12:00:00Z"}}"""
    }
    on("GET", "/api/wallet/balances") {
        """{"balance_expiring_usd":4.2,"balance_expiring_expires_at":"2027-01-01T12:00:00Z","balance_nonexpiring_usd":12.5,"total_balance_usd":16.7}"""
    }
    on("GET", "/api/package_info/package_info") {
        list(
            """{"id":20,"name":"build-monthly","price":1900,"credit_cents":1900,"interval":"month","interval_count":1,"catalog_group":"build"}""",
            """{"id":21,"name":"build-yearly","price":19000,"credit_cents":22800,"interval":"year","interval_count":1,"catalog_group":"build"}""",
            """{"id":22,"name":"launch-monthly","price":4900,"credit_cents":4900,"interval":"month","interval_count":1,"catalog_group":"launch"}""",
            """{"id":23,"name":"launch-yearly","price":49000,"credit_cents":58800,"interval":"year","interval_count":1,"catalog_group":"launch"}""",
        )
    }
    on("GET", "/api/wallet/credit-issuances") {
        list(
            """{"id":5,"amount_usd":19,"bucket":"expiring","source":"subscription","issued_at":"${ago(192)}","expires_at":"2027-01-01T12:00:00Z"}""",
            """{"id":4,"amount_usd":5,"bucket":"nonexpiring","source":"admin_grant","issued_at":"${ago(504)}","expires_at":null}""",
            """{"id":3,"amount_usd":19,"bucket":"expiring","source":"subscription","issued_at":"${ago(912)}","expires_at":"${ago(192)}"}""",
            """{"id":2,"amount_usd":25,"bucket":"nonexpiring","source":"topup","issued_at":"${ago(1440)}","expires_at":null}""",
            """{"id":1,"amount_usd":2,"bucket":"nonexpiring","source":"signup_bonus","issued_at":"${ago(2208)}","expires_at":null}""",
        )
    }
    on("GET", "/api/package_order/my-orders") {
        fun plan(id: Int, hours: Long, status: String) = """{"id":$id,"package_name":"build-monthly","package_price":1900,"package_currency":"usd",
            "package_interval":"month","order_type":"package","plan_status":"$status","customer_id":"cus_demo","created_at":"${ago(hours)}"}"""
        list(plan(31, 192, if (cancelled) "cancelled" else "paid"), plan(27, 912, "paid"),
            """{"id":-2,"package_name":"Top-up","package_price":2500,"package_currency":"usd","package_interval":null,"order_type":"topup","plan_status":"paid","created_at":"${ago(1440)}"}""")
    }
    on("POST", "/api/package_order/cancel-plan") { cancelled = true; """{"plan_status":"cancelled"}""" }
    on("POST", "/api/package_order/resume-plan") { cancelled = false; """{"plan_status":"paid"}""" }

    on("GET", "/api/billing/usage") { call ->
        val months = call.query("months")?.toIntOrNull()?.coerceIn(1, 36) ?: 12
        val now = java.time.LocalDate.now()
        fun project(id: String, name: String, scale: Double, archived: Boolean = false): String {
            val rows = (minOf(months, 7) - 1 downTo 0).map { back ->
                val date = now.minusMonths(back.toLong())
                val cost = Math.round(scale * (0.55 + 0.45 * Math.abs(Math.sin((date.year * 12 + date.monthValue - 1) * 1.3 + scale))) * 100) / 100.0
                JSONObject().put("year", date.year).put("month", date.monthValue).put("total_cost_usd", cost)
                    .put("total_input_tokens", (cost * 310_000).toLong()).put("total_output_tokens", (cost * 42_000).toLong())
            }
            fun sum(key: String) = rows.sumOf { it.getDouble(key) }
            return JSONObject().put("project_id", id).put("project_name", name).put("archived", archived).put("monthly", JSONArray(rows))
                .put("total_cost_usd", Math.round(sum("total_cost_usd") * 100) / 100.0)
                .put("total_input_tokens", sum("total_input_tokens").toLong()).put("total_output_tokens", sum("total_output_tokens").toLong()).toString()
        }
        """{"currency":"USD","projects":${list(project("demo-1", "Bloom Florist", 6.4), project("demo-2", "Trailhead", 3.1),
            project("demo-3", "Ledgerly", 1.7), project("demo-6", "Launch Countdown", 0.4, true))}}"""
    }
}
