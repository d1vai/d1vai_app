package ai.d1v.android.data

import org.json.JSONArray
import org.json.JSONObject
import java.io.IOException
import java.time.Instant
import java.time.LocalDate
import java.time.LocalDateTime
import java.time.OffsetDateTime
import java.time.ZoneOffset
import kotlin.math.roundToInt

/** The server sends ISO 8601 with or without a zone; a time without one is UTC. */
internal fun billingDate(value: String?): Instant? {
    val s = value?.trim()?.replace(' ', 'T').orEmpty()
    if (s.isEmpty()) return null
    return runCatching { OffsetDateTime.parse(s).toInstant() }
        .recoverCatching { LocalDateTime.parse(s).toInstant(ZoneOffset.UTC) }
        .recoverCatching { LocalDate.parse(s).atStartOfDay().toInstant(ZoneOffset.UTC) }
        .getOrNull()
}

enum class BillingPlan(val displayName: String) {
    Free("Free"), Build("Build"), Launch("Launch");
    companion object {
        fun of(raw: String?) = entries.firstOrNull { it.name.equals(raw?.trim(), true) }
    }
}

enum class BillingPeriod(val months: Int) { Monthly(1), Yearly(12) }

/** What each plan includes, as on the other apps. The live limits come from the membership. */
data class BillingFeatures(
    val projects: Int, val computers: Int, val hours: Int?, val limitedTime: Boolean, val profile: String, val storageGib: Int,
)

val BillingPlan.features: BillingFeatures get() = when (this) {
    BillingPlan.Free -> BillingFeatures(10, 1, 3, true, "basic", 5)
    BillingPlan.Build -> BillingFeatures(200, 3, 50, true, "standard", 15)
    BillingPlan.Launch -> BillingFeatures(2000, 10, null, false, "performance", 50)
}

data class BillingMembership(
    val plan: BillingPlan,
    /** `free`, `subscription` or `grant`. */
    val source: String,
    val expiresAt: String?,
    val maxProjects: Long?,
    /** Null together with [unlimitedHours] false means the server did not say. */
    val secondsLimit: Long?, val unlimitedHours: Boolean,
    val profile: String, val storageGib: Long?,
    val projects: Long, val seconds: Long, val periodEnd: String?,
) {
    val projectsFraction: Float? get() = maxProjects?.takeIf { it > 0 }?.let { (projects.toFloat() / it).coerceIn(0f, 1f) }
    val hoursFraction: Float? get() = secondsLimit?.let { if (it <= 0) 1f else (seconds.toFloat() / it).coerceIn(0f, 1f) }

    companion object {
        fun parse(o: JSONObject): BillingMembership {
            val limits = o.optJSONObject("limits") ?: JSONObject()
            val usage = o.optJSONObject("usage") ?: JSONObject()
            return BillingMembership(
                BillingPlan.of(o.string("plan")) ?: BillingPlan.Free, o.string("source") ?: "free", o.string("expires_at"),
                limits.lenientLong("max_projects"), limits.lenientLong("workspace_seconds_per_month"),
                limits.has("workspace_seconds_per_month") && limits.isNull("workspace_seconds_per_month"),
                limits.string("workspace_profile").orEmpty(), limits.lenientLong("workspace_storage_gib"),
                usage.lenientLong("projects") ?: 0, usage.lenientLong("workspace_seconds") ?: 0, usage.string("period_end"),
            )
        }
    }
}

data class BillingBalances(val expiring: Double, val expiringAt: String?, val permanent: Double, val total: Double) {
    companion object {
        fun parse(o: JSONObject): BillingBalances {
            val expiring = o.lenientDouble("balance_expiring_usd") ?: 0.0
            val permanent = o.lenientDouble("balance_nonexpiring_usd") ?: 0.0
            return BillingBalances(expiring, o.string("balance_expiring_expires_at"), permanent,
                o.lenientDouble("total_balance_usd") ?: (expiring + permanent))
        }
    }
}

