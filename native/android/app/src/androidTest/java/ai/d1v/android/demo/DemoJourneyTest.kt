package ai.d1v.android.demo

import android.content.ContentValues
import android.content.Context
import android.content.Intent
import android.content.pm.ActivityInfo
import android.graphics.Bitmap
import android.os.Environment
import android.provider.MediaStore
import androidx.compose.ui.test.*
import androidx.compose.ui.test.junit4.createEmptyComposeRule
import androidx.core.view.ViewCompat
import androidx.core.view.WindowInsetsCompat
import androidx.test.core.app.ActivityScenario
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.filters.SdkSuppress
import androidx.test.platform.app.InstrumentationRegistry
import org.junit.After
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith

/**
 * The demo on a real window: navigation, the keyboard, rotation and the system bars. What the
 * screens look like is covered by the JVM `Shots`; this is for what only a device can show.
 * Nothing leaves the device. Pictures go to Downloads/d1v-native-qa.
 */
@OptIn(ExperimentalTestApi::class)
@RunWith(AndroidJUnit4::class)
@SdkSuppress(minSdkVersion = 29)
class DemoJourneyTest {
    @get:Rule val compose = createEmptyComposeRule()
    private val instrumentation = InstrumentationRegistry.getInstrumentation()
    private val context = instrumentation.targetContext
    private val appearance = context.getSharedPreferences("d1v_appearance", Context.MODE_PRIVATE)
    private val profile = InstrumentationRegistry.getArguments().getString("d1vQaProfile", "local").filter { it.isLetterOrDigit() }
    private var scenario: ActivityScenario<DemoActivity>? = null

    @After fun close() { scenario?.close(); appearance.edit().clear().commit() }

    private fun start(theme: String) {
        appearance.edit().putString("appearance", theme).commit()
        scenario = ActivityScenario.launch(Intent(context, DemoActivity::class.java))
        shown("Bloom Florist")
    }

    /** Replies come from other threads, so wait for the text rather than for an idle screen. */
    private fun shown(text: String) = shown(hasText(text, substring = true))
    private fun shown(what: SemanticsMatcher) = compose.waitUntilAtLeastOneExists(what, 10_000)
    private fun tap(what: SemanticsMatcher) { shown(what); compose.onAllNodes(what).onFirst().performClick() }
    private fun tap(text: String) = tap(hasText(text) and hasClickAction())
    private fun tab(name: String) = tap(hasText(name) and isSelectable())
    private fun back() = tap(hasContentDescription("Back"))

    private fun picture(name: String) {
        compose.waitForIdle()
        Thread.sleep(500) // presented, not only drawn
        val bitmap = checkNotNull(instrumentation.uiAutomation.takeScreenshot())
        val resolver = context.contentResolver
        val uri = checkNotNull(resolver.insert(MediaStore.Downloads.EXTERNAL_CONTENT_URI, ContentValues().apply {
            put(MediaStore.MediaColumns.DISPLAY_NAME, "$profile-$name.png")
            put(MediaStore.MediaColumns.MIME_TYPE, "image/png")
            put(MediaStore.MediaColumns.RELATIVE_PATH, Environment.DIRECTORY_DOWNLOADS + "/d1v-native-qa")
        }))
        checkNotNull(resolver.openOutputStream(uri)).use { bitmap.compress(Bitmap.CompressFormat.PNG, 100, it) }
        bitmap.recycle()
    }

    @Test fun light() = journey("light")
    @Test fun dark() = journey("dark")

    private fun journey(theme: String) {
        start(theme)
        picture("$theme-1-projects")
        tap(hasText("Bloom Florist", substring = true) and hasClickAction())
        shown("Deployments")
        picture("$theme-2-project")
        back(); shown("Trailhead")
        tab("Computers"); shown("MacBook Pro")
        picture("$theme-3-computers")
        tap(hasText("MacBook Pro", substring = true) and hasClickAction())
        shown("Fix docs links")
        picture("$theme-4-sessions")
        back(); shown("Mac Studio") // the tabs are hidden inside a computer
        tab("Community"); shown("Posts")
        picture("$theme-5-community")
        tab("Account"); shown("alex@example.com")
        picture("$theme-6-account")
    }

    @Test fun chatKeepsTheDraftAboveTheKeyboardAndAcrossRotation() {
        appearance.edit().putString("appearance", "light").commit()
        scenario = ActivityScenario.launch(Intent(context, DemoActivity::class.java).putExtra("route", "chat")
            .putExtra("args", arrayOf("demo-1", "Bloom Florist")))
        shown("slot picker")
        compose.onNodeWithTag("composer").performClick().performTextInput("Add a gift note")
        var keyboard = 0
        compose.waitUntil(10_000) {
            scenario!!.onActivity { keyboard = ViewCompat.getRootWindowInsets(it.window.decorView)?.getInsets(WindowInsetsCompat.Type.ime())?.bottom ?: 0 }
            keyboard > 0
        }
        picture("chat-1-keyboard")
        val height = context.resources.displayMetrics.heightPixels
        val composer = compose.onNodeWithTag("composer").fetchSemanticsNode().boundsInWindow
        assertTrue("The keyboard ($keyboard of $height) covers the composer $composer", composer.bottom <= height - keyboard + 1)
        scenario!!.onActivity { it.requestedOrientation = ActivityInfo.SCREEN_ORIENTATION_LANDSCAPE }
        compose.waitUntil(10_000) { landscape() }
        compose.onNodeWithTag("composer").assertTextContains("Add a gift note")
        picture("chat-2-landscape")
        scenario!!.onActivity { it.requestedOrientation = ActivityInfo.SCREEN_ORIENTATION_PORTRAIT }
        compose.waitUntil(10_000) { !landscape() }
        compose.onNodeWithTag("composer").assertTextContains("Add a gift note")
    }

    private fun landscape(): Boolean {
        var wide = false
        scenario!!.onActivity { wide = it.window.decorView.width > it.window.decorView.height }
        return wide
    }
}
