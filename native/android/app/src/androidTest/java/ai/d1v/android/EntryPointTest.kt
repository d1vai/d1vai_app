package ai.d1v.android

import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import androidx.test.core.app.ActivityScenario
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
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
        val context = InstrumentationRegistry.getInstrumentation().targetContext
        val intent = Intent(Intent.ACTION_VIEW, Uri.parse("d1vai://login?code=offline-fixture&state=missing"))
            .setClass(context, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        ActivityScenario.launch<MainActivity>(intent).use { scenario ->
            scenario.onActivity { assertNull(it.intent.data) }
            scenario.recreate()
            scenario.onActivity { assertNull(it.intent.data) }
        }
    }
}
