package ai.d1v.android.data

import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.async
import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeout
import kotlinx.coroutines.flow.toList
import okhttp3.WebSocketListener
import okhttp3.WebSocket
import okhttp3.Response
import okhttp3.ResponseBody.Companion.toResponseBody
import okhttp3.OkHttpClient
import okhttp3.HttpUrl.Companion.toHttpUrl
import okhttp3.mockwebserver.MockResponse
import okhttp3.mockwebserver.MockWebServer
import org.json.JSONObject
import org.junit.After
import org.junit.Assert.*
import org.junit.Before
import org.junit.Test
import java.util.concurrent.TimeUnit

class D1vClientTest {
    private lateinit var server: MockWebServer
    private lateinit var client: D1vClient
    private val prefs = mutableMapOf<String, String>()
    private val memory = object : Secrets {
        override fun get(name: String) = prefs[name]
        override fun set(name: String, value: String?) { if (value == null) prefs.remove(name) else prefs[name] = value }
    }
    private fun newClient() = D1vClient(memory, server.url("/"), OkHttpClient.Builder().followRedirects(false).build(), { 10_000 })
    @Before fun setup() { server = MockWebServer().apply { start() }; client = newClient() }
    @After fun stop() { client.close(); server.shutdown() }
    private fun response(data: String) = server.enqueue(MockResponse().setBody("""{"code":0,"msg":"ok","data":$data}"""))
    private fun login() = runBlocking {
        response("\"fixture-token\"")
        client.loginCode("d@example.test", "654321")
        val req = server.takeRequest(2, TimeUnit.SECONDS)!!
        assertEquals("/api/user/login", req.path)
        assertNull(req.getHeader("Authorization"))
        assertEquals("654321", JSONObject(req.body.readUtf8()).getString("verify_code"))
    }

    @Test fun profileSendsOnlyChangedFieldsAndAnEditCannotOutliveItsAccount() = runBlocking {
        login()
        response("""{"company_name":"OldCo","company_website":"https://example.test","industry":"Tools","picture":"ignored","email":"private"}""")
        val before = client.profile()
        assertEquals("/api/user/info", server.takeRequest().path)
        assertEquals("OldCo", before.companyName)
        assertEquals(client.accountKey, before.accountKey)
        val unchanged = before.copy()
        client.updateProfile(before, unchanged)
        assertEquals(2, server.requestCount)
        response("null")
        client.updateProfile(before, before.copy(companyName = "NewCo", industry = ""))
        val req = server.takeRequest()
        assertEquals("/api/user/info", req.path)
        assertEquals("PUT", req.method)
        val body = JSONObject(req.body.readUtf8())
        assertEquals(setOf("company_name", "industry"), body.keySet())
        assertEquals("NewCo", body.getString("company_name"))
        assertEquals("", body.getString("industry"))
        client.signOut()
        response("\"different-account\"")
        client.loginCode("other@example.test", "654321")
        server.takeRequest()
        assertTrue(runCatching { client.updateProfile(before, before.copy(companyName = "Unexpected")) }.isFailure)
        assertEquals(4, server.requestCount)
    }

    @Test fun storedFilesArriveAsTheyAreAndTheirErrorsStillRead() = runBlocking {
        login()
        val api = client.boundWorkspace(client.accountKey!!) as ProjectFileBytes
        val bytes = byteArrayOf(0, -1, 0x7b, 10, -128)
        server.enqueue(MockResponse().setHeader("Content-Type", "image/png").setBody(okio.Buffer().write(bytes)))
        assertArrayEquals(bytes, api.fileBytes("/api/projects/p/integrations/storage-files/f"))
        assertEquals("Bearer fixture-token", server.takeRequest().getHeader("Authorization"))
        server.enqueue(MockResponse().setResponseCode(404).setBody("""{"code":404,"msg":"No such file","data":null}"""))
        assertEquals(404, (runCatching { api.fileBytes("/api/projects/p/integrations/storage-files/g") }.exceptionOrNull() as ApiFailure).status)
        assertTrue(client.hasToken())
        client.signOut()
        assertTrue(runCatching { api.fileBytes("/api/projects/p/integrations/storage-files/f") }.isFailure)
        assertEquals(3, server.requestCount)
    }

