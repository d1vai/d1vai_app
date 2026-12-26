package ai.d1v.android.update

import android.content.Context
import android.content.pm.PackageInfo
import android.content.pm.PackageManager
import android.os.Build
import java.io.File
import java.security.MessageDigest

/** What identifies an app file: it replaces the installed app only with the same name and signers. */
internal data class ApkInfo(val name: String, val code: Long, val signers: Set<String>)

internal interface PackageReader {
    fun installed(): ApkInfo
    /** Null when the file is not an app. */
    fun read(file: File): ApkInfo?
}

internal class AndroidPackages(private val context: Context) : PackageReader {
    // On some versions only the older field is filled for a file that is not installed, so ask for both.
    @Suppress("DEPRECATION")
    private val flags = PackageManager.GET_SIGNATURES or (if (Build.VERSION.SDK_INT >= 28) PackageManager.GET_SIGNING_CERTIFICATES else 0)

    override fun installed(): ApkInfo = info(context.packageManager.getPackageInfo(context.packageName, flags))
    override fun read(file: File): ApkInfo? = context.packageManager.getPackageArchiveInfo(file.path, flags)?.let(::info)

    @Suppress("DEPRECATION")
    private fun info(source: PackageInfo): ApkInfo {
        val signatures = (if (Build.VERSION.SDK_INT >= 28) source.signingInfo?.apkContentsSigners else null) ?: source.signatures
        val signers = signatures.orEmpty().map { MessageDigest.getInstance("SHA-256").digest(it.toByteArray()).hex() }.toSet()
        return ApkInfo(source.packageName, if (Build.VERSION.SDK_INT >= 28) source.longVersionCode else source.versionCode.toLong(), signers)
    }
}

internal fun ByteArray.hex(): String = joinToString("") { "%02x".format(it) }
