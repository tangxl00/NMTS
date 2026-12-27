package dev.pages.tingyou

import android.content.Context
import android.content.pm.PackageInfo
import android.content.pm.PackageManager
import android.os.Build
import java.io.File
import java.util.concurrent.Executors

internal object ApkVerifier {
    // Serialize downloads and final installation checks across Activity recreation.
    val worker = Executors.newSingleThreadExecutor()

    @Suppress("DEPRECATION")
    private fun signers(info: PackageInfo) =
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            info.signingInfo?.apkContentsSigners?.toSet().orEmpty()
        } else {
            info.signatures?.toSet().orEmpty()
        }

    @Suppress("DEPRECATION")
    fun valid(context: Context, file: File, version: String): Boolean = try {
        val pm = context.packageManager
        val flags = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            PackageManager.GET_SIGNING_CERTIFICATES
        } else {
            PackageManager.GET_SIGNATURES
        }
        val installed = pm.getPackageInfo(context.packageName, flags)
        val archive = pm.getPackageArchiveInfo(file.absolutePath, flags)
        archive != null && archive.packageName == context.packageName &&
            archive.versionName == version && archive.versionCode > installed.versionCode &&
            signers(installed).isNotEmpty() && signers(archive) == signers(installed)
    } catch (_: Exception) {
        false
    }
}
