package ai.d1v.android.data

import java.math.BigDecimal
import java.time.Instant
import java.time.LocalDate
import java.time.LocalDateTime
import java.time.OffsetDateTime
import java.time.ZoneId
import java.time.ZoneOffset
import java.time.ZonedDateTime
import java.time.temporal.ChronoUnit
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.async
import kotlinx.coroutines.coroutineScope
import org.json.JSONArray
import org.json.JSONObject
import org.json.JSONTokener

/** The bytes of a stored file, for a client that can read more than JSON. */
interface ProjectFileBytes {
    suspend fun fileBytes(path: String): ByteArray

    companion object {
        /** A file is held in memory while it is saved; larger ones open on the web. */
        const val LIMIT = 32L * 1024 * 1024
    }
}

// ---- Lenient reading -----------------------------------------------------------------------

private fun JSONObject.text(vararg names: String): String? =
    names.firstNotNullOfOrNull { opt(it)?.takeIf { v -> v is String || v is Number }?.toString()?.takeIf(String::isNotBlank) }
private fun JSONObject.number(name: String): Double? = when (val v = opt(name)) {
    is Number -> v.toDouble()
    is String -> v.trim().toDoubleOrNull()
    else -> null
}?.takeIf { it.isFinite() }
private fun JSONObject.count(name: String): Long? = number(name)?.toLong()
private fun JSONObject.flag(name: String): Boolean? = when (val v = opt(name)) {
    is Boolean -> v
    is Number -> v.toInt() != 0
    "true", "1" -> true
    "false", "0" -> false
    else -> null
}
private fun JSONObject.objects(name: String): List<JSONObject> = optJSONArray(name)?.items().orEmpty()
private fun JSONArray.strings(): List<String> = (0 until length()).mapNotNull { opt(it) as? String }

private fun asObject(value: Any?): JSONObject = value as? JSONObject ?: throw java.io.IOException("Unexpected response")
private fun asList(value: Any?): List<JSONObject> = (value as? JSONArray ?: throw java.io.IOException("Unexpected response")).items()

/** ISO 8601, with or without a zone; zone-less values are read in [zone]. */
internal fun parseDate(raw: String?, zone: ZoneId = ZoneOffset.UTC): Instant? {
    val text = raw?.trim()?.replace(' ', 'T') ?: return null
    if (text.isEmpty()) return null
    return runCatching { OffsetDateTime.parse(text).toInstant() }
        .recoverCatching { LocalDateTime.parse(text).atZone(zone).toInstant() }
        .recoverCatching { LocalDate.parse(text).atStartOfDay(zone).toInstant() }
        .getOrNull()
}

// ---- Models --------------------------------------------------------------------------------

internal data class DataProject(
    val id: String, val name: String, val databaseId: String?, val payId: String?, val analyticsId: String?,
    val repository: String?, val workspaceBranch: String?, val currentBranch: String?, val defaultBranch: String?,
) {
    val hasDatabase get() = !databaseId.isNullOrBlank() && databaseId != "0"
    val hasPayments get() = !payId.isNullOrBlank()
    val hasAnalytics get() = !analyticsId.isNullOrBlank()
    val branch get() = listOf(workspaceBranch, currentBranch, defaultBranch).firstNotNullOfOrNull { it?.trim()?.takeIf(String::isNotEmpty) }

    companion object {
        fun of(x: JSONObject) = DataProject(x.text("id").orEmpty(), x.text("project_name").orEmpty(), x.text("project_database_id"),
            x.text("project_pay_id"), x.text("analytics_id"), x.text("repository_full_name"), x.text("workspace_current_branch"),
            x.text("repository_current_branch"), x.text("repository_default_branch"))
    }
}

internal data class Branch(val name: String, val protected: Boolean) {
    companion object {
        fun list(value: Any?): List<Branch> {
            val array = value as? JSONArray ?: throw java.io.IOException("Unexpected response")
            return (0 until array.length()).mapNotNull { i ->
                when (val x = array.opt(i)) {
                    is String -> Branch(x, false)
                    is JSONObject -> Branch(x.text("name").orEmpty(), x.flag("protected") ?: false)
                    else -> null
                }
            }.filter { it.name.isNotEmpty() }.distinctBy { it.name }
        }
    }
}

