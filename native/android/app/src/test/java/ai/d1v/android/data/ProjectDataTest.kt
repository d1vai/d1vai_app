package ai.d1v.android.data

import java.time.Instant
import java.time.ZoneId
import kotlinx.coroutines.runBlocking
import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test

class ProjectDataTest {
    private class Fake(val replies: Map<String, Any?>) : AccountHttp {
        data class Sent(val method: String, val path: String, val query: Map<String, String>, val body: Any?)
        val sent = mutableListOf<Sent>()
        override suspend fun call(method: String, path: String, query: Map<String, String>, body: Any?): Any? {
            synchronized(sent) { sent += Sent(method, path, query, body) }
            val reply = replies["$method $path"]
            if (reply is Exception) throw reply
            return (reply as? String)?.let { org.json.JSONTokener(it).nextValue() }
        }
    }

    @Test fun projectFlagsReadTheServersFields() {
        val p = DataProject.of(JSONObject("""{"id":"p","project_name":"Atlas","project_database_id":0,"project_pay_id":" ","repository_default_branch":"main","workspace_current_branch":""}"""))
        assertFalse(p.hasDatabase); assertFalse(p.hasPayments); assertFalse(p.hasAnalytics)
        assertEquals("main", p.branch)
        assertTrue(DataProject.of(JSONObject("""{"id":"p","project_database_id":41}""")).hasDatabase)
    }

    @Test fun branchesAcceptNamesAndObjectsAndDropDuplicates() {
        assertEquals(listOf("main", "dev"), Branch.list(JSONArray("""["main",{"name":"dev","protected":true},{"name":"main"},{}]""")).map { it.name })
    }

    @Test fun commitsAndDiffsTolerateMissingFields() {
        val commit = Commit.of(JSONObject("""{"sha":"9f3c2ab41d7e","message":"Title\n\nBody","author":null,"stats":null}"""))
        assertEquals("9f3c2ab", commit.shortSha); assertEquals("Title", commit.title); assertEquals("Body", commit.body); assertNull(commit.author)
        val diff = CommitDiff.of(JSONObject("""{"files":[{"filename":"a","additions":3,"deletions":1},{"filename":"b.png"}]}"""))
        assertEquals(3L, diff.additions); assertEquals(1L, diff.deletions); assertNull(diff.files[1].patch)
    }

    @Test fun diffLinesAreNumberedInBothFiles() {
        val lines = DiffLine.parse("@@ -38,3 +40,4 @@ fn\n same\n-old\n+new\n+more\n--- not a header\n\\ No newline at end of file\n")
        assertEquals(DiffKind.Hunk, lines[0].kind)
        assertEquals(38 to 40, lines[1].old to lines[1].new)
        assertEquals(DiffKind.Deletion, lines[2].kind); assertEquals(39, lines[2].old); assertNull(lines[2].new)
        assertEquals(41, lines[3].new); assertEquals(42, lines[4].new)
        // Inside a hunk a removed line may itself start with dashes.
        assertEquals("-- not a header", lines[5].text); assertEquals(40, lines[5].old)
        assertNull(lines[6].old); assertEquals(7, lines.size)
    }

    private val columns = listOf(
        Column("id", "integer", false, "nextval('s')", true), Column("name", "text", false), Column("vip", "boolean", false, "false"),
        Column("note", "text", true), Column("price", "numeric", false), Column("tags", "jsonb", true),
    )
    private val table = Table("public", "t", "BASE TABLE", columns, listOf("id"), 1)

    @Test fun typedTextIsCheckedAgainstTheColumn() {
        assertEquals(42L, Cells.parse(" 42 ", columns[0]))
        assertNull(Cells.parse("4.2", columns[0]))
        assertEquals("19.90", Cells.parse("19.90", columns[4]).toString())
        assertNull(Cells.parse("NaN", columns[4]))
        assertEquals(true, Cells.parse("Yes", columns[2])); assertNull(Cells.parse("maybe", columns[2]))
        assertTrue(Cells.parse("""["a"]""", columns[5]) is JSONArray)
        assertNull(Cells.parse("abc", columns[5])); assertNull(Cells.parse("""{"a":1} x""", columns[5]))
        assertEquals(ColumnKind.Json, Column("a", "integer[]").kind)
        assertEquals(ColumnKind.Text, Column("a", "interval").kind)
    }

