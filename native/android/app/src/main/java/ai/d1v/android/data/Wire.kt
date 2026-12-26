package ai.d1v.android.data

import okhttp3.HttpUrl
import org.json.JSONArray
import org.json.JSONObject
import org.json.JSONTokener
import java.io.IOException
import java.net.URI
import java.net.URLDecoder
import java.security.MessageDigest
import java.security.SecureRandom
import java.util.Base64

class ApiFailure(val status: Int, val code: Int?, reason: String) : IOException(reason)

internal fun normalizedCredential(raw: String): String? = raw.trim()
    .replaceFirst(Regex("^Bearer +", RegexOption.IGNORE_CASE), "")
    .takeIf { it.isNotBlank() && it.none { c -> c <= ' ' || c == '\u007f' } }

internal fun JSONObject.string(vararg names: String): String? =
    names.firstNotNullOfOrNull { key -> opt(key)?.takeIf { it is String || it is Number }?.toString()?.takeIf(String::isNotBlank) }
internal fun JSONArray.items(): List<JSONObject> = (0 until length()).mapNotNull(::optJSONObject)

internal object Wire {
    fun decode(status: Int, bytes: String): Any? {
        val raw = if (bytes.isBlank()) null else try { JSONTokener(bytes).nextValue() } catch (_: Exception) { null }
        val obj = raw as? JSONObject
        val enveloped = obj != null && obj.has("code") && obj.has("msg")
        val error = if (enveloped) obj!!.string("code")?.toIntOrNull() ?: -1 else null
        if (status !in 200..299 || (error != null && error != 0)) {
            val detail = obj?.optJSONObject("detail")
            val code = error?.takeUnless { it == 0 } ?: detail?.string("code")?.toIntOrNull()
            throw ApiFailure(status, code, (obj?.string("msg", "message", "detail") ?: detail?.string("msg", "message")
                ?: "Request failed (HTTP $status)").take(300))
        }
        if (raw == null && bytes.isNotBlank()) throw IOException("Response is not valid JSON")
        return (if (enveloped) obj!!.opt("data") else raw).takeUnless { it == JSONObject.NULL }
    }

    /** Only endpoint paths constructed by this client. Never resolve an untrusted authority or URL. */
    fun url(origin: HttpUrl, path: String, query: Map<String, String>): HttpUrl {
        require(path.startsWith('/') && !path.startsWith("//") && path.none { it in "?#\\" }) { "Invalid endpoint" }
        val u = origin.newBuilder().encodedPath(path).query(null).fragment(null)
        query.forEach { (key, value) -> u.addQueryParameter(key, value) }
        return u.build()
    }

    fun segment(raw: String): String {
        require(raw.isNotBlank() && raw !in setOf(".", "..") && raw.none { it == '/' || it == '\\' || it.code < 32 }) { "Invalid resource identifier" }
        return HttpUrl.Builder().scheme("https").host("example.invalid").addPathSegment(raw).build().encodedPath.removePrefix("/")
    }

    private fun random() = Base64.getUrlEncoder().withoutPadding().encodeToString(ByteArray(32).also { SecureRandom().nextBytes(it) })
    private fun digest(value: String) = Base64.getUrlEncoder().withoutPadding().encodeToString(
        MessageDigest.getInstance("SHA-256").digest(value.toByteArray(Charsets.UTF_8)))
    fun fingerprint(token: String): String = digest(token)
    fun newLogin(now: Long): JSONObject = JSONObject().put("state", random()).put("verifier", random()).put("started", now)
    fun loginUrl(pending: JSONObject, origin: HttpUrl): String = url(origin, "/login", mapOf(
        "app_login" to "1", "device" to "Android", "state" to pending.getString("state"),
        "code_challenge" to digest(pending.getString("verifier")))).toString()
    fun exchange(callback: String, pending: JSONObject, now: Long): Pair<String, String> {
        val invalid = "Sign-in callback is invalid or expired"
        val uri = try { URI(callback) } catch (_: Exception) { throw IllegalArgumentException(invalid) }
        require(uri.scheme == "d1vai" && uri.rawAuthority == "login" && uri.rawPath.orEmpty() in setOf("", "/") &&
            uri.rawFragment == null && now - pending.getLong("started") in 0..600_000) { invalid }
        val query = uri.rawQuery.orEmpty().split('&').groupBy({ it.substringBefore('=') }, {
            URLDecoder.decode(it.substringAfter('=', ""), "UTF-8")
        })
        require(query["provider"]?.singleOrNull() == "d1v" && query["state"]?.singleOrNull() == pending.getString("state")
            && !query.containsKey("error") && !query.containsKey("oauth_error") && !query.containsKey("token")) { invalid }
        val code = query["code"]?.singleOrNull()?.takeIf { it.isNotBlank() && it.length <= 4096 }
            ?: throw IllegalArgumentException(invalid)
        return code to pending.getString("verifier")
    }

    fun run(obj: JSONObject): Run {
        val nested = obj.optJSONObject("session")
        val id = obj.string("session_id") ?: nested?.string("session_id") ?: throw IOException("Session id missing")
        val handoff = obj.optJSONObject("context_handoff")
        val notice = when {
            handoff?.string("mode") == "dropped" -> "dropped"
            handoff?.string("mode") in listOf("trimmed", "summarized") -> "condensed"
            handoff?.string("reason") in listOf("session_expired", "session_unavailable") -> "carried"
            else -> null
        }
        return Run(id, obj.string("websocket_url") ?: nested?.string("websocket_url"), notice, obj.string("turn_id"))
    }
}
