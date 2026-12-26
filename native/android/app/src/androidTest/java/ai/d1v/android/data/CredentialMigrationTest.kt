package ai.d1v.android.data

import android.content.Context
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import org.junit.Assert.*
import org.junit.Test
import org.junit.runner.RunWith

/** Install on a clean test device only. All credentials and prefs written here are synthetic. */
@RunWith(AndroidJUnit4::class)
class CredentialMigrationTest {
    @Test fun legacyUpgradeEncryptsOnlySessionAndLogoutDoesNotResurrectIt() {
        val ctx = InstrumentationRegistry.getInstrumentation().targetContext
        val legacy = ctx.getSharedPreferences("FlutterSharedPreferences", Context.MODE_PRIVATE)
        val native = ctx.getSharedPreferences("native_session_v1", Context.MODE_PRIVATE)
        native.edit().remove("token").remove(KeystoreSecrets.LEGACY_MIGRATED).commit()
        legacy.edit().putString("flutter.auth_token", "Bearer test-only")
            .putString("flutter.auth_user", """{"bearer_token":"test-only"}""")
            .putString("flutter.unrelated", "retain").commit()
        try {
            val store = KeystoreSecrets(ctx)
            assertEquals("test-only", store.get("token"))
            assertFalse(native.getString("token", "")!!.contains("test-only"))
            assertFalse(legacy.contains("flutter.auth_token"))
            assertFalse(legacy.contains("flutter.auth_user"))
            assertEquals("retain", legacy.getString("flutter.unrelated", null))
            assertTrue(native.getBoolean(KeystoreSecrets.LEGACY_MIGRATED, false))
            // Emulate an unsuccessful deletion or obsolete legacy file restored to disk.
            legacy.edit().putString("flutter.auth_token", "stale-legacy-fixture")
                .putString("flutter.auth_user", """{"bearer_token":"stale-legacy-fixture"}""").commit()
            store.set("token", null)
            assertTrue(native.getBoolean(KeystoreSecrets.LEGACY_MIGRATED, false))
            assertNull(KeystoreSecrets(ctx).get("token"))
            assertFalse(legacy.contains("flutter.auth_token"))
            assertFalse(legacy.contains("flutter.auth_user"))
            assertEquals("retain", legacy.getString("flutter.unrelated", null))
        } finally {
            legacy.edit().remove("flutter.auth_token").remove("flutter.auth_user").remove("flutter.unrelated").commit()
            native.edit().remove("token").remove(KeystoreSecrets.LEGACY_MIGRATED).commit()
        }
    }
}
