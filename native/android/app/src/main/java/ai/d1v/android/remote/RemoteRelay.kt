package ai.d1v.android.remote

import ai.d1v.android.data.D1vClient
import ai.d1v.android.remote.crypto.RemoteCrypto
import android.os.Build
import java.io.IOException
import java.util.concurrent.TimeUnit
import kotlin.coroutines.resume
import kotlin.coroutines.resumeWithException
import kotlinx.coroutines.*
import kotlinx.coroutines.channels.Channel
import okhttp3.*
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.RequestBody.Companion.toRequestBody
import okio.ByteString
import org.json.JSONObject

internal class Relay(private val client: D1vClient, private val account: String, network: OkHttpClient = OkHttpClient()) {
    /** Even a same-origin redirect could move a bearer to another host. */
    private val owner = client.boundWorkspace(account)
    private val http = network.newBuilder().followRedirects(false).followSslRedirects(false)
        .callTimeout(20, TimeUnit.SECONDS).build()
    private fun request(path: String, query: Map<String, String> = emptyMap()): Request.Builder {
        if (!owner.hasToken()) throw RemoteFailure("unauthorized")
        val builder = client.relayRequest(path, query, account)
        val url = builder.build().url
        check(url.scheme == "https" && url.host == "relay.d1v.ai" && url.port == 443)
        return builder
    }
    private suspend fun http(req: Request): String = suspendCancellableCoroutine { cont ->
        val call = http.newCall(req)
        cont.invokeOnCancellation { call.cancel() }
        call.enqueue(object : Callback {
            override fun onFailure(call: Call, e: IOException) { if (cont.isActive) cont.resumeWithException(RemoteFailure("network")) }
            override fun onResponse(call: Call, response: Response) {
                response.use {
                    if (!cont.isActive) return@use
                    try {
                        if (!response.isSuccessful) throw RemoteFailure.ofStatus(response.code)
                        val result = response.body?.source()?.let { src ->
                            require(!src.request(1024L * 1024 + 1)) { "Unexpected relay response size." }
                            src.readUtf8()
                        }.orEmpty()
                        cont.resume(result)
                    } catch (e: Exception) { if (cont.isActive) cont.resumeWithException(e) }
                }
            }
        })
    }
    suspend fun register(device: String, model: String = Build.MODEL.orEmpty()) {
        http(request("/v1/devices/$device").put(obj("name" to model.take(80),
            "platform" to "android", "model" to model.take(80)).toString().toRequestBody(JSON)).build())
        client.recordRelayRegistration(device, account)
    }
    suspend fun hosts(): HostList = hostList(JSONObject(http(request("/v1/hosts").build())))
    /** Makes this computer one of those the plan covers. */
    suspend fun use(host: String) {
        http(request("/v1/hosts/$host/use").post("".toRequestBody(null)).build())
    }

    fun connect(host: String, device: String, scope: CoroutineScope): Wire {
        val req = request("/v1/client", mapOf("host_id" to host, "device_id" to device)).build()
        val inbox = Channel<String>(128)
        val ws = http.newWebSocket(req, object : WebSocketListener() {
            override fun onMessage(webSocket: WebSocket, text: String) {
                if (text.length > 100_000 || !inbox.trySend(text).isSuccess) {
                    inbox.close(RemoteFailure("protocol")); webSocket.cancel()
                }
            }
            override fun onMessage(webSocket: WebSocket, bytes: ByteString) {
                inbox.close(RemoteFailure("protocol")); webSocket.cancel()
            }
            override fun onClosing(webSocket: WebSocket, code: Int, reason: String) {
                inbox.close(RemoteFailure.ofClose(code))
                webSocket.close(1000, null)
            }
            override fun onFailure(webSocket: WebSocket, t: Throwable, response: Response?) {
                inbox.close(response?.let { RemoteFailure.ofStatus(it.code) } ?: RemoteFailure("network"))
            }
        })
        val lastHeard = java.util.concurrent.atomic.AtomicLong(android.os.SystemClock.elapsedRealtime())
        val heartbeat = scope.launch {
            while (isActive) {
                delay(25_000)
                if (!owner.hasToken()) { inbox.close(RemoteFailure("unauthorized")); ws.cancel(); break }
                if (android.os.SystemClock.elapsedRealtime() - lastHeard.get() > 55_000 || !ws.send("ping")) {
                    inbox.close(RemoteFailure("network")); ws.cancel(); break
                }
            }
        }
        return object : Wire {
            override fun write(frame: JSONObject) {
                if (!owner.hasToken()) { close(); throw RemoteFailure("unauthorized") }
                if (!ws.send(frame.toString())) throw RemoteFailure("network")
            }
            override suspend fun next(): JSONObject {
                while (true) {
                    val text = inbox.receive()
                    if (!owner.hasToken()) { close(); throw RemoteFailure("unauthorized") }
                    lastHeard.set(android.os.SystemClock.elapsedRealtime())
                    if (text == "pong") continue
                    val frame = JSONObject(text)
                    if (frame.optString("k") == "error") throw RemoteFailure.ofFrame(frame.optString("code"))
                    return frame
                }
            }
            override fun close() { heartbeat.cancel(); inbox.close(RemoteFailure("network")); ws.cancel() }
        }
    }
    companion object {
        private val JSON = "application/json; charset=utf-8".toMediaType()
    }
}

internal data class HostList(val hosts: List<Computer>, val limit: HostLimit?)

/** `GET /v1/hosts`. A key that does not match its id is not listed; an older relay sends no limit. */
internal fun hostList(reply: JSONObject) = HostList(reply.getJSONArray("hosts").objects().mapNotNull {
    val k = it.optString("public_key"); val id = it.optString("host_id")
    val key = runCatching { k.bytes64() }.getOrNull() ?: return@mapNotNull null
    if (key.size != 32 || RemoteCrypto.id(key) != id) null
    else Computer(id, it.text("name"), it.text("platform"), k, it.optBoolean("online"), it.optBoolean("paused"),
        if (it.isNull("last_seen_at")) null else it.optLong("last_seen_at"))
}, reply.optJSONObject("limit")?.let {
    HostLimit(if (it.isNull("max_computers")) null else it.optInt("max_computers"), it.optBoolean("enforced"))
})