    @Test fun insertOmitsWhatTheDatabaseFillsIn() {
        var draft = RowDraft.of(columns, null)
        assertThrows(RowDraft.Invalid::class.java) { draft.insertValues(columns) }
        draft = draft.set("price", RowDraft.Field("5", false))
        val values = draft.insertValues(columns)
        // A required text column is sent empty; defaults and nullable columns are left out.
        assertEquals(setOf("name", "price"), values.keys); assertEquals("", values["name"])
    }

    @Test fun updateSendsOnlyChangesAndKeepsNullApartFromEmpty() {
        val row = JSONObject("""{"id":1,"name":"a","vip":true,"note":null,"price":48,"tags":["x"]}""").row()
        val draft = RowDraft.of(columns, row)
        assertTrue(draft.updateValues(columns).isEmpty())
        assertEquals(RowDraft.Field("", true), draft.fields["note"])
        val changed = draft.set("note", RowDraft.Field("", false)).set("name", RowDraft.Field("b", true)).updateValues(columns)
        assertEquals("", changed["note"]); assertEquals(JSONObject.NULL, changed["name"]); assertEquals(2, changed.size)
    }

    @Test fun rowsAreFoundByPrimaryKeyOrByTheirScalars() {
        val row = JSONObject("""{"id":1,"name":"a","note":null,"tags":["x"]}""").row()
        assertEquals(mapOf("id" to 1), Cells.where(row, table))
        assertEquals(setOf("id", "name"), Cells.where(row, table.copy(primaryKey = emptyList())).keys)
        assertEquals(setOf("name"), Cells.where(JSONObject("""{"id":null,"name":"a"}""").row(), table).keys)
    }

    @Test fun cellsReadTheSameEveryTime() {
        assertNull(Cells.text(JSONObject.NULL))
        assertEquals("48", Cells.text(48.0)); assertEquals("64.5", Cells.text(64.5))
        assertEquals("""{"a":"x/y","b":[1,null]}""", Cells.text(JSONObject("""{"b":[1,null],"a":"x/y"}""")))
    }

    @Test fun rowMutationsCarryEnvironmentConditionsAndNull() = runBlocking {
        val api = Fake(emptyMap())
        val service = ProjectData(api)
        service.updateRow("p", table, "prod", mapOf("id" to 1), mapOf("note" to JSONObject.NULL))
        service.deleteRow("p", table, "dev", mapOf("id" to 2))
        val (update, delete) = api.sent
        assertEquals("PATCH", update.method); assertEquals("/api/projects/p/db/tables/public/t/rows", update.path)
        val body = update.body as JSONObject
        assertEquals("prod", body.getString("environment")); assertEquals(1, body.getJSONObject("where").getInt("id"))
        assertTrue(body.getJSONObject("values").isNull("note"))
        assertEquals("POST", delete.method); assertEquals("/api/projects/p/db/tables/public/t/rows/delete", delete.path)
        assertFalse((delete.body as JSONObject).has("values"))
        // Without conditions nothing is sent.
        assertThrows(IllegalArgumentException::class.java) { runBlocking { service.deleteRow("p", table, "dev", emptyMap()) } }
        assertEquals(2, api.sent.size)
    }

    @Test fun schemaReadsColumnsKeysAndCounts() = runBlocking {
        val api = Fake(mapOf("GET /api/projects/p/db/schema" to
            """{"tables":[{"table_name":"a","columns":["x",{"name":"id","data_type":"int4","is_primary_key":true}],"row_count":"3"},{"name":""}]}"""))
        val tables = ProjectData(api).tables("p", "dev")
        assertEquals(1, tables.size); assertEquals(listOf("id"), tables[0].primaryKey); assertEquals(3L, tables[0].rowCount)
        assertEquals("true", api.sent[0].query["with_row_counts"])
    }

