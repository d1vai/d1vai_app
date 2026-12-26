package ai.d1v.android.data

import kotlinx.coroutines.runBlocking
import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test
import java.io.IOException

internal class FakeHttp(private val reply: (String) -> Any? = { null }) : AccountHttp {
    val calls = mutableListOf<String>()
    var query = emptyMap<String, String>()
    var uploadReply: Any? = null
    override suspend fun call(method: String, path: String, query: Map<String, String>, body: Any?): Any? {
        calls += "$method $path" + (body?.let { " $it" } ?: "")
        this.query = query
        return reply("$method $path")
    }
    override suspend fun upload(path: String, bytes: ByteArray, mime: String, filename: String, fields: Map<String, String>): Any? {
        calls += "UPLOAD $path $mime $filename"
        return uploadReply
    }
}

class AccountServiceTest {
    @Test fun userIsReadLeniently() {
        val user = AccountUser.parse(JSONObject("""{"id":1024,"slug":"avery","email":null,"invite_code":"A1","referral_code":"-","company_name":"Bloom"}"""))
        assertEquals("1024", user.id)
        assertEquals("", user.email)
        assertEquals("avery", user.profileName)
        assertFalse(user.hasReferralCode)
        assertEquals("Bloom", user.company.name)
        val empty = AccountUser.parse(JSONObject("{}"))
        assertEquals("#", empty.displayName)
    }

    @Test fun onlyChangedCompanyFieldsAreSent() = runBlocking {
        val http = FakeHttp()
        val service = AccountService(http)
        val before = AccountCompany("Bloom", "https://a.example", "Retail")
        service.saveCompany(before, before)
        assertTrue(http.calls.isEmpty())
        service.saveCompany(before, before.copy(industry = ""))
        assertEquals(listOf("""PUT /api/user/info {"industry":""}"""), http.calls)
    }

    @Test fun pictureIsUploadedThenSaved() = runBlocking {
        val http = FakeHttp().apply { uploadReply = "https://cdn.d1v.ai/a.jpg" }
        AccountService(http).setPicture(byteArrayOf(1))
        assertEquals("UPLOAD /api/upload/pic image/jpeg avatar.jpg", http.calls[0])
        assertTrue(http.calls[1].startsWith("PUT /api/user/info"))
        val failed = FakeHttp()
        assertThrows(IOException::class.java) { runBlocking { AccountService(failed).setPicture(byteArrayOf(1)) } }
        assertEquals(1, failed.calls.size)
    }

    @Test fun emailUsesChangeOrBindEndpoints() = runBlocking {
        val http = FakeHttp()
        val service = AccountService(http)
        service.sendEmailCode("a@b.co", hasEmail = true)
        service.confirmEmail("a@b.co", "1234", hasEmail = false)
        assertTrue(http.calls[0], http.calls[0].startsWith("POST /api/user/email/change/send") && "\"new_email\":\"a@b.co\"" in http.calls[0])
        assertTrue(http.calls[1], http.calls[1].startsWith("POST /api/user/bind-email/confirm") && "\"code\":\"1234\"" in http.calls[1])
    }

    @Test fun apiKeyIsRevokedBeforeItIsRemoved() = runBlocking {
        val http = FakeHttp()
        val key = AccountApiKey.parse(JSONObject("""{"id":12,"name":"CLI","key_prefix":"d1v_sk_9f","revoked_at":null}"""))!!
        AccountService(http).deleteApiKey(key)
        assertEquals(listOf("DELETE /api/user/api-keys/12", "DELETE /api/user/api-keys/12/permanent"), http.calls)
        http.calls.clear()
        AccountService(http).deleteApiKey(key.copy(revoked = true))
        assertEquals(listOf("DELETE /api/user/api-keys/12/permanent"), http.calls)
        assertNull(AccountApiKey.parse(JSONObject("""{"name":"no id"}""")))
    }

    @Test fun createdKeyIsNeverPrinted() = runBlocking {
        val http = FakeHttp { JSONObject("""{"api_key":"d1v_secret","item":{"id":1,"name":"CLI"}}""") }
        val key = AccountService(http).createApiKey("CLI")
        assertEquals("d1v_secret", key.secret)
        assertFalse("secret" in key.toString())
        assertThrows(IOException::class.java) { runBlocking { AccountService(FakeHttp { JSONObject("{}") }).createApiKey("x") } }
        Unit
    }

    @Test fun gitHubStateAndConnectUrl() = runBlocking {
        fun state(json: String) = AccountGitHub.parse(JSONObject(json)).state
        assertEquals(AccountGitHubState.Connected, state("""{"configured":true,"connected":true,"token_valid":true}"""))
        assertEquals(AccountGitHubState.NeedsReconnect, state("""{"connected":true,"token_valid":false}"""))
        assertEquals(AccountGitHubState.NotConnected, state("{}"))
        val bad = AccountService(FakeHttp { JSONObject("""{"url":"javascript:alert(1)"}""") })
        assertThrows(IOException::class.java) { runBlocking { bad.gitHubConnectUrl() } }
        Unit
    }

    @Test fun aListThatIsNotAListFails() {
        val service = AccountService(FakeHttp { JSONObject("{}") })
        assertThrows(IOException::class.java) { runBlocking { service.apiKeys() } }
        assertThrows(IOException::class.java) { runBlocking { service.invitees() } }
    }

    @Test fun deletionSendsTheCodeInTheBody() = runBlocking {
        val http = FakeHttp()
        AccountService(http).deleteAccount("123456")
        AccountService(http).acceptInvitation("ABC")
        assertEquals(listOf("""DELETE /api/user/account {"code":"123456"}""", """POST /api/user/invitation/accept {"invite_code":"ABC"}"""), http.calls)
    }
}
