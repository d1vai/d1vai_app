package ai.d1v.android.screens

import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.ui.test.*
import ai.d1v.android.data.AccountHttp
import ai.d1v.android.data.ProjectData
import ai.d1v.android.data.ProjectFileBytes
import ai.d1v.android.data.StoredFile
import ai.d1v.android.ui.*
import org.junit.Test

class ProjectDataShots : Shots() {
    private fun swipeUp() { compose.onAllNodes(isRoot()).onFirst().performTouchInput { swipeUp(startY = bottom * 0.85f, endY = bottom * 0.15f, durationMillis = 200) }; settle() }
    private fun tap(text: String) { compose.onAllNodesWithText(text).onFirst().performClick(); settle() }
    private fun icon(label: String) { compose.onNodeWithContentDescription(label).performClick(); settle() }
    private fun done(name: String) { shot("data-$name"); assertNothingMissing() }

    @Test fun repository() {
        look(Look.Light); open("data/repository", "demo-1"); done("repository")
        tap("dev"); done("repository-branches")
    }
    @Test fun repositoryEmpty() { look(Look.Light); open("data/repository", "demo-4"); done("repository-empty") }
    @Test fun commit() {
        look(Look.Light); open("data/commit", "demo-1", "9f3c2ab41d7e", "D1V", "2026-12-26T01:00:00Z"); done("commit")
        swipeUp(); done("commit-files")
        swipeUp(); swipeUp(); done("commit-end")
    }
    @Test fun commitDark() { look(Look.Dark); open("data/commit", "demo-1", "9f3c2ab41d7e"); done("commit-dark") }

    @Test fun database() { look(Look.Light); open("data/database", "demo-1"); done("database"); swipeUp(); done("database-more") }
    @Test fun databaseOff() { look(Look.Light); open("data/database", "demo-4"); done("database-off") }
    @Test fun databaseFailed() {
        demo.on("GET", "/api/projects/{id}/db/schema") { "broken" }
        look(Look.Light); open("data/database", "demo-1"); done("database-failed")
    }
    @Test fun table() {
        look(Look.Light); open("data/table", "demo-1", "public", "orders"); done("table")
        compose.onNodeWithText("1120").performTouchInput { longClick() }; settle(); done("table-menu")
        tap("Edit Row"); done("row-edit")
        swipeUp(); done("row-edit-end")
        tap("Delete Row"); done("row-delete")
    }
    @Test fun rowNew() {
        look(Look.Light); open("data/table", "demo-1", "public", "customers"); done("table-customers")
        icon("Add Row"); done("row-new")
        swipeUp(); compose.onAllNodesWithText("Add Row").onLast().performClick(); settle(); swipeUp(); done("row-invalid")
    }
    @Test fun rowConfirmProduction() {
        look(Look.Dark); open("data/table", "demo-1", "public", "products", "prod"); done("table-dark")
        tap("Sunflower Dozen"); done("row-edit-dark")
        compose.onNodeWithText("Sunflower Dozen").performTextReplacement("Sunflower Bunch"); settle()
        swipeUp(); tap("Save changes"); done("row-confirm-dark")
    }
    @Test fun tableChinese() { look(Look.Chinese); open("data/table", "demo-1", "public", "orders"); done("table-zh"); tap("1120"); done("row-edit-zh") }
    @Test fun tableEmpty() {
        demo.on("GET", "/api/projects/{id}/db/tables/{schema}/{table}/rows") { "[]" }
        look(Look.Light); open("data/table", "demo-1", "public", "orders"); done("table-empty")
    }

