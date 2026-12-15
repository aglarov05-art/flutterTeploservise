package com.example.teploservice_flutter

import android.content.Intent
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine

class MainActivity : FlutterActivity() {
    private var installer: PulseApkInstaller? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        installer = PulseApkInstaller(this, flutterEngine.dartExecutor.binaryMessenger)
    }

    @Deprecated("FlutterActivity dispatches permission settings through this callback")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        if (installer?.onSettingsResult(requestCode) == true) return
        super.onActivityResult(requestCode, resultCode, data)
    }

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        installer?.dispose()
        installer = null
        super.cleanUpFlutterEngine(flutterEngine)
    }
}
