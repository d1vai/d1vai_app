package ai.d1v.android.screens

import androidx.compose.foundation.layout.*
import androidx.compose.material3.Surface
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.ui.Modifier
import androidx.compose.ui.test.*
import androidx.compose.ui.unit.dp
import ai.d1v.android.remote.Segment
import ai.d1v.android.remote.Timeline
import ai.d1v.android.remote.TranscriptSegment
import ai.d1v.android.demo.DemoRoot
import ai.d1v.android.ui.Route
import ai.d1v.android.update.*
import org.junit.Assert.assertEquals
import org.junit.Before
import org.json.JSONObject
import org.junit.Test
import org.robolectric.RuntimeEnvironment

class UpdateShots : Shots() {
    private var updates = Updates()
    @Before fun clean() { updates.folder.deleteRecursively(); updates.prefs.edit().clear().commit() }

    private fun start(route: String? = null, signedIn: Boolean = true, prepare: UpdateCenter.() -> Unit = {}): UpdateCenter {
        val center = updates.center().apply { foreground(); prepare() }
        val client = demo.client(signedIn)
        compose.setContent { CompositionLocalProvider(LocalUpdates provides center) { DemoRoot(client, route?.let { Route(it, emptyList()) }) } }
        settle()
        return center
    }
    private fun qualified(qualifiers: String) { RuntimeEnvironment.setQualifiers(qualifiers); compose.activityRule.scenario.recreate() }
    private fun arabic() = qualified("ar-rEG-ldrtl-w393dp-h852dp-notnight-420dpi")
    private fun scroll(text: String) { compose.onAllNodesWithText(text, substring = true).onFirst().performScrollTo(); settle(200) }

    private fun sheet(name: String, title: String = "D1V 2.3.0") { start(); compose.onNodeWithText(title).assertExists(); shot("update-sheet-$name") }
    @Test fun sheetLight() { look(Look.Light); sheet("light") }
    @Test fun sheetDark() { look(Look.Dark); sheet("dark") }
    @Test fun sheetChinese() { look(Look.Chinese); sheet("zh") }
    @Test fun sheetArabic() { arabic(); sheet("ar") }
    @Test fun sheetLargeText() { RuntimeEnvironment.setFontScale(2f); look(Look.Small); sheet("large") }
    @Test fun sheetTablet() { look(Look.Tablet); sheet("tablet") }

    @Test fun aPushedScreenIsNotInterrupted() {
        look(Look.Light)
        val center = start("account/about")
        compose.onNodeWithText("D1V 2.3.0").assertDoesNotExist()
        assertEquals(1193L, center.offer?.code)
    }
    @Test fun laterButton() {
        look(Look.Light)
        val center = start()
        compose.onNodeWithText("Later").performClick(); settle()
        compose.onNodeWithText("D1V 2.3.0").assertDoesNotExist()
        assertEquals(null, center.offer)
        compose.onNodeWithText("Account").performClick(); settle()
        compose.onNodeWithText("About").performScrollTo(); settle(200)
        compose.onNodeWithContentDescription("Update available", useUnmergedTree = true).assertExists()
        shot("update-account-dot")
    }

