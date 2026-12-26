package ai.d1v.android

import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import androidx.lifecycle.ViewModelProvider
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import androidx.test.runner.lifecycle.ActivityLifecycleCallback
import androidx.test.runner.lifecycle.ActivityLifecycleMonitorRegistry
import androidx.test.runner.lifecycle.Stage
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicReference
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotSame
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith

/** Uses the installed app's real manifest; no login, device authorization, or live endpoint. */
@RunWith(AndroidJUnit4::class)
class EntryPointTest {
    @Test fun packageAndCallbackMatchReleasedAndroidIdentity() {
        val context = InstrumentationRegistry.getInstrumentation().targetContext
        assertEquals("ai.d1v.d1vaiapp", context.packageName)
        fun resolves(uri: String): String? {
            val intent = Intent(Intent.ACTION_VIEW, Uri.parse(uri))
                .addCategory(Intent.CATEGORY_BROWSABLE).setPackage(context.packageName)
            return context.packageManager.resolveActivity(intent, PackageManager.MATCH_DEFAULT_ONLY)
                ?.activityInfo?.name
        }
        assertEquals(MainActivity::class.java.name, resolves("d1vai://login?code=fixture"))
        assertNull(resolves("d1vai://other?code=fixture"))
    }

    @Test fun unrequestedColdCallbackIsNotKeptByActivityOrReplayedOnRecreation() {
        val instrumentation = InstrumentationRegistry.getInstrumentation()
        val context = instrumentation.targetContext
        // Require the disposable, unsigned-in fixture before launching the real Activity.
        val native = context.getSharedPreferences("native_session_v1", Context.MODE_PRIVATE)
        val legacy = context.getSharedPreferences("FlutterSharedPreferences", Context.MODE_PRIVATE)
        assertFalse("Expected a clean test account", native.contains("token") || legacy.contains("flutter.auth_token"))
        assertFalse("Expected no pending browser sign-in", native.contains("pending"))
        val intent = Intent(Intent.ACTION_VIEW, Uri.parse("d1vai://login?code=offline-fixture&state=missing"))
            .addCategory(Intent.CATEGORY_BROWSABLE)
            .setClass(context, MainActivity::class.java)
            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TASK)
        // ActivityScenario 1.6.1 matches every lifecycle event against the launch Intent's
        // data URI. Our real Activity deliberately removes it in onCreate, so that observer
        // would ignore CREATED/RESUMED. Observe actual instances instead of weakening clearing.
        val monitor = ActivityLifecycleMonitorRegistry.getInstance()
        val initial = AtomicReference<MainActivity>()
        val recreated = AtomicReference<MainActivity>()
        val firstResume = CountDownLatch(1)
        val nextResume = CountDownLatch(1)
        val recreating = AtomicBoolean(false)
        val instances = linkedSetOf<MainActivity>() // accessed only on the main thread
        val callback = ActivityLifecycleCallback { activity, stage ->
            if (activity is MainActivity) {
                instances.add(activity)
                if (stage == Stage.RESUMED) {
                    if (initial.compareAndSet(null, activity)) firstResume.countDown()
                    else if (recreating.get() && activity !== initial.get() &&
                        recreated.compareAndSet(null, activity)) nextResume.countDown()
                }
            }
        }
        data class Snapshot(val uri: Uri?, val completion: Pair<Int, String?>, val signedIn: Boolean)
        fun snapshot(activity: MainActivity): Snapshot {
            instrumentation.waitForIdleSync()
            lateinit var result: Snapshot
            instrumentation.runOnMainSync {
                val state = ViewModelProvider(activity)[AppState::class.java]
                result = Snapshot(activity.intent.data, state.completion.value, state.client.hasToken())
            }
            return result
        }

        instrumentation.runOnMainSync { monitor.addLifecycleCallback(callback) }
        try {
            context.startActivity(intent)
            assertTrue("Cold callback activity did not resume", firstResume.await(30, TimeUnit.SECONDS))
            val before = snapshot(initial.get())
            assertNull(before.uri)
            assertFalse(before.signedIn)
            assertEquals(1 to context.getString(R.string.auth_callback_failure), before.completion)

            instrumentation.runOnMainSync {
                recreating.set(true)
                initial.get().recreate()
            }
            assertTrue("Recreated activity did not resume", nextResume.await(30, TimeUnit.SECONDS))
            assertNotSame(initial.get(), recreated.get())
            val after = snapshot(recreated.get())
            assertNull(after.uri)
            assertFalse(after.signedIn)
            assertEquals(before.completion, after.completion) // not a second attempt
        } finally {
            instrumentation.runOnMainSync {
                monitor.removeLifecycleCallback(callback)
                instances.filterNot { it.isDestroyed }.forEach { it.finish() }
            }
            instrumentation.waitForIdleSync()
        }
    }
}