    @Test fun usagePreservesServerNumbersAndDistinguishesUnknownFromUnlimited() = runBlocking {
        login()
        response("""{"plan":"launch","limits":{"max_projects":40,"workspace_seconds_per_month":36000,"workspace_profile":"pro","workspace_storage_gib":10},"usage":{"projects":6,"workspace_seconds":"1234","period_start":"2027-01-01","period_end":"2027-02-01"},"enforced":true}""")
        assertEquals(PlanUsage("launch",6L,40L,1234L,36000L,false,"pro",10L,"2027-01-01","2027-02-01",true), client.usage())
        assertEquals("/api/user/membership", server.takeRequest().path)
        response("""{"plan":"launch","limits":{"workspace_seconds_per_month":null},"usage":{"projects":0}}""")
        val unlimited = client.usage()!!
        assertTrue(unlimited.workspaceUnlimited)
        assertEquals(0L, unlimited.projects)
        assertNull(unlimited.maxProjects)
        assertNull(unlimited.workspaceSeconds)
        server.takeRequest()
        response("""{"limits":{"max_projects":-1},"usage":{"workspace_seconds":"n/a"}}""")
        val unknown = client.usage()!!
        assertFalse(unknown.workspaceUnlimited)
        assertNull(unknown.workspaceSecondsPerMonth)
        assertNull(unknown.maxProjects)
        assertNull(unknown.workspaceSeconds)
        server.takeRequest()
        response("""{"plan":"free"}""")
        assertNull(client.usage())
    }

    @Test fun staleWorkspaceCannotSendCancelUploadReadOpenOrLogoutTheReplacementAccount() = runBlocking {
        login()
        val old = client.boundWorkspace(client.accountKey!!)
        assertTrue(old.hasToken())
        val png = byteArrayOf(137.toByte(),80,78,71,13,10,26,10)
        response("\"https://cdn.d1v.ai/image.png\"")
        assertEquals("https://cdn.d1v.ai/image.png", (old as ImageUploadApi).uploadImage(png, "image/png", "fixture.png"))
        assertEquals("/api/upload/pic", server.takeRequest().path)
        val pendingFrames = old.chatFrames(Run("old-run"))
        client.signOut()
        response("\"different-account\"")
        client.loginCode("other@example.test", "654321")
        server.takeRequest()
        val count = server.requestCount
        assertFalse(old.hasToken())
        val actions: List<suspend () -> Any?> = listOf(
            { old.execute("old-project", "old prompt", "old-run", null, "codex") },
            { old.cancel("old-run") },
            { old.uploadImage(png, "image/png", "fixture.png") },
            { old.projects() },
            { old.me() },
            { (old as AccountProfileApi).profile() },
            { (old as AccountProfileApi).usage() },
            { (old as CommunityCatalogApi).catalog(CatalogKind.POSTS) },
            { (old as ProjectInspectorApi).inspect("old-project", InspectorSection.COMMITS) },
            { withTimeout(1000) { pendingFrames.toList() } },
            { withTimeout(1000) { old.chatFrames(Run("old-run")).toList() } },
        )
        for (action in actions) assertTrue(
            runCatching { action() }.exceptionOrNull() is kotlinx.coroutines.CancellationException
        )
        old.signOut()
        assertTrue(client.hasToken())
        assertEquals(count, server.requestCount)
        response("""{"id":"other"}""")
        assertEquals("other", client.me().id)
        assertEquals("Bearer different-account", server.takeRequest().getHeader("Authorization"))
    }

    @Test fun accountChangeWhileWaitingForWorkspaceReadinessStopsBeforeAnotherPollOrExecution() = runBlocking {
        login()
        val old = client.boundWorkspace(client.accountKey!!)
        response("""{"status":"STANDBY"}""")
        response("""{"status":"STARTING"}""")
        val run = async(start = CoroutineStart.UNDISPATCHED) {
            runCatching { old.execute("old-project", "old prompt", "old-run", null, "claude") }
        }
        withContext(Dispatchers.IO) {
            assertEquals("/api/workspace/status", server.takeRequest(2,TimeUnit.SECONDS)!!.requestUrl!!.encodedPath)
            assertEquals("/api/workspace/discover", server.takeRequest(2,TimeUnit.SECONDS)!!.requestUrl!!.encodedPath)
        }
        client.signOut()
        response("\"replacement-token\"")
        client.loginCode("other@example.test", "654321")
        assertEquals("/api/user/login", server.takeRequest().path)
        assertTrue(withTimeout(6000) { run.await() }.isFailure)
        // In particular, never issue the final POST using the new account's credential.
        assertEquals(4, server.requestCount)
    }