internal data class Commit(val sha: String, val message: String, val author: String?, val date: String?) {
    val shortSha get() = sha.take(7)
    val title get() = message.lineSequence().firstOrNull { it.isNotBlank() }?.trim().orEmpty()
    val body get() = message.trim().substringAfter('\n', "").trim().takeIf(String::isNotEmpty)

    companion object {
        fun of(x: JSONObject): Commit {
            val author = x.optJSONObject("author")
            return Commit(x.text("sha").orEmpty(), x.optString("message"), author?.text("name"), author?.text("date"))
        }
    }
}

internal data class CommitFile(val filename: String, val status: String, val additions: Long, val deletions: Long, val patch: String?)

internal data class CommitDiff(val sha: String, val message: String, val additions: Long, val deletions: Long, val files: List<CommitFile>) {
    companion object {
        fun of(x: JSONObject): CommitDiff {
            val files = x.objects("files").map {
                CommitFile(it.text("filename").orEmpty(), it.text("status") ?: "modified", it.count("additions") ?: 0,
                    it.count("deletions") ?: 0, it.text("patch"))
            }
            val stats = x.optJSONObject("stats")
            return CommitDiff(x.text("sha").orEmpty(), x.optString("message"), stats?.count("additions") ?: files.sumOf { it.additions },
                stats?.count("deletions") ?: files.sumOf { it.deletions }, files)
        }
    }
}

internal enum class DiffKind { Hunk, Addition, Deletion, Context }

/** A line of a unified diff without its sign, numbered in the old and new file. */
internal data class DiffLine(val kind: DiffKind, val text: String, val old: Int? = null, val new: Int? = null) {
    companion object {
        private val hunk = Regex("^@@ -(\\d+)(?:,\\d+)? \\+(\\d+)(?:,\\d+)? @@")
        fun parse(patch: String): List<DiffLine> {
            var old = 0
            var new = 0
            var inHunk = false
            return patch.removeSuffix("\n").split('\n').map { raw ->
                val line = raw.removeSuffix("\r")
                val start = hunk.find(line)
                when {
                    start != null -> {
                        old = start.groupValues[1].toInt(); new = start.groupValues[2].toInt(); inHunk = true
                        DiffLine(DiffKind.Hunk, line)
                    }
                    // "\ No newline at end of file" and any preamble belong to neither side.
                    !inHunk || line.startsWith("\\") -> DiffLine(DiffKind.Context, line)
                    line.startsWith("+") -> DiffLine(DiffKind.Addition, line.drop(1), new = new++)
                    line.startsWith("-") -> DiffLine(DiffKind.Deletion, line.drop(1), old = old++)
                    else -> DiffLine(DiffKind.Context, line.removePrefix(" "), old++, new++)
                }
            }
        }
    }
}

internal enum class ColumnKind { Integer, Decimal, Bool, Json, Text }

internal data class Column(val name: String, val type: String = "text", val nullable: Boolean = true, val default: String? = null, val primary: Boolean = false) {
    val hasDefault get() = !default.isNullOrEmpty()
    val kind: ColumnKind get() {
        val t = type.lowercase()
        return when {
            t.endsWith("[]") || t == "array" || "json" in t -> ColumnKind.Json
            t == "interval" || t == "point" -> ColumnKind.Text
            "int" in t || "serial" in t -> ColumnKind.Integer
            listOf("numeric", "decimal", "real", "double precision", "money").any { it in t } -> ColumnKind.Decimal
            t.startsWith("bool") -> ColumnKind.Bool
            else -> ColumnKind.Text
        }
    }
}

internal data class Table(val schema: String, val name: String, val kind: String, val columns: List<Column>, val primaryKey: List<String>, val rowCount: Long?) {
    val isView get() = "view" in kind.lowercase()
    val label get() = if (schema == "public") name else "$schema.$name"

