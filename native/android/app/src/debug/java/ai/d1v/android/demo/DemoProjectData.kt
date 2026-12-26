package ai.d1v.android.demo

import java.time.Instant
import java.time.ZoneId
import java.time.ZonedDateTime
import java.time.format.DateTimeFormatter
import kotlin.math.ceil
import kotlin.math.cos
import kotlin.math.max
import kotlin.math.roundToInt
import kotlin.math.sin
import org.json.JSONArray
import org.json.JSONObject

private fun ago(hours: Double) = Instant.now().minusSeconds((hours * 3600).toLong()).toString().substringBefore('.').removeSuffix("Z") + "Z"
private fun obj(vararg pairs: Pair<String, Any?>) = JSONObject().apply { pairs.forEach { (k, v) -> put(k, v ?: JSONObject.NULL) } }
private fun arr(items: List<Any?>) = JSONArray().apply { items.forEach { put(it ?: JSONObject.NULL) } }
private fun arr(vararg items: Any?) = arr(items.toList())

private fun column(name: String, type: String, nullable: Boolean = false, default: String? = null) =
    obj("name" to name, "data_type" to type, "is_nullable" to nullable, "default" to default, "is_primary_key" to (name == "id"))

private val columns = mapOf(
    "customers" to listOf(column("id", "integer", default = "nextval('customers_id_seq')"), column("name", "text"), column("email", "text"),
        column("vip", "boolean", default = "false"), column("created_at", "timestamp with time zone", default = "now()")),
    "orders" to listOf(column("id", "integer", default = "nextval('orders_id_seq')"), column("customer_id", "integer"), column("total", "numeric"),
        column("status", "text", default = "'pending'"), column("gift_note", "text", nullable = true), column("placed_at", "timestamp with time zone", default = "now()")),
    "products" to listOf(column("id", "integer", default = "nextval('products_id_seq')"), column("name", "text"), column("price", "numeric"),
        column("in_stock", "boolean", default = "true"), column("tags", "jsonb", nullable = true)),
)

private fun seedRows(): Map<String, MutableList<JSONObject>> {
    val names = listOf("Mia Chen", "Oliver Brandt", "Sam Rivera", "Priya Kapoor", "Lena Fischer", "Noah Tanaka", "Ava Rossi", "Leo Martin")
    val customers = names.mapIndexed { i, name ->
        obj("id" to i + 1, "name" to name, "email" to name.lowercase().replace(" ", ".") + "@example.com", "vip" to (i % 3 == 0), "created_at" to ago(900.0 - i * 70))
    }
    val statuses = listOf("delivered", "delivered", "out_for_delivery", "pending", "cancelled")
    val notes = listOf("Happy birthday, Mum!", null, null, "Congratulations on the new home", null, "Thank you for everything")
    val orders = (0 until 120).map { i ->
        obj("id" to 1120 - i, "customer_id" to i % names.size + 1, "total" to (2800 + (i * 37) % 9500) / 100.0, "status" to statuses[i % statuses.size],
            "gift_note" to notes[i % notes.size], "placed_at" to ago(i * 3.5 + 1))
    }
    val products = listOf(
        obj("id" to 1, "name" to "Spring Mix Bouquet", "price" to 48, "in_stock" to true, "tags" to arr("seasonal", "bestseller")),
        obj("id" to 2, "name" to "White Peony Bundle", "price" to 64.5, "in_stock" to true, "tags" to arr("peony")),
        obj("id" to 3, "name" to "Dried Lavender Wreath", "price" to 39, "in_stock" to false, "tags" to null),
        obj("id" to 4, "name" to "Sunflower Dozen", "price" to 32, "in_stock" to true, "tags" to arr("summer")),
    )
    return mapOf("customers" to customers.toMutableList(), "orders" to orders.toMutableList(), "products" to products.toMutableList())
}

private fun file(id: String, name: String, size: Long, mime: String, visibility: String, hours: Double) =
    obj("id" to id, "name" to name, "size" to size, "mimeType" to mime, "visibility" to visibility, "createdAt" to ago(hours))

