package com.shocknight.finance

import android.Manifest
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.speech.RecognitionListener
import android.speech.RecognitionSupport
import android.speech.RecognitionSupportCallback
import android.speech.RecognizerIntent
import android.speech.SpeechRecognizer
import androidx.activity.result.contract.ActivityResultContracts
import androidx.annotation.RequiresApi
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel

/**
 * One utterance using only Android's on-device recognizer. EXTRA_PREFER_OFFLINE
 * alone is not a guarantee. Never substitute createSpeechRecognizer or ask for
 * a model download. On API 33+ the installed language list can be checked.
 */
internal class OnDeviceDictation(private val activity: MainActivity) {
    private val handler = Handler(Looper.getMainLooper())
    private var channel: MethodChannel? = null
    private var current: MethodChannel.Result? = null
    private var requesting: MethodChannel.Result? = null
    private var recognizer: SpeechRecognizer? = null
    private val deadline = Runnable { complete(error = "timeout") }

    private val permission = activity.registerForActivityResult(
        ActivityResultContracts.RequestPermission()
    ) { granted ->
        val attempt = requesting
        requesting = null
        if (attempt != null && attempt === current) {
            if (granted) listen(attempt) else complete(error = "microphone")
        }
    }

    private fun available(): Boolean =
        Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU &&
            runCatching { SpeechRecognizer.isOnDeviceRecognitionAvailable(activity) }.getOrDefault(false)

    fun attach(messenger: BinaryMessenger) {
        channel = MethodChannel(messenger, "com.shocknight.finance/on_device_speech")
        channel?.setMethodCallHandler { call, result ->
            when (call.method) {
                "available" -> result.success(available())
                "listen" -> when {
                    current != null || requesting != null -> result.error("busy", null, null)
                    Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU || !available() ->
                        result.error("unavailable", null, null)
                    else -> begin(result)
                }
                "cancel" -> {
                    cancel()
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }
    }

    private fun timeout(ms: Long) {
        handler.removeCallbacks(deadline)
        handler.postDelayed(deadline, ms)
    }

    private fun request() = Intent(RecognizerIntent.ACTION_RECOGNIZE_SPEECH).apply {
        putExtra(RecognizerIntent.EXTRA_LANGUAGE, "ru-RU")
        putExtra(RecognizerIntent.EXTRA_LANGUAGE_MODEL, RecognizerIntent.LANGUAGE_MODEL_FREE_FORM)
        putExtra(RecognizerIntent.EXTRA_PREFER_OFFLINE, true)
        putExtra(RecognizerIntent.EXTRA_PARTIAL_RESULTS, false)
        putExtra(RecognizerIntent.EXTRA_MAX_RESULTS, 1)
    }

    @RequiresApi(Build.VERSION_CODES.TIRAMISU)
    private fun begin(attempt: MethodChannel.Result) {
        current = attempt
        timeout(8000)
        try {
            val engine = SpeechRecognizer.createOnDeviceSpeechRecognizer(activity)
            recognizer = engine
            engine.setRecognitionListener(Listener(attempt))
            engine.checkRecognitionSupport(
                request(), activity.mainExecutor,
                object : RecognitionSupportCallback {
                    override fun onSupportResult(support: RecognitionSupport) {
                        if (current !== attempt) return
                        if (support.installedOnDeviceLanguages.none {
                                it.equals("ru", true) || it.replace('_', '-').equals("ru-RU", true)
                            }) {
                            complete(error = "language")
                            return
                        }
                        if (activity.checkSelfPermission(Manifest.permission.RECORD_AUDIO) ==
                            PackageManager.PERMISSION_GRANTED) {
                            listen(attempt)
                        } else {
                            requesting = attempt
                            timeout(60000)
                            try {
                                permission.launch(Manifest.permission.RECORD_AUDIO)
                            } catch (_: RuntimeException) {
                                requesting = null
                                complete(error = "microphone")
                            }
                        }
                    }

                    override fun onError(error: Int) {
                        if (current === attempt) complete(error = "unavailable")
                    }
                }
            )
        } catch (_: RuntimeException) {
            complete(error = "unavailable")
        }
    }

    private fun listen(attempt: MethodChannel.Result) {
        if (current !== attempt) return
        timeout(45000)
        try {
            requireNotNull(recognizer).startListening(request())
        } catch (_: SecurityException) {
            complete(error = "microphone")
        } catch (_: RuntimeException) {
            complete(error = "unavailable")
        }
    }

    private inner class Listener(private val attempt: MethodChannel.Result) : RecognitionListener {
        override fun onResults(results: Bundle?) {
            if (current !== attempt) return
            val text = results?.getStringArrayList(SpeechRecognizer.RESULTS_RECOGNITION)
                ?.firstOrNull()?.trim()
            if (text.isNullOrEmpty() || text.length > 12000) {
                complete(error = "no_match")
            } else {
                complete(text)
            }
        }

        override fun onError(error: Int) {
            if (current !== attempt) return
            complete(error = when (error) {
                SpeechRecognizer.ERROR_INSUFFICIENT_PERMISSIONS -> "microphone"
                SpeechRecognizer.ERROR_LANGUAGE_NOT_SUPPORTED,
                SpeechRecognizer.ERROR_LANGUAGE_UNAVAILABLE -> "language"
                SpeechRecognizer.ERROR_SPEECH_TIMEOUT,
                SpeechRecognizer.ERROR_NO_MATCH -> "no_match"
                else -> "unavailable"
            })
        }

        override fun onEndOfSpeech() {
            if (current === attempt) timeout(8000)
        }

        override fun onReadyForSpeech(params: Bundle?) = Unit
        override fun onBeginningOfSpeech() = Unit
        override fun onRmsChanged(rmsdB: Float) = Unit
        override fun onBufferReceived(buffer: ByteArray?) = Unit
        override fun onPartialResults(partialResults: Bundle?) = Unit
        override fun onEvent(eventType: Int, params: Bundle?) = Unit
    }

    private fun complete(text: String? = null, error: String? = null) {
        val result = current ?: return
        current = null
        handler.removeCallbacks(deadline)
        val engine = recognizer
        recognizer = null
        if (text == null) runCatching { engine?.cancel() }
        runCatching { engine?.destroy() }
        if (error == null) result.success(text) else result.error(error, null, null)
    }

    fun cancel() = complete()

    fun close() {
        cancel()
        requesting = null
        channel?.setMethodCallHandler(null)
        channel = null
    }
}