    companion object {
        fun of(x: JSONObject): Table {
            val columns = x.optJSONArray("columns")?.let { array ->
                (0 until array.length()).mapNotNull { i ->
                    when (val c = array.opt(i)) {
                        is String -> Column(c)
                        is JSONObject -> Column(c.text("name").orEmpty(), c.text("data_type") ?: "text", c.flag("is_nullable") ?: true,
                            c.text("default"), c.flag("is_primary_key") ?: false)
                        else -> null
                    }
                }.filter { it.name.isNotEmpty() }
            }.orEmpty()
            val declared = x.optJSONArray("primary_key")?.strings().orEmpty()
            return Table(x.text("schema", "schema_name") ?: "public", x.text("name", "table_name").orEmpty(), x.text("kind") ?: "BASE TABLE",
                columns, declared.ifEmpty { columns.filter { it.primary }.map { it.name } }, x.count("row_count"))
        }
    }
}

internal data class DatabaseBranch(val id: String, val name: String, val primary: Boolean) {
    companion object { fun of(x: JSONObject) = DatabaseBranch(x.text("id").orEmpty(), x.text("name").orEmpty(), x.flag("primary") ?: false) }
}

internal data class DatabaseUsage(val computeSeconds: Double, val transferBytes: Double)

/** A table row: column name to JSON value, with `JSONObject.NULL` for SQL NULL. */
internal typealias Row = Map<String, Any>

internal fun JSONObject.row(): Row = keys().asSequence().associateWith { get(it) }

internal object Cells {
    /** The text of a cell; null stands for SQL NULL. */
    fun text(value: Any?): String? = when (value) {
        null, JSONObject.NULL -> null
        is String -> value
        is Boolean -> value.toString()
        is Number -> plain(value)
        else -> json(value)
    }

    private fun plain(n: Number): String = when (n) {
        is Double, is Float -> BigDecimal.valueOf(n.toDouble()).let { if (it.signum() == 0) "0" else it.stripTrailingZeros().toPlainString() }
        else -> n.toString()
    }

    /** Compact JSON with sorted keys, so the same value always reads the same. */
    fun json(value: Any?): String = when (value) {
        null, JSONObject.NULL -> "null"
        is JSONObject -> value.keys().asSequence().sorted().joinToString(",", "{", "}") { quote(it) + ":" + json(value.get(it)) }
        is JSONArray -> (0 until value.length()).joinToString(",", "[", "]") { json(value.get(it)) }
        is Map<*, *> -> value.entries.sortedBy { it.key.toString() }.joinToString(",", "{", "}") { quote(it.key.toString()) + ":" + json(it.value) }
        is String -> quote(value)
        is Number -> plain(value)
        else -> value.toString()
    }

    private fun quote(s: String) = JSONObject.quote(s).replace("\\/", "/")

    /** Null when the typed text does not fit the column's type. */
    fun parse(text: String, column: Column): Any? {
        val trimmed = text.trim()
        return when (column.kind) {
            ColumnKind.Integer -> trimmed.toLongOrNull()
            ColumnKind.Decimal -> trimmed.toBigDecimalOrNull()?.takeIf { it.toDouble().isFinite() }
            ColumnKind.Bool -> when (trimmed.lowercase()) {
                "true", "t", "1", "yes" -> true
                "false", "f", "0", "no" -> false
                else -> null
            }
            ColumnKind.Json -> runCatching {
                val reader = JSONTokener(trimmed)
                val value = reader.nextValue()
                // Unquoted words and trailing text are not JSON.
                val literal = value is JSONObject || value is JSONArray || (value is String && trimmed.startsWith("\"")) ||
                    value is Number || value is Boolean || value == JSONObject.NULL
                if (literal && reader.nextClean() == 0.toChar()) value else null
            }.getOrNull()
            ColumnKind.Text -> text
        }
    }

