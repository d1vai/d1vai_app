package ai.d1v.android.screens

import android.content.Context
import androidx.activity.ComponentActivity
import androidx.compose.runtime.Composable
import androidx.compose.ui.test.junit4.AndroidComposeTestRule
import androidx.compose.ui.test.junit4.createAndroidComposeRule
import androidx.test.core.app.ApplicationProvider
import androidx.test.ext.junit.rules.ActivityScenarioRule
import androidx.test.ext.junit.runners.AndroidJUnit4
import ai.d1v.android.demo.Demo
import ai.d1v.android.demo.DemoRoot
import ai.d1v.android.ui.D1vTheme
import ai.d1v.android.ui.Route
import com.github.takahirom.roborazzi.ExperimentalRoborazziApi
import com.github.takahirom.roborazzi.captureScreenRoboImage
import org.junit.Assert.assertEquals
import org.junit.Rule
import org.junit.runner.RunWith
import org.robolectric.RuntimeEnvironment
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode

/**
 * Draws screens of the demo to `app/build/shots/<name>.png`. One subclass per feature, one test per
 * screen or small group. The pictures are for looking at; the assertions are the test.
 */
@RunWith(AndroidJUnit4::class)
@GraphicsMode(GraphicsMode.Mode.NATIVE)
@Config(sdk = [34])
abstract class Shots {
    @get:Rule val compose: AndroidComposeTestRule<ActivityScenarioRule<ComponentActivity>, ComponentActivity> = createAndroidComposeRule<ComponentActivity>()
    internal val demo = Demo.standard()

    enum class Look(val qualifiers: String) {
        Light("en-rUS-w393dp-h852dp-notnight-420dpi"), Dark("en-rUS-w393dp-h852dp-night-420dpi"),
        Chinese("zh-rCN-w393dp-h852dp-notnight-420dpi"), Small("ja-rJP-w360dp-h640dp-notnight-420dpi"),
        Tablet("en-rUS-w1180dp-h820dp-land-notnight-240dpi"),
    }

    /** Must be called first in a test: it recreates the activity with the look's size, theme and language. */
    fun look(look: Look) { RuntimeEnvironment.setQualifiers(look.qualifiers); compose.activityRule.scenario.recreate() }

    /** Opens the signed-in demo at a route, e.g. `open("project", "atlas", "Atlas")`, and waits until it is idle. */
    fun open(route: String? = null, vararg args: String, signedIn: Boolean = true) {
        ApplicationProvider.getApplicationContext<Context>().getSharedPreferences("d1v_appearance", 0).edit().clear().commit()
        val client = demo.client(signedIn)
        compose.setContent { DemoRoot(client, route?.let { Route(it, args.toList()) }) }
        settle()
    }
    fun show(dark: Boolean = false, content: @Composable () -> Unit) { compose.setContent { D1vTheme(dark, content) }; settle() }

    /** Network replies arrive on other threads, so idle alone is not enough. */
    fun settle(millis: Long = 600) {
        val end = System.currentTimeMillis() + millis
        while (System.currentTimeMillis() < end) { compose.mainClock.advanceTimeBy(100); org.robolectric.shadows.ShadowLooper.idleMainLooper(); Thread.sleep(20) }
    }
    @OptIn(ExperimentalRoborazziApi::class)
    fun shot(name: String) { captureScreenRoboImage("build/shots/$name.png") }
    fun assertNothingMissing() = assertEquals("Requests the demo does not answer", emptySet<String>(), demo.missing.toSet())
}
