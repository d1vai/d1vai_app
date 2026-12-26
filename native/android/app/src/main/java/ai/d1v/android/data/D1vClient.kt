package ai.d1v.android.data

import android.content.Context
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.delay
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeout
import kotlin.coroutines.AbstractCoroutineContextElement
import kotlin.coroutines.CoroutineContext
import kotlin.coroutines.coroutineContext
import kotlinx.coroutines.channels.awaitClose
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.callbackFlow
import kotlinx.coroutines.launch
import kotlinx.coroutines.suspendCancellableCoroutine
import okhttp3.*
import okhttp3.HttpUrl.Companion.toHttpUrl
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.RequestBody.Companion.toRequestBody
import okio.ByteString
import org.json.JSONArray
import org.json.JSONObject
import java.io.IOException
import java.util.Locale
import java.util.concurrent.TimeUnit
import kotlin.coroutines.resume
import kotlin.coroutines.resumeWithException

private class AccountScope(val fingerprint: String, val epoch: Long) : AbstractCoroutineContextElement(Key) {
    companion object Key : CoroutineContext.Key<AccountScope>
}

class D1vClient internal constructor(
    private val secrets: Secrets,
    private val base: HttpUrl,
    private val network: OkHttpClient,
    private val now: () -> Long = System::currentTimeMillis,
) : WorkspaceApi, ProjectInspectorApi, CommunityCatalogApi, ImageUploadApi, AccountProfileApi {
    constructor(context: Context) : this(KeystoreSecrets(context.applicationContext), "https://api.d1v.ai".toHttpUrl(),
        OkHttpClient.Builder().followRedirects(false).followSslRedirects(false).retryOnConnectionFailure(false)
            .connectTimeout(15, TimeUnit.SECONDS).readTimeout(120, TimeUnit.SECONDS).build())

    private val bootstrapNetwork by lazy { network.newBuilder().readTimeout(480, TimeUnit.SECONDS).build() }
    private val lock = Any()
    // A previous login attempt/401 must not install or clear a later account.
    private val streams = mutableSetOf<WebSocket>()
    private val calls = mutableSetOf<Call>()
    private var generation = 0L
    private var accountEpoch = 0L
    private var token: String? = secrets.get("token")?.let(::normalizedCredential)
    private val identity = MutableStateFlow(token?.let(Wire::fingerprint))
    val accountIdentity = identity.asStateFlow()
    private val isAuthenticated = MutableStateFlow(token != null)
    val authenticated = isAuthenticated.asStateFlow()
    val accountKey: String? get() = identity.value
    private val locale get() = Locale.getDefault().toLanguageTag()
    override fun hasToken() = synchronized(lock) { token != null }

    fun recordRelayRegistration(deviceId: String, expectedAccountKey: String) = synchronized(lock) {
        require(deviceId.matches(Regex("[0-9a-f]{32}"))) { "Invalid relay device id" }
        if (expectedAccountKey == identity.value) secrets.set("relay_device", "$expectedAccountKey:$deviceId")
    }

    override fun signOut() = signOutScoped(null)

    private fun signOutScoped(scope: AccountScope?) {
        // Best effort, same as iOS. Snapshot only this account's registered installation before
        // clearing locally; errors or an unreachable relay cannot hold the user signed in.
        val revoke = synchronized(lock) {
            if (scope != null && !validLocked(scope)) return
            val id = identity.value?.let { owner ->
                secrets.get("relay_device")?.takeIf { it.startsWith("$owner:") }?.substringAfter(':')
            }?.takeIf { it.matches(Regex("[0-9a-f]{32}")) }
            val req = id?.let { relayRequest("/v1/devices/$it", expectedAccountKey = identity.value).delete().build() }
            clearAccountLocked()
            req
        }
        if (revoke != null) network.newCall(revoke).enqueue(object : Callback {
            override fun onFailure(call: Call, e: IOException) = Unit
            override fun onResponse(call: Call, response: Response) { response.close() }
        })
    }

    private fun clearAccountLocked() {
        generation++
        accountEpoch++
        token = null
        identity.value = null
        isAuthenticated.value = false
        disconnectLocked()
        secrets.set("token", null)
        secrets.set("pending", null)
        secrets.set("relay_device", null)
    }

    private fun disconnectLocked() {
        streams.toList().forEach { it.cancel() }
        streams.clear()
        calls.toList().forEach { it.cancel() }
        calls.clear()
    }

    /** Releases live transports when the owner goes away. Does not sign out the persisted account. */
    fun close() = synchronized(lock) { generation++; accountEpoch++; disconnectLocked() }

    private fun install(raw: Any?, expected: Long) = synchronized(lock) {
        if (expected != generation) throw CancellationException("Sign-in was superseded")
        val credential = (raw as? String ?: (raw as? JSONObject)?.string("token", "access_token"))
            ?.let(::normalizedCredential)
            ?: throw IOException("Sign-in did not return a valid credential")
        disconnectLocked()
        secrets.set("token", credential)
        token = credential
        accountEpoch++
        identity.value = Wire.fingerprint(credential)
        isAuthenticated.value = true
        generation++
    }

    override fun beginBrowserLogin(): String = synchronized(lock) {
        generation++
        val pending = Wire.newLogin(now())
        secrets.set("pending", pending.toString())
        Wire.loginUrl(pending, "https://www.d1v.ai".toHttpUrl())
    }

    override suspend fun completeBrowserLogin(callback: String) {
        val (proof, expected) = synchronized(lock) {
            val pending = secrets.get("pending") ?: throw IllegalStateException("No sign-in in progress")
            val proof = Wire.exchange(callback, JSONObject(pending), now())
            secrets.set("pending", null)
            proof to ++generation
        }
        install(publicPost("/api/auth/app/exchange", JSONObject().put("code", proof.first)
            .put("code_verifier", proof.second).put("locale", locale).put("client_language", locale)), expected)
    }

    private fun nextLogin() = synchronized(lock) { secrets.set("pending", null); ++generation }
    override suspend fun requestCode(email: String) {
        publicPost("/api/user/verify-code", null, mapOf("email" to email.trim(), "locale" to locale))
    }
    override suspend fun loginCode(email: String, code: String) = login("/api/user/login", email, "verify_code", code)
    override suspend fun loginPassword(email: String, password: String) = login("/api/user/login/password", email, "password", password)
    private suspend fun login(path: String, email: String, key: String, value: String) {
        val epoch = nextLogin()
        install(publicPost(path, JSONObject().put("email", email.trim()).put(key, value)
            .put("locale", locale).put("client_language", locale)), epoch)
    }

    private suspend fun publicPost(path: String, body: JSONObject?, query: Map<String, String> = emptyMap()): Any? =
        perform("POST", path, query, body, authenticated = false)

    fun segment(raw: String): String = Wire.segment(raw)

    private fun headers(url: HttpUrl): Request.Builder = Request.Builder().url(url).header("Accept", "application/json")
        .header("X-D1V-Client", "D1V-Android").header("User-Agent", "D1V-Android")
        .header("X-D1V-Locale", locale).header("Accept-Language", locale)
        .header("Origin", "https://www.d1v.ai").header("Referer", "https://www.d1v.ai/")

    private fun credential(): String = synchronized(lock) { token } ?: throw ApiFailure(401, null, "Sign in to continue")

    private fun validLocked(scope: AccountScope): Boolean =
        token != null && identity.value == scope.fingerprint && accountEpoch == scope.epoch

    private fun validateLocked(scope: AccountScope) {
        if (!validLocked(scope)) throw CancellationException("Account changed")
    }

    private suspend fun currentScope(): AccountScope = coroutineContext[AccountScope] ?: synchronized(lock) {
        AccountScope(identity.value ?: throw ApiFailure(401, null, "Sign in to continue"), accountEpoch)
    }

    private suspend fun <T> within(scope: AccountScope, block: suspend () -> T): T {
        val inherited = coroutineContext[AccountScope]
        if (inherited != null && (inherited.fingerprint != scope.fingerprint || inherited.epoch != scope.epoch))
            throw CancellationException("Account changed")
        synchronized(lock) { validateLocked(scope) }
        return withContext(scope) {
            val result = block()
            synchronized(lock) { validateLocked(scope) }
            result
        }
    }

    /** A workspace rendered for one account must not use a replacement credential, even when an
     * old click or suspended action is dispatched before Compose has disposed its controller. */
    fun boundWorkspace(expectedFingerprint: String): WorkspaceApi =
        BoundWorkspace(synchronized(lock) { AccountScope(expectedFingerprint, accountEpoch) })

    private inner class BoundWorkspace(private val scope: AccountScope) :
        WorkspaceApi, ProjectInspectorApi, CommunityCatalogApi, ImageUploadApi, AccountProfileApi, ProjectFileBytes {
        // A signed-in facade has no unscoped authentication entrypoint. Sign-in owns the raw client.
        private fun signInOnly(): Nothing = throw IllegalStateException("Use the sign-in screen")
        override fun hasToken() = synchronized(lock) { validLocked(scope) }
        override suspend fun call(method: String, path: String, query: Map<String, String>, body: Any?) =
            within(scope) { this@D1vClient.call(method, path, query, body) }
        override suspend fun upload(path: String, bytes: ByteArray, mime: String, filename: String, fields: Map<String, String>) =
            within(scope) { this@D1vClient.upload(path, bytes, mime, filename, fields) }
        override suspend fun fileBytes(path: String) = within(scope) { this@D1vClient.fileBytes(path) }
        override fun signOut() = signOutScoped(scope)
        override fun beginBrowserLogin(): String = signInOnly()
        override suspend fun completeBrowserLogin(callback: String): Unit = signInOnly()
        override suspend fun requestCode(email: String): Unit = signInOnly()
        override suspend fun loginPassword(email: String, password: String): Unit = signInOnly()
        override suspend fun loginCode(email: String, code: String): Unit = signInOnly()
        override suspend fun me() = within(scope) { this@D1vClient.me() }
        override suspend fun membership() = within(scope) { this@D1vClient.membership() }
        override suspend fun organizations() = within(scope) { this@D1vClient.organizations() }
        override suspend fun projects(organizationId: String?) = within(scope) { this@D1vClient.projects(organizationId) }
        override suspend fun createProject(name: String, prompt: String, organizationId: String?) =
            within(scope) { this@D1vClient.createProject(name, prompt, organizationId) }
        override suspend fun files(projectId: String) = within(scope) { this@D1vClient.files(projectId) }
        override suspend fun file(projectId: String, path: String) = within(scope) { this@D1vClient.file(projectId, path) }
        override suspend fun models() = within(scope) { this@D1vClient.models() }
        override suspend fun history(projectId: String, before: ChatRow?) = within(scope) { this@D1vClient.history(projectId, before) }
        override suspend fun activeSession(projectId: String) = within(scope) { this@D1vClient.activeSession(projectId) }
        override suspend fun execute(projectId: String, prompt: String, sessionId: String?, model: String?, engine: String) =
            within(scope) { this@D1vClient.execute(projectId, prompt, sessionId, model, engine) }
        override suspend fun cancel(sessionId: String) = within(scope) { this@D1vClient.cancel(sessionId) }
        override fun chatFrames(run: Run) = chatFramesScoped(run, scope)
        override suspend fun inspect(projectId: String, section: InspectorSection) =
            within(scope) { this@D1vClient.inspect(projectId, section) }
        override suspend fun catalog(kind: CatalogKind, query: String, offset: Int, limit: Int) =
            within(scope) { this@D1vClient.catalog(kind, query, offset, limit) }
        override suspend fun catalogPost(slug: String) = within(scope) { this@D1vClient.catalogPost(slug) }
        override suspend fun uploadImage(bytes: ByteArray, mime: String, filename: String) =
            within(scope) { this@D1vClient.uploadImage(bytes, mime, filename) }
        override suspend fun profile() = within(scope) { this@D1vClient.profile() }
        override suspend fun updateProfile(before: EditableProfile, after: EditableProfile) =
            within(scope) { this@D1vClient.updateProfile(before, after) }
        override suspend fun usage() = within(scope) { this@D1vClient.usage() }
    }

    /** First-party relay has its own origin; callers must not replace this URL or follow redirects. */
    fun relayRequest(path: String, query: Map<String, String> = emptyMap(), expectedAccountKey: String? = null): Request.Builder = synchronized(lock) {
        require(path.startsWith("/v1/"))
        if (expectedAccountKey != null && expectedAccountKey != identity.value) throw CancellationException("Account changed")
        headers(Wire.url("https://relay.d1v.ai".toHttpUrl(), path, query))
            .header("Authorization", "Bearer " + credential())
    }

    override suspend fun call(method: String, path: String, query: Map<String, String>, body: Any?): Any? =
        perform(method, path, query, body, authenticated = true)
    override suspend fun upload(path: String, bytes: ByteArray, mime: String, filename: String, fields: Map<String, String>): Any? {
        val form = MultipartBody.Builder().setType(MultipartBody.FORM).addFormDataPart("file", filename, bytes.toRequestBody(mime.toMediaType()))
        fields.forEach { (name, value) -> form.addFormDataPart(name, value) }
        return perform("POST", path, emptyMap(), null, authenticated = true, binary = form.build())
    }

    /** A stored file as it is. An error still arrives as the usual JSON envelope. */
    suspend fun fileBytes(path: String): ByteArray =
        perform("GET", path, emptyMap(), null, authenticated = true, raw = true) as ByteArray

    suspend fun request(method: String, path: String, query: Map<String, String> = emptyMap(), body: JSONObject? = null): Any? =
        perform(method, path, query, body, authenticated = true)

    /** Attach the account that owned the UI gesture to subsequent terminal lifecycle operations. */
    suspend fun accountRequest(expectedAccountKey: String, method: String, path: String, body: JSONObject? = null): Any? =
        within(coroutineContext[AccountScope]?.also {
            if (it.fingerprint != expectedAccountKey) throw CancellationException("Account changed")
        } ?: synchronized(lock) { AccountScope(expectedAccountKey, accountEpoch) }) {
            request(method, path, body = body)
        }

    private suspend fun perform(method: String, path: String, query: Map<String, String>, body: Any?, authenticated: Boolean, binary: RequestBody? = null, raw: Boolean = false): Any? {
        require(path.startsWith("/api/") && (body == null || body is JSONObject || body is JSONArray))
        val expectedAccount = coroutineContext[AccountScope]
        val (captured, epoch) = synchronized(lock) {
            if (expectedAccount != null) {
                validateLocked(expectedAccount)
                check(authenticated) { "Sign-in requires an unbound client" }
            }
            (if (authenticated) credential() else null) to accountEpoch
        }
        val builder = headers(Wire.url(base, path, query))
        if (captured != null) builder.header("Authorization", "Bearer $captured")
        val payload = binary ?: body?.toString()?.toRequestBody("application/json; charset=utf-8".toMediaType())
            ?: if (method in listOf("POST", "PUT", "PATCH")) ByteArray(0).toRequestBody(null) else null
        val req = builder.method(method, payload).build()
        return suspendCancellableCoroutine { cont ->
            val client = if (path in setOf("/api/projects/create-with-integrations", "/api/github-app/import")) bootstrapNetwork else network
            val call = client.newCall(req)
            if (captured != null) synchronized(lock) {
                if (captured != token || epoch != accountEpoch) {
                    cont.cancel(CancellationException("Account changed"))
                    return@suspendCancellableCoroutine
                }
                calls.add(call)
            }
            cont.invokeOnCancellation { call.cancel() }
            call.enqueue(object : Callback {
                override fun onFailure(call: Call, e: IOException) {
                    synchronized(lock) { calls.remove(call) }
                    if (cont.isActive) cont.resumeWithException(IOException("Could not reach D1V"))
                }
                override fun onResponse(call: Call, response: Response) {
                    try {
                        val data = response.use {
                            val source = it.body?.source()
                            val bytes = raw && it.isSuccessful
                            if (source != null && source.request((if (bytes) ProjectFileBytes.LIMIT else 16L * 1024 * 1024) + 1)) throw IOException("Response is too large")
                            if (bytes) source?.readByteArray() ?: ByteArray(0) else Wire.decode(it.code, source?.readUtf8().orEmpty())
                        }
                        if (captured != null && synchronized(lock) { token != captured || epoch != accountEpoch })
                            throw CancellationException("Account changed")
                        if (cont.isActive) cont.resume(data)
                    } catch (e: Exception) {
                        if (e is ApiFailure && (e.status == 401 || e.code == 401) && captured != null)
                            synchronized(lock) { if (token == captured && epoch == accountEpoch) clearAccountLocked() }
                        if (cont.isActive) cont.resumeWithException(e)
                    } finally { synchronized(lock) { calls.remove(call) } }
                }
            })
        }
    }

    private fun objectReply(reply: Any?): JSONObject = reply as? JSONObject ?: throw IOException("Expected an object")
    private fun arrayReply(reply: Any?, vararg keys: String): JSONArray = reply as? JSONArray
        ?: keys.firstNotNullOfOrNull { (reply as? JSONObject)?.optJSONArray(it) } ?: throw IOException("Expected a list")

    override suspend fun me(): Account {
        val x = objectReply(request("GET", "/api/user/info"))
        return Account(x.string("id") ?: throw IOException("Missing account id"), x.string("nickname", "slug").orEmpty(), x.string("email").orEmpty())
    }
    override suspend fun membership(): String = objectReply(request("GET", "/api/user/membership")).string("plan").orEmpty()

    override suspend fun profile(): EditableProfile {
        val scope = currentScope()
        return within(scope) {
            AccountProfileWire.profile(objectReply(request("GET", "/api/user/info")), scope.fingerprint)
        }
    }

    override suspend fun updateProfile(before: EditableProfile, after: EditableProfile) {
        val owner = before.accountKey ?: throw IllegalArgumentException("Reload account profile before saving")
        if (after.accountKey != owner || owner != accountKey) throw CancellationException("Account changed")
        val body = AccountProfileWire.changes(before, after)
        if (body.length() > 0) accountRequest(owner, "PUT", "/api/user/info", body)
    }

    override suspend fun usage(): PlanUsage? =
        AccountProfileWire.usage(objectReply(request("GET", "/api/user/membership")))
    override suspend fun organizations(): List<Organization> = arrayReply(request("GET", "/api/organizations/context/current"), "organizations")
        .items().mapNotNull { x -> x.string("id")?.let { Organization(it, x.string("name", "slug") ?: it) } }
    override suspend fun projects(organizationId: String?): List<Project> = arrayReply(request("GET", "/api/projects",
        organizationId?.let { mapOf("organization_id" to it) }.orEmpty()), "projects", "items").items().mapNotNull { x ->
        x.string("id")?.let { Project(it, x.string("project_name", "name") ?: it, x.string("project_description").orEmpty(), x.string("status").orEmpty()) }
    }

    override suspend fun createProject(name: String, prompt: String, organizationId: String?): String {
        val text = listOf(name.trim(), prompt.trim()).filter(String::isNotBlank).joinToString("\n")
        require(text.isNotBlank())
        val body = JSONObject().put("prompt", text).put("max_desc_len", 120).put("enable_database", true).put("enable_pay", false)
        if (organizationId != null) body.put("organization_id", organizationId.toLong())
        return objectReply(request("POST", "/api/projects/create-with-integrations", body = body))
            .optJSONObject("project")?.string("id") ?: throw IOException("Missing project id")
    }

    override suspend fun files(projectId: String): List<String> {
        val root = objectReply(request("GET", "/api/projects/storage/${segment(projectId)}/structure"))
        val result = mutableListOf<String>()
        fun collect(dir: JSONObject, parent: String, depth: Int) {
            if (depth > 64) throw IOException("File tree too deep")
            dir.optJSONArray("children")?.items()?.forEach { child ->
                val name = child.string("name") ?: return@forEach
                segment(name)
                val path = if (parent.isEmpty()) name else "$parent/$name"
                if (child.optBoolean("is_directory")) collect(child, path, depth + 1) else result.add(path)
            }
        }
        collect(root, "", 0)
        return result.sorted()
    }

    override suspend fun file(projectId: String, path: String): String {
        val encoded = path.split('/').joinToString("/") { segment(it) }
        val x = objectReply(request("GET", "/api/projects/storage/${segment(projectId)}/files/$encoded"))
        if (x.optBoolean("is_binary") || x.string("encoding") == "base64") throw IOException("Binary file is not a text preview")
        return x.getString("content")
    }

    override suspend fun models(): List<String> {
        val cfg = objectReply(request("GET", "/api/model-config"))
        val available = cfg.optJSONArray("available_models")?.items().orEmpty().mapNotNull { it.string("id") }
        return (listOfNotNull(cfg.string("model")) + available).distinct()
    }

    override suspend fun history(projectId: String, before: ChatRow?): List<ChatRow> {
        val query = mutableMapOf("limit" to "60", "include_payload" to "true", "message_type" to "all")
        if (before != null && before.createdAt.isNotBlank()) {
            query["before_ts"] = before.createdAt
            before.id.toLongOrNull()?.let { query["before_id"] = it.toString() }
        }
        return arrayReply(request("GET", "/api/projects/${segment(projectId)}/history", query),
            "data", "items", "history", "messages").items()
            .filter { it.string("project_id") in listOf(null, projectId) }
            .mapNotNull(ChatWire::history).sortedWith(compareBy({ it.createdAt }, { it.id.toLongOrNull() ?: Long.MAX_VALUE }, { it.id }))
    }
    override suspend fun activeSession(projectId: String): Run? = (request("GET", "/api/projects/${segment(projectId)}/sessions/active") as? JSONObject)
        ?.takeIf { it.string("status") == "running" && it.string("session_id") != null }?.let(Wire::run)

    override suspend fun execute(projectId: String, prompt: String, sessionId: String?, model: String?, engine: String): Run {
        require(prompt.isNotBlank() && engine in setOf("claude", "codex"))
        val body = JSONObject().put("prompt", prompt).put("optimistic_message", prompt).put("engine", engine)
        if (!sessionId.isNullOrBlank()) body.put("session_type", "continue").put("session_id", sessionId)
        if (!model.isNullOrBlank()) body.put("model", model)
        return within(currentScope()) {
            ensureWorkspace(projectId)
            Wire.run(objectReply(request("POST", "/api/projects/${segment(projectId)}/sessions/execute", body = body)))
        }
    }

    /** Opening history does not consume workspace hours; discovery follows an explicit send. */
    private suspend fun ensureWorkspace(projectId: String) = withTimeout(180_000L) {
        val query = mapOf("project_id" to projectId)
        suspend fun status() = objectReply(request("GET", "/api/workspace/status", query + ("keepalive" to "1")))
        fun ready(x: JSONObject): Boolean {
            if (x.string("error_code") == "workspace_hours_exhausted")
                throw ApiFailure(403, 40302, x.string("error_message") ?: "Workspace hours exhausted")
            val state = x.string("status")?.uppercase(Locale.ROOT).orEmpty()
            if (state.contains("FAIL") || state.contains("ERROR")) throw IOException(x.string("error_message") ?: "Workspace startup failed")
            return x.optBoolean("workspace_ready") || (x.string("ip") != null && x.optInt("port") > 0) ||
                state in setOf("ACTIVE", "READY", "RUNNING")
        }
        var state = status()
        if (!ready(state)) state = objectReply(request("POST", "/api/workspace/discover", query, JSONObject()))
        var polls = 0
        while (!ready(state)) { delay(if (polls++ < 10) 3000L else 5000L); state = status() }
    }

    override suspend fun inspect(projectId: String, section: InspectorSection): List<InspectorRecord> {
        return within(currentScope()) { inspectSection(projectId, section) }
    }

    override suspend fun catalog(kind: CatalogKind, query: String, offset: Int, limit: Int): List<CatalogItem> =
        catalogPage(kind, query, offset, limit)
    override suspend fun catalogPost(slug: String): CatalogItem = catalogItem(objectReply(request("GET",
        "/api/community/posts/${segment(slug)}")), true) ?: throw IOException("Invalid community post")

    override suspend fun uploadImage(bytes: ByteArray, mime: String, filename: String): String {
        val safeName = ImageUpload.prepare(bytes, mime, filename)
        val form = MultipartBody.Builder().setType(MultipartBody.FORM).addFormDataPart(
            "file", safeName, bytes.toRequestBody(mime.toMediaType())).build()
        val result = perform("POST", "/api/upload/pic", emptyMap(), null, authenticated = true, binary = form)
        return ImageUpload.safeUrl(result as? String ?: throw IOException("Image upload returned no URL"))
    }

    override suspend fun cancel(sessionId: String) {
        request("POST", "/api/projects/sessions/${segment(sessionId)}/cancel", body = JSONObject())
    }

    private fun socket(path: String, scope: AccountScope, listener: WebSocketListener): WebSocket = synchronized(lock) {
        validateLocked(scope)
        val url = Wire.url(base, path, mapOf("token" to credential()))
        network.newWebSocket(headers(url).build(), listener).also { streams.add(it) }
    }

    override fun chatFrames(run: Run): Flow<ChatRow> {
        val scope = synchronized(lock) { identity.value?.let { AccountScope(it, accountEpoch) } }
        return chatFramesScoped(run, scope)
    }

    private fun chatFramesScoped(run: Run, scope: AccountScope?): Flow<ChatRow> = callbackFlow {
        val owner = scope ?: throw ApiFailure(401, null, "Sign in to continue")
        val path = "/api/projects/ws/session/${segment(run.id)}"
        // Server-supplied absolute URLs may not redirect a bearer to a different origin or session.
        // The canonical route (also used by Flutter) is always backed by the same API.
        val producer = this
        val ws = socket(path, owner, listener = object : WebSocketListener() {
            val decoder = ChatWire.Stream(run.id, run.turnId)
            var tail = false
            fun receive(text: String) {
                if (!synchronized(lock) { validLocked(owner) }) { close(); return }
                val row = decoder.parse(text) ?: return
                if (trySend(row).isFailure) {
                    if (decoder.tailing && !row.terminal) close() else close(IOException("Stream consumer fell behind; reload history"))
                    return
                }
                if (!row.terminal) return
                if (!decoder.tailing) { close(); return }
                // Commits and deployment updates follow the result: wait 10 s, longer (to 300 s) while deploying.
                tail = true
                producer.launch {
                    var waited = 0
                    do { delay(10_000); waited += 10 } while (decoder.deploying && waited < 300)
                    close()
                }
            }
            override fun onMessage(webSocket: WebSocket, text: String) = receive(text)
            override fun onMessage(webSocket: WebSocket, bytes: ByteString) = receive(bytes.utf8())
            override fun onClosing(webSocket: WebSocket, code: Int, reason: String) { webSocket.close(1000, null); close() }
            override fun onClosed(webSocket: WebSocket, code: Int, reason: String) { close() }
            override fun onFailure(webSocket: WebSocket, t: Throwable, response: Response?) {
                response?.close()
                // After the result the run is complete, so a dropped socket is a normal end.
                if (tail) close()
                // An exception from the socket may contain its URL (including a token); never surface it.
                else close(IOException("Session stream disconnected"))
            }
        })
        awaitClose { synchronized(lock) { streams.remove(ws) }; ws.cancel() }
    }
}