    @Test fun logoutAndReinstallOfSameTokenStillInvalidatesPreviouslyRenderedWorkspace() = runBlocking {
        login()
        val old = client.boundWorkspace(client.accountKey!!)
        val pending = client.chatFrames(Run("previous"))
        client.signOut()
        login() // Same credential, different local session epoch.
        assertFalse(old.hasToken())
        assertTrue(runCatching { old.cancel("previous") }.exceptionOrNull() is kotlinx.coroutines.CancellationException)
        assertTrue(runCatching { withTimeout(1000) { pending.toList() } }.exceptionOrNull() is kotlinx.coroutines.CancellationException)
        old.signOut()
        assertTrue(client.hasToken())
        assertEquals(2, server.requestCount)
        val current = client.boundWorkspace(client.accountKey!!)
        current.signOut()
        assertFalse(client.hasToken())
    }

    @Test fun authAndTypedProjects() = runBlocking {
        login()
        response("""[{"id":4,"project_name":"Desk","project_description":"A","status":"ok"}]""")
        assertEquals(listOf(Project("4", "Desk", "A", "ok")), client.projects("7"))
        val req = server.takeRequest()
        assertEquals("/api/projects?organization_id=7", req.path)
        assertEquals("Bearer fixture-token", req.getHeader("Authorization"))
        assertEquals("relay.d1v.ai", client.relayRequest("/v1/client", mapOf("host_id" to "abc")).build().url.host)
        client.signOut()
        assertFalse(client.hasToken())
    }

    @Test fun browserCallbackBindsStateHostProviderAndSingleUseVerifierAcrossRecreation() = runBlocking {
        val start = client.beginBrowserLogin().toHttpUrl()
        val code = start.queryParameter("state")!!
        assertEquals("www.d1v.ai", start.host)
        assertNotNull(start.queryParameter("code_challenge"))
        assertFalse(start.toString().contains("code_verifier"))
        client = newClient() // simulated process recreation
        for (bad in listOf("d1vai://other?provider=d1v&state=$code&code=a", "d1vai://login?provider=github&state=$code&code=a",
                "d1vai://login?provider=d1v&state=old&code=a", "d1vai://login?provider=d1v&state=$code&code=a&code=b")) {
            assertTrue(runCatching { client.completeBrowserLogin(bad) }.isFailure)
        }
        val callback = "d1vai://login?provider=d1v&state=$code&code=abc"
        response("\"ok-token\"")
        client.completeBrowserLogin(callback)
        val req = server.takeRequest()
        assertEquals("/api/auth/app/exchange", req.path)
        val proof = JSONObject(req.body.readUtf8()).getString("code_verifier")
        assertEquals(start.queryParameter("code_challenge"), Wire.fingerprint(proof))
        assertTrue(runCatching { client.completeBrowserLogin(callback) }.isFailure)
        assertEquals(1, server.requestCount)
    }

    @Test fun invalidLoginDoesNotEvictCurrentSessionButProtected401Does() = runBlocking {
        login()
        server.enqueue(MockResponse().setResponseCode(401).setBody("""{"detail":"Invalid credentials"}"""))
        assertTrue(runCatching { client.loginPassword("d@example.test", "bad") }.isFailure)
        assertTrue(client.hasToken())
        server.enqueue(MockResponse().setBody("""{"code":401,"msg":"Expired","data":null}"""))
        assertTrue(runCatching { client.me() }.isFailure)
        assertFalse(client.hasToken())
    }

    @Test fun executeResumesSameProjectWithHandoffAndEncodedParameters() = runBlocking {
        login()
        response("""{"status":"READY"}""")
        response("""{"session":{"session_id":"new-run"},"turn_id":"turn-1","context_handoff":{"mode":"trimmed"}}""")
        val run = client.execute("p 1", "work", "previous", "chosen", "codex")
        assertEquals(Run("new-run", handoff = "condensed", turnId = "turn-1"), run)
        assertEquals("/api/workspace/status?project_id=p%201&keepalive=1", server.takeRequest().path)
        val req = server.takeRequest()
        assertEquals("/api/projects/p%201/sessions/execute", req.path)
        val body = JSONObject(req.body.readUtf8())
        assertEquals("previous", body.getString("session_id"))
        assertEquals("continue", body.getString("session_type"))
        assertEquals("work", body.getString("optimistic_message"))
        assertEquals("codex", body.getString("engine"))
    }

    @Test fun historyKeepsPairedCursorAndRejectsWrongProject() = runBlocking {
        login()
        response("""{"items":[{"id":9,"project_id":"p","created_at":"2026-01-01 00:00:00","direction":"user","message_text":"hello"},
            {"id":10,"project_id":"other","message_text":"not ours"},{"id":3,"project_id":"p","created_at":"2026-01-01 00:00:00","message_text":"earlier"}]}""")
        val rows = client.history("p", ChatRow("20","user","x","2026-01-01 00:00:00"))
        assertEquals(listOf("3", "9"), rows.map { it.id })
        val req = server.takeRequest().requestUrl!!
        assertEquals("20", req.queryParameter("before_id"))
        assertEquals("2026-01-01 00:00:00", req.queryParameter("before_ts"))
    }

