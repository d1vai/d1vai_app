package ai.d1v.android.ui

import android.content.ContentValues
import android.content.Context
import android.graphics.Bitmap
import android.os.Build
import android.os.Environment
import android.os.Handler
import android.os.HandlerThread
import android.os.SystemClock
import android.provider.MediaStore
import android.view.FrameMetrics
import android.view.Window
import android.view.WindowManager
import androidx.activity.ComponentActivity
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Button
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.SideEffect
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.getValue
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.luminance
import androidx.compose.ui.semantics.SemanticsProperties
import androidx.compose.ui.test.*
import androidx.compose.ui.test.junit4.createAndroidComposeRule
import androidx.core.view.ViewCompat
import androidx.core.view.WindowCompat
import androidx.core.view.WindowInsetsCompat
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.filters.SdkSuppress
import androidx.test.platform.app.InstrumentationRegistry
import ai.d1v.android.R
import ai.d1v.android.data.*
import ai.d1v.android.remote.Computer
import ai.d1v.android.remote.ComputerCard
import ai.d1v.android.remote.PairingPanel
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.flow
import org.json.JSONArray
import org.json.JSONObject
import org.junit.After
import org.junit.Assert.*
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import kotlin.math.ceil

/**
 * Real Compose routes on a disposable emulator with a completely synthetic repository.
 * No login endpoint, live project, browser navigation or paired computer is contacted.
 * Evidence is written to the emulator Downloads folder, not to the source tree.
 */
@RunWith(AndroidJUnit4::class)
@SdkSuppress(minSdkVersion = 29)
class ResponsiveWorkspaceTest {
    @get:Rule val compose = createAndroidComposeRule<ComponentActivity>()
    private val instrumentation get() = InstrumentationRegistry.getInstrumentation()
    private val context get() = instrumentation.targetContext
    private val args get() = InstrumentationRegistry.getArguments()
    private val profile get() = args.getString("d1vQaProfile", "local").safeLabel()
    private val revision get() = args.getString("d1vQaRevision", "current").safeLabel()
    private val preference get() = context.getSharedPreferences("d1v_appearance", Context.MODE_PRIVATE)
    private var savedAppearance: String? = null
    private var changedAppearance = false
    private fun String.safeLabel() = replace(Regex("[^A-Za-z0-9_-]"), "_").take(32)
    private fun label(id: Int) = context.getString(id)

    private fun appearance(theme: String) {
        if (!changedAppearance) {
            savedAppearance = preference.getString("appearance", null)
            changedAppearance = true
        }
        check(preference.edit().putString("appearance", theme).commit())
        compose.runOnUiThread {
            WindowCompat.setDecorFitsSystemWindows(compose.activity.window, false)
            compose.activity.window.setSoftInputMode(WindowManager.LayoutParams.SOFT_INPUT_ADJUST_RESIZE)
        }
    }

    @After fun restoreAppearance() {
        if (changedAppearance) check(preference.edit().putString("appearance", savedAppearance).commit())
    }

