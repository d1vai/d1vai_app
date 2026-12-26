package ai.d1v.android.ui

import android.content.ContentResolver
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Matrix
import android.media.ExifInterface
import android.net.Uri
import ai.d1v.android.data.ImageUploadApi
import java.io.ByteArrayOutputStream
import java.io.IOException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext

/** Selection is local, held only in this project's memory. No image is sent until Send. */
internal class ChatImage(val bytes: ByteArray, val mime: String, private val name: String) {
    suspend fun upload(api: ImageUploadApi): String {
        // The endpoint validated the URL. Escape Markdown delimiters without changing the origin.
        return api.uploadImage(bytes, mime, name).replace("(", "%28").replace(")", "%29")
    }
    fun thumbnail(side: Int = 240): Bitmap? = decode(bytes, side)

    companion object {
        const val MAX_COUNT = 4
        private const val MAX_SOURCE = 32 * 1024 * 1024
        private const val MAX_PIXEL = 1600

        /** The prompt sent to the agent: the text followed by one Markdown image per attachment. */
        suspend fun prompt(text: String, images: List<ChatImage>, api: ImageUploadApi): String {
            val links = images.map { "![image](${it.upload(api)})" }.joinToString("\n")
            return listOf(text.trim(), links).filter(String::isNotEmpty).joinToString("\n\n")
        }

        private fun decode(bytes: ByteArray, side: Int): Bitmap? {
            val info = BitmapFactory.Options().apply { inJustDecodeBounds = true }
            BitmapFactory.decodeByteArray(bytes, 0, bytes.size, info)
            if (info.outWidth <= 0 || info.outHeight <= 0) return null
            var sample = 1
            while (maxOf(info.outWidth, info.outHeight) / (sample * 2) >= side) sample *= 2
            return BitmapFactory.decodeByteArray(bytes, 0, bytes.size, BitmapFactory.Options().apply { inSampleSize = sample })
        }

        /** Upright, at most 1600 px on the long side, JPEG: what the iPhone app uploads. */
        suspend fun read(resolver: ContentResolver, uri: Uri): ChatImage = withContext(Dispatchers.IO) {
            require(uri.scheme == ContentResolver.SCHEME_CONTENT)
            val source = (resolver.openInputStream(uri) ?: throw IOException("Unavailable image")).use { input ->
                val out = ByteArrayOutputStream(); val buffer = ByteArray(32 * 1024)
                while (true) {
                    val n = input.read(buffer); if (n < 0) break
                    require(n > 0 && out.size() + n <= MAX_SOURCE) { "Invalid image length" }
                    out.write(buffer, 0, n)
                }
                out.toByteArray()
            }
            val decoded = requireNotNull(decode(source, MAX_PIXEL)) { "Unsupported image format" }
            val scale = minOf(1f, MAX_PIXEL.toFloat() / maxOf(decoded.width, decoded.height))
            val degrees = runCatching {
                when (ExifInterface(source.inputStream()).getAttributeInt(ExifInterface.TAG_ORIENTATION, 0)) {
                    ExifInterface.ORIENTATION_ROTATE_90 -> 90f
                    ExifInterface.ORIENTATION_ROTATE_180 -> 180f
                    ExifInterface.ORIENTATION_ROTATE_270 -> 270f
                    else -> 0f
                }
            }.getOrDefault(0f)
            val turned = Bitmap.createBitmap(decoded, 0, 0, decoded.width, decoded.height,
                Matrix().apply { postScale(scale, scale); postRotate(degrees) }, true)
            // JPEG has no transparency.
            val flat = Bitmap.createBitmap(turned.width, turned.height, Bitmap.Config.ARGB_8888)
            Canvas(flat).apply { drawColor(Color.WHITE); drawBitmap(turned, 0f, 0f, null) }
            val jpeg = ByteArrayOutputStream().also { flat.compress(Bitmap.CompressFormat.JPEG, 82, it) }.toByteArray()
            ChatImage(jpeg, "image/jpeg", "attachment.jpg")
        }
    }
}
