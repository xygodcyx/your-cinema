package com.xygodcyx.your_cinema

import android.Manifest
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.media.AudioManager
import android.net.Uri
import android.net.wifi.WifiManager
import android.os.Build
import android.provider.Settings
import android.view.WindowManager
import androidx.core.content.FileProvider
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File
import kotlin.math.roundToInt

class MainActivity : FlutterActivity() {
    private val channelName = "com.xygodcyx.your_cinema/native"
    private var multicastLock: WifiManager.MulticastLock? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        volumeControlStream = AudioManager.STREAM_MUSIC
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, channelName)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "acquireMulticastLock" -> {
                        try {
                            val wifi = applicationContext.getSystemService(Context.WIFI_SERVICE) as? WifiManager
                            if (multicastLock == null) {
                                multicastLock = wifi?.createMulticastLock("your_cinema_dlna")?.apply {
                                    setReferenceCounted(false)
                                }
                            }
                            if (multicastLock?.isHeld == false) {
                                multicastLock?.acquire()
                            }
                            result.success(true)
                        } catch (e: Exception) {
                            result.success(false)
                        }
                    }
                    "releaseMulticastLock" -> {
                        try {
                            if (multicastLock?.isHeld == true) {
                                multicastLock?.release()
                            }
                            result.success(true)
                        } catch (e: Exception) {
                            result.success(false)
                        }
                    }
                    "setKeepScreenOn" -> {
                        val enabled = call.argument<Boolean>("enabled") ?: false
                        runOnUiThread {
                            if (enabled) {
                                window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                            } else {
                                window.clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                            }
                        }
                        result.success(true)
                    }
                    "getSystemVolume" -> {
                        try {
                            val audio = getSystemService(Context.AUDIO_SERVICE) as? AudioManager
                            if (audio == null) {
                                result.success(null)
                            } else {
                                val maxVol = audio.getStreamMaxVolume(AudioManager.STREAM_MUSIC).coerceAtLeast(1)
                                val curVol = audio.getStreamVolume(AudioManager.STREAM_MUSIC)
                                result.success(curVol.toDouble() / maxVol.toDouble())
                            }
                        } catch (_: Exception) {
                            result.success(null)
                        }
                    }
                    "setSystemVolume" -> {
                        val volume = (call.argument<Number>("volume")?.toDouble() ?: 0.5).coerceIn(0.0, 1.0)
                        val showUi = call.argument<Boolean>("showUi") ?: false
                        try {
                            val audio = getSystemService(Context.AUDIO_SERVICE) as? AudioManager
                            if (audio == null) {
                                result.success(false)
                            } else {
                                val maxVol = audio.getStreamMaxVolume(AudioManager.STREAM_MUSIC).coerceAtLeast(1)
                                val target = (volume * maxVol).roundToInt().coerceIn(0, maxVol)
                                val flags = if (showUi) AudioManager.FLAG_SHOW_UI else 0
                                audio.setStreamVolume(AudioManager.STREAM_MUSIC, target, flags)
                                result.success(true)
                            }
                        } catch (_: Exception) {
                            result.success(false)
                        }
                    }
                    "getScreenBrightness" -> {
                        try {
                            val current = window.attributes.screenBrightness
                            if (current >= 0f) {
                                result.success(current.toDouble().coerceIn(0.0, 1.0))
                            } else {
                                val sys = Settings.System.getInt(
                                    contentResolver,
                                    Settings.System.SCREEN_BRIGHTNESS,
                                    128
                                )
                                val maxVal = if (sys > 255) 4095.0 else 255.0
                                result.success((sys / maxVal).coerceIn(0.01, 1.0))
                            }
                        } catch (_: Exception) {
                            result.success(0.5)
                        }
                    }
                    "setScreenBrightness" -> {
                        val brightness = (call.argument<Number>("brightness")?.toDouble() ?: 0.5)
                            .coerceIn(0.01, 1.0)
                        runOnUiThread {
                            val lp = window.attributes
                            lp.screenBrightness = brightness.toFloat()
                            window.attributes = lp
                        }
                        result.success(true)
                    }
                    "resetScreenBrightness" -> {
                        runOnUiThread {
                            val lp = window.attributes
                            lp.screenBrightness = WindowManager.LayoutParams.BRIGHTNESS_OVERRIDE_NONE
                            window.attributes = lp
                        }
                        result.success(true)
                    }
                    "requestNotificationPermission" -> {
                        try {
                            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                                val granted = checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) ==
                                    PackageManager.PERMISSION_GRANTED
                                if (!granted) {
                                    runOnUiThread {
                                        requestPermissions(
                                            arrayOf(Manifest.permission.POST_NOTIFICATIONS),
                                            1001
                                        )
                                    }
                                }
                                result.success(granted)
                            } else {
                                result.success(true)
                            }
                        } catch (_: Exception) {
                            result.success(false)
                        }
                    }
                    "showNotification" -> {
                        val id = call.argument<Int>("id") ?: (System.currentTimeMillis() % 100000).toInt()
                        val title = call.argument<String>("title") ?: "Your Cinema"
                        val body = call.argument<String>("body") ?: ""
                        result.success(postLocalNotification(id, title, body))
                    }
                    "getAppInfo" -> {
                        try {
                            val pkgInfo = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                                packageManager.getPackageInfo(
                                    packageName,
                                    PackageManager.PackageInfoFlags.of(0)
                                )
                            } else {
                                @Suppress("DEPRECATION")
                                packageManager.getPackageInfo(packageName, 0)
                            }
                            val verCode = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                                pkgInfo.longVersionCode.toString()
                            } else {
                                @Suppress("DEPRECATION")
                                pkgInfo.versionCode.toString()
                            }
                            result.success(
                                mapOf(
                                    "version" to (pkgInfo.versionName ?: ""),
                                    "buildNumber" to verCode,
                                    "abis" to Build.SUPPORTED_ABIS.toList()
                                )
                            )
                        } catch (_: Exception) {
                            result.success(null)
                        }
                    }
                    "installUpdatePackage" -> {
                        val path = call.argument<String>("path") ?: ""
                        result.success(installApkFile(path))
                    }
                    "restartApp" -> {
                        result.success(restartApplication())
                    }
                    "openUrl" -> {
                        val url = call.argument<String>("url") ?: ""
                        result.success(openExternalUrl(url))
                    }
                    else -> result.notImplemented()
                }
            }
    }

    private fun postLocalNotification(id: Int, title: String, body: String): Boolean {
        return try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU &&
                checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED
            ) {
                return false
            }
            val nm = getSystemService(Context.NOTIFICATION_SERVICE) as? NotificationManager
                ?: return false
            val channelId = "series_updates"
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                val existing = nm.getNotificationChannel(channelId)
                if (existing == null) {
                    val channel = NotificationChannel(
                        channelId,
                        "剧集更新",
                        NotificationManager.IMPORTANCE_DEFAULT
                    )
                    nm.createNotificationChannel(channel)
                }
            }
            val launchIntent = Intent(this, MainActivity::class.java).apply {
                flags = Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP
            }
            val pendingFlags = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
            } else {
                PendingIntent.FLAG_UPDATE_CURRENT
            }
            val pendingIntent = PendingIntent.getActivity(this, id, launchIntent, pendingFlags)
            val builder = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                Notification.Builder(this, channelId)
            } else {
                @Suppress("DEPRECATION")
                Notification.Builder(this)
            }
            val notification = builder
                .setSmallIcon(R.mipmap.ic_launcher)
                .setContentTitle(title)
                .setContentText(body)
                .setAutoCancel(true)
                .setContentIntent(pendingIntent)
                .build()
            nm.notify(id, notification)
            true
        } catch (_: Exception) {
            false
        }
    }

    private fun installApkFile(path: String): String {
        if (path.isBlank()) return "failed"
        val file = File(path)
        if (!file.exists()) return "failed"
        return try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O &&
                !packageManager.canRequestPackageInstalls()
            ) {
                val permIntent = Intent(
                    Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES,
                    Uri.parse("package:$packageName")
                ).apply {
                    addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                }
                startActivity(permIntent)
                return "need_permission"
            }

            val apkUri = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
                FileProvider.getUriForFile(this, "$packageName.fileprovider", file)
            } else {
                Uri.fromFile(file)
            }
            val intent = Intent(Intent.ACTION_VIEW).apply {
                setDataAndType(apkUri, "application/vnd.android.package-archive")
                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            }
            startActivity(intent)
            "started"
        } catch (_: Exception) {
            "failed"
        }
    }

    private fun restartApplication(): Boolean {
        return try {
            val launchIntent = packageManager.getLaunchIntentForPackage(packageName)
                ?: return false
            val component = launchIntent.component ?: return false
            val restartIntent = Intent.makeRestartActivityTask(component)
            android.os.Handler(android.os.Looper.getMainLooper()).postDelayed({
                try {
                    startActivity(restartIntent)
                } finally {
                    Runtime.getRuntime().exit(0)
                }
            }, 80)
            true
        } catch (_: Exception) {
            false
        }
    }

    private fun openExternalUrl(url: String): Boolean {
        if (url.isBlank()) return false
        return try {
            val intent = Intent(Intent.ACTION_VIEW, Uri.parse(url)).apply {
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            }
            startActivity(intent)
            true
        } catch (_: Exception) {
            false
        }
    }

    override fun onDestroy() {
        try {
            if (multicastLock?.isHeld == true) {
                multicastLock?.release()
            }
        } catch (_: Exception) {
        }
        super.onDestroy()
    }
}