    /** Equality conditions that pick out one row: the primary key when it is complete, otherwise every scalar column. */
    fun where(row: Row, table: Table): Row {
        val keyed = table.primaryKey.filter { row[it] != null && row[it] != JSONObject.NULL }
        if (table.primaryKey.isNotEmpty() && keyed.size == table.primaryKey.size) return keyed.associateWith { row.getValue(it) }
        return row.filterValues { it is String || it is Number || it is Boolean }
    }
}

/** What was typed into the row form, and how it turns into values for the server. */
internal data class RowDraft(val fields: Map<String, Field>, private val original: Map<String, Field>) {
    data class Field(val text: String, val isNull: Boolean)
    class Invalid(val column: String, val type: String) : Exception()

    fun set(name: String, field: Field) = copy(fields = fields + (name to field))

    /** Columns left empty are omitted when the database can fill them in. */
    fun insertValues(columns: List<Column>): Row = buildMap {
        for (column in columns) {
            val field = fields[column.name] ?: continue
            when {
                field.isNull -> put(column.name, JSONObject.NULL)
                field.text.isEmpty() -> {
                    if (column.hasDefault || column.nullable) continue
                    if (column.kind != ColumnKind.Text) throw Invalid(column.name, column.type)
                    put(column.name, "")
                }
                else -> put(column.name, parse(field.text, column))
            }
        }
    }

    /** Only the columns whose value was changed. */
    fun updateValues(columns: List<Column>): Row = buildMap {
        for (column in columns) {
            val field = fields[column.name] ?: continue
            if (field == original[column.name]) continue
            put(column.name, if (field.isNull) JSONObject.NULL else parse(field.text, column))
        }
    }

    private fun parse(text: String, column: Column): Any = Cells.parse(text, column) ?: throw Invalid(column.name, column.type)

    companion object {
        fun of(columns: List<Column>, row: Row?): RowDraft {
            val fields = columns.associate { c ->
                val text = Cells.text(row?.get(c.name))
                c.name to Field(text.orEmpty(), row != null && text == null)
            }
            return RowDraft(fields, fields)
        }
    }
}

internal data class StorageStatus(
    val enabled: Boolean, val provisioned: Boolean, val writable: Boolean, val issues: List<String>,
    val storedBytes: Long?, val downloadBytes: Long?, val writeOps: Long?, val readOps: Long?,
) {
    val ready get() = enabled && provisioned

    companion object {
        fun of(x: JSONObject): StorageStatus {
            val usage = x.optJSONObject("usage")
            return StorageStatus(x.flag("enabled") ?: false, x.flag("provisioned") ?: false, x.flag("writable") ?: false,
                x.optJSONArray("issues")?.strings().orEmpty(), usage?.count("storedBytes"), usage?.count("downloadBytes"),
                usage?.count("writeOps"), usage?.count("readOps"))
        }
    }
}

internal data class StoredFile(val id: String, val name: String, val size: Long?, val mime: String, val visibility: String?, val createdAt: String?) {
    val isImage get() = mime.lowercase().startsWith("image/")

    companion object {
        fun of(x: JSONObject): StoredFile {
            val id = x.text("id").orEmpty()
            return StoredFile(id, x.text("originalName", "original_name", "name") ?: id, x.count("size"),
                x.text("mimeType", "mime_type").orEmpty(), x.text("visibility"), x.text("createdAt", "created_at"))
        }
    }
}

internal data class PayPrice(val amount: Double, val currency: String, val interval: String?, val active: Boolean) {
    companion object {
        fun of(x: JSONObject) = PayPrice(x.number("amount") ?: 0.0, (x.text("currency") ?: "USD").uppercase(), x.text("interval"), x.flag("active") ?: true)
    }
}

internal data class PayProduct(val id: String, val name: String, val summary: String?, val active: Boolean, val prices: List<PayPrice>) {
    val price get() = prices.firstOrNull { it.active } ?: prices.firstOrNull()

    companion object {
        fun of(x: JSONObject) = PayProduct(x.text("id").orEmpty(), x.text("name").orEmpty(), x.text("description"),
            x.flag("active") ?: x.flag("is_active") ?: true, x.objects("prices").map(PayPrice::of))
    }
}

