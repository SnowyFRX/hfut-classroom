package com.hfut.live

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Intent
import android.os.Build
import android.os.IBinder
import android.os.PowerManager

class ClassroomTaskService : Service() {
    private var lock: PowerManager.WakeLock? = null
    override fun onCreate() {
        super.onCreate()
        val manager = getSystemService(NotificationManager::class.java)
        if (Build.VERSION.SDK_INT >= 26) manager.createNotificationChannel(NotificationChannel("classroom_tasks", "课堂下载与转写", NotificationManager.IMPORTANCE_LOW))
        val launch = PendingIntent.getActivity(this, 0, Intent(this, MainActivity::class.java), PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT)
        val builder = if (Build.VERSION.SDK_INT >= 26) Notification.Builder(this, "classroom_tasks") else Notification.Builder(this)
        startForeground(710, builder.setSmallIcon(android.R.drawable.stat_sys_download)
            .setContentTitle("工大课堂直播姬").setContentText("正在处理课堂下载或转写，点击查看进度")
            .setContentIntent(launch).setOngoing(true).build())
        lock = (getSystemService(POWER_SERVICE) as PowerManager).newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "HFUTClassroom:Tasks").apply { acquire(3 * 60 * 60 * 1000L) }
    }
    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int) = START_NOT_STICKY
    override fun onBind(intent: Intent?): IBinder? = null
    override fun onDestroy() { lock?.let { if (it.isHeld) it.release() }; super.onDestroy() }
}