    private class Fixture(private val historyRows: Int = 6) :
        WorkspaceApi, CommunityCatalogApi, ProjectInspectorApi, AccountProfileApi {
        var signedIn = false
        var account = "fixture-one"
        var submits = 0
        var latest = ""
        override fun hasToken() = signedIn
        override fun signOut() { signedIn = false }
        override fun beginBrowserLogin(): String = error("No browser in fixture")
        override suspend fun completeBrowserLogin(callback: String) = error("No auth endpoint in fixture")
        override suspend fun requestCode(email: String) = error("No OTP in fixture")
        override suspend fun loginPassword(email: String, password: String) = error("No password in fixture")
        override suspend fun loginCode(email: String, code: String) = error("No OTP in fixture")
        override suspend fun me() = Account(account, "Alex · Demo account", "alex@example.invalid")
        override suspend fun membership() = "Demo plan"
        override suspend fun organizations() = listOf(Organization("design", "Studio team"))
        override suspend fun projects(organizationId: String?) = if (account == "fixture-one") listOf(
            Project("atlas", "Atlas workspace", "Design system and release notes", "active"),
            Project("harbor", "Harbor docs", "Developer documentation", "active"),
            Project("orbit", "Orbit dashboard", "Usage reports and analytics", "active"),
        ) else listOf(Project("new", "New account workspace", "Separate synthetic account", "active"))
        override suspend fun createProject(name: String, prompt: String, organizationId: String?) =
            error("No project creation in fixture")
        override suspend fun files(projectId: String) = listOf("README.md", "src/App.kt")
        override suspend fun file(projectId: String, path: String) = "Synthetic file for $projectId"
        override suspend fun models() = listOf("demo-model", "demo-fast")
        override suspend fun history(projectId: String, before: ChatRow?): List<ChatRow> {
            if (before != null) return emptyList()
            return (1..historyRows).map { i ->
                val text = when (i) {
                    historyRows -> "Build checks passed for $projectId.\n\n```kotlin\nval status = \"ready\"\nprintln(status)\n```\nThe release checklist is ready."
                    historyRows - 1 -> "Please review the build and explain the next steps."
                    else -> "Fixture message $i for $projectId. This is synthetic development history."
                }
                ChatRow("$projectId-$i", if (i % 2 == 0) "assistant" else "user",
                    text, "2026-01-01T00:${(i / 60).toString().padStart(2,'0')}:${(i % 60).toString().padStart(2,'0')}Z",
                    "run-$projectId")
            }
        }
        override suspend fun activeSession(projectId: String): Run? = null
        override suspend fun execute(projectId: String, prompt: String, sessionId: String?, model: String?, engine: String): Run {
            check(signedIn && projectId == "atlas") { "Unexpected fixture command" }
            submits++
            latest = if (historyRows > 6) streamText(submits) else "Fixture reply: checklist reviewed."
            return Run("run-$projectId", turnId = "fixture-$submits")
        }
        override suspend fun cancel(sessionId: String) = Unit
        override fun chatFrames(run: Run) = flow {
            val turn = submits
            if (historyRows > 6) {
                for (i in 1..160) {
                    emit(ChatRow("delta-$turn", "assistant", "chunk-$i ", sessionId = run.id, delta = true))
                    if (i % 10 == 0) delay(10)
                }
                emit(ChatRow("delta-$turn", "assistant", streamText(turn), sessionId = run.id, terminal = true))
            } else emit(ChatRow("reply-$turn", "assistant", latest, sessionId = run.id, terminal = true))
        }
        override suspend fun inspect(projectId: String, section: InspectorSection) =
            listOf(InspectorRecord("Demo ${section.name.lowercase()}", "Synthetic read-only metadata"))
        override suspend fun catalog(kind: CatalogKind, query: String, offset: Int, limit: Int) =
            listOf(CatalogItem("one", "one", "Example component", "Synthetic catalog", "Demo author"))
        override suspend fun catalogPost(slug: String) =
            CatalogItem(slug, slug, "Example component", "Synthetic catalog", "Demo author", "Fixture detail")
        override suspend fun profile() = EditableProfile("Example Studio", "https://example.invalid", "Software", account)
        override suspend fun updateProfile(before: EditableProfile, after: EditableProfile) = Unit
        override suspend fun usage() = PlanUsage("Demo plan", 3, 20, 1200, 3600, false, "Small", 2, null, null, true)
        private fun streamText(turn: Int) = (1..160).joinToString("") { "chunk-$it " } + "QA stream completed $turn"
    }

    private fun click(text: String) =
        compose.onNode(hasText(text) and hasClickAction()).assertIsDisplayed().performClick()
    private fun textShown(text: String) = compose.onNodeWithText(text, substring = true).assertIsDisplayed()
    private fun assertTarget(text: String) {
        val node = compose.onNode(hasText(text) and hasClickAction()).assertIsDisplayed()
        val bounds = node.fetchSemanticsNode().touchBoundsInRoot
        val density = compose.activity.resources.displayMetrics.density
        // Check semantics hit bounds (including Compose minimum touch expansion), not glyph bounds.
        assertTrue("Touch target is too narrow: $text", bounds.width / density >= 47.5f)
        assertTrue("Touch target is too short: $text", bounds.height / density >= 47.5f)
    }

    private fun metadata(): JSONObject {
        val config = compose.activity.resources.configuration
        val metrics = compose.activity.resources.displayMetrics
        if (profile == "phone") {
            assertTrue("Expected compact profile", config.screenWidthDp < 600)
            assertEquals("Phone font scale", 1f, config.fontScale, .02f)
        }
        if (profile == "tablet") {
            assertTrue("Expected wide profile", config.screenWidthDp >= 720)
            assertEquals("Tablet large-font scale", 1.3f, config.fontScale, .02f)
        }
        return JSONObject().put("profile", profile).put("revision", revision)
            .put("sdk", Build.VERSION.SDK_INT).put("locale", config.locales[0].toLanguageTag())
            .put("widthDp", config.screenWidthDp).put("heightDp", config.screenHeightDp)
            .put("densityDpi", metrics.densityDpi).put("fontScale", config.fontScale.toDouble())
            .put("environment", "debug instrumentation; offline synthetic repository, no production measurement")
    }

