package ai.d1v.android.update

import org.json.JSONObject
import java.net.URI
import java.util.Locale

private const val MAX_APK = 200L * 1024 * 1024
internal const val MAX_FEED = 256L * 1024
private val SHA256 = Regex("[0-9a-fA-F]{64}")
private val VERSION = Regex("[0-9A-Za-z._-]{1,40}")
private val STORAGE_PATH = Regex("/public/files/[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}")

/** The lines of one release in each language that has them. */
internal typealias Notes = Map<String, List<String>>

/** Plain text, at most 12 lines of 300 characters; Chinese readers get zh-Hans, everyone else English. */
internal fun Notes.lines(locale: Locale): List<String> = this[if (locale.language == "zh") "zh-Hans" else "en"].orEmpty()

internal fun parseNotes(notes: JSONObject?): Notes = listOf("en", "zh-Hans").associateWith { language ->
    val lines = notes?.optJSONArray(language) ?: return@associateWith emptyList()
    (0 until lines.length()).mapNotNull { (lines.opt(it) as? String)?.trim()?.take(300)?.ifEmpty { null } }.take(12)
}

/** What the update feed offers. [urls] are where the same file can be fetched, the preferred first. */
internal data class Release(
    val version: String, val code: Long, val requiredCode: Long, val notes: Notes,
    val size: Long, val sha256: String, val urls: List<String>,
) {
    companion object {
        /** Throws on anything this app must not act on. Unknown fields are ignored. */
        fun parse(body: String): Release {
            val json = JSONObject(body)
            require(json.opt("schema") == 1) { "schema" }
            require(json.opt("product") == "d1v-android") { "product" }
            val version = json.opt("version") as? String
            require(version != null && VERSION.matches(version)) { "version" }
            val code = whole(json.opt("code"))
            require(code != null && code > 0) { "code" }
            val required = if (json.has("requiredCode")) whole(json.opt("requiredCode")) else 0L
            require(required != null && required >= 0) { "requiredCode" }
            val installers = json.getJSONArray("installers")
            val apk = (0 until installers.length()).map { installers.getJSONObject(it) }.firstOrNull { it.opt("arch") == "universal" }
            requireNotNull(apk) { "installers" }
            val size = whole(apk.opt("size"))
            require(size != null && size in 1..MAX_APK) { "size" }
            val sha = apk.opt("sha256") as? String
            require(sha != null && SHA256.matches(sha)) { "sha256" }
            val url = apk.opt("url") as? String
            require(url != null && allowed(url, version, code)) { "url" }
            val mirror = (apk.opt("github") as? String)?.takeIf { allowed(it, version, code) }
            return Release(version, code, required, parseNotes(json.optJSONObject("notes")), size, sha.lowercase(), listOfNotNull(url, mirror).distinct())
        }

        private fun whole(value: Any?): Long? = if (value is Int || value is Long) (value as Number).toLong() else null

        private fun allowed(url: String, version: String, code: Long): Boolean {
            val uri = runCatching { URI(url) }.getOrNull() ?: return false
            if (uri.scheme != "https" || uri.rawUserInfo != null || uri.port != -1 || uri.rawQuery != null || uri.rawFragment != null) return false
            return when (uri.host) {
                "github.com" -> uri.rawPath == "/d1vai/d1v-app/releases/download/android-v$version-build.$code/D1V.apk"
                "storage.d1v.ai" -> STORAGE_PATH.matches(uri.rawPath)
                else -> false
            }
        }
    }
}