    @Test fun paymentsDegradeWithoutProductsFailing() = runBlocking {
        val replies = mapOf<String, Any?>(
            "GET /api/projects/p/pay/products" to """[{"id":"a","name":"A","is_active":false,"prices":[{"amount":"48.00","currency":"usd"}]}]""",
            "GET /api/projects/p/pay/transactions" to ApiFailure(500, null, "down"),
            "GET /api/projects/p/pay/dashboard/metrics" to """{"totalRevenue":"12.5"}""",
            "GET /api/projects/p/pay/dashboard/revenue" to """[{"date":"2026-01-01","revenue":2},{"date":"2026-01-03","revenue":"4"}]""",
        )
        val data = ProjectData(Fake(replies)).payments("p")
        assertEquals(48.0, data.products[0].price!!.amount, 0.0); assertFalse(data.products[0].active)
        assertTrue(data.transactions.isEmpty()); assertEquals(12.5, data.metrics!!.revenue, 0.0); assertEquals("USD", data.currency)
        assertEquals(listOf(2.0, 0.0, 4.0), revenueDays(data.revenue).map { it.second })
        val broken = replies + ("GET /api/projects/p/pay/products" to ApiFailure(403, null, "no"))
        assertThrows(ApiFailure::class.java) { runBlocking { ProjectData(Fake(broken)).payments("p") } }
        Unit
    }

    @Test fun analyticsFillsQuietBucketsAndSurvivesAFailingBreakdown() = runBlocking {
        val api = Fake(mapOf(
            "GET /api/analytics/data/p/pageviews" to """{"pageviews":[{"x":"2026-03-08 00:00:00","y":4},{"t":"2026-03-10T00:00:00","y":"6"}],"sessions":[{"x":"2026-03-10 00:00:00","y":2}]}""",
            "GET /api/analytics/data/p/metrics" to ApiFailure(500, null, "down"),
        ))
        val zone = ZoneId.of("UTC")
        val now = Instant.parse("2026-03-10T12:00:00Z")
        val data = ProjectData(api).analytics("p", AnalyticsRange.Week, zone, now)
        assertTrue(data.pages.isEmpty()); assertEquals(10L, data.totalViews); assertEquals(5.0, data.viewsPerVisit!!, 0.0)
        val trend = data.trend(now, zone)
        assertEquals(7, trend.size); assertEquals(listOf(4.0, 0.0, 6.0), trend.takeLast(3).map { it.views }); assertEquals(2.0, trend.last().visits, 0.0)
        val query = api.sent.first { it.path.endsWith("pageviews") }.query
        assertEquals("day", query["unit"]); assertEquals("UTC", query["timezone"])
        assertEquals("${now.toEpochMilli() - 7 * 86_400_000L}", query["startAt"])
        assertTrue(data.copy(views = emptyList()).trend(now, zone).isEmpty())
    }

    @Test fun storageAndUsageReadNestedFigures() = runBlocking {
        val status = StorageStatus.of(JSONObject("""{"enabled":true,"provisioned":false,"usage":{"storedBytes":"5"}}"""))
        assertFalse(status.ready); assertEquals(5L, status.storedBytes); assertNull(status.readOps)
        assertEquals("o.png", StoredFile.of(JSONObject("""{"id":"f","name":"k","originalName":"o.png","mime_type":"image/png"}""")).name)
        val api = Fake(mapOf("GET /api/projects/db/neon-usage" to
            """{"projects":[{"project_id":"p","totals":{"compute_unit_seconds":"90","public_network_transfer_bytes":1,"private_network_transfer_bytes":2}}]}"""))
        assertEquals(DatabaseUsage(90.0, 3.0), ProjectData(api).databaseUsage("p"))
        assertNull(ProjectData(api).databaseUsage("other"))
        assertFalse(ProjectData(api).canDownload(StoredFile.of(JSONObject("""{"id":"f"}"""))))
    }

    @Test fun idsCannotChangeThePath() {
        assertThrows(IllegalArgumentException::class.java) { runBlocking { ProjectData(Fake(emptyMap())).commitDiff("p", "../x") } }
        Unit
    }

    @Test fun datesParseWithAndWithoutAZone() {
        val zone = ZoneId.of("Asia/Shanghai")
        assertEquals(Instant.parse("2026-01-01T00:00:00Z"), parseDate("2026-01-01T08:00:00+08:00"))
        assertEquals(Instant.parse("2026-01-01T00:00:00Z"), parseDate("2026-01-01 08:00:00", zone))
        assertEquals(Instant.parse("2025-12-31T16:00:00Z"), parseDate("2026-01-01", zone))
        assertNull(parseDate("soon")); assertNull(parseDate(""))
    }
}