    /** MediaStore Downloads survives instrumentation/APK cleanup and can be pulled before emulator shutdown. */
    private fun writeEvidence(name: String, mime: String, write: (java.io.OutputStream) -> Unit) {
        val resolver = context.contentResolver
        val values = ContentValues().apply {
            put(MediaStore.MediaColumns.DISPLAY_NAME, name)
            put(MediaStore.MediaColumns.MIME_TYPE, mime)
            put(MediaStore.MediaColumns.RELATIVE_PATH, Environment.DIRECTORY_DOWNLOADS + "/d1v-native-qa")
            put(MediaStore.MediaColumns.IS_PENDING, 1)
        }
        val uri = checkNotNull(resolver.insert(MediaStore.Downloads.EXTERNAL_CONTENT_URI, values))
        try {
            checkNotNull(resolver.openOutputStream(uri, "w")).use(write)
            resolver.update(uri, ContentValues().apply { put(MediaStore.MediaColumns.IS_PENDING, 0) }, null, null)
        } catch (error: Throwable) {
            resolver.delete(uri, null, null)
            throw error
        }
    }
    private fun evidenceJson(name: String, doc: JSONObject) =
        writeEvidence("$revision-$profile-$name.json", "application/json") { it.write(doc.toString(2).toByteArray()) }
    private fun screenshot(theme: String, name: String, entries: JSONArray) {
        compose.waitForIdle()
        instrumentation.waitForIdleSync()
        val bitmap = checkNotNull(instrumentation.uiAutomation.takeScreenshot()) { "No emulator screenshot" }
        val file = "$revision-$profile-$theme-$name.png"
        try {
            val width = bitmap.width; val height = bitmap.height
            var keyboard = false
            compose.runOnUiThread {
                keyboard = ViewCompat.getRootWindowInsets(compose.activity.window.decorView)
                    ?.isVisible(WindowInsetsCompat.Type.ime()) == true
            }
            writeEvidence(file, "image/png") { check(bitmap.compress(Bitmap.CompressFormat.PNG, 100, it)) }
            entries.put(JSONObject().put("file", file).put("screen", name)
                .put("widthPx", width).put("heightPx", height).put("imeVisible", keyboard))
        } finally { bitmap.recycle() }
    }

    @Test fun lightScreensAndInteraction() = visualJourney("light")
    @Test fun darkScreensAndInteraction() = visualJourney("dark")