internal data class PayTransaction(val id: String, val amount: Double, val currency: String, val status: String, val email: String?, val product: String?, val createdAt: String?) {
    companion object {
        fun of(x: JSONObject) = PayTransaction(x.text("id").orEmpty(), x.number("amount") ?: 0.0, (x.text("currency") ?: "USD").uppercase(),
            x.text("status") ?: "pending", x.text("customerEmail", "customer_email"),
            x.optJSONObject("product")?.text("name") ?: x.text("product_name"), x.text("createdAt", "created_at"))
    }
}

internal data class PayMetrics(val revenue: Double, val customers: Long, val products: Long, val pending: Double) {
    companion object {
        fun of(x: JSONObject) = PayMetrics(x.number("totalRevenue") ?: 0.0, x.count("activeUsers") ?: 0, x.count("totalProducts") ?: 0,
            x.number("pendingWithdrawals") ?: 0.0)
    }
}

internal data class RevenuePoint(val date: String, val revenue: Double)

internal data class PayOverview(val metrics: PayMetrics?, val products: List<PayProduct>, val transactions: List<PayTransaction>, val revenue: List<RevenuePoint>) {
    val currency get() = transactions.firstOrNull()?.currency ?: products.firstOrNull()?.price?.currency ?: "USD"
}

/** Every day from the first to the last reported one, so gaps in sales read as gaps. */
internal fun revenueDays(points: List<RevenuePoint>): List<Pair<LocalDate, Double>> {
    val byDay = points.mapNotNull { p -> runCatching { LocalDate.parse(p.date.take(10)) }.getOrNull()?.let { it to p.revenue } }.toMap()
    val first = byDay.keys.minOrNull() ?: return emptyList()
    val last = byDay.keys.max()
    return generateSequence(first) { it.plusDays(1) }.takeWhile { it <= last }.take(366).map { it to (byDay[it] ?: 0.0) }.toList()
}

internal data class AnalyticsPoint(val x: String, val y: Double) {
    companion object { fun of(x: JSONObject) = AnalyticsPoint(x.text("x", "t").orEmpty(), x.number("y") ?: 0.0) }
}

internal enum class AnalyticsRange(val days: Int) {
    Day(1), Week(7), Month(30), Quarter(90);
    val unit get() = if (this == Day) "hour" else "day"
    val buckets get() = if (this == Day) 24 else days
}

internal data class TrendBucket(val start: ZonedDateTime, val views: Double, val visits: Double)

internal data class AnalyticsSnapshot(
    val range: AnalyticsRange, val views: List<AnalyticsPoint>, val visits: List<AnalyticsPoint>,
    val pages: List<AnalyticsPoint>, val referrers: List<AnalyticsPoint>, val countries: List<AnalyticsPoint>,
) {
    val totalViews get() = views.sumOf { it.y }.toLong()
    val totalVisits get() = visits.sumOf { it.y }.toLong()
    val viewsPerVisit get() = if (totalVisits > 0) totalViews.toDouble() / totalVisits else null

    /** One bucket per hour or day up to [now]; the server leaves out the quiet ones. */
    fun trend(now: Instant, zone: ZoneId): List<TrendBucket> {
        val unit = if (range == AnalyticsRange.Day) ChronoUnit.HOURS else ChronoUnit.DAYS
        fun bucket(at: Instant) = at.atZone(zone).truncatedTo(unit)
        fun sums(points: List<AnalyticsPoint>) = points.mapNotNull { p -> parseDate(p.x, zone)?.let { bucket(it) to p.y } }
            .groupBy({ it.first.toInstant() }, { it.second }).mapValues { it.value.sum() }
        val v = sums(views)
        val s = sums(visits)
        if (v.isEmpty()) return emptyList()
        val end = bucket(now)
        var at = minOf(end.minus(range.buckets - 1L, unit), v.keys.min().atZone(zone))
        val last = maxOf(end, v.keys.max().atZone(zone))
        val result = mutableListOf<TrendBucket>()
        while (!at.isAfter(last) && result.size < 400) {
            result += TrendBucket(at, v[at.toInstant()] ?: 0.0, s[at.toInstant()] ?: 0.0)
            at = at.plus(1, unit).truncatedTo(unit)
        }
        return result
    }
}