    @Test fun cloudStreamUsesOwnOriginAndSingleSessionOnWire() = runBlocking {
        login()
        server.enqueue(MockResponse().withWebSocketUpgrade(object : WebSocketListener() {
            override fun onOpen(webSocket: WebSocket, response: Response) {
                webSocket.send("""{"type":"assistant_message","content":[{"type":"text","text":"Our update"}]}""")
                webSocket.send("""{"type":"complete"}""")
            }
        }))
        val rows = withTimeout(4_000) {
            client.chatFrames(Run("demo", "wss://example.invalid/other/session")).toList()
        }
        val upgrade = server.takeRequest()
        assertEquals("/api/projects/ws/session/demo", upgrade.requestUrl!!.encodedPath)
        assertEquals("fixture-token", upgrade.requestUrl!!.queryParameter("token"))
        assertEquals("Our update", rows.first().text)
        assertTrue(rows.last().terminal)
    }

    @Test fun stoppedWorkspaceIsDiscoveredOnceBeforeSendingAndHoursGateDoesNotExecute() = runBlocking {
        login()
        response("""{"status":"STANDBY"}""")
        response("""{"error_code":"workspace_hours_exhausted"}""")
        val e = runCatching { client.execute("p","start",null,null,"claude") }.exceptionOrNull() as ApiFailure
        assertEquals(40302, e.code)
        assertEquals("/api/workspace/status",server.takeRequest().requestUrl!!.encodedPath)
        assertEquals("/api/workspace/discover",server.takeRequest().requestUrl!!.encodedPath)
        assertEquals(3, server.requestCount)
    }

    @Test fun newLoginOrSignoutInvalidatesOldCallback() = runBlocking {
        val state = client.beginBrowserLogin().toHttpUrl().queryParameter("state")
        val cb = "d1vai://login?code=single&provider=d1v&state=$state"
        client.signOut()
        assertNull(client.accountIdentity.value)
        assertTrue(runCatching { client.completeBrowserLogin(cb) }.isFailure)
        assertEquals(0, server.requestCount)
    }

    @Test fun inspectorRequestsOnlySelectedReadOnlyMetadata() = runBlocking {
        login()
        response("""{"tables":[{"name":"notes","schema":"public","kind":"BASE TABLE","rows":[{"body":"do not render"}]}]}""")
        val rows = client.inspect("p 1", InspectorSection.SCHEMA)
        assertEquals(listOf(InspectorRecord("public.notes","BASE TABLE")), rows)
        val req = server.takeRequest()
        assertEquals("GET",req.method)
        assertEquals("/api/projects/p%201/db/schema",req.requestUrl!!.encodedPath)
        assertEquals("dev",req.requestUrl!!.queryParameter("environment"))
        assertEquals("false",req.requestUrl!!.queryParameter("with_row_counts"))
        response("""{"totalRevenue":17,"activeUsers":4,"customerEmail":"private","api_key":"secret"}""")
        val pay = client.inspect("p", InspectorSection.PAYMENTS)
        assertEquals(listOf(InspectorRecord("Total revenue","17"),InspectorRecord("Active users","4")),pay)
    }

    @Test fun logoutExplicitlyClearsPublishedIdentityAndProtectedAccess() = runBlocking {
        login()
        assertTrue(client.accountIdentity.value != null)
        val original = client.accountIdentity.value
        client.signOut()
        assertNull(client.accountIdentity.value)
        val e = runCatching { client.projects() }.exceptionOrNull() as ApiFailure
        assertEquals(401,e.status)
        assertEquals(1,server.requestCount)
        assertNotEquals("fixture-token", original)
    }

    @Test fun searchableCatalogKeepsPaginationAndDoesNotUsePrivateAuthorEmail() = runBlocking {
        login()
        response("""{"items":[{"id":"x","slug":"card","title":"Card","description":"Preview"}]}""")
        assertEquals("Card", client.catalog(CatalogKind.COMPONENTS," UI ",30,30).single().title)
        val query = server.takeRequest().requestUrl!!
        assertEquals("/api/community-components",query.encodedPath)
        assertEquals("30",query.queryParameter("offset")); assertEquals("UI",query.queryParameter("q"))
        response("""{"id":1,"slug":"hello","title":"A post","content":"Body","author":{"email":"private@example.test"}}""")
        val post = client.catalogPost("hello")
        assertEquals("Body",post.content)
        assertEquals("",post.author)
        assertEquals("/api/community/posts/hello",server.takeRequest().path)
    }

