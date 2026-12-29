package com.shocknight.finance

import android.app.ActivityManager
import android.content.Context
import android.content.Intent
import android.view.WindowManager
import io.flutter.embedding.android.FlutterFragmentActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterFragmentActivity() {
    private val documents = DocumentBridge(this)
    private val google = GoogleAccess(this, this)
    private val dictation = OnDeviceDictation(this)
    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val messenger = flutterEngine.dartExecutor.binaryMessenger
        // Default to privacy until Dart reads the local lock configuration.
        window.addFlags(WindowManager.LayoutParams.FLAG_SECURE)
        MethodChannel(messenger, "com.shocknight.finance/security")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "secureWindow" -> {
                        if (call.arguments == true) {
                            window.addFlags(WindowManager.LayoutParams.FLAG_SECURE)
                        } else {
                            window.clearFlags(WindowManager.LayoutParams.FLAG_SECURE)
                        }
                        result.success(null)
                    }
                    "clearLocalData" -> {
                        // Only the app's own data. Android also removes Keystore
                        // entries and schedules, then terminates this process.
                        val manager = getSystemService(Context.ACTIVITY_SERVICE) as ActivityManager
                        try {
                            result.success(manager.clearApplicationUserData())
                        } catch (_: SecurityException) {
                            result.error("erase_failed", null, null)
                        }
                    }
                    else -> result.notImplemented()
                }
            }
        Vault(applicationContext).attach(messenger)
        PaperReader(applicationContext).attach(messenger)
        documents.attach(messenger)
        google.attach(messenger)
        dictation.attach(messenger)
        FinanceJobs.attach(applicationContext, messenger)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        documents.receive(intent)
    }

    override fun onStop() {
        dictation.cancel()
        documents.cancelRecording()
        super.onStop()
    }

    override fun onDestroy() {
        dictation.close()
        documents.close()
        super.onDestroy()
    }
}