// ---- Service -------------------------------------------------------------------------------

private suspend fun <T> optional(block: suspend () -> T): T? = try { block() } catch (e: CancellationException) { throw e } catch (_: Exception) { null }

internal class ProjectData(private val api: AccountHttp) {
    private fun id(raw: String) = Wire.segment(raw)

    suspend fun project(projectId: String) = DataProject.of(asObject(api.call("GET", "/api/projects/${id(projectId)}")))

    // Repository
    suspend fun branches(projectId: String) = Branch.list(api.call("GET", "/api/github-ops/${id(projectId)}/branches"))
    suspend fun commits(projectId: String, branch: String) = asList(api.call("GET", "/api/github-ops/${id(projectId)}/commits",
        mapOf("branch" to branch, "limit" to "50", "include_stats" to "false"))).map(Commit::of)
    suspend fun commitDiff(projectId: String, sha: String) =
        CommitDiff.of(asObject(api.call("GET", "/api/github-ops/${id(projectId)}/commits/${id(sha)}/diff")))

    // Database
    suspend fun activateDatabase(projectId: String) = activated(api.call("POST", "/api/projects/${id(projectId)}/integrations/activate-database", body = JSONObject()))
    private fun activated(value: Any?) = (value as? JSONObject)?.optJSONObject("project")?.let(DataProject::of)?.takeIf { it.id.isNotEmpty() }

    suspend fun tables(projectId: String, environment: String): List<Table> = asObject(api.call("GET", "/api/projects/${id(projectId)}/db/schema",
        mapOf("environment" to environment, "with_row_counts" to "true", "include_views" to "true"))).objects("tables").map(Table::of).filter { it.name.isNotEmpty() }
    suspend fun databaseBranches(projectId: String, environment: String) =
        asList(api.call("GET", "/api/projects/${id(projectId)}/db/branches", mapOf("environment" to environment))).map(DatabaseBranch::of)
    suspend fun databaseUsage(projectId: String): DatabaseUsage? =
        asObject(api.call("GET", "/api/projects/db/neon-usage", mapOf("granularity" to "daily"))).objects("projects")
            .firstOrNull { it.text("project_id") == projectId }?.let { item ->
                val totals = item.optJSONObject("totals") ?: JSONObject()
                DatabaseUsage(totals.number("compute_unit_seconds") ?: 0.0,
                    (totals.number("public_network_transfer_bytes") ?: 0.0) + (totals.number("private_network_transfer_bytes") ?: 0.0))
            }

    private fun rowsPath(projectId: String, table: Table) = "/api/projects/${id(projectId)}/db/tables/${id(table.schema)}/${id(table.name)}/rows"
    private fun mutation(environment: String, where: Row?, values: Row?) = JSONObject().put("environment", environment).apply {
        if (where != null) put("where", JSONObject().also { o -> where.forEach { (k, v) -> o.put(k, v) } })
        if (values != null) put("values", JSONObject().also { o -> values.forEach { (k, v) -> o.put(k, v) } })
    }
    suspend fun rows(projectId: String, table: Table, environment: String, limit: Int, offset: Int): List<Row> =
        asList(api.call("GET", rowsPath(projectId, table), mapOf("environment" to environment, "limit" to "$limit", "offset" to "$offset"))).map { it.row() }
    suspend fun insertRow(projectId: String, table: Table, environment: String, values: Row) {
        api.call("POST", rowsPath(projectId, table), body = mutation(environment, null, values))
    }
    suspend fun updateRow(projectId: String, table: Table, environment: String, where: Row, values: Row) {
        require(where.isNotEmpty())
        api.call("PATCH", rowsPath(projectId, table), body = mutation(environment, where, values))
    }
    suspend fun deleteRow(projectId: String, table: Table, environment: String, where: Row) {
        require(where.isNotEmpty())
        api.call("POST", rowsPath(projectId, table) + "/delete", body = mutation(environment, where, null))
    }

