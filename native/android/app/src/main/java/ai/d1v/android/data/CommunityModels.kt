package ai.d1v.android.data

import org.json.JSONArray
import org.json.JSONObject
import java.time.Instant
import java.time.LocalDate
import java.time.LocalDateTime
import java.time.OffsetDateTime
import java.time.ZoneOffset

internal data class CommunityPost(
    val id: Long, val slug: String, val title: String = "", val summary: String = "", val content: String = "",
    val coverUrl: String? = null, val embedUrl: String? = null, val authorSlug: String = "", val authorName: String = "",
    val authorPicture: String? = null, val likes: Int = 0, val liked: Boolean = false, val createdAt: String = "",
    val publishedAt: String? = null, val tags: List<String> = emptyList(), val projectId: String? = null,
    val status: String = "", val userId: String = "",
) {
    val published get() = status.equals("published", ignoreCase = true)
    val date: Instant? get() = parseInstant(publishedAt) ?: parseInstant(createdAt)
    val shareUrl get() = CommunityLinks.post(slug)

    /** A detail reply laid over what is already known, so an omitted field does not blank the screen. */
    fun over(known: CommunityPost?): CommunityPost = if (known == null) this else copy(
        summary = summary.ifEmpty { known.summary }, content = content.ifEmpty { known.content },
        coverUrl = coverUrl ?: known.coverUrl, embedUrl = embedUrl ?: known.embedUrl,
        authorSlug = authorSlug.ifEmpty { known.authorSlug }, authorName = authorName.ifEmpty { known.authorName },
        authorPicture = authorPicture ?: known.authorPicture, tags = tags.ifEmpty { known.tags },
        projectId = projectId ?: known.projectId,
    )

    companion object {
        fun from(x: JSONObject): CommunityPost? {
            val id = x.long("id")?.takeIf { it > 0 } ?: return null
            val author = x.optJSONObject("author")
            val handle = author?.text("slug").orEmpty()
            return CommunityPost(
                id = id, slug = x.text("slug") ?: id.toString(), title = x.text("title").orEmpty(),
                summary = x.text("summary").orEmpty(), content = x.text("content").orEmpty(),
                coverUrl = x.text("cover_url") ?: x.text("image_url"), embedUrl = x.text("embed_url"),
                authorSlug = handle, authorName = handle.ifEmpty { author?.text("email")?.substringBefore('@').orEmpty() },
                authorPicture = author?.text("picture"), likes = x.int("like_count"), liked = x.flag("is_liked"),
                createdAt = x.text("created_at").orEmpty(), publishedAt = x.text("published_at"), tags = x.strings("tags"),
                projectId = x.text("project_id"), status = x.text("status").orEmpty(), userId = x.text("user_id").orEmpty(),
            )
        }
    }
}

internal data class CommunityComponent(
    val id: String, val slug: String, val title: String = "", val summary: String = "", val category: String = "",
    val previewImage: String? = null, val dependencies: List<String> = emptyList(), val likes: Int = 0, val liked: Boolean = false,
) {
    val previewUrl get() = CommunityLinks.component(slug)
    /** Null unless every name is a plain package name, so the command is safe to paste into a shell. */
    val installCommand: String? get() = dependencies.takeIf { list -> list.isNotEmpty() && list.all(PACKAGE::matches) }
        ?.joinToString(" ", prefix = "npm install ")

    companion object {
        private val PACKAGE = Regex("(@[a-z0-9~][a-z0-9._~-]*/)?[a-z0-9~][a-z0-9._~-]*(@[\\w.^~-]+)?")
        fun from(x: JSONObject): CommunityComponent? {
            val id = x.text("id") ?: return null
            return CommunityComponent(
                id = id, slug = x.text("slug") ?: id, title = x.text("title").orEmpty(), summary = x.text("description").orEmpty(),
                category = x.text("category").orEmpty(), previewImage = x.text("preview_image_url") ?: x.text("previewImageUrl"),
                dependencies = x.strings("dependencies"), likes = x.int("like_count"), liked = x.flag("is_liked"),
            )
        }
    }
}