data class BillingPackage(val name: String, val cents: Long, val creditCents: Long, val plan: BillingPlan?, val period: BillingPeriod?) {
    companion object {
        fun parse(o: JSONObject): BillingPackage {
            val name = o.string("name").orEmpty()
            val group = o.string("catalog_group").orEmpty()
            val plan = (BillingPlan.of(group) ?: BillingPlan.of(name.substringBefore('-')))?.takeIf { it != BillingPlan.Free }
            val period = when (o.string("interval")?.lowercase()) {
                "month" -> if ((o.lenientLong("interval_count") ?: 1) >= 12) BillingPeriod.Yearly else BillingPeriod.Monthly
                "year" -> BillingPeriod.Yearly
                else -> name.lowercase().let {
                    if (it.endsWith("yearly") || it.endsWith("annual")) BillingPeriod.Yearly
                    else if (it.endsWith("monthly")) BillingPeriod.Monthly else null
                }
            }
            return BillingPackage(name, o.lenientLong("price") ?: 0, o.lenientLong("credit_cents") ?: 0, plan, period)
        }
    }
}

internal fun List<BillingPackage>.offer(plan: BillingPlan, period: BillingPeriod) =
    firstOrNull { it.plan == plan && it.period == period && it.cents > 0 }

/** Whole percent saved by paying yearly instead of twelve months. */
internal fun List<BillingPackage>.yearlySaving(plan: BillingPlan): Int? {
    val full = (offer(plan, BillingPeriod.Monthly)?.cents ?: return null) * 12
    val yearly = offer(plan, BillingPeriod.Yearly)?.cents ?: return null
    if (full <= 0 || yearly >= full) return null
    return ((full - yearly) * 100.0 / full).roundToInt().takeIf { it > 0 }
}

/** What choosing an offer does compared with the plan the user has. */
enum class BillingChange {
    Subscribe, Upgrade, Downgrade, SwitchPeriod, Current;
    companion object {
        fun of(target: BillingPlan, period: BillingPeriod, current: BillingPlan, currentPeriod: BillingPeriod?): BillingChange = when {
            current == BillingPlan.Free -> if (target == BillingPlan.Free) Current else Subscribe
            target.ordinal > current.ordinal -> Upgrade
            target.ordinal < current.ordinal -> Downgrade
            currentPeriod == null || currentPeriod == period -> Current
            else -> SwitchPeriod
        }
    }
}

data class BillingCredit(val id: Long, val amount: Double, val bucket: String, val source: String, val issuedAt: String?, val expiresAt: String?) {
    enum class Kind { Subscription, TopUp, Gift, Refund, Other }
    val expiring: Boolean get() = bucket.equals("expiring", true)
    val kind: Kind get() = source.lowercase().let { s ->
        when {
            "refund" in s -> Kind.Refund
            s.startsWith("topup") || "top-up" in s -> Kind.TopUp
            "subscription" in s || "package" in s || "renew" in s -> Kind.Subscription
            listOf("grant", "gift", "admin", "promo", "invite", "signup", "bonus").any { it in s } -> Kind.Gift
            else -> Kind.Other
        }
    }
    companion object {
        fun parse(o: JSONObject) = BillingCredit(o.lenientLong("id") ?: 0, o.lenientDouble("amount_usd") ?: 0.0,
            o.string("bucket").orEmpty(), o.string("source").orEmpty(), o.string("issued_at"), o.string("expires_at"))
    }
}

data class BillingOrder(
    val id: Long, val packageName: String, val cents: Long, val currency: String, val interval: String,
    val topUp: Boolean, val status: String, val createdAt: String?, val boughtInStore: Boolean,
) {
    val plan: BillingPlan? get() = BillingPlan.of(packageName.substringBefore('-'))
    val period: BillingPeriod? get() = when (interval.lowercase()) {
        "year" -> BillingPeriod.Yearly; "month" -> BillingPeriod.Monthly; else -> null
    }
    companion object {
        fun parse(o: JSONObject) = BillingOrder(
            o.lenientLong("id") ?: 0, o.string("package_name").orEmpty(), o.lenientLong("package_price") ?: 0,
            (o.string("package_currency") ?: "usd").uppercase(), o.string("package_interval").orEmpty(),
            o.string("order_type").equals("topup", true), o.string("plan_status").orEmpty().lowercase(), o.string("created_at"),
            // Plans bought inside a phone's store cannot be changed through web checkout.
            o.string("customer_id") == "apple_iap",
        )
    }
}

