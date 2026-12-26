package ai.d1v.android.data

import org.json.JSONArray
import org.json.JSONObject
import java.io.IOException
import java.util.Locale

/** Profile, sign-in security, API keys, the GitHub connection and invitations. */
internal class AccountService(private val api: AccountHttp) {
    private val locale get() = Locale.getDefault().toLanguageTag()

    private suspend fun obj(method: String, path: String, body: JSONObject? = null) =
        api.call(method, path, body = body) as? JSONObject ?: throw IOException("Expected an object")
    private suspend fun list(path: String) = (api.call("GET", path) as? JSONArray)?.items() ?: throw IOException("Expected a list")
    private suspend fun send(method: String, path: String, body: JSONObject? = null) { api.call(method, path, body = body) }

    suspend fun user() = AccountUser.parse(obj("GET", "/api/user/info"))

    suspend fun saveCompany(before: AccountCompany, after: AccountCompany) {
        val changes = after.changes(before)
        if (changes.length() > 0) send("PUT", "/api/user/info", changes)
    }

    /** Uploads the picture and makes it the avatar. */
    suspend fun setPicture(jpeg: ByteArray): String {
        val url = api.upload("/api/upload/pic", jpeg, "image/jpeg", "avatar.jpg") as? String
        if (url.isNullOrBlank()) throw IOException("Upload returned no URL")
        send("PUT", "/api/user/info", JSONObject().put("picture", url))
        return url
    }

    suspend fun sendEmailCode(email: String, hasEmail: Boolean) =
        if (hasEmail) send("POST", "/api/user/email/change/send", JSONObject().put("new_email", email).put("locale", locale))
        else send("POST", "/api/user/bind-email/send", JSONObject().put("email", email).put("locale", locale))

    suspend fun confirmEmail(email: String, code: String, hasEmail: Boolean) =
        if (hasEmail) send("POST", "/api/user/email/change/confirm", JSONObject().put("new_email", email).put("code", code))
        else send("POST", "/api/user/bind-email/confirm", JSONObject().put("email", email).put("code", code))

    suspend fun setPassword(password: String) = send("POST", "/api/user/password/set", JSONObject().put("password", password))

    suspend fun sendDeleteCode() = send("POST", "/api/user/account/delete/send", JSONObject().put("locale", locale))
    suspend fun deleteAccount(code: String) = send("DELETE", "/api/user/account", JSONObject().put("code", code))

    suspend fun apiKeys() = list("/api/user/api-keys").mapNotNull(AccountApiKey::parse)

    suspend fun createApiKey(name: String): AccountNewKey {
        val reply = obj("POST", "/api/user/api-keys", JSONObject().put("name", name))
        val secret = reply.string("api_key") ?: throw IOException("The key is missing")
        return AccountNewKey(secret, reply.optJSONObject("item")?.string("name") ?: name)
    }

    /** Revokes the key, then removes it from the list for good. */
    suspend fun deleteApiKey(key: AccountApiKey) {
        if (!key.revoked) send("DELETE", "/api/user/api-keys/${Wire.segment(key.id.toString())}")
        send("DELETE", "/api/user/api-keys/${Wire.segment(key.id.toString())}/permanent")
    }

    suspend fun gitHub() = AccountGitHub.parse(obj("GET", "/api/github-app/status"))

    suspend fun gitHubConnectUrl(): String {
        val url = obj("GET", "/api/github-app/connect-url").string("url").orEmpty()
        if (!url.startsWith("https://")) throw IOException("Invalid connect URL")
        return url
    }

    suspend fun disconnectGitHub() = send("DELETE", "/api/github-app/disconnect")

    suspend fun invitees() = list("/api/user/invitations").map(AccountUser::parse)
    suspend fun acceptInvitation(code: String) = send("POST", "/api/user/invitation/accept", JSONObject().put("invite_code", code))
}