    private fun visualJourney(theme: String) {
        appearance(theme)
        val doc = metadata().put("theme", theme)
        val entries = JSONArray(); doc.put("screens", entries)
        val palette = JSONObject()
        val repo = Fixture()
        val epoch = mutableIntStateOf(0)
        compose.setContent {
            WorkspaceRoot(repo, authRevision = epoch.intValue,
                openBrowser = { error("Unexpected browser") }, terminal = { Text("Terminal fixture route only") }) { back ->
                val scheme = MaterialTheme.colorScheme
                SideEffect {
                    fun ratio(fg: Color, bg: Color): Double {
                        val a = fg.luminance().toDouble(); val b = bg.luminance().toDouble()
                        return (maxOf(a, b) + .05) / (minOf(a, b) + .05)
                    }
                    palette.put("onSurface/surface", ratio(scheme.onSurface, scheme.surface))
                    palette.put("onPrimary/primary", ratio(scheme.onPrimary, scheme.primary))
                    palette.put("onSurfaceVariant/surfaceVariant", ratio(scheme.onSurfaceVariant, scheme.surfaceVariant))
                    palette.put("onSecondaryContainer/secondaryContainer", ratio(scheme.onSecondaryContainer, scheme.secondaryContainer))
                }
                var pairing by remember { mutableStateOf(false) }
                Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(16.dp),
                    verticalArrangement = Arrangement.spacedBy(12.dp)) {
                    Text("Synthetic remote panels · no connected computer", style = MaterialTheme.typography.labelMedium)
                    if (pairing) PairingPanel("123456") { pairing = false }
                    else {
                        ComputerCard(Computer("example-online", "Studio Mac · Example", "macos", "", true)) { pairing = true }
                        ComputerCard(Computer("example-offline", "Offline workstation", "windows", "", false)) { error("Offline host clicked") }
                    }
                    Button(onClick = back) { Text("Return from fixture computer") }
                }
            }
        }
        try {
            assertTarget(label(R.string.ui_browser))
            assertTarget(label(R.string.ui_email_option))
            screenshot(theme, "01-login", entries)
            // Switch the in-memory repository only; the real sign-in implementation is not invoked.
            compose.runOnIdle { repo.signedIn = true; epoch.intValue++ }
            textShown("Atlas workspace")
            assertTarget(label(R.string.ui_new_project))
            for (destination in listOf(R.string.ui_projects, R.string.ui_computers, R.string.ui_terminal,
                R.string.ui_community, R.string.ui_account)) assertTarget(label(destination))
            screenshot(theme, "02-projects", entries)
            click("Atlas workspace")
            assertTarget(label(R.string.ui_start_chat))
            screenshot(theme, "03-overview", entries)
            click(label(R.string.ui_start_chat))
            textShown("Build checks passed for atlas.")
            textShown("val status = \"ready\"")
            screenshot(theme, "04-chat", entries)
            val composer = compose.onNodeWithTag("composer").assertIsDisplayed()
            composer.performClick().performTextInput("Review the release checklist")
            composer.assertTextContains("Review the release checklist")
            assertTarget(label(R.string.ui_send))
            screenshot(theme, "05-draft", entries)
            // Hide the keyboard for the model-sheet assertion, not for the preceding evidence.
            compose.runOnUiThread {
                WindowCompat.getInsetsController(compose.activity.window, compose.activity.window.decorView)
                    .hide(WindowInsetsCompat.Type.ime())
            }
            compose.onNode(hasText("Codex", substring = true) and hasClickAction()).performClick()
            textShown("demo-model")
            screenshot(theme, "06-model-picker", entries)
            click(label(R.string.ui_done))
            composer.assertTextContains("Review the release checklist")
            click(label(R.string.ui_send))
            textShown("Fixture reply: checklist reviewed.")
            compose.runOnIdle { assertEquals(1, repo.submits) }
            click(label(R.string.ui_back))
            click(label(R.string.ui_back))
            click("Harbor docs")
            click(label(R.string.ui_start_chat))
            textShown("Build checks passed for harbor.")
            compose.onNodeWithText("Fixture reply: checklist reviewed.").assertDoesNotExist()
            assertEquals("", composer.fetchSemanticsNode().config[SemanticsProperties.EditableText].text)
            click(label(R.string.ui_back))
            click(label(R.string.ui_back))
            click(label(R.string.ui_account))
            textShown("Alex · Demo account")
            screenshot(theme, "07-account", entries)
            compose.onNodeWithText("Demo plan").performScrollTo().assertIsDisplayed()
            screenshot(theme, "08-account-usage", entries)
            click(label(R.string.ui_computers))
            textShown("Studio Mac · Example")
            textShown("Offline workstation")
            compose.onAllNodes(hasText(label(R.string.remote_connect)) and hasClickAction()).assertCountEquals(1)
            assertTarget(label(R.string.remote_connect))
            screenshot(theme, "09-remote-components-fixture", entries)
            click(label(R.string.remote_connect))
            textShown("123 456")
            textShown(label(R.string.remote_wait_approval))
            compose.onNode(hasText(label(R.string.remote_enable)) and hasClickAction()).assertDoesNotExist()
            screenshot(theme, "10-pairing-component-fixture", entries)
            click(label(R.string.remote_cancel_pair))
            click("Return from fixture computer")
            // Palette from the actual WorkspaceRoot theme, not a screenshot pixel estimate.
            compose.runOnIdle {
                assertEquals(4, palette.length())
                for (key in palette.keys()) assertTrue("Low semantic color contrast: $key", palette.getDouble(key) >= 4.5)
                doc.put("paletteContrast", palette)
            }
            // Account replacement invalidates navigation and editable state even when the API object is reused.
            compose.runOnIdle { repo.account = "fixture-two"; epoch.intValue++ }
            textShown("New account workspace")
            compose.onNodeWithText("Atlas workspace").assertDoesNotExist()
            doc.put("passed", true)
        } finally { evidenceJson("$theme-screens", doc) }
    }

    @Suppress("DEPRECATION")
    @Test fun boundedChatWorkload() {
        appearance("dark")
        val doc = metadata().put("historyRows", 200).put("deltaFramesPerTurn", 160)
            .put("fixtureDelayMs", 160).put("repetitions", 3)
            .put("method", "wall-clock route-to-visible and send-to-final-visible; includes test synchronization and synthetic delay")
        val repo = Fixture(historyRows = 200).apply { signedIn = true }
        val measurements = JSONArray(); doc.put("runs", measurements)
        compose.setContent {
            WorkspaceRoot(repo, openBrowser = { error("Unexpected browser") },
                terminal = { Text("Fixture terminal") }) { back ->
                Button(onClick = back) { Text("Fixture computer") }
            }
        }
        // Debug frame timings are descriptive only; no threshold or release-FPS claim.
        val frames = mutableListOf<Long>()
        var dropped = 0
        val thread = HandlerThread("d1v-qa-frame-metrics").apply { start() }
        val callback = Window.OnFrameMetricsAvailableListener { _, metric, lost ->
            synchronized(frames) {
                val ns = metric.getMetric(FrameMetrics.TOTAL_DURATION)
                if (ns > 0) frames.add(ns)
                dropped += lost
            }
        }
        compose.runOnUiThread {
            compose.activity.window.addOnFrameMetricsAvailableListener(callback, Handler(thread.looper))
            doc.put("refreshRateHz", compose.activity.windowManager.defaultDisplay.refreshRate.toDouble())
        }
        try {
            repeat(3) { n ->
                val start = SystemClock.elapsedRealtimeNanos()
                click("Atlas workspace")
                click(label(R.string.ui_start_chat))
                textShown("Build checks passed for atlas.")
                val navigationMs = (SystemClock.elapsedRealtimeNanos() - start) / 1e6
                val list = compose.onNode(hasScrollToIndexAction() and hasAnyAncestor(hasTestTag("chat:atlas")))
                // Same deterministic scroll task for all repetitions.
                val scrollStart = SystemClock.elapsedRealtimeNanos()
                list.performTouchInput { swipeDown(durationMillis = 360) }
                list.performScrollToIndex(1)
                textShown("Fixture message 1 for atlas.")
                compose.onNodeWithTag("jump-latest").assertIsDisplayed().performClick()
                textShown("Build checks passed for atlas.")
                val scrollMs = (SystemClock.elapsedRealtimeNanos() - scrollStart) / 1e6
                val composer = compose.onNodeWithTag("composer")
                composer.performTextInput("Synthetic workload ${n + 1}")
                val sendStart = SystemClock.elapsedRealtimeNanos()
                click(label(R.string.ui_send))
                compose.waitUntil(15_000) {
                    compose.onAllNodesWithText("QA stream completed ${n + 1}", substring = true).fetchSemanticsNodes().isNotEmpty()
                }
                textShown("QA stream completed ${n + 1}")
                val sendMs = (SystemClock.elapsedRealtimeNanos() - sendStart) / 1e6
                compose.runOnIdle { assertEquals(n + 1, repo.submits) }
                measurements.put(JSONObject().put("run", n + 1).put("navigationMs", navigationMs)
                    .put("scrollToEarlierAndJumpLatestMs", scrollMs).put("sendToFinalVisibleMs", sendMs))
                click(label(R.string.ui_back))
                click(label(R.string.ui_back))
            }
            doc.put("passed", true)
        } finally {
            compose.runOnUiThread { compose.activity.window.removeOnFrameMetricsAvailableListener(callback) }
            thread.quitSafely(); thread.join(2000)
            synchronized(frames) {
                val sorted = frames.sorted()
                val refresh = doc.optDouble("refreshRateHz", 60.0)
                val frameBudget = 1e9 / refresh
                doc.put("frameSamples", sorted.size).put("droppedCallbacks", dropped)
                if (sorted.isNotEmpty()) {
                    fun pct(p: Double) = sorted[(ceil(p * sorted.size).toInt() - 1).coerceIn(sorted.indices)] / 1e6
                    doc.put("frameDurationP50Ms", pct(.5)).put("frameDurationP95Ms", pct(.95))
                        .put("framesOverRefreshBudget", sorted.count { it > frameBudget })
                }
            }
            evidenceJson("chat-workload", doc)
        }
    }
}
