package com.hfut.live

import android.app.Activity
import android.app.Notification
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.os.PowerManager
import android.provider.Settings
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.Base64
import androidx.core.content.FileProvider
import com.antonkarpenko.ffmpegkit.FFmpegKit
import com.antonkarpenko.ffmpegkit.FFprobeKit
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.security.KeyStore
import java.util.concurrent.ConcurrentHashMap
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

class AndroidServices(private val activity: Activity, messenger: BinaryMessenger) {
    private val channel = MethodChannel(messenger, "com.hfut.live/platform")
    private val sessions = ConcurrentHashMap<String, Long>()
    private val preferences = activity.getSharedPreferences("classroom_vault", 0)
    private var closed = false
    private var exportResult: MethodChannel.Result? = null
    private var exportSource: File? = null

    init { channel.setMethodCallHandler(::handle) }

    private fun encryptionKey(): SecretKey {
        val store = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
        val alias = "HFUTClassroom.AES"
        (store.getKey(alias, null) as? SecretKey)?.let { return it }
        return KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, "AndroidKeyStore").apply {
            init(KeyGenParameterSpec.Builder(alias, KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT)
                .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
                .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
                .setKeySize(256).build())
        }.generateKey()
    }

    private fun handle(call: MethodCall, result: MethodChannel.Result) {
        try {
            when (call.method) {
                "readSecret", "writeSecret", "deleteSecret" -> {
                    val identity = "${call.argument<String>("namespace")}:${call.argument<String>("key")}"
                    when (call.method) {
                        "readSecret" -> {
                            val stored = preferences.getString(identity, null)
                            if (stored == null) result.success(null) else {
                                val parts = stored.split(':', limit = 2)
                                val cipher = Cipher.getInstance("AES/GCM/NoPadding")
                                cipher.init(Cipher.DECRYPT_MODE, encryptionKey(), GCMParameterSpec(128, Base64.decode(parts[0], Base64.NO_WRAP)))
                                cipher.updateAAD(identity.toByteArray(Charsets.UTF_8))
                                result.success(String(cipher.doFinal(Base64.decode(parts[1], Base64.NO_WRAP)), Charsets.UTF_8))
                            }
                        }
                        "writeSecret" -> {
                            val cipher = Cipher.getInstance("AES/GCM/NoPadding")
                            cipher.init(Cipher.ENCRYPT_MODE, encryptionKey())
                            cipher.updateAAD(identity.toByteArray(Charsets.UTF_8))
                            val bytes = cipher.doFinal(call.argument<String>("value")!!.toByteArray(Charsets.UTF_8))
                            val value = Base64.encodeToString(cipher.iv, Base64.NO_WRAP) + ":" + Base64.encodeToString(bytes, Base64.NO_WRAP)
                            check(preferences.edit().putString(identity, value).commit())
                            result.success(null)
                        }
                        else -> { check(preferences.edit().remove(identity).commit()); result.success(null) }
                    }
                }
                "startMedia" -> startMedia(call, result)
                "cancelMedia" -> { sessions[call.argument<String>("id")]?.let { FFmpegKit.cancel(it) }; result.success(null) }
                "setBackgroundTasks" -> {
                    val intent = Intent(activity, ClassroomTaskService::class.java)
                    if (call.arguments == true) {
                        if (Build.VERSION.SDK_INT >= 33 && activity.checkSelfPermission(android.Manifest.permission.POST_NOTIFICATIONS) != android.content.pm.PackageManager.PERMISSION_GRANTED) {
                            activity.requestPermissions(arrayOf(android.Manifest.permission.POST_NOTIFICATIONS), 4402)
                        }
                        if (Build.VERSION.SDK_INT >= 26) activity.startForegroundService(intent)
                        else activity.startService(intent)
                    } else activity.stopService(intent)
                    result.success(null)
                }
                "updateBackgroundStatus" -> {
                    if (ClassroomTaskService.isServiceRunning) {
                        ClassroomTaskService.ensureChannels(activity)
                        val title = call.argument<String>("title") ?: "工大课堂直播姬"
                        val text = call.argument<String>("text") ?: "后台任务运行中"
                        val manager = activity.getSystemService(NotificationManager::class.java)
                        manager.notify(
                            ClassroomTaskService.FOREGROUND_ID,
                            ClassroomTaskService.buildOngoingNotification(activity, title, text),
                        )
                    }
                    result.success(null)
                }
                "showAlertNotification" -> {
                    ClassroomTaskService.ensureChannels(activity)
                    val id = call.argument<Int>("id") ?: ((System.currentTimeMillis() % 100000).toInt() + 1000)
                    val title = call.argument<String>("title") ?: "工大课堂直播姬"
                    val body = call.argument<String>("body") ?: ""
                    val launch = PendingIntent.getActivity(
                        activity,
                        id,
                        Intent(activity, MainActivity::class.java),
                        PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
                    )
                    val builder = if (Build.VERSION.SDK_INT >= 26) {
                        Notification.Builder(activity, ClassroomTaskService.CHANNEL_ALERTS)
                    } else {
                        @Suppress("DEPRECATION")
                        Notification.Builder(activity).setPriority(Notification.PRIORITY_HIGH)
                    }
                    val notification = builder
                        .setSmallIcon(android.R.drawable.ic_dialog_info)
                        .setContentTitle(title)
                        .setContentText(body)
                        .setStyle(Notification.BigTextStyle().bigText(body))
                        .setContentIntent(launch)
                        .setAutoCancel(true)
                        .build()
                    activity.getSystemService(NotificationManager::class.java).notify(id, notification)
                    result.success(null)
                }
                "getPermissionStatus" -> {
                    val notifGranted = if (Build.VERSION.SDK_INT >= 33) {
                        activity.checkSelfPermission(android.Manifest.permission.POST_NOTIFICATIONS) == android.content.pm.PackageManager.PERMISSION_GRANTED
                    } else {
                        true
                    }
                    val pm = activity.getSystemService(PowerManager::class.java)
                    val ignoringBattery = if (Build.VERSION.SDK_INT >= 23) {
                        pm.isIgnoringBatteryOptimizations(activity.packageName)
                    } else {
                        true
                    }
                    result.success(
                        mapOf(
                            "notificationGranted" to notifGranted,
                            "ignoringBatteryOptimizations" to ignoringBattery,
                        )
                    )
                }
                "openPermissionSettings" -> {
                    val target = call.argument<String>("target") ?: "notification"
                    when (target) {
                        "battery" -> {
                            try {
                                activity.startActivity(
                                    Intent(Settings.ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS)
                                        .setData(Uri.parse("package:${activity.packageName}"))
                                )
                            } catch (_: Exception) {
                                activity.startActivity(Intent(Settings.ACTION_IGNORE_BATTERY_OPTIMIZATION_SETTINGS))
                            }
                        }
                        else -> {
                            val intent = if (Build.VERSION.SDK_INT >= 26) {
                                Intent(Settings.ACTION_APP_NOTIFICATION_SETTINGS)
                                    .putExtra(Settings.EXTRA_APP_PACKAGE, activity.packageName)
                            } else {
                                Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS)
                                    .setData(Uri.parse("package:${activity.packageName}"))
                            }
                            activity.startActivity(intent)
                        }
                    }
                    result.success(null)
                }
                "readCrashLog" -> result.success(CrashHandler.readLog(activity))
                "clearCrashLog" -> {
                    CrashHandler.clearLog(activity)
                    result.success(null)
                }
                "openFile" -> {
                    val file = File(call.argument<String>("path")!!)
                    val uri = FileProvider.getUriForFile(activity, "${activity.packageName}.files", file)
                    activity.startActivity(Intent(Intent.ACTION_VIEW).setDataAndType(uri, mime(file))
                        .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION))
                    result.success(null)
                }
                "exportFile" -> {
                    check(exportResult == null) { "An export is already open" }
                    val file = File(call.argument<String>("path")!!)
                    require(file.isFile)
                    exportResult = result; exportSource = file
                    activity.startActivityForResult(Intent(Intent.ACTION_CREATE_DOCUMENT)
                        .addCategory(Intent.CATEGORY_OPENABLE).setType(mime(file))
                        .putExtra(Intent.EXTRA_TITLE, file.name), 4401)
                }
                else -> result.notImplemented()
            }
        } catch (e: Exception) {
            result.error("platform_error", when (call.method) {
                "openFile" -> "没有可用的应用打开此文件，可先导出到文件管理器。"
                "exportFile" -> "无法导出文件，请重新选择保存位置。"
                else -> "系统操作失败（${e.javaClass.simpleName}），请重试。"
            }, null)
        }
    }

    private fun mime(file: File): String = when (file.extension.lowercase()) {
        "mp3" -> "audio/mpeg"
        "mp4" -> "video/mp4"
        "png" -> "image/png"
        "jpg", "jpeg" -> "image/jpeg"
        "json" -> "application/json"
        else -> "text/plain"
    }

    private fun event(id: String, stream: String, text: String = "", code: Int = 0) {
        activity.runOnUiThread {
            if (!closed) channel.invokeMethod("mediaEvent", mapOf("id" to id, "stream" to stream, "text" to text, "code" to code))
        }
    }

    private fun startMedia(call: MethodCall, result: MethodChannel.Result) {
        val id = call.argument<String>("id")!!
        val probe = call.argument<String>("tool") == "ffprobe"
        val input = call.argument<List<String>>("args")!!
        val args = mutableListOf<String>()
        var skip = false
        for (argument in input) {
            if (skip) { skip = false; continue }
            if (argument == "-progress") { skip = true; continue }
            args.add(argument)
        }
        if (probe) {
            val session = FFprobeKit.executeWithArgumentsAsync(args.toTypedArray(), { finished ->
                event(id, "stdout", finished.output ?: "")
                sessions.remove(id)
                event(id, "exit", code = finished.returnCode?.value ?: 1)
            }, { log -> event(id, "stderr", log.message) })
            sessions[id] = session.sessionId
        } else {
            val session = FFmpegKit.executeWithArgumentsAsync(args.toTypedArray(), { finished ->
                sessions.remove(id)
                event(id, "exit", code = finished.returnCode?.value ?: 1)
            }, { log -> event(id, "stderr", log.message) }, { stats ->
                event(id, "stdout", "out_time_us=${(stats.time * 1000).toLong()}\n")
            })
            sessions[id] = session.sessionId
        }
        result.success(null)
    }

    fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?): Boolean {
        if (requestCode != 4401) return false
        val reply = exportResult ?: return true
        val source = exportSource
        exportResult = null; exportSource = null
        val uri = data?.data
        if (resultCode != Activity.RESULT_OK || uri == null || source == null) { reply.success(null); return true }
        Thread {
            try {
                activity.contentResolver.openOutputStream(uri, "w")!!.use { output -> source.inputStream().use { it.copyTo(output) } }
                activity.runOnUiThread { reply.success(uri.toString()) }
            } catch (_: Exception) {
                activity.runOnUiThread { reply.error("export_failed", "文件导出失败，请检查存储空间。", null) }
            }
        }.start()
        return true
    }

    fun close() {
        closed = true
        sessions.values.forEach { FFmpegKit.cancel(it) }
        sessions.clear()
        channel.setMethodCallHandler(null)
    }
}
