package ai.d1v.android.remote

import ai.d1v.android.data.D1vClient
import ai.d1v.android.data.Secrets
import ai.d1v.android.remote.crypto.RemoteCrypto
import kotlinx.coroutines.runBlocking
import okhttp3.HttpUrl.Companion.toHttpUrl
import okhttp3.OkHttpClient
import okhttp3.Protocol
import okhttp3.Response
import okhttp3.ResponseBody.Companion.toResponseBody
import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test

class RemoteRelayTest {
    private class TestSecrets : Secrets {
        val values = mutableMapOf("token" to "synthetic-session-only")
        override fun get(name: String) = values[name]
        override fun set(name: String, value: String?) { if (value == null) values.remove(name) else values[name] = value }
    }
    @Test fun listAndRegisterUseTheAuthenticatedOfficialOriginOnly() = runBlocking {
        val hostKey = RemoteCrypto.publicKey(RemoteCrypto.newPrivateKey())
        val id = RemoteCrypto.id(hostKey); val requests = mutableListOf<String>()
        val clientHttp = OkHttpClient.Builder().addInterceptor { chain ->
            val req = chain.request()
            assertEquals("https://relay.d1v.ai", "${req.url.scheme}://${req.url.host}")
            assertEquals("Bearer synthetic-session-only", req.header("Authorization"))
            requests += req.method + " " + req.url.encodedPath
            val body = if (req.method == "GET")
                obj("hosts" to JSONArray().put(obj("host_id" to id, "name" to "Fixture", "platform" to "linux", "online" to true, "public_key" to hostKey.b64()))
                    .put(obj("host_id" to "wrong", "name" to "Ignore", "platform" to "linux", "online" to true, "public_key" to hostKey.b64()))).toString()
            else {
                val buf = okio.Buffer(); req.body!!.writeTo(buf)
                val device = JSONObject(buf.readUtf8()); assertEquals("android", device.getString("platform")); assertEquals("fixture", device.getString("name"))
                "{}"
            }
            Response.Builder().request(req).protocol(Protocol.HTTP_1_1).message("Synthetic").code(200).body(body.toResponseBody()).build()
        }.build()
        val app = D1vClient(TestSecrets(), "https://api.d1v.ai".toHttpUrl(), clientHttp)
        val relay = Relay(app, app.accountKey!!, clientHttp)
        assertEquals(listOf(id), relay.hosts().hosts.map { it.id })
        val dev = RemoteCrypto.id(RemoteCrypto.publicKey(RemoteCrypto.newPrivateKey()))
        relay.register(dev, "fixture")
        assertEquals(listOf("GET /v1/hosts", "PUT /v1/devices/$dev"), requests)
    }
    @Test fun accountMismatchDoesNotEvenCreateARequest() = runBlocking {
        var calls = 0
        val net = OkHttpClient.Builder().addInterceptor { calls++; error("Unexpected network use") }.build()
        val app = D1vClient(TestSecrets(), "https://api.d1v.ai".toHttpUrl(), net)
        assertTrue(runCatching { Relay(app, "old-account", net).hosts() }.isFailure)
        assertEquals(0, calls)
    }
    @Test fun relayFromPreviousEpochCannotReuseSameCredential() = runBlocking {
        var calls = 0
        val net = OkHttpClient.Builder().addInterceptor { calls++; error("Unexpected network use") }.build()
        val app = D1vClient(TestSecrets(), "https://api.d1v.ai".toHttpUrl(), net)
        val key = app.accountKey!!
        val previous = Relay(app, key, net)
        // Closing the previous account scope advances its epoch even with the same stored token.
        app.close()
        assertEquals(key, app.accountKey)
        assertTrue(runCatching { previous.hosts() }.isFailure)
        assertEquals(0, calls)
    }

}
