package com.shocknight.finance

import android.content.Intent
import io.flutter.embedding.android.FlutterFragmentActivity
import io.flutter.embedding.engine.FlutterEngine

class MainActivity : FlutterFragmentActivity() {
    private val documents = DocumentBridge(this)
    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val messenger = flutterEngine.dartExecutor.binaryMessenger
        Vault(applicationContext).attach(messenger)
        PaperReader(applicationContext).attach(messenger)
        documents.attach(messenger)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        documents.receive(intent)
    }

    override fun onStop() {
        documents.cancelRecording()
        super.onStop()
    }

    override fun onDestroy() {
        documents.close()
        super.onDestroy()
    }
}
