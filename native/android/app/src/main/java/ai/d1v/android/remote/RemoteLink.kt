package ai.d1v.android.remote

import ai.d1v.android.remote.crypto.RemoteCrypto
import java.io.ByteArrayOutputStream
import java.io.IOException
import kotlinx.coroutines.*
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import org.json.JSONObject

/**
 * Why a connection failed, as a short code; the screens put it into words. We never fall back to plaintext.
 * Only the failures listed as retryable are tried again: the others would fail the same way, or concern trust.
 */
internal class RemoteFailure(val reason: String) : IOException(reason) {
    val retryable = reason in setOf("network", "offline", "unavailable", "too_many", "too_large", "bad_request", "busy", "timeout")
    companion object {
        fun ofStatus(status: Int) = RemoteFailure(when (status) {
            400 -> "bad_request"; 401, 403 -> "unauthorized"; 402 -> "paused"; 404 -> "turned_off"
            429 -> "too_many"; 503 -> "offline"; else -> "unavailable"
        })
        fun ofClose(code: Int) = RemoteFailure(when (code) {
            4402 -> "paused"; 4403 -> "removed"; 4409 -> "replaced"; 4410 -> "offline"; 1009 -> "too_large"; else -> "network"
        })
        /** An `error` frame from the computer. */
        fun ofFrame(code: String) = RemoteFailure(if (code in setOf("not_paired", "bad_handshake", "busy", "version")) code else "protocol")
    }
}

/** The computer answered a request with an error; its own words. */
internal class RemoteRejected(message: String) : IOException(message)

internal interface Wire {
    fun write(frame: JSONObject)
    suspend fun next(): JSONObject
    fun close()
}

private suspend fun Wire.expect(kind: String, time: Long): JSONObject {
    val value = withTimeoutOrNull(time) { next() } ?: throw RemoteFailure("timeout")
    if (value.optString("k") != kind) throw RemoteFailure("protocol")
    return value
}

/** Host shows and approves the same numeric code; no phone-side shortcut may grant trust. */
internal suspend fun pair(wire: Wire, deviceKey: ByteArray, host: Computer, describe: String, onCode: (String) -> Unit): ByteArray {
    val pub = RemoteCrypto.publicKey(deviceKey)
    val nonce = RemoteCrypto.randomNonce()
    try {
        wire.write(obj("k" to "pair_request", "v" to 1, "device_id" to RemoteCrypto.id(pub), "name" to describe.take(80),
            "platform" to "android", "model" to describe.take(80), "commit" to RemoteCrypto.commit(pub, nonce).b64()))
        val challenge = wire.expect("pair_challenge", 20_000)
        val hostKey = challenge.getString("host_key").bytes64()
        val hostNonce = challenge.getString("host_nonce").bytes64()
        if (hostKey.size != 32 || hostNonce.size != 32 || RemoteCrypto.id(hostKey) != host.id ||
            !java.security.MessageDigest.isEqual(hostKey, host.key.bytes64())) throw RemoteFailure("changed_key")
        wire.write(obj("k" to "pair_reveal", "device_key" to pub.b64(), "device_nonce" to nonce.b64()))
        onCode(RemoteCrypto.code(pub, hostKey, nonce, hostNonce))
        val result = wire.expect("pair_result", 315_000)
        if (result.opt("allowed") != true) throw RemoteFailure(if (result.optString("reason") == "expired") "expired" else "declined")
        Grant.parse(result.getString("access"))
        return hostKey
    } finally { nonce.fill(0) }
}

internal suspend fun secure(wire: Wire, deviceKey: ByteArray, pinned: ByteArray, hostId: String): RemoteCrypto.Session {
    if (RemoteCrypto.id(pinned) != hostId) throw RemoteFailure("changed_key")
    val hs = RemoteCrypto.initiator(deviceKey, pinned, hostId, RemoteCrypto.id(RemoteCrypto.publicKey(deviceKey)))
    try {
        wire.write(obj("k" to "hs", "n" to hs.firstMessage().b64()))
        val msg = wire.expect("hs", 15_000)
        return try { hs.finish(msg.getString("n").bytes64()) } catch (_: Exception) { throw RemoteFailure("bad_handshake") }
    } finally { hs.close() }
}

internal interface Rpc {
    suspend fun call(method: String, params: JSONObject? = null): JSONObject
}

/** Owned by one Main-thread scope. Socket receives are ordered and never share nonce state across connections. */
internal class Daemon(private val wire: Wire, private val secure: RemoteCrypto.Session) : Rpc {
    private val pending = mutableMapOf<Long, CompletableDeferred<JSONObject>>()
    private val writeLock = Mutex()
    private var next = 1L
    private var closed = false

    override suspend fun call(method: String, params: JSONObject?): JSONObject {
        check(!closed)
        val id = next++
        val answer = CompletableDeferred<JSONObject>()
        pending[id] = answer
        try {
            val bytes = (obj("jsonrpc" to "2.0", "id" to id, "method" to method, "params" to params).toString() + "\n").toByteArray()
            require(bytes.size <= 1024 * 1024) { "Request too large." }
            writeLock.withLock {
                try {
                    var start = 0
                    while (start < bytes.size) {
                        val end = minOf(start + 60_000, bytes.size)
                        wire.write(obj("k" to "data", "n" to secure.encrypt(bytes.copyOfRange(start, end)).b64()))
                        start = end
                    }
                } catch (e: Exception) {
                    // Once a write fails the peer may have seen a partial JSON line. Never
                    // replay this RPC or use the same encrypted stream for another request.
                    close(); throw e
                }
            }
            return withTimeoutOrNull(30_000) { answer.await() } ?: throw RemoteFailure("timeout")
        } finally { pending.remove(id) }
    }

    suspend fun read(notify: (String, JSONObject) -> Unit) {
        val line = ByteArrayOutputStream()
        while (!closed) {
            val frame = wire.next()
            if (frame.optString("k") != "data") throw RemoteFailure("protocol")
            val bytes = try { secure.decrypt(frame.getString("n").bytes64()) } catch (_: Exception) { throw RemoteFailure("crypto") }
            for (b in bytes) {
                if (b != 10.toByte()) {
                    if (line.size() >= 8 * 1024 * 1024) throw RemoteFailure("protocol")
                    line.write(b.toInt()); continue
                }
                val json = JSONObject(line.toString("UTF-8")); line.reset()
                if (json.optString("jsonrpc") != "2.0") throw RemoteFailure("protocol")
                if (json.has("id")) {
                    // The controller is not a daemon capability provider; never execute inbound RPCs.
                    if (json.has("method")) throw RemoteFailure("protocol")
                    val result = pending[json.getLong("id")] ?: continue
                    if (json.has("error")) result.completeExceptionally(RemoteRejected(json.getJSONObject("error").optString("message")))
                    else result.complete(json.optJSONObject("result") ?: JSONObject())
                } else notify(json.getString("method"), json.optJSONObject("params") ?: JSONObject())
            }
        }
    }
    fun close() {
        if (closed) return
        closed = true; wire.close(); secure.close()
        pending.values.toList().forEach { it.completeExceptionally(RemoteFailure("network")) }
        pending.clear()
    }
}
