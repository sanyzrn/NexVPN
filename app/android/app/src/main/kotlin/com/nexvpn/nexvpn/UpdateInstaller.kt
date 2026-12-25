package com.nexvpn.nexvpn

import android.app.Activity
import android.content.ClipData
import android.content.Intent
import android.content.pm.PackageInfo
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.provider.Settings
import androidx.core.content.FileProvider
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.security.MessageDigest
import java.util.concurrent.Executors

/**
 * The Flutter layer verifies the pinned signed release manifest and file hash.
 * Before exposing a content:// URI, native code verifies the same file again,
 * checks the application id, monotonic version and the installed signer, and
 * requires the OS installer (never a silent PackageInstaller commit).
 */
internal class UpdateInstaller(private val activity: Activity) {
    private val worker = Executors.newSingleThreadExecutor()

    fun install(path: String?, sha256: String?, version: String?, build: Int?, result: MethodChannel.Result) {
        if (path.isNullOrBlank() || sha256 == null || !sha256.matches(Regex("[a-f0-9]{64}")) ||
            version == null || !version.matches(Regex("(0|[1-9][0-9]{0,8})\\.(0|[1-9][0-9]{0,8})\\.(0|[1-9][0-9]{0,8})")) ||
            build == null || build <= 0
        ) {
            result.error("invalid_update", "Invalid update parameters", null)
            return
        }
        if (TunnelBridge.isRunning()) {
            result.error("tunnel_active", "Disconnect the VPN first", null)
            return
        }
        worker.execute {
            try {
                val file = File(path).canonicalFile
                val updateRoot = File(activity.filesDir, "nexvpn-updates").canonicalFile
                // Only a file inside an app-private download directory can be shared.
                val parent = file.parentFile ?: error("Invalid update directory")
                require(parent.parentFile == updateRoot && parent.name.startsWith("download-"))
                require(file.isFile && file.name == "NexVPN-$version-android.apk")
                require(file.length() in 1L..(512L * 1024 * 1024))
                require(digest(file) == sha256) { "APK hash mismatch" }

                val packageManager = activity.packageManager
                val signingFlags = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                    PackageManager.GET_SIGNING_CERTIFICATES
                } else {
                    @Suppress("DEPRECATION")
                    PackageManager.GET_SIGNATURES
                }
                @Suppress("DEPRECATION")
                val archive = packageManager.getPackageArchiveInfo(file.absolutePath, signingFlags)
                    ?: error("Invalid APK")
                @Suppress("DEPRECATION")
                val installed = packageManager.getPackageInfo(activity.packageName, signingFlags)
                require(archive.packageName == activity.packageName)
                require(archive.versionName == version && versionCode(archive) == build.toLong())
                require(versionCode(archive) > versionCode(installed))
                val currentSigners = signers(installed)
                require(currentSigners.isNotEmpty() && signers(archive) == currentSigners) {
                    "APK signer does not match the installed application"
                }

                activity.runOnUiThread {
                    try {
                        if (activity.isFinishing || activity.isDestroyed || TunnelBridge.isRunning()) {
                            result.error("tunnel_active", "Installer unavailable while VPN is active", null)
                            return@runOnUiThread
                        }
                        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O &&
                            !packageManager.canRequestPackageInstalls()
                        ) {
                            // One visible, per-app OS permission screen; no automatic
                            // resumption. The user explicitly taps Install again.
                            activity.startActivity(
                                Intent(Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES)
                                    .setData(Uri.parse("package:${activity.packageName}"))
                            )
                            result.success("permissionRequired")
                            return@runOnUiThread
                        }
                        val uri = FileProvider.getUriForFile(
                            activity, "${activity.packageName}.updates", file
                        )
                        val install = Intent(Intent.ACTION_VIEW)
                            .setDataAndType(uri, "application/vnd.android.package-archive")
                            .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                        install.clipData = ClipData.newRawUri("NexVPN update", uri)
                        activity.startActivity(install)
                        result.success("launched")
                    } catch (_: Exception) {
                        result.error("install_failed", "Could not open the Android installer", null)
                    }
                }
            } catch (_: Exception) {
                activity.runOnUiThread {
                    result.error("invalid_update", "The APK could not be verified", null)
                }
            }
        }
    }

    private fun versionCode(info: PackageInfo): Long =
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            info.longVersionCode
        } else {
            @Suppress("DEPRECATION")
            info.versionCode.toLong()
        }

    @Suppress("DEPRECATION")
    private fun signers(info: PackageInfo): Set<String> {
        val signatures = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            info.signingInfo?.apkContentsSigners
        } else {
            info.signatures
        }
        return signatures?.map { signature ->
            MessageDigest.getInstance("SHA-256").digest(signature.toByteArray()).hex()
        }?.toSet() ?: emptySet()
    }

    private fun digest(file: File): String {
        val digest = MessageDigest.getInstance("SHA-256")
        file.inputStream().use { input ->
            val buffer = ByteArray(64 * 1024)
            while (true) {
                val count = input.read(buffer)
                if (count < 0) break
                digest.update(buffer, 0, count)
            }
        }
        return digest.digest().hex()
    }

    private fun ByteArray.hex(): String = joinToString("") { "%02x".format(it.toInt() and 0xff) }

    fun close() = worker.shutdown()
}