/** The newest subscription order, which decides whether renewal can be stopped or resumed. */
internal fun List<BillingOrder>.latestSubscription() = firstOrNull { !it.topUp }

data class BillingMonth(val year: Int, val month: Int, val cost: Double) {
    val key get() = year * 12 + month - 1
}
data class BillingProjectUsage(
    val id: String, val name: String, val archived: Boolean, val months: List<BillingMonth>,
    val cost: Double, val tokensIn: Long, val tokensOut: Long,
)

data class BillingUsage(val projects: List<BillingProjectUsage>) {
    val cost get() = projects.sumOf { it.cost }
    val tokensIn get() = projects.sumOf { it.tokensIn }
    val tokensOut get() = projects.sumOf { it.tokensOut }
    /** Projects with any use, most expensive first. */
    val ranked get() = projects.filter { it.cost > 0 || it.tokensIn > 0 }.sortedByDescending { it.cost }

    /** Cost per month over all projects, oldest first, with empty months filled in. */
    fun monthlyTotals(count: Int, now: LocalDate = LocalDate.now(ZoneOffset.UTC)): List<BillingMonth> {
        val sums = projects.flatMap { it.months }.groupBy { it.key }.mapValues { (_, v) -> v.sumOf { it.cost } }
        val current = now.year * 12 + now.monthValue - 1
        return (count - 1 downTo 0).map { back ->
            val key = current - back
            BillingMonth(key / 12, key % 12 + 1, sums[key] ?: 0.0)
        }
    }

    companion object {
        fun parse(o: JSONObject) = BillingUsage(o.optJSONArray("projects")?.items().orEmpty().map { p ->
            BillingProjectUsage(
                p.string("project_id").orEmpty(), p.string("project_name").orEmpty(), p.lenientBool("archived") ?: false,
                p.optJSONArray("monthly")?.items().orEmpty().mapNotNull { m ->
                    val year = m.lenientLong("year")?.toInt() ?: return@mapNotNull null
                    val month = m.lenientLong("month")?.toInt()?.takeIf { it in 1..12 } ?: return@mapNotNull null
                    BillingMonth(year, month, m.lenientDouble("total_cost_usd") ?: 0.0)
                },
                p.lenientDouble("total_cost_usd") ?: 0.0, p.lenientLong("total_input_tokens") ?: 0, p.lenientLong("total_output_tokens") ?: 0,
            )
        })
    }
}

/** Plan, wallet, orders and usage. Buying happens on the website, so there is no checkout call here. */
internal class BillingService(private val api: AccountHttp) {
    private suspend fun obj(path: String, query: Map<String, String> = emptyMap()) =
        api.call("GET", path, query) as? JSONObject ?: throw IOException("Expected an object")
    private suspend fun list(path: String, query: Map<String, String> = emptyMap()) =
        (api.call("GET", path, query) as? JSONArray)?.items() ?: throw IOException("Expected a list")

    suspend fun membership() = BillingMembership.parse(obj("/api/user/membership"))
    suspend fun balances() = BillingBalances.parse(obj("/api/wallet/balances"))
    suspend fun packages() = list("/api/package_info/package_info", mapOf("public_only" to "true")).map(BillingPackage::parse)
    suspend fun credits() = list("/api/wallet/credit-issuances", mapOf("limit" to "50")).map(BillingCredit::parse)
    suspend fun orders() = list("/api/package_order/my-orders", mapOf("include_topups" to "true", "limit" to "50")).map(BillingOrder::parse)
    suspend fun usage(months: Int) = BillingUsage.parse(obj("/api/billing/usage", mapOf("months" to months.toString())))
    suspend fun cancelPlan() { api.call("POST", "/api/package_order/cancel-plan") }
    suspend fun resumePlan() { api.call("POST", "/api/package_order/resume-plan") }
}