    @Test fun storage() {
        look(Look.Light); open("data/storage", "demo-1"); done("storage")
        swipeUp(); done("storage-more")
        tap("care-guide.pdf"); done("storage-file")
        tap("Delete File"); done("storage-delete")
    }
    @Test fun storageOff() { look(Look.Light); open("data/storage", "demo-4"); done("storage-off") }
    @Test fun storageDownload() {
        val png = java.io.ByteArrayOutputStream().also {
            val bitmap = android.graphics.Bitmap.createBitmap(640, 360, android.graphics.Bitmap.Config.ARGB_8888)
            bitmap.eraseColor(0xFFE7A3B5.toInt())
            bitmap.compress(android.graphics.Bitmap.CompressFormat.PNG, 100, it)
        }.toByteArray()
        var reads = 0
        val bytes = object : AccountHttp, ProjectFileBytes { override suspend fun fileBytes(path: String) = png.also { reads++ } }
        look(Look.Light)
        val shell = Shell(demo.client(), Nav(emptyList(), Route("data/storage")), null, {}, "light", {}, {}, {}, {})
        show {
            CompositionLocalProvider(LocalShell provides shell) {
                FileSheet("demo-1", StoredFile("file_1", "spring-mix-hero.jpg", 1_842_113, "image/jpeg", "public", "2026-12-25T01:00:00Z"), ProjectData(bytes), {}, {})
            }
        }
        val image = { compose.onAllNodesWithContentDescription("spring-mix-hero.jpg").fetchSemanticsNodes().isNotEmpty() }
        for (i in 0 until 10) if (!image()) settle()
        if (!image()) org.junit.Assert.fail("downloading=" + compose.onAllNodesWithText("Downloading…").fetchSemanticsNodes().size +
            " decoded=" + android.graphics.BitmapFactory.decodeByteArray(png, 0, png.size)?.width + " reads=" + reads)
        done("storage-image")
    }

    @Test fun localisedFigures() {
        val now = java.time.Instant.parse("2026-03-10T12:00:00Z")
        org.junit.Assert.assertEquals("3小时前", relativeText(now.minusSeconds(3 * 3600), now, java.util.Locale.SIMPLIFIED_CHINESE))
        org.junit.Assert.assertEquals("$48.00", money(48.0, "USD", java.util.Locale.JAPAN))
        org.junit.Assert.assertEquals("¥1,200", money(1200.0, "JPY", java.util.Locale.US))
    }

    @Test fun payments() { look(Look.Light); open("data/payments", "demo-1"); done("payments"); swipeUp(); done("payments-more"); swipeUp(); done("payments-end") }
    @Test fun paymentsOff() { look(Look.Light); open("data/payments", "demo-4"); done("payments-off") }

    @Test fun analytics() {
        look(Look.Light); open("data/analytics", "demo-1"); done("analytics")
        compose.onNodeWithContentDescription("Page views and visits over time").performClick(); settle(); done("analytics-selected")
        swipeUp(); done("analytics-more")
    }
    @Test fun analyticsOff() { look(Look.Light); open("data/analytics", "demo-4"); done("analytics-off") }
    @Test fun analyticsDark() { look(Look.Dark); open("data/analytics", "demo-1"); done("analytics-dark") }

    @Test fun chinese() { look(Look.Chinese); open("data/payments", "demo-1"); done("payments-zh") }
    @Test fun chineseDatabase() { look(Look.Chinese); open("data/database", "demo-1"); done("database-zh") }
    @Test fun chineseAnalytics() { look(Look.Chinese); open("data/analytics", "demo-1"); done("analytics-zh") }
    @Test fun chineseStorage() { look(Look.Chinese); open("data/storage", "demo-1"); done("storage-zh") }
    @Test fun smallCommit() { look(Look.Small); open("data/commit", "demo-1", "9f3c2ab41d7e"); done("commit-ja-small"); swipeUp(); done("commit-ja-small-files") }
    @Test fun smallAnalytics() { look(Look.Small); open("data/analytics", "demo-1"); done("analytics-ja-small") }
    @Test fun smallPayments() { look(Look.Small); open("data/payments", "demo-1"); done("payments-ja-small") }
    @Test fun smallDatabaseOff() { look(Look.Small); open("data/database", "demo-4"); done("database-off-ja-small") }
    @Test fun tabletTable() { look(Look.Tablet); open("data/table", "demo-1", "public", "orders"); done("table-tablet") }
    @Test fun tabletAnalytics() { look(Look.Tablet); open("data/analytics", "demo-1"); done("analytics-tablet") }
    @Test fun tabletPayments() { look(Look.Tablet); open("data/payments", "demo-1"); done("payments-tablet") }
}
