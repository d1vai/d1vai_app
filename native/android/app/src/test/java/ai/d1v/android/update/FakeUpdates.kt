package ai.d1v.android.update

import android.content.Context
import androidx.test.core.app.ApplicationProvider
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.awaitCancellation
import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import java.io.IOException
import java.security.MessageDigest

internal val APK = "a new D1V".toByteArray()
internal const val NOW = 100_000_000L

/** The feed of version 2.3.0 (code 1193); [edit] changes the top level, [apk] the installer. */
internal fun feed(required: Long = 0, code: Long = 1193, apk: JSONObject.() -> Unit = {}, edit: JSONObject.() -> Unit = {}): String {
    val installer = JSONObject().put("arch", "universal").put("size", APK.size).put("sha256", MessageDigest.getInstance("SHA-256").digest(APK).hex())
        .put("url", "https://github.com/d1vai/d1v-app/releases/download/android-v2.3.0-build.$code/D1V.apk").apply(apk)
    val notes = JSONObject()
        .put("en", JSONArray(listOf("Updates download by themselves. Confirm once and the new version is installed.", "Background task results in computer sessions take one line. Tap to see the output.")))
        .put("zh-Hans", JSONArray(listOf("新版本会自动下载，确认一下就能装好。", "电脑会话里的后台任务结果收成一行，点开再看输出。")))
    return JSONObject().put("schema", 1).put("product", "d1v-android").put("version", "2.3.0").put("code", code).put("requiredCode", required)
        .put("notes", notes).put("installers", JSONArray().put(installer)).apply(edit).toString()
}

internal class FakeSource(var body: String? = feed()) : UpdateSource {
    var asked = 0
    var offline = false
    var bytes = APK
    /** Stops partway, to look at a download in progress. */
    var hold = false
    val downloads = mutableListOf<String>()
    override suspend fun feed(): String? {
        asked++
        if (offline) throw IOException("offline")
        return body
    }
    override suspend fun download(url: String, into: File, size: Long, progress: (Float) -> Unit) {
        downloads += url
        if (offline) throw IOException("offline")
        if (hold) { progress(0.45f); awaitCancellation() }
        into.writeBytes(bytes)
    }
}

internal class FakePackages : PackageReader {
    var own = ApkInfo("ai.d1v.d1vaiapp", 1100, setOf("ours"))
    var file: ApkInfo? = ApkInfo("ai.d1v.d1vaiapp", 1193, setOf("ours"))
    override fun installed() = own
    override fun read(file: File) = this.file
}

internal class Updates(
    val source: FakeSource = FakeSource(), val packages: FakePackages = FakePackages(),
    var time: Long = NOW, private val versionName: String = "2.2.0", private val updatedInPlace: Boolean = false,
    private val bundled: Notes = mapOf("en" to listOf("The screen after pairing a computer is centred."), "zh-Hans" to listOf("与电脑配对成功后的画面已居中。")),
) {
    private val context = ApplicationProvider.getApplicationContext<Context>()
    val folder = File(context.cacheDir, "updates")
    val prefs = context.getSharedPreferences("d1v_updates_test", 0)
    /** A new one is what a new process sees: the same files and preferences. */
    fun center() = UpdateCenter(source, folder, packages, prefs, CoroutineScope(Dispatchers.Unconfined), versionName, updatedInPlace,
        bundled, { time }, Dispatchers.Unconfined)
}
