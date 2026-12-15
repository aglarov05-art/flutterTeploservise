package com.example.teploservice_flutter

import android.app.Activity
import android.content.Intent
import android.content.pm.PackageInfo
import android.content.pm.PackageInstaller
import android.content.pm.PackageManager
import android.content.pm.Signature
import android.net.Uri
import android.os.Build
import android.provider.Settings
import androidx.core.content.FileProvider
import androidx.core.content.pm.PackageInfoCompat
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.util.concurrent.Executors

class PulseUpdateProvider : FileProvider()

/** Website APKs only. Android owns the final confirmation and installation. */
internal class PulseApkInstaller(private val activity: Activity, messenger: BinaryMessenger) {
    private companion object {
        const val SETTINGS_REQUEST = 0x5D41
        val updateDirectory = Regex("pulse-update-[A-Za-z0-9_-]+")
        val release = Regex("""(0|[1-9][0-9]{0,3})\.(0|[1-9][0-9]{0,2})\.(0|[1-9][0-9]{0,2})""")
        val stores = setOf("com.android.vending", "com.amazon.venezia",
            "com.huawei.appmarket", "com.sec.android.app.samsungapps", "ru.vk.store")
    }

    private class Update(val file: File, val version: String, val result: MethodChannel.Result)

    private val channel = MethodChannel(messenger, "pulse/installer")
    private val worker = Executors.newSingleThreadExecutor()
    private val pm = activity.packageManager
    private val packageName = activity.packageName
    private var pending: Update? = null
    private var waitingForSettings = false

    init {
        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "canInstallApk" -> result.success(acceptsWebsiteUpdates())
                "installApk" -> {
                    val args = call.arguments as? Map<*, *>
                    val path = args?.get("path") as? String
                    val version = args?.get("version") as? String
                    when {
                        pending != null -> result.error("busy", "Установка уже начата.", null)
                        !acceptsWebsiteUpdates() -> result.error("store_install", "Обновите Pulse через магазин приложений.", null)
                        path == null || version == null || !release.matches(version) ->
                            result.error("invalid_apk", "Некорректные данные обновления.", null)
                        else -> {
                            val update = Update(File(path), version, result)
                            pending = update
                            verifyAndOpen(update, allowSettings = true)
                        }
                    }
                }
                else -> result.notImplemented()
            }
        }
    }

    // Unknown sources permission is requested only after a user starts an update.
    @Suppress("DEPRECATION")
    private fun acceptsWebsiteUpdates(): Boolean = try {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            val source = pm.getInstallSourceInfo(packageName)
            source.installingPackageName !in stores && source.initiatingPackageName !in stores &&
                (Build.VERSION.SDK_INT < 33 || source.packageSource != PackageInstaller.PACKAGE_SOURCE_STORE)
        } else {
            pm.getInstallerPackageName(packageName) !in stores
        }
    } catch (_: Exception) {
        false
    }

    @Suppress("DEPRECATION")
    private fun PackageInfo.signers(): Set<Signature> {
        val certificates = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            signingInfo?.apkContentsSigners
        } else {
            signatures
        }
        return certificates?.toSet().orEmpty()
    }

    @Suppress("DEPRECATION")
    private fun isValid(update: Update): Boolean {
        val file = update.file
        val directory = file.parentFile ?: return false
        if (!file.isAbsolute || file.name != "Pulse.apk" || !updateDirectory.matches(directory.name)) return false
        val expected = File(activity.cacheDir.canonicalFile, "pulse-updates/${directory.name}/Pulse.apk")
        if (file.canonicalFile != expected || !file.isFile) return false

        val flags = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            PackageManager.GET_SIGNING_CERTIFICATES
        } else {
            PackageManager.GET_SIGNATURES
        }
        val apk = pm.getPackageArchiveInfo(file.absolutePath, flags) ?: return false
        if (apk.packageName != packageName || apk.versionName != update.version) return false
        val installed = pm.getPackageInfo(packageName, flags)
        // Same versionCode encoding as tool/sync_version.py.
        val (major, minor, patch) = update.version.split('.').map { it.toLong() }
        val code = major * 1_000_000 + minor * 1_000 + patch
        if (code != PackageInfoCompat.getLongVersionCode(apk) ||
            code <= PackageInfoCompat.getLongVersionCode(installed)) return false
        val signers = installed.signers()
        return signers.isNotEmpty() && signers == apk.signers()
    }

    private fun verifyAndOpen(update: Update, allowSettings: Boolean) {
        worker.execute {
            val valid = try { isValid(update) } catch (_: Exception) { false }
            activity.runOnUiThread {
                if (pending !== update) return@runOnUiThread
                if (!valid) {
                    fail("invalid_apk", "Проверьте версию и подпись установщика Pulse.")
                    return@runOnUiThread
                }
                try {
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O && !pm.canRequestPackageInstalls()) {
                        if (!allowSettings) {
                            fail("permission_denied", "Установка обновлений не разрешена.")
                            return@runOnUiThread
                        }
                        waitingForSettings = true
                        val settings = Intent(Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES, Uri.parse("package:$packageName"))
                        activity.startActivityForResult(settings, SETTINGS_REQUEST)
                        return@runOnUiThread
                    }
                    val uri = FileProvider.getUriForFile(activity, "$packageName.updates", update.file)
                    val intent = Intent(Intent.ACTION_VIEW)
                        .setDataAndType(uri, "application/vnd.android.package-archive")
                        .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                    activity.startActivity(intent)
                    pending = null
                    update.result.success(true)
                } catch (_: SecurityException) {
                    fail("permission_denied", "Установка обновлений не разрешена.")
                } catch (_: Exception) {
                    fail("installer_unavailable", "Не удалось открыть установщик Android.")
                }
            }
        }
    }

    fun onSettingsResult(requestCode: Int): Boolean {
        if (requestCode != SETTINGS_REQUEST || !waitingForSettings) return false
        waitingForSettings = false
        val update = pending ?: return true
        // Re-open the archive after leaving Settings. The cached file could have changed.
        verifyAndOpen(update, allowSettings = false)
        return true
    }

    private fun fail(code: String, message: String) {
        val update = pending ?: return
        pending = null
        waitingForSettings = false
        update.result.error(code, message, null)
    }

    fun dispose() {
        channel.setMethodCallHandler(null)
        fail("cancelled", "Обновление прервано.")
        worker.shutdownNow()
    }
}
