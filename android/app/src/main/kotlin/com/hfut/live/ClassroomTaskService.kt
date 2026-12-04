package com.hfut.live

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.os.Build
import android.os.IBinder
import android.os.PowerManager

class ClassroomTaskService : Service() {
    companion object {
        const val CHANNEL_TASKS = "classroom_tasks"
        const val CHANNEL_ALERTS = "classroom_alerts"
        const val FOREGROUND_ID = 710
        const val EXTRA_TITLE = "extra_title"
        const val EXTRA_TEXT = "extra_text"

        @Volatile
        var isServiceRunning = false

        fun ensureChannels(context: Context) {
            if (Build.VERSION.SDK_INT < 26) return
            val manager = context.getSystemService(NotificationManager::class.java)
            manager.createNotificationChannel(
                NotificationChannel(
                    CHANNEL_TASKS,
                    "课堂后台任务",
                    NotificationManager.IMPORTANCE_LOW,
                )
            )
            manager.createNotificationChannel(
                NotificationChannel(
                    CHANNEL_ALERTS,
                    "自动签到与重要提醒",
                    NotificationManager.IMPORTANCE_HIGH,
                ).apply {
                    description = "签到成功、需人工介入等高优先级提醒"
                    enableVibration(true)
                }
            )
        }

        fun buildOngoingNotification(
            context: Context,
            title: String,
            text: String,
        ): Notification {
            val launch = PendingIntent.getActivity(
                context,
                0,
                Intent(context, MainActivity::class.java),
                PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
            )
            val builder = if (Build.VERSION.SDK_INT >= 26) {
                Notification.Builder(context, CHANNEL_TASKS)
            } else {
                @Suppress("DEPRECATION")
                Notification.Builder(context)
            }
            return builder
                .setSmallIcon(android.R.drawable.stat_sys_download)
                .setContentTitle(title)
                .setContentText(text)
                .setContentIntent(launch)
                .setOngoing(true)
                .setOnlyAlertOnce(true)
                .build()
        }
    }

    private var lock: PowerManager.WakeLock? = null

    override fun onCreate() {
        super.onCreate()
        isServiceRunning = true
        ensureChannels(this)
        startForeground(
            FOREGROUND_ID,
            buildOngoingNotification(this, "工大课堂直播姬", "课堂后台任务与自动签到运行中，点击查看"),
        )
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        val title = intent?.getStringExtra(EXTRA_TITLE)?.takeIf { it.isNotBlank() }
        val text = intent?.getStringExtra(EXTRA_TEXT)?.takeIf { it.isNotBlank() }
        if (title != null || text != null) {
            val manager = getSystemService(NotificationManager::class.java)
            manager.notify(
                FOREGROUND_ID,
                buildOngoingNotification(
                    this,
                    title ?: "工大课堂直播姬",
                    text ?: "课堂后台任务运行中",
                ),
            )
        }
        return START_STICKY
    }

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onDestroy() {
        isServiceRunning = false
        lock?.let { if (it.isHeld) it.release() }
        super.onDestroy()
    }
}
