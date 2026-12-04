package com.hfut.live

import android.content.Context
import android.os.Build
import android.util.Log
import java.io.File
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale

object CrashHandler : Thread.UncaughtExceptionHandler {
    private const val FILE_NAME = "crash.log"
    private const val MAX_BYTES = 64 * 1024L

    @Volatile
    private var appContext: Context? = null
    private var previousHandler: Thread.UncaughtExceptionHandler? = null
    private val lock = Any()

    fun install(context: Context) {
        if (appContext != null) return
        appContext = context.applicationContext
        val current = Thread.getDefaultUncaughtExceptionHandler()
        if (current !== this) {
            previousHandler = current
            Thread.setDefaultUncaughtExceptionHandler(this)
        }
    }

    override fun uncaughtException(thread: Thread, throwable: Throwable) {
        try {
            val ctx = appContext
            if (ctx != null) {
                writeCrash(ctx, thread, throwable)
            }
        } catch (_: Throwable) {
            // 写日志失败不能阻断原崩溃链
        } finally {
            previousHandler?.uncaughtException(thread, throwable)
        }
    }

    private fun writeCrash(context: Context, thread: Thread, throwable: Throwable) {
        val ts = SimpleDateFormat("yyyy-MM-dd HH:mm:ss.SSS", Locale.US).format(Date())
        val entry = buildString {
            append("=== CRASH @ ").append(ts).append(" ===\n")
            append("Model: ").append(Build.MANUFACTURER).append(' ').append(Build.MODEL)
            append(" | Android ").append(Build.VERSION.RELEASE)
            append(" (API ").append(Build.VERSION.SDK_INT).append(")\n")
            append("Thread: ").append(thread.name).append('\n')
            append(Log.getStackTraceString(throwable))
            append('\n')
        }
        synchronized(lock) {
            val file = File(context.filesDir, FILE_NAME)
            val existing = if (file.exists() && file.length() > MAX_BYTES) {
                val tailLen = (MAX_BYTES / 2).toInt()
                val raw = file.readBytes()
                if (raw.size > tailLen) {
                    String(raw, raw.size - tailLen, tailLen, Charsets.UTF_8)
                } else {
                    String(raw, Charsets.UTF_8)
                }
            } else if (file.exists()) {
                file.readText(Charsets.UTF_8)
            } else {
                ""
            }
            var combined = existing + entry
            if (combined.toByteArray(Charsets.UTF_8).size > MAX_BYTES) {
                val cut = (combined.length / 2).coerceAtLeast(0)
                combined = combined.substring(cut)
            }
            file.writeText(combined, Charsets.UTF_8)
        }
    }

    fun readLog(context: Context): String {
        synchronized(lock) {
            val file = File(context.filesDir, FILE_NAME)
            if (!file.exists()) return ""
            return try {
                file.readText(Charsets.UTF_8)
            } catch (_: Throwable) {
                ""
            }
        }
    }

    fun clearLog(context: Context) {
        synchronized(lock) {
            val file = File(context.filesDir, FILE_NAME)
            if (file.exists()) file.delete()
        }
    }
}
