package ai.d1v.android.data

import kotlinx.coroutines.runBlocking
import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test
import java.io.IOException
import java.time.Instant
import java.time.LocalDate

class BillingTest {
    private fun membership(json: String) = BillingMembership.parse(JSONObject(json))

    @Test fun membershipWithLimits() {
        val m = membership("""{"plan":"build","source":"subscription","limits":{"max_projects":200,"workspace_seconds_per_month":180000,
            "workspace_profile":"standard","workspace_storage_gib":15},"usage":{"projects":6,"workspace_seconds":"64800"}}""")
        assertEquals(BillingPlan.Build, m.plan)
        assertEquals(0.36f, m.hoursFraction!!, 0.001f)
        assertEquals(0.03f, m.projectsFraction!!, 0.001f)
        assertFalse(m.unlimitedHours)
    }

    @Test fun unlimitedIsOnlyAnExplicitNull() {
        assertTrue(membership("""{"plan":"launch","limits":{"workspace_seconds_per_month":null}}""").unlimitedHours)
        val empty = membership("""{"plan":"enterprise"}""")
        assertEquals(BillingPlan.Free, empty.plan)
        assertFalse(empty.unlimitedHours)
        assertNull(empty.hoursFraction)
        assertNull(empty.projectsFraction)
        assertNull(empty.storageGib)
    }

    @Test fun balanceTotalFallsBackToTheSum() {
        assertEquals(16.7, BillingBalances.parse(JSONObject("""{"balance_expiring_usd":4.2,"balance_nonexpiring_usd":"12.5"}""")).total, 1e-9)
        assertEquals(9.0, BillingBalances.parse(JSONObject("""{"balance_expiring_usd":4,"total_balance_usd":9}""")).total, 1e-9)
    }

    private fun pack(name: String, price: Int, interval: String?, group: String = "") = BillingPackage.parse(JSONObject()
        .put("name", name).put("price", price).put("interval", interval).put("catalog_group", group))

    @Test fun packagesAreMatchedByPlanAndPeriod() {
        val list = listOf(pack("build-monthly", 1900, "month"), pack("build-yearly", 19000, "year"), pack("launch-annual", 49000, null), pack("topup", 100, null))
        assertEquals(1900L, list.offer(BillingPlan.Build, BillingPeriod.Monthly)!!.cents)
        assertEquals(17, list.yearlySaving(BillingPlan.Build))
        assertEquals(49000L, list.offer(BillingPlan.Launch, BillingPeriod.Yearly)!!.cents)
        assertNull(list.yearlySaving(BillingPlan.Launch))
        assertNull(list.last().plan)
        assertNull(list.offer(BillingPlan.Free, BillingPeriod.Monthly))
    }

    @Test fun planChanges() {
        fun change(target: BillingPlan, current: BillingPlan, period: BillingPeriod = BillingPeriod.Monthly, active: BillingPeriod? = BillingPeriod.Monthly) =
            BillingChange.of(target, period, current, active)
        assertEquals(BillingChange.Subscribe, change(BillingPlan.Build, BillingPlan.Free))
        assertEquals(BillingChange.Current, change(BillingPlan.Free, BillingPlan.Free))
        assertEquals(BillingChange.Upgrade, change(BillingPlan.Launch, BillingPlan.Build))
        assertEquals(BillingChange.Downgrade, change(BillingPlan.Build, BillingPlan.Launch))
        assertEquals(BillingChange.Current, change(BillingPlan.Build, BillingPlan.Build))
        assertEquals(BillingChange.SwitchPeriod, change(BillingPlan.Build, BillingPlan.Build, BillingPeriod.Yearly))
        assertEquals(BillingChange.Current, change(BillingPlan.Build, BillingPlan.Build, BillingPeriod.Yearly, null))
    }

    @Test fun ordersKnowTopUpsAndStorePurchases() {
        val orders = listOf(
            """{"id":-2,"order_type":"topup","package_price":2500,"plan_status":"PAID"}""",
            """{"id":3,"package_name":"build-yearly","package_interval":"year","customer_id":"apple_iap","plan_status":"cancelled"}""",
        ).map { BillingOrder.parse(JSONObject(it)) }
        val latest = orders.latestSubscription()!!
        assertEquals(BillingPlan.Build, latest.plan)
        assertEquals(BillingPeriod.Yearly, latest.period)
        assertTrue(latest.boughtInStore)
        assertEquals("paid", orders[0].status)
        assertEquals("USD", orders[0].currency)
    }

    @Test fun creditKinds() {
        fun kind(source: String) = BillingCredit.parse(JSONObject().put("source", source)).kind
        assertEquals(BillingCredit.Kind.Subscription, kind("subscription"))
        assertEquals(BillingCredit.Kind.TopUp, kind("topup"))
        assertEquals(BillingCredit.Kind.Gift, kind("signup_bonus"))
        assertEquals(BillingCredit.Kind.Refund, kind("subscription_refund"))
        assertEquals(BillingCredit.Kind.Other, kind("?"))
    }

    @Test fun usageFillsEmptyMonthsAcrossTheYear() {
        val usage = BillingUsage.parse(JSONObject("""{"projects":[
            {"project_id":"a","total_cost_usd":3,"monthly":[{"year":2025,"month":12,"total_cost_usd":1},{"year":2026,"month":2,"total_cost_usd":2},{"month":13}]},
            {"project_id":"b","total_cost_usd":0}]}"""))
        val totals = usage.monthlyTotals(3, LocalDate.of(2026, 2, 10))
        assertEquals(listOf(12, 1, 2), totals.map { it.month })
        assertEquals(listOf(1.0, 0.0, 2.0), totals.map { it.cost })
        assertEquals(listOf("a"), usage.ranked.map { it.id })
        assertTrue(BillingUsage.parse(JSONObject("{}")).projects.isEmpty())
    }

    @Test fun datesWithAndWithoutZone() {
        val noon = Instant.parse("2027-01-01T12:00:00Z")
        assertEquals(noon, billingDate("2027-01-01T12:00:00Z"))
        assertEquals(noon, billingDate("2027-01-01T20:00:00+08:00"))
        assertEquals(noon, billingDate("2027-01-01 12:00:00"))
        assertNull(billingDate("soon"))
        assertNull(billingDate(null))
    }

    @Test fun requestsAskForTheRightLists() = runBlocking {
        val http = FakeHttp { JSONArray() }
        BillingService(http).orders()
        assertEquals(mapOf("include_topups" to "true", "limit" to "50"), http.query)
        BillingService(http).packages()
        assertEquals(mapOf("public_only" to "true"), http.query)
        assertThrows(IOException::class.java) { runBlocking { BillingService(FakeHttp()).membership() } }
        Unit
    }
}
