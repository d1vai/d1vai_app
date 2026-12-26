package ai.d1v.android.remote

import ai.d1v.android.remote.crypto.RemoteCrypto
import com.southernstorm.noise.protocol.CipherStatePair
import com.southernstorm.noise.protocol.HandshakeState
import kotlinx.coroutines.*
import kotlinx.coroutines.channels.Channel
import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test

/** A local scripted d1vd peer, not a computer on the relay. No network or credentials. */
class RemoteWorkflowTest {
    private class MemoryWire(val onWrite: (JSONObject, MemoryWire) -> Unit) : Wire {
        private val inbound = Channel<JSONObject>(64)
        val kinds = mutableListOf<String>()
        override fun write(frame: JSONObject) { kinds += frame.getString("k"); onWrite(frame, this) }
        fun queue(frame: JSONObject) { check(inbound.trySend(frame).isSuccess) }
        override suspend fun next(): JSONObject = inbound.receive()
        override fun close() { inbound.close() }
    }
    @Test fun hostConfirmationAndEncryptedRpc() = runBlocking {
        val device = RemoteCrypto.newPrivateKey()
        val pub = RemoteCrypto.publicKey(device)
        val host = RemoteCrypto.newPrivateKey(); val hostPub = RemoteCrypto.publicKey(host)
        val id = RemoteCrypto.id(hostPub)
        val computer = Computer(id, "Fixture Mac", "macos", hostPub.b64(), true)
        val nonce = RemoteCrypto.randomNonce()
        val noise = HandshakeState("Noise_KK_25519_ChaChaPoly_SHA256", HandshakeState.RESPONDER).apply {
            localKeyPair.setPrivateKey(host, 0)
            remotePublicKey.setPublicKey(pub, 0)
            val prologue = "d1v-remote-v1|$id|${RemoteCrypto.id(pub)}".toByteArray()
            setPrologue(prologue, 0, prologue.size)
            start()
        }
        lateinit var transport: CipherStatePair
        var commit = byteArrayOf(); var expectedCode = ""
        val methods = mutableListOf<String>()
        var refuseWrite = false
        val wire = MemoryWire { frame, pipe ->
            when (frame.getString("k")) {
                "pair_request" -> {
                    assertEquals("android", frame.getString("platform"))
                    commit = frame.getString("commit").bytes64()
                    pipe.queue(obj("k" to "pair_challenge", "host_key" to hostPub.b64(), "host_nonce" to nonce.b64()))
                }
                "pair_reveal" -> {
                    assertArrayEquals(pub, frame.getString("device_key").bytes64())
                    val revealed = frame.getString("device_nonce").bytes64()
                    assertArrayEquals(commit, RemoteCrypto.commit(pub, revealed))
                    expectedCode = RemoteCrypto.code(pub, hostPub, revealed, nonce)
                    pipe.queue(obj("k" to "pair_result", "allowed" to true, "access" to "control"))
                }
                "hs" -> {
                    val request = frame.getString("n").bytes64()
                    assertEquals(0, noise.readMessage(request, 0, request.size, ByteArray(0), 0))
                    val response = ByteArray(48)
                    assertEquals(48, noise.writeMessage(response, 0, ByteArray(0), 0, 0))
                    transport = noise.split()
                    pipe.queue(obj("k" to "hs", "n" to response.b64()))
                }
                "data" -> {
                    if (refuseWrite) throw java.io.IOException("simulated transport closure")
                    val incoming = frame.getString("n").bytes64(); val plain = ByteArray(incoming.size)
                    val n = transport.receiver.decryptWithAd(null, incoming, 0, plain, 0, incoming.size)
                    val rpc = JSONObject(String(plain.copyOf(n), Charsets.UTF_8)); val method = rpc.getString("method")
                    methods += method
                    val answer = when (method) {
                        "hello" -> obj("protocol" to 1)
                        "remote.self" -> obj("access" to "control")
                        "sessions.list" -> obj("sessions" to org.json.JSONArray().put(obj("id" to "s1")))
                        "sessions.send", "sessions.interrupt" -> { assertEquals("s1", rpc.getJSONObject("params").getString("session_id")); obj() }
                        else -> error("Unexpected RPC")
                    }
                    val text = (obj("jsonrpc" to "2.0", "id" to rpc.getLong("id"), "result" to answer).toString() + "\n").toByteArray()
                    // A single JSON line may be split across encrypted fragments.
                    listOf(text.copyOfRange(0, 7), text.copyOfRange(7, text.size)).forEach {
                        val encrypted = ByteArray(it.size + 16)
                        transport.sender.encryptWithAd(null, it, 0, encrypted, 0, it.size)
                        pipe.queue(obj("k" to "data", "n" to encrypted.b64()))
                    }
                }
            }
        }
        val pinned = pair(wire, device, computer, "test phone") { assertEquals(expectedCode, it) }
        assertArrayEquals(hostPub, pinned)
        val daemon = Daemon(wire, secure(wire, device, pinned, id))
        val reader = launch { daemon.read { _, _ -> } }
        try {
            assertEquals(1, daemon.call("hello", obj("protocol" to 1, "client" to "android", "client_version" to "1")).getInt("protocol"))
            assertEquals("control", daemon.call("remote.self").getString("access"))
            assertEquals("s1", daemon.call("sessions.list", obj("include_archived" to false)).getJSONArray("sessions").getJSONObject(0).getString("id"))
            daemon.call("sessions.send", obj("session_id" to "s1", "text" to "fixture", "delivery" to "queue"))
            daemon.call("sessions.interrupt", obj("session_id" to "s1"))
            assertEquals(listOf("hello", "remote.self", "sessions.list", "sessions.send", "sessions.interrupt"), methods)
            reader.cancelAndJoin()
            refuseWrite = true
            assertTrue(runCatching { daemon.call("sessions.list") }.exceptionOrNull() is java.io.IOException)
            val sent = wire.kinds.size
            assertTrue(runCatching { daemon.call("sessions.list") }.isFailure)
            assertEquals(sent, wire.kinds.size)
        } finally { reader.cancelAndJoin(); daemon.close(); transport.destroy(); noise.destroy() }
    }

