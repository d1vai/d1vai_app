package ai.d1v.android.ui

import android.content.ContentResolver
import android.graphics.BitmapFactory
import android.net.Uri
import ai.d1v.android.data.ImageUploadApi
import java.io.ByteArrayOutputStream
import java.io.IOException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext

/** Selection is local, held only in this project's memory. No image is sent until Send. */
internal class ChatImage(val bytes: ByteArray, val mime: String, private val name: String) {
    suspend fun attach(text: String, api: ImageUploadApi): String {
        val url = api.uploadImage(bytes, mime, name)
        // The endpoint validated the URL. Escape Markdown delimiters without changing the origin.
        val target=url.replace("(", "%28").replace(")", "%29")
        return listOf(text.trim(), "![image]($target)").filter(String::isNotEmpty).joinToString("\n\n")
    }
    companion object {
        private const val MAX_BYTES=8*1024*1024
        suspend fun read(resolver: ContentResolver, uri: Uri): ChatImage = withContext(Dispatchers.IO) {
            require(uri.scheme == ContentResolver.SCHEME_CONTENT)
            val bytes = (resolver.openInputStream(uri) ?: throw IOException("Unavailable image")).use { input ->
                val out=ByteArrayOutputStream(); val buffer=ByteArray(32*1024)
                while(true) {
                    val n=input.read(buffer); if(n<0) break
                    require(n>0 && out.size()+n<=MAX_BYTES) { "Invalid image length" }
                    out.write(buffer,0,n)
                }
                out.toByteArray()
            }
            val info=BitmapFactory.Options().apply { inJustDecodeBounds=true }
            BitmapFactory.decodeByteArray(bytes,0,bytes.size,info)
            require(info.outWidth in 1..16384 && info.outHeight in 1..16384)
            val ext=when(info.outMimeType) {
                "image/png" -> "png"; "image/jpeg" -> "jpg"; "image/webp" -> "webp"
                else -> throw IllegalArgumentException("Unsupported image format")
            }
            ChatImage(bytes,info.outMimeType,"attachment.$ext")
        }
    }
}