/** The data screens' half of the Apple demo: Bloom Florist has everything, Trailhead nothing yet. */
internal fun Demo.projectDataDemo() {
    fun project(id: String, name: String, summary: String, emoji: String, extra: Map<String, String> = emptyMap()) = obj(
        "id" to id, "project_name" to name, "project_description" to summary, "emoji" to emoji, "status" to "active",
        "repository_full_name" to "d1v-apps/" + name.lowercase().replace(" ", "-"), "repository_default_branch" to "main",
        "workspace_current_branch" to "dev",
    ).also { p -> extra.forEach { (k, v) -> p.put(k, v) } }
    val projects = mapOf(
        "demo-1" to project("demo-1", "Bloom Florist", "Online shop for a neighborhood florist with same-day delivery slots.", "💐",
            mapOf("project_database_id" to "41", "project_pay_id" to "pay_demo", "analytics_id" to "site-demo-1",
                "latest_preview_url" to "https://bloom-preview.d1v.app", "vercel_prod_domain" to "bloomflorist.example.com")),
        "demo-2" to project("demo-2", "Trailhead", "Hiking route planner with offline maps and elevation profiles.", "🥾").apply {
            remove("repository_full_name")
        },
    )
    projects.forEach { (id, value) -> on("GET", "/api/projects/$id") { value.toString() } }

    fun activate(id: String, key: String, value: String) = obj("project" to projects[id]?.apply { put(key, value) }, "message" to "ok").toString()
    on("POST", "/api/projects/{id}/integrations/activate-database") { activate(it.params[0], "project_database_id", "77") }
    on("POST", "/api/projects/{id}/integrations/activate-pay") { activate(it.params[0], "project_pay_id", "pay_${it.params[0]}") }
    on("POST", "/api/analytics/{id}/init") { call ->
        projects[call.params[0]]?.put("analytics_id", "site-${call.params[0]}")
        obj("analytics_id" to "site-${call.params[0]}", "message" to "ok").toString()
    }

    // Repository
    on("GET", "/api/github-ops/{id}/branches") { call ->
        if (call.params[0] == "demo-2") "[]" else arr(
            obj("name" to "main", "protected" to true, "commit" to obj("sha" to "4b1d9e07aa21")),
            obj("name" to "dev", "protected" to false, "commit" to obj("sha" to "9f3c2ab41d7e"))).toString()
    }
    val commits = listOf(
        listOf("9f3c2ab41d7e", "Add gift message field to checkout\n\nCustomers can attach a short note to their order. The note is printed on the delivery card.", "D1V", 0.4),
        listOf("c71e55d0b3f2", "Show same-day delivery slots on product page", "D1V", 5.0),
        listOf("4b1d9e07aa21", "Fix total rounding for mixed bouquets", "Avery", 26.0),
        listOf("0a9e3f1c77d4", "Add order confirmation email", "D1V", 49.0),
        listOf("e2d4c6a8b0f1", "Initial storefront from template", "D1V", 900.0),
    )
    on("GET", "/api/github-ops/{id}/commits") { call ->
        arr(commits.drop(if (call.query("branch") == "main") 2 else 0).map {
            obj("sha" to it[0], "message" to it[1], "author" to obj("name" to it[2], "date" to ago(it[3] as Double)), "stats" to null)
        }).toString()
    }
    on("GET", "/api/github-ops/{id}/commits/{sha}/diff") { call ->
        fun changed(name: String, status: String, additions: Int, deletions: Int, patch: String?) =
            obj("filename" to name, "status" to status, "additions" to additions, "deletions" to deletions).apply { if (patch != null) put("patch", patch) }
        obj("sha" to call.params[1], "message" to commits.firstOrNull { it[0] == call.params[1] }?.get(1).let { it ?: commits[0][1] },
            "stats" to obj("additions" to 23, "deletions" to 4, "total" to 27),
            "files" to arr(
                changed("app/routes/checkout.tsx", "modified", 14, 3, checkoutPatch),
                changed("app/db/schema.ts", "modified", 1, 0, schemaPatch),
                changed("app/components/GiftNote.tsx", "added", 8, 1, giftNotePatch),
                changed("public/images/card.png", "added", 0, 0, null),
            )).toString()
    }

    // Database
    val rows = seedRows()
    on("GET", "/api/projects/{id}/db/schema") {
        obj("default_schema" to "public", "tables" to arr(columns.map { (name, list) ->
            obj("schema" to "public", "name" to name, "kind" to "BASE TABLE", "columns" to arr(list), "primary_key" to arr("id"), "row_count" to rows.getValue(name).size)
        })).toString()
    }
    on("GET", "/api/projects/{id}/db/tables/{schema}/{table}/rows") { call ->
        val offset = call.query("offset")?.toInt() ?: 0
        arr(rows[call.params[2]].orEmpty().drop(offset).take(call.query("limit")?.toInt() ?: 50)).toString()
    }
    fun matches(row: JSONObject, where: JSONObject?) = where != null && where.length() > 0 &&
        where.keys().asSequence().all { row.opt(it)?.toString() == where.get(it).toString() }
    on("POST", "/api/projects/{id}/db/tables/{schema}/{table}/rows") { call ->
        val list = rows.getValue(call.params[2])
        val values = JSONObject(call.body).getJSONObject("values")
        if (!values.has("id")) values.put("id", (list.maxOfOrNull { it.optInt("id") } ?: 0) + 1)
        list.add(0, values)
        """{"affected":1}"""
    }
    on("PATCH", "/api/projects/{id}/db/tables/{schema}/{table}/rows") { call ->
        val body = JSONObject(call.body)
        val values = body.getJSONObject("values")
        val hit = rows.getValue(call.params[2]).filter { matches(it, body.optJSONObject("where")) }
        hit.forEach { row -> values.keys().forEach { row.put(it, values.get(it)) } }
        obj("affected" to hit.size).toString()
    }
    on("POST", "/api/projects/{id}/db/tables/{schema}/{table}/rows/delete") { call ->
        val where = JSONObject(call.body).optJSONObject("where")
        val removed = rows.getValue(call.params[2]).removeAll { matches(it, where) }
        obj("affected" to if (removed) 1 else 0).toString()
    }
    on("GET", "/api/projects/{id}/db/branches") { call ->
        val main = obj("id" to "br-main", "name" to "main", "parent_id" to null, "primary" to true)
        if (call.query("environment") == "prod") arr(main).toString()
        else arr(main, obj("id" to "br-dev", "name" to "dev", "parent_id" to "br-main", "primary" to false)).toString()
    }
    on("GET", "/api/projects/db/neon-usage") {
        obj("granularity" to "daily", "projects" to arr(obj("project_id" to "demo-1", "status" to "active",
            "totals" to obj("compute_unit_seconds" to 15_480, "public_network_transfer_bytes" to 268_435_456, "private_network_transfer_bytes" to 0)))).toString()
    }

    // Analytics
    on("GET", "/api/analytics/data/{id}/website/active") { """{"visitors":9}""" }
    on("GET", "/api/analytics/data/{id}/pageviews") { call ->
        val hourly = call.query("unit") == "hour"
        val zone = ZoneId.of(call.query("timezone") ?: "UTC")
        val format = DateTimeFormatter.ofPattern(if (hourly) "yyyy-MM-dd HH:00:00" else "yyyy-MM-dd 00:00:00")
        val end = call.query("endAt")!!.toLong()
        val step = if (hourly) 3_600_000L else 86_400_000L
        var time = call.query("startAt")!!.toLong() + step
        var index = 0
        val views = JSONArray()
        val sessions = JSONArray()
        // A weekly rhythm with a gentle upward trend; the same input always gives the same curve.
        while (time <= end + 1000) {
            val x = format.format(ZonedDateTime.ofInstant(Instant.ofEpochMilli(time), zone))
            val wave = 1 + 0.45 * sin(index * if (hourly) 0.55 else 0.9) + 0.25 * cos(index * 0.37)
            val base = (if (hourly) 34.0 else 410.0) * wave * (1 + index * if (hourly) 0.01 else 0.012)
            views.put(obj("x" to x, "y" to max(3, base.roundToInt())))
            sessions.put(obj("x" to x, "y" to max(1, (base * 0.38).roundToInt())))
            index++
            time += step
        }
        obj("pageviews" to views, "sessions" to sessions).toString()
    }
    on("GET", "/api/analytics/data/{id}/metrics") { call ->
        val scale = max(1.0, (call.query("endAt")!!.toLong() - call.query("startAt")!!.toLong()) / 86_400_000.0)
        val data = when (call.query("type")) {
            "referrer" -> listOf("google.com" to 118, "instagram.com" to 76, "" to 61, "pinterest.com" to 33, "maps.apple.com" to 21, "chatgpt.com" to 12)
            "country" -> listOf("US" to 164, "GB" to 58, "DE" to 41, "CN" to 37, "JP" to 22, "BR" to 14)
            else -> listOf("/" to 182, "/bouquets" to 131, "/bouquets/spring-mix" to 74, "/delivery" to 52, "/checkout" to 39, "/about" to 18)
        }
        arr(data.map { obj("x" to it.first, "y" to ceil(it.second * scale / 7).toInt()) }).toString()
    }

    // Storage
    val enabled = mutableSetOf("demo-1")
    val files = mutableListOf(
        file("file_1", "spring-mix-hero.jpg", 1_842_113, "image/jpeg", "public", 3.0),
        file("file_2", "peony-bundle.jpg", 1_204_887, "image/jpeg", "public", 30.0),
        file("file_3", "care-guide.pdf", 412_004, "application/pdf", "public", 75.0),
        file("file_4", "wholesale-prices-2026.csv", 18_322, "text/csv", "private", 200.0),
        file("file_5", "shop-tour.mp4", 38_402_551, "video/mp4", "public", 410.0),
    )
    on("GET", "/api/projects/{id}/integrations/storage-status") { call ->
        val on = call.params[0] in enabled
        obj("enabled" to on, "provisioned" to on, "writable" to on, "issues" to arr(),
            "usage" to if (on) obj("storedBytes" to 48_234_112, "downloadBytes" to 312_475_648, "writeOps" to 214, "readOps" to 9_840) else null).toString()
    }
    on("GET", "/api/projects/{id}/integrations/storage-files") { call -> obj("files" to arr(if (call.params[0] in enabled) files else emptyList<Any>())).toString() }
    on("POST", "/api/projects/{id}/integrations/ensure") { call -> enabled += call.params[0]; """{"errors":[]}""" }
    on("DELETE", "/api/projects/{id}/integrations/storage-files/{file}") { call -> files.removeAll { it.getString("id") == call.params[1] }; """{"deleted":true}""" }

    // Payments
    on("GET", "/api/projects/{id}/pay/products") {
        fun product(id: String, name: String, summary: String?, active: Boolean, amount: String, interval: String?) = obj("id" to id, "name" to name,
            "description" to summary, "active" to active, "prices" to arr(obj("amount" to amount, "currency" to "usd", "interval" to interval, "active" to true)))
        arr(product("prod_1", "Spring Mix Bouquet", "Seasonal stems, hand tied.", true, "48.00", null),
            product("prod_2", "Weekly Flower Subscription", "A fresh bouquet every Friday.", true, "39.00", "week"),
            product("prod_3", "Wedding Consultation", null, false, "120.00", null)).toString()
    }
    on("GET", "/api/projects/{id}/pay/transactions") {
        fun paid(i: Int, amount: String, status: String, email: String, product: String, hours: Double) = obj("id" to "txn_$i", "amount" to amount,
            "currency" to "usd", "status" to status, "customerEmail" to email, "product" to obj("name" to product), "createdAt" to ago(hours))
        arr(paid(0, "48.00", "succeeded", "mia.chen@example.com", "Spring Mix Bouquet", 2.0),
            paid(1, "39.00", "succeeded", "oliver.b@example.com", "Weekly Flower Subscription", 9.0),
            paid(2, "48.00", "pending", "sam@example.com", "Spring Mix Bouquet", 20.0),
            paid(3, "120.00", "failed", "priya.k@example.com", "Wedding Consultation", 31.0),
            paid(4, "39.00", "succeeded", "lena@example.com", "Weekly Flower Subscription", 54.0)).toString()
    }
    on("GET", "/api/projects/{id}/pay/dashboard/metrics") { """{"totalRevenue":1846.5,"activeUsers":37,"totalProducts":3,"pendingWithdrawals":420}""" }
    on("GET", "/api/projects/{id}/pay/dashboard/revenue") {
        val today = java.time.LocalDate.now(java.time.ZoneOffset.UTC)
        arr((0 until 30).map { day ->
            val revenue = max(0.0, 62 + 48 * sin(day * 0.8) + if (day % 7 == 5) 90 else 0)
            obj("date" to today.minusDays(29L - day).toString(), "revenue" to revenue.roundToInt())
        }).toString()
    }
}

