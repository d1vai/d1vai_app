package ai.d1v.android.update

import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.withContext
import okhttp3.OkHttpClient
import okhttp3.Request
import java.io.File
import java.io.IOException

internal interface UpdateSource {
    /** The feed as received, or null when nothing is published. */
    suspend fun feed(): String?
    /** Writes at most [size] bytes of [url] to [into]; [progress] goes from 0 to 1. */
    suspend fun download(url: String, into: File, size: Long, progress: (Float) -> Unit)
}

/** No sign-in and no identifiers: the request says nothing about who asks. */
internal class HttpUpdateSource(
    private val endpoint: String = "https://api.d1v.ai/api/desktop/updates/android",
    // Redirects stay on https: none is followed to another scheme.
    private val client: OkHttpClient = OkHttpClient.Builder().followSslRedirects(false).build(),
) : UpdateSource {
    override suspend fun feed(): String? = withContext(Dispatchers.IO) {
        client.newCall(Request.Builder().url(endpoint).header("Cache-Control", "no-cache").build()).execute().use { response ->
            if (response.code == 204) return@use null
            if (response.code != 200) throw IOException("Feed status ${response.code}")
            val source = checkNotNull(response.body).source()
            if (source.request(MAX_FEED + 1)) throw IOException("Feed too large")
            source.readUtf8()
        }
    }

    override suspend fun download(url: String, into: File, size: Long, progress: (Float) -> Unit) = withContext(Dispatchers.IO) {
        client.newCall(Request.Builder().url(url).build()).execute().use { response ->
            if (response.code != 200) throw IOException("Download status ${response.code}")
            checkNotNull(response.body).byteStream().use { input ->
                into.outputStream().use { output ->
                    val buffer = ByteArray(64 * 1024)
                    var total = 0L
                    var percent = 0L
                    while (true) {
                        ensureActive()
                        val count = input.read(buffer)
                        if (count < 0) break
                        total += count
                        if (total > size) throw IOException("Download too large")
                        output.write(buffer, 0, count)
                        if (total * 100 / size != percent) { percent = total * 100 / size; progress(total.toFloat() / size) }
                    }
                }
            }
        }
    }
}
