package ai.d1v.android.data

import okhttp3.HttpUrl.Companion.toHttpUrlOrNull

interface ImageUploadApi {
    suspend fun uploadImage(bytes: ByteArray, mime: String, filename: String): String
}

internal object ImageUpload {
    const val limit = 8 * 1024 * 1024
    private fun ByteArray.starts(vararg expected: Int) = size >= expected.size && expected.indices.all { (this[it].toInt() and 255) == expected[it] }
    fun prepare(bytes: ByteArray, mime: String, filename: String): String {
        require(bytes.size in 1..limit) { "Image must be at most 8 MiB" }
        val extension = when {
            mime == "image/png" && bytes.starts(137,80,78,71,13,10,26,10) -> "png"
            mime == "image/jpeg" && bytes.starts(255,216,255) -> "jpg"
            mime == "image/gif" && bytes.size >= 6 && String(bytes,0,6,Charsets.US_ASCII) in setOf("GIF87a","GIF89a") -> "gif"
            mime == "image/webp" && bytes.starts(82,73,70,70) && bytes.size >= 12 && String(bytes,8,4,Charsets.US_ASCII) == "WEBP" -> "webp"
            else -> throw IllegalArgumentException("Unsupported image format")
        }
        // Never send an original private path or inject multipart headers.
        val name = filename.substringAfterLast('/').substringAfterLast('\\').substringBeforeLast('.')
            .filter { it.isLetterOrDigit() || it == '-' || it == '_' }.take(60).ifEmpty { "image" }
        return "$name.$extension"
    }

    fun safeUrl(raw: String): String {
        val url = raw.toHttpUrlOrNull() ?: throw IllegalArgumentException("Invalid uploaded image URL")
        require(url.scheme == "https" && url.username.isEmpty() && url.password.isEmpty() && url.port == 443 &&
            (url.host == "d1v.ai" || url.host.endsWith(".d1v.ai"))) { "Untrusted image origin" }
        // This URL goes into Markdown, not a string-concatenated request or WebView.
        return url.toString().replace("(", "%28").replace(")", "%29")
    }
}