    @Test fun mismatchedKeyNeverRevealedAndDeclineNotRemembered() = runBlocking {
        val device = RemoteCrypto.newPrivateKey(); val host = RemoteCrypto.publicKey(RemoteCrypto.newPrivateKey())
        val computer = Computer(RemoteCrypto.id(host), "fixture", "macos", host.b64(), true)
        suspend fun attempt(challenge: ByteArray): Pair<String?, List<String>> {
            val w = MemoryWire { frame, pipe ->
                when (frame.getString("k")) {
                    "pair_request" -> pipe.queue(obj("k" to "pair_challenge", "host_key" to challenge.b64(), "host_nonce" to RemoteCrypto.randomNonce().b64()))
                    "pair_reveal" -> pipe.queue(obj("k" to "pair_result", "allowed" to false))
                }
            }
            return (runCatching { pair(w, device, computer, "fixture") {} }.exceptionOrNull() as? RemoteFailure)?.reason to w.kinds
        }
        assertEquals("changed_key" to listOf("pair_request"), attempt(RemoteCrypto.publicKey(RemoteCrypto.newPrivateKey())))
        assertEquals("declined" to listOf("pair_request", "pair_reveal"), attempt(host))
    }

    @Test fun grantIsolationAndReplay() {
        assertFalse(Grant.VIEW.mayWrite("ask"))
        assertFalse(Grant.CONTROL.mayWrite("full_access"))
        assertFalse(Grant.CONTROL.mayWrite("future-unknown-preset"))
        assertTrue(Grant.FULL.mayWrite("full_access"))
        val gates = Selection(); val a = gates.advance(); gates.advance(); gates.advance()
        assertFalse(gates.accept(a))
        val event = obj("type" to "approval_requested", "session_id" to "s", "seq" to 1, "approval" to
            obj("id" to "a", "subject" to "test", "summary" to "sample", "local_only" to true))
        val t = Timeline().append("s", event)
        assertTrue(t.approvals.getValue("a").localOnly)
        assertEquals(t, t.append("s", event))
        val cleared = t.append("s", obj("type" to "approval_resolved", "session_id" to "s", "seq" to 2, "approval_id" to "a"))
        assertTrue(cleared.approvals.isEmpty())
        assertEquals(cleared, cleared.append("other", event))
    }
}
