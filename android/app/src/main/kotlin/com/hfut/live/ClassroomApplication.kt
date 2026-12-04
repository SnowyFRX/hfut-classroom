package com.hfut.live

import android.app.Application

class ClassroomApplication : Application() {
    override fun onCreate() {
        super.onCreate()
        CrashHandler.install(this)
    }
}