    private fun required(name: String, downloading: Boolean, title: String) {
        updates.source.body = feed(required = 1150)
        updates.source.hold = downloading
        start(signedIn = false)
        compose.onNodeWithText(title).assertExists()
        shot("update-required-${if (downloading) "downloading" else "ready"}-$name")
    }
    @Test fun requiredDownloadingLight() { look(Look.Light); required("light", true, "Update required") }
    @Test fun requiredDownloadingDark() { look(Look.Dark); required("dark", true, "Update required") }
    @Test fun requiredDownloadingChinese() { look(Look.Chinese); required("zh", true, "需要更新") }
    @Test fun requiredReadyLight() { look(Look.Light); required("light", false, "Update required") }
    @Test fun requiredReadyDark() { look(Look.Dark); required("dark", false, "Update required") }
    @Test fun requiredReadyChinese() { look(Look.Chinese); required("zh", false, "需要更新") }
    @Test fun requiredReadyLargeText() { RuntimeEnvironment.setFontScale(2f); look(Look.Small); updates.source.body = feed(required = 1150); start(); shot("update-required-ready-large") }
    @Test fun requiredFailed() {
        updates.source.body = feed(required = 1150)
        updates.source.bytes = ByteArray(1)
        look(Look.Light); start()
        compose.onNodeWithText("Try again").assertExists(); shot("update-required-failed")
        updates.source.bytes = APK
        compose.onNodeWithText("Try again").performClick(); settle()
        compose.onNodeWithText("Update now").assertExists()
    }
    @Test fun requiredStaysOnBack() {
        look(Look.Light); updates.source.body = feed(required = 1150); start()
        compose.activityRule.scenario.onActivity { it.onBackPressedDispatcher.onBackPressed() }; settle()
        compose.onNodeWithText("Update required").assertExists()
        compose.onNodeWithText("Computers").assertDoesNotExist()
    }
    @Test fun requiredAsksForThePermission() {
        look(Look.Light); updates.source.body = feed(required = 1150); start()
        compose.onNodeWithText("Update now").performClick(); settle()
        compose.onNodeWithText("Open settings").assertExists(); shot("update-required-permission")
    }
    @Test fun permissionSheet() {
        look(Look.Light); start()
        compose.onNodeWithText("Update now").performClick(); settle()
        compose.onNodeWithText("Open settings").assertExists(); shot("update-permission")
    }

    private fun about(name: String, check: String) {
        start("account/about") { putOff() }
        compose.onNodeWithText("D1V 2.3.0", substring = true).assertExists()
        scroll(check); shot("update-about-$name")
    }
    @Test fun aboutLight() { look(Look.Light); about("light", "Check for updates") }
    @Test fun aboutDark() { look(Look.Dark); about("dark", "Check for updates") }
    @Test fun aboutChinese() { look(Look.Chinese); about("zh", "检查更新") }
    @Test fun aboutUpToDate() {
        updates.source.body = null
        look(Look.Light); start("account/about")
        compose.onNodeWithText("Check for updates").performScrollTo().performClick(); settle()
        compose.onNodeWithText("D1V is up to date").assertExists(); shot("update-about-latest")
        compose.onNodeWithText("What’s new").performScrollTo().performClick(); settle()
        compose.onNodeWithText("Continue").assertExists()
    }

    private fun news(name: String, button: String) {
        updates = Updates(versionName = "2.3.0", updatedInPlace = true)
        updates.source.body = null
        val center = start()
        shot("update-news-$name")
        compose.onNodeWithText(button).performClick(); settle()
        assertEquals(false, center.whatsNewPending)
        compose.onNodeWithText(button).assertDoesNotExist()
    }
    @Test fun newsLight() { look(Look.Light); news("light", "Continue") }
    @Test fun newsDark() { look(Look.Dark); news("dark", "Continue") }
    @Test fun newsChinese() { look(Look.Chinese); news("zh", "继续") }
}

/** The line a background task's result takes in a computer's transcript. */
class TaskNoteShots : Shots() {
    @Test fun oneLineThatFoldsOut() {
        val text = "Background task \"pnpm build\" (task_9) failed with exit code 1 after 12s.\nsrc/App.tsx: error TS2304\n1 error"
        val row = Timeline().append("s", JSONObject().put("session_id", "s").put("seq", 1).put("type", "task_note").put("text", text)).rows.values.single()
        look(Look.Light)
        show { Surface { Column(Modifier.fillMaxSize().padding(16.dp)) { TranscriptSegment(Segment.Single(row), false, false, null, false) {} } } }
        compose.onNodeWithText("error TS2304", substring = true).assertDoesNotExist()
        compose.onNodeWithText("Background task", substring = true).assertDoesNotExist()
        compose.onNodeWithText("pnpm build").performClick(); settle()
        compose.onNodeWithText("error TS2304", substring = true).assertExists()
        shot("update-task-note")
    }
}