private val checkoutPatch = """
@@ -38,9 +38,20 @@ export default function Checkout() {
   const [slot, setSlot] = useState<string | null>(null);
-  const unused = 1;
+  const [giftNote, setGiftNote] = useState("");

   return (
     <Form method="post" className="checkout">
       <DeliverySlots value={slot} onChange={setSlot} />
+      <GiftNote
+        value={giftNote}
+        maxLength={140}
+        onChange={setGiftNote}
+      />
+      <input type="hidden" name="giftNote" value={giftNote} />
-      <button type="submit">Pay</button>
+      <button type="submit" disabled={!slot}>
+        Pay {formatMoney(total)}
+      </button>
     </Form>
   );
""".trim('\n')

private val schemaPatch = """
@@ -21,6 +21,7 @@ export const orders = pgTable("orders", {
   total: numeric("total").notNull(),
   status: text("status").notNull().default("pending"),
+  giftNote: text("gift_note"),
   placedAt: timestamp("placed_at", { withTimezone: true }).notNull().defaultNow(),
 });
""".trim('\n')

private val giftNotePatch = """
@@ -0,0 +1,8 @@
+export function GiftNote({ value, maxLength, onChange }: Props) {
+  return (
+    <label className="gift-note">
+      Add a note for the card
+      <textarea value={value} maxLength={maxLength} onChange={(e) => onChange(e.target.value)} />
+    </label>
+  );
+}
""".trim('\n')
