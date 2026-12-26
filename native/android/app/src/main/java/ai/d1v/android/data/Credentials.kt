package ai.d1v.android.data

import android.content.Context
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import java.security.KeyStore
import java.util.Base64
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

internal interface Secrets {
    fun get(name: String): String?
    fun set(name: String, value: String?)
}

/** Only ciphertext reaches preferences; backups are disabled in the application manifest. */
internal class KeystoreSecrets(context: Context) : Secrets {
    private val prefs = context.getSharedPreferences("native_session_v1", Context.MODE_PRIVATE)
    private val alias = "ai.d1v.android.native_session_v1"

    companion object { internal const val LEGACY_MIGRATED = "legacy_migration_complete_v1" }

    init {
        // The legacy Dart StorageService uses SharedPreferences.getInstance() and its "flutter." prefix.
        // Remove the old cached account too: several previous versions serialized bearer_token into it.
        try {
            val legacy = context.getSharedPreferences("FlutterSharedPreferences", Context.MODE_PRIVATE)
            if (!prefs.getBoolean(LEGACY_MIGRATED, false)) {
                // The presence of any native ciphertext takes precedence over legacy credentials, even
                // if the key is temporarily locked. Never resurrect a stale legacy sign-in in that case.
                val prior = if (prefs.contains("token")) null else
                    runCatching { legacy.getString("flutter.auth_token", null) }.getOrNull()?.let(::normalizedCredential)
                if (prior != null) set("token", prior) // ciphertext + completion marker committed atomically
                else check(prefs.edit().putBoolean(LEGACY_MIGRATED, true).commit()) { "Could not mark account migration" }
            }
            // Marker MUST be durable before attempting deletion. If that cleanup fails, retry it on a
            // future launch, but never import the old credential again after native logout.
            if (legacy.contains("flutter.auth_token") || legacy.contains("flutter.auth_user"))
                legacy.edit().remove("flutter.auth_token").remove("flutter.auth_user").commit()
        } catch (_: Exception) {
            // Can be retried on next launch. Never log the old credential or a serialized account.
        }
    }
    private fun key(): SecretKey {
        val store = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
        (store.getKey(alias, null) as? SecretKey)?.let { return it }
        return KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, "AndroidKeyStore").apply {
            init(KeyGenParameterSpec.Builder(alias, KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT)
                .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
                .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE).build())
        }.generateKey()
    }

    @Synchronized
    override fun get(name: String): String? {
        val raw = prefs.getString(name, null) ?: return null
        return try {
            val parts = raw.split(':', limit = 2)
            require(parts.size == 2)
            val (iv, data) = parts.map { Base64.getDecoder().decode(it) }
            Cipher.getInstance("AES/GCM/NoPadding").run {
                init(Cipher.DECRYPT_MODE, key(), GCMParameterSpec(128, iv))
                updateAAD(name.toByteArray())
                doFinal(data).toString(Charsets.UTF_8)
            }
        } catch (_: java.security.GeneralSecurityException) {
            // Device key may be temporarily unavailable. Do not erase encrypted state on read failure.
            null
        } catch (_: IllegalArgumentException) {
            prefs.edit().remove(name).commit()
            null
        }
    }

    @Synchronized
    override fun set(name: String, value: String?) {
        val edit = prefs.edit()
        // Also mark completion on every native sign-in/sign-out, including installs upgraded from
        // builds that predate the migration marker. Import and marker persist in one transaction.
        if (name == "token") edit.putBoolean(LEGACY_MIGRATED, true)
        if (value == null) {
            edit.remove(name)
        } else {
            val c = Cipher.getInstance("AES/GCM/NoPadding")
            c.init(Cipher.ENCRYPT_MODE, key())
            c.updateAAD(name.toByteArray())
            val encrypted = c.doFinal(value.toByteArray())
            edit.putString(name, listOf(c.iv, encrypted).joinToString(":") { Base64.getEncoder().encodeToString(it) })
        }
        check(edit.commit()) { "Could not save account state" }
    }
}