    // Analytics
    suspend fun enableAnalytics(projectId: String): String? =
        (api.call("POST", "/api/analytics/${id(projectId)}/init", body = JSONObject()) as? JSONObject)?.text("analytics_id", "umami_website_id")
    suspend fun activeVisitors(projectId: String): Long =
        asObject(api.call("GET", "/api/analytics/data/${id(projectId)}/website/active")).let { it.count("visitors") ?: it.count("x") ?: 0 }

    /** The series decides whether the screen loads; a failing breakdown just stays empty. */
    suspend fun analytics(projectId: String, range: AnalyticsRange, zone: ZoneId = ZoneId.systemDefault(), now: Instant = Instant.now()): AnalyticsSnapshot = coroutineScope {
        val bounds = mapOf("startAt" to "${now.toEpochMilli() - range.days * 86_400_000L}", "endAt" to "${now.toEpochMilli()}")
        val base = "/api/analytics/data/${id(projectId)}"
        fun metrics(type: String) = async {
            optional { asList(api.call("GET", "$base/metrics", mapOf("type" to type, "limit" to "8") + bounds)).map(AnalyticsPoint::of) }.orEmpty()
        }
        val pages = metrics("path")
        val referrers = metrics("referrer")
        val countries = metrics("country")
        val series = asObject(api.call("GET", "$base/pageviews", mapOf("unit" to range.unit, "timezone" to zone.id) + bounds))
        AnalyticsSnapshot(range, series.objects("pageviews").map(AnalyticsPoint::of), series.objects("sessions").map(AnalyticsPoint::of),
            pages.await(), referrers.await(), countries.await())
    }

    // Storage
    suspend fun storageStatus(projectId: String) = StorageStatus.of(asObject(api.call("GET", "/api/projects/${id(projectId)}/integrations/storage-status")))
    suspend fun storageFiles(projectId: String) = asObject(api.call("GET", "/api/projects/${id(projectId)}/integrations/storage-files"))
        .objects("files").map(StoredFile::of).filter { it.id.isNotEmpty() }
    suspend fun enableStorage(projectId: String) {
        api.call("POST", "/api/projects/${id(projectId)}/integrations/ensure", body = JSONObject().put("storage", true))
    }
    suspend fun deleteFile(projectId: String, fileId: String) {
        api.call("DELETE", "/api/projects/${id(projectId)}/integrations/storage-files/${id(fileId)}")
    }
    fun canDownload(file: StoredFile) = api is ProjectFileBytes && (file.size ?: 0) <= ProjectFileBytes.LIMIT
    suspend fun fileBytes(projectId: String, fileId: String): ByteArray =
        (api as ProjectFileBytes).fileBytes("/api/projects/${id(projectId)}/integrations/storage-files/${id(fileId)}")

    // Payments
    suspend fun activatePayments(projectId: String) = activated(api.call("POST", "/api/projects/${id(projectId)}/integrations/activate-pay", body = JSONObject()))

    /** Products decide whether the screen loads; the rest degrade to empty. */
    suspend fun payments(projectId: String): PayOverview = coroutineScope {
        val base = "/api/projects/${id(projectId)}/pay"
        val transactions = async { optional { asList(api.call("GET", "$base/transactions")).map(PayTransaction::of) }.orEmpty() }
        val metrics = async { optional { PayMetrics.of(asObject(api.call("GET", "$base/dashboard/metrics", mapOf("days" to "30")))) } }
        val revenue = async {
            optional { asList(api.call("GET", "$base/dashboard/revenue", mapOf("days" to "30"))).map { RevenuePoint(it.text("date").orEmpty(), it.number("revenue") ?: 0.0) } }.orEmpty()
        }
        val products = asList(api.call("GET", "$base/products")).map(PayProduct::of)
        PayOverview(metrics.await(), products, transactions.await(), revenue.await())
    }
}
