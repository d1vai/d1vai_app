package ai.d1v.android.update

import android.content.Context
import android.content.SharedPreferences
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableLongStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import ai.d1v.android.R
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import org.json.JSONObject
import java.io.File
import java.security.MessageDigest

private const val INTERVAL = 4 * 60 * 60 * 1000L

internal enum class UpdatePhase { Idle, Downloading, Ready, Failed }

/**
 * Everything about updates, on the main thread: what the feed offers, the downloaded file, what the
 * user has already been told. The screens only read it.
 */
internal class UpdateCenter(
    private val source: UpdateSource, private val folder: File, private val packages: PackageReader,
    private val prefs: SharedPreferences, private val scope: CoroutineScope,
    val versionName: String,
    /** The app was installed over an earlier one, which may not have recorded its version. */
    updatedInPlace: Boolean,
    /** What this version brought, as shipped in the APK. */
    val bundled: Notes,
    private val clock: () -> Long = System::currentTimeMillis,
    private val io: CoroutineDispatcher = Dispatchers.IO,
) {
    private val installed = packages.installed()

    /** Newer than the installed app, or null. A stored one is known before the network answers. */
    var release by mutableStateOf(newer(prefs.getString("feed", null))); private set
    var phase by mutableStateOf(UpdatePhase.Idle); private set
    var progress by mutableFloatStateOf(0f); private set
    var checking by mutableStateOf(false); private set
    /** How a check the user asked for ended. */
    var upToDate by mutableStateOf(false); private set
    var checkFailed by mutableStateOf(false); private set
    var installFailed by mutableStateOf(false); private set
    var needsPermission by mutableStateOf(false); private set
    /** A verified file to hand to the system installer, until [installerOpened]. */
    var installer by mutableStateOf<File?>(null); private set
    var whatsNewPending by mutableStateOf(false); private set
    private var later by mutableLongStateOf(prefs.getLong("later", 0))
    private var asked = false
    private var job: Job? = null

    val required get() = release.let { it != null && installed.code < it.requiredCode }
    /** An ordinary update that is downloaded and not yet put off: worth a sheet. */
    val offer get() = release?.takeIf { phase == UpdatePhase.Ready && !required && it.code != later }

    init {
        val seen = prefs.getString("seen", null)
        if (seen == null && !updatedInPlace) sawWhatsNew() else whatsNewPending = seen != versionName
    }

    fun foreground() {
        if (job?.isActive == true) return
        if (clock() - prefs.getLong("checked", 0) !in 0 until INTERVAL) start(fetch = true)
        else if (release != null && phase != UpdatePhase.Ready) start(fetch = false)
    }

    /** "Check for updates" and "Try again": says how it went. */
    fun check() {
        asked = true
        if (job?.isActive != true) start(fetch = true)
    }

    private fun start(fetch: Boolean) {
        upToDate = false; checkFailed = false; installFailed = false
        job = scope.launch {
            if (fetch) {
                checking = true
                val answered = attempt { fetch() }
                checking = false
                if (!answered) checkFailed = asked
            }
            val next = release
            if (next != null && phase != UpdatePhase.Ready) prepare(next)
            else if (next == null) {
                attempt { withContext(io) { folder.deleteRecursively() } }
                upToDate = asked && !checkFailed
            }
            asked = false
        }
    }

    private suspend fun attempt(block: suspend () -> Unit): Boolean = try {
        block(); true
    } catch (e: CancellationException) {
        throw e
    } catch (_: Exception) {
        false
    }

    private fun newer(body: String?): Release? =
        body?.let { runCatching { Release.parse(it) }.getOrNull() }?.takeIf { it.code > installed.code }

    private suspend fun fetch() {
        val body = source.feed()
        body?.let(Release::parse) // A feed that cannot be trusted changes nothing.
        val next = newer(body)
        prefs.edit().putLong("checked", clock()).putString("feed", body.takeIf { next != null }).apply()
        if (next != release) phase = UpdatePhase.Idle
        release = next
    }

    private suspend fun prepare(release: Release) {
        phase = UpdatePhase.Downloading
        progress = 0f
        var ok = false
        attempt { ok = withContext(io) { download(release) } }
        phase = if (ok) UpdatePhase.Ready else UpdatePhase.Failed
        if (!ok && asked) checkFailed = true
    }

    private fun file(release: Release) = File(folder, "${release.code}.apk")

    private suspend fun download(release: Release): Boolean {
        folder.mkdirs()
        val target = file(release)
        folder.listFiles()?.filter { it != target }?.forEach { it.delete() }
        if (target.exists() && verified(target, release)) return true
        target.delete()
        val part = File(folder, "${release.code}.apk.part")
        try {
            for (url in release.urls) {
                part.delete()
                if (!attempt { source.download(url, part, release.size) { progress = it } }) continue
                if (verified(part, release)) return part.renameTo(target)
            }
            return false
        } finally {
            part.delete()
        }
    }

    /** The size and hash of the feed, and an app that can replace this one. */
    private fun verified(file: File, release: Release): Boolean {
        if (file.length() != release.size) return false
        val digest = MessageDigest.getInstance("SHA-256")
        file.inputStream().use { input ->
            val buffer = ByteArray(64 * 1024)
            while (true) { val count = input.read(buffer); if (count < 0) break; digest.update(buffer, 0, count) }
        }
        if (digest.digest().hex() != release.sha256) return false
        val apk = runCatching { packages.read(file) }.getOrNull() ?: return false
        return apk.name == installed.name && apk.code == release.code && apk.signers.isNotEmpty() && apk.signers == installed.signers
    }

    /** "Update now". [allowed] is whether Android lets this app open its installer. */
    fun install(allowed: Boolean) {
        val next = release ?: return
        if (phase != UpdatePhase.Ready) return
        installFailed = false
        if (!allowed) { needsPermission = true; return }
        scope.launch {
            var ok = false
            attempt { ok = withContext(io) { verified(file(next), next) } }
            if (ok) installer = file(next)
            else {
                file(next).delete()
                phase = UpdatePhase.Failed
                installFailed = true
            }
        }
    }

    /** Back from the system setting: go on by itself when it is now allowed. */
    fun permissionResult(allowed: Boolean) {
        if (!needsPermission) return
        needsPermission = false
        if (allowed) install(true)
    }

    fun dismissPermission() { needsPermission = false }

    fun installerOpened(worked: Boolean) {
        installer = null
        installFailed = !worked
    }

    /** No more sheets for this version; About still offers it. */
    fun putOff() {
        val code = release?.code ?: return
        later = code
        prefs.edit().putLong("later", code).apply()
    }

    fun sawWhatsNew() {
        whatsNewPending = false
        prefs.edit().putString("seen", versionName).apply()
    }

    companion object {
        /** Only for release builds: tests and the demo never ask the server. */
        fun create(context: Context, scope: CoroutineScope): UpdateCenter {
            val info = context.packageManager.getPackageInfo(context.packageName, 0)
            val bundled = runCatching {
                parseNotes(JSONObject(context.resources.openRawResource(R.raw.whats_new).bufferedReader().use { it.readText() }).getJSONObject("notes"))
            }.getOrDefault(emptyMap())
            return UpdateCenter(HttpUpdateSource(), File(context.cacheDir, "updates"), AndroidPackages(context),
                context.getSharedPreferences("d1v_updates", Context.MODE_PRIVATE), scope,
                info.versionName.orEmpty(), info.lastUpdateTime > info.firstInstallTime, bundled)
        }
    }
}
