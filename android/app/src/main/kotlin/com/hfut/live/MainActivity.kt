package com.hfut.live

import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import android.content.Intent

class MainActivity : FlutterActivity() {
    private var services: AndroidServices? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        services = AndroidServices(this, flutterEngine.dartExecutor.binaryMessenger)
    }

    @Deprecated("Activity result bridge for document export")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        if (services?.onActivityResult(requestCode, resultCode, data) == true) return
        super.onActivityResult(requestCode, resultCode, data)
    }

    override fun onDestroy() {
        services?.close()
        super.onDestroy()
    }
}
