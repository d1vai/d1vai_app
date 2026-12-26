package ai.d1v.android.remote

import android.content.Context
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import ai.d1v.android.remote.crypto.RemoteCrypto
import java.security.KeyStore
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

/** Pins and persisted X25519 key are account-scoped. The encrypted blob is useless on another device. */
internal class TrustStore(context: Context, private val account: String) {
    private val prefs = context.getSharedPreferences("remote.trust.v1", Context.MODE_PRIVATE)
    private val alias = "d1v.remote.wrap.v1"
    private val key: SecretKey
        get() {
            val ks = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
            (ks.getKey(alias, null) as? SecretKey)?.let { return it }
            return KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, "AndroidKeyStore").run {
                init(KeyGenParameterSpec.Builder(alias, KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT)
                    .setBlockModes(KeyProperties.BLOCK_MODE_GCM).setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE).build())
                generateKey()
            }
        }
    private fun read(id: String): ByteArray? {
        val data = prefs.getString(id, null)?.bytes64() ?: return null
        require(data.size >= 28) { "Remote credentials are unavailable." }
        return Cipher.getInstance("AES/GCM/NoPadding").run {
            init(Cipher.DECRYPT_MODE, key, GCMParameterSpec(128, data.copyOfRange(0, 12)))
            updateAAD(id.toByteArray()); doFinal(data, 12, data.size - 12)
        }
    }
    private fun write(id: String, data: ByteArray) {
        val cipher = Cipher.getInstance("AES/GCM/NoPadding").apply { init(Cipher.ENCRYPT_MODE, key); updateAAD(id.toByteArray()) }
        check(prefs.edit().putString(id, (cipher.iv + cipher.doFinal(data)).b64()).commit()) { "Could not save remote credentials." }
    }
    fun identity(): ByteArray = synchronized(lock) {
        val keyId = "identity:$account"
        read(keyId) ?: RemoteCrypto.newPrivateKey().also { write(keyId, it) }
    }
    fun pin(host: String): ByteArray? = synchronized(lock) { read("host:$account:$host") }
    fun remember(host: String, key: ByteArray) = synchronized(lock) { write("host:$account:$host", key) }
    fun forget(host: String) = synchronized(lock) { prefs.edit().remove("host:$account:$host").commit() }
    companion object { private val lock = Any() }
}