internal data class CommunitySkill(
    val id: String, val slug: String, val name: String = "", val summary: String = "", val category: String = "",
    val tags: List<String> = emptyList(), val repoUrl: String = "", val sourcePath: String? = null, val version: String = "",
    val risk: String = "", val publisher: String = "",
) {
    /** The skill's folder on GitHub when the path is known, otherwise the repository. */
    val sourceUrl: String? get() {
        val repo = CommunityLinks.web(repoUrl) ?: return null
        if (sourcePath.isNullOrBlank() || !repo.contains("github.com/")) return repo
        return repo.trimEnd('/') + "/tree/HEAD/" + sourcePath.trim('/')
    }

    companion object {
        fun from(x: JSONObject): CommunitySkill? {
            val id = x.text("id") ?: x.text("slug") ?: return null
            val publisher = x.optJSONObject("publisher")
            return CommunitySkill(
                id = id, slug = x.text("slug") ?: id, name = x.text("name") ?: x.text("slug") ?: id,
                summary = x.text("description").orEmpty(), category = x.text("category").orEmpty(), tags = x.strings("source_tags"),
                repoUrl = x.text("repo_url").orEmpty(), sourcePath = x.text("source_path"), version = x.text("version").orEmpty(),
                risk = x.text("risk_level").orEmpty(), publisher = publisher?.text("name") ?: publisher?.text("login").orEmpty(),
            )
        }
    }
}

internal data class CommunityUser(
    val slug: String, val picture: String? = null, val company: String = "", val website: String? = null,
) {
    companion object {
        fun from(x: JSONObject, requested: String) = CommunityUser(
            slug = x.text("slug") ?: requested, picture = x.text("picture"),
            company = if (x.flag("is_company")) x.text("company_name").orEmpty() else "",
            website = CommunityLinks.web(x.text("company_website")),
        )
    }
}

/** Prompts per day (`YYYY-MM-DD`, UTC). */
internal data class CommunityActivity(val days: List<Pair<String, Int>>) {
    val total get() = days.sumOf { it.second }
    val activeDays get() = days.count { it.second > 0 }

    /** Sunday-first weeks; null pads the first and last one. */
    fun weeks(): List<List<Int?>> {
        val weeks = mutableListOf<List<Int?>>()
        var week = arrayOfNulls<Int>(7)
        var filled = false
        for ((date, count) in days) {
            val day = runCatching { LocalDate.parse(date) }.getOrNull() ?: continue
            val index = day.dayOfWeek.value % 7
            if (index == 0 && filled) { weeks += week.toList(); week = arrayOfNulls(7) }
            week[index] = count
            filled = true
        }
        if (filled) weeks += week.toList()
        return weeks
    }

    companion object {
        fun from(x: JSONObject) = CommunityActivity(x.optJSONArray("counts")?.items().orEmpty().mapNotNull { day ->
            day.text("date")?.let { it to day.int("count") }
        })
    }
}

internal data class CommunityLike(val liked: Boolean, val count: Int?) {
    companion object {
        fun from(x: JSONObject) = CommunityLike(
            if (x.has("is_liked")) x.flag("is_liked") else x.flag("liked"),
            x.long("like_count")?.toInt(),
        )
    }
}

internal object CommunityLinks {
    private const val SITE = "https://www.d1v.ai"
    fun post(slug: String) = "$SITE/c/${encode(slug)}"
    fun component(slug: String) = "$SITE/compreview/${encode(slug)}"
    fun user(slug: String) = "$SITE/u/${encode(slug)}"
    private fun encode(raw: String) = java.net.URLEncoder.encode(raw, "UTF-8").replace("+", "%20")

    /** An http(s) address, or null for anything else. */
    fun web(raw: String?): String? = raw?.trim()?.takeIf { it.startsWith("https://", true) || it.startsWith("http://", true) }
    /** What may be loaded inside the app. */
    fun secure(raw: String?): String? = raw?.trim()?.takeIf { it.startsWith("https://", true) }
    fun host(url: String): String = runCatching { java.net.URI(url).host }.getOrNull() ?: url
}

internal fun parseInstant(raw: String?): Instant? {
    val text = raw?.trim()?.takeIf { it.isNotEmpty() } ?: return null
    return runCatching { OffsetDateTime.parse(text).toInstant() }.getOrNull()
        // The server writes UTC without a zone.
        ?: runCatching { LocalDateTime.parse(text.replace(' ', 'T')).toInstant(ZoneOffset.UTC) }.getOrNull()
}

private fun JSONObject.text(name: String): String? = string(name)
private fun JSONObject.long(name: String): Long? = when (val v = opt(name)) {
    is Number -> v.toLong()
    is String -> v.trim().toLongOrNull()
    else -> null
}
private fun JSONObject.int(name: String): Int = long(name)?.toInt() ?: 0
private fun JSONObject.flag(name: String): Boolean = when (val v = opt(name)) {
    is Boolean -> v
    is Number -> v.toInt() != 0
    is String -> v.equals("true", true) || v == "1"
    else -> false
}
private fun JSONObject.strings(name: String): List<String> = (opt(name) as? JSONArray)?.let { a ->
    (0 until a.length()).mapNotNull { (a.opt(it) as? String)?.takeIf(String::isNotBlank) }
}.orEmpty()