    @Test fun explicitSignoutOnlyUnregistersItsOwnDevice() = runBlocking {
        val requests = java.util.concurrent.LinkedBlockingQueue<okhttp3.Request>()
        // In-memory interceptor: never contact the production relay.
        val transport = OkHttpClient.Builder().addInterceptor { chain ->
            val request = chain.request()
            if (request.url.host != "relay.d1v.ai") chain.proceed(request)
            else {
                requests.put(request)
                okhttp3.Response.Builder().request(request).protocol(okhttp3.Protocol.HTTP_1_1)
                    .code(200).message("ok").body("{}".toResponseBody()).build()
            }
        }.build()
        client = D1vClient(memory, server.url("/"), transport)
        login()
        val device = "abcd".repeat(8)
        val owner = client.accountKey!!
        client.recordRelayRegistration(device, "stale")
        assertFalse(prefs.containsKey("relay_device"))
        client.recordRelayRegistration(device, owner)
        client.signOut()
        assertNull(client.accountKey)
        val req = requests.poll(2, TimeUnit.SECONDS)!!
        assertEquals("DELETE", req.method)
        assertEquals("/v1/devices/$device", req.url.encodedPath)
        assertEquals("Bearer fixture-token", req.header("Authorization"))
        assertFalse(prefs.containsKey("relay_device"))
    }

    @Test fun imageUploadChecksMagicSizeOriginAndMultipartField() = runBlocking {
        login()
        val jpeg = byteArrayOf(0xff.toByte(),0xd8.toByte(),0xff.toByte(),0xdb.toByte(),42)
        assertTrue(runCatching { client.uploadImage(jpeg,"image/png","x.png") }.isFailure)
        assertTrue(runCatching { client.uploadImage(ByteArray(8*1024*1024+1),"image/png","x.png") }.isFailure)
        assertTrue(runCatching { ImageUpload.safeUrl("https://d1v.ai.example.com/image.png") }.isFailure)
        assertTrue(runCatching { ImageUpload.safeUrl("http://cdn.d1v.ai/image.png") }.isFailure)
        assertEquals(1,server.requestCount)
        response("\"https://cdn.d1v.ai/images/a(b).jpg\"")
        assertEquals("https://cdn.d1v.ai/images/a%28b%29.jpg", client.uploadImage(jpeg,"image/jpeg","private/path/photo.jpeg"))
        val req = server.takeRequest()
        assertEquals("/api/upload/pic",req.path)
        assertTrue(req.getHeader("Content-Type")!!.startsWith("multipart/form-data"))
        val wire = req.body.readUtf8()
        assertTrue(wire.contains("""name="file"; filename="photo.jpg""""))
        assertFalse(wire.contains("private/path/"))
    }

    @Test fun staleAccountCannotStartTerminalOrOpenRelay() = runBlocking {
        login()
        assertTrue(runCatching { client.accountRequest("wrong","POST","/api/projects/p/shell") }.isFailure)
        assertTrue(runCatching { client.relayRequest("/v1/hosts", expectedAccountKey = "wrong") }.isFailure)
        assertEquals(1,server.requestCount)
    }

    @Test fun protectedResourcesRejectTraversalAndOtherOrigins() {
        listOf("..", ".", "x/y", "\\server", "x\n").forEach {
            assertTrue(runCatching { client.segment(it) }.isFailure)
        }
        listOf("//example.test/v1", "https://example.test", "/x?token=abc").forEach {
            assertTrue(runCatching { client.relayRequest(it) }.isFailure)
        }
    }

    @Test fun streamFiltersForeignRunsAndReadsNestedTextAndTerminal() {
        val stream = ChatWire.Stream("s1","t1")
        assertNull(stream.parse("""{"type":"history"}"""))
        assertNull(stream.parse("""{"type":"assistant","session_id":"s2","text":"wrong"}"""))
        assertNull(stream.parse("""{"type":"assistant","turn_id":"t2","text":"wrong"}"""))
        assertEquals("hello", stream.parse("""{"payload":{"type":"content_block_delta","delta":{"type":"text_delta","text":"hello"}}}""")?.text)
        assertEquals("done", stream.parse("""{"type":"codex_event","event":{"type":"item.completed","item":{"type":"agent_message","text":"done"}}}""")?.text)
        assertTrue(stream.parse("""{"type":"complete"}""")!!.terminal)
        assertNull(stream.parse("""{"type":"assistant","text":"late"}"""))
    }
}
