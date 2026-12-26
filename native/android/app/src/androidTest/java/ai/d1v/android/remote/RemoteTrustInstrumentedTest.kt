package ai.d1v.android.remote

import android.content.Context
import androidx.test.core.app.ApplicationProvider
import androidx.test.ext.junit.runners.AndroidJUnit4
import java.util.UUID
import org.junit.Assert.*
import org.junit.Test
import org.junit.runner.RunWith

/** Exercises the real AndroidKeyStore, without pairing a real host or contacting a relay. */
@RunWith(AndroidJUnit4::class)
class RemoteTrustInstrumentedTest {
    @Test fun sameAccountPinSurvivesRecreationButNeverMovesBetweenAccounts() {
        val context = ApplicationProvider.getApplicationContext<Context>()
        val a = UUID.randomUUID().toString(); val b = UUID.randomUUID().toString()
        val key = ai.d1v.android.remote.crypto.RemoteCrypto.publicKey(ai.d1v.android.remote.crypto.RemoteCrypto.newPrivateKey())
        val id = ai.d1v.android.remote.crypto.RemoteCrypto.id(key)
        val first = TrustStore(context, a)
        try {
            val device = first.identity()
            assertArrayEquals(device, TrustStore(context, a).identity())
            assertFalse(device.contentEquals(TrustStore(context, b).identity()))
            first.remember(id, key)
            assertArrayEquals(key, TrustStore(context, a).pin(id))
            assertNull(TrustStore(context, b).pin(id))
            first.forget(id)
            assertNull(TrustStore(context, a).pin(id))
        } finally {
            context.getSharedPreferences("remote.trust.v1", Context.MODE_PRIVATE).edit()
                .remove("identity:$a").remove("identity:$b").remove("host:$a:$id").commit()
        }
    }
}
