package com.shocknight.finance

import android.Manifest
import android.app.Activity
import android.content.Intent
import android.content.pm.PackageManager
import android.media.MediaRecorder
import android.net.Uri
import android.os.Build
import androidx.activity.result.contract.ActivityResultContracts
import androidx.core.content.FileProvider
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.InputStream
import java.util.concurrent.Executors

class CaptureProvider : FileProvider()

/** Only user-chosen content URIs or a one-time camera file cross this boundary. */
internal class DocumentBridge(private val activity: MainActivity) {
    private companion object {
        const val normalLimit = 16 * 1024 * 1024
        const val backupLimit = 48 * 1024 * 1024
    }

    private val io = Executors.newSingleThreadExecutor()
    private var channel: MethodChannel? = null
    private val incoming = ShareInbox()
    private var pending: MethodChannel.Result? = null
    private var limit = normalLimit
    private var output: ByteArray? = null
    private var cameraFile: File? = null
    private var audioFile: File? = null
    private var recorder: MediaRecorder? = null
    private var microphoneRequest: MethodChannel.Result? = null
    private var microphoneCancelled = false

    private val camera = activity.registerForActivityResult(ActivityResultContracts.TakePicture()) { ok ->
        val result = takeResult()
        val file = cameraFile
        cameraFile = null
        if (result != null && ok && file != null) {
            inBackground(result) {
                try {
                    payload("image/jpeg", file.inputStream().use { it.bounded(normalLimit) })
                } finally {
                    file.delete()
                }
            }
        } else {
            file?.delete()
            result?.success(null)
        }
    }

    private val picker = activity.registerForActivityResult(ActivityResultContracts.OpenDocument()) { uri ->
        val result = takeResult() ?: return@registerForActivityResult
        val max = limit
        if (uri == null) result.success(null) else inBackground(result) { readUri(uri, max) }
    }

    private val save = activity.registerForActivityResult(ActivityResultContracts.StartActivityForResult()) { event ->
        val result = takeResult() ?: return@registerForActivityResult
        val data = output
        output = null
        val destination = event.data?.data
        if (event.resultCode != Activity.RESULT_OK || destination == null || data == null) {
            result.success(false)
        } else inBackground(result) {
            validateUri(destination)
            requireNotNull(activity.contentResolver.openOutputStream(destination, "wt")).use { it.write(data) }
            true
        }
    }

    private val permission = activity.registerForActivityResult(ActivityResultContracts.RequestPermission()) { granted ->
        // An Activity can stop with the permission sheet still open. Keep
        // ownership of its result until Android responds, but never start a
        // new recording from a cancelled request or a stale callback.
        val request = microphoneRequest ?: return@registerForActivityResult
        microphoneRequest = null
        if (pending !== request) return@registerForActivityResult
        takeResult()
        when {
            microphoneCancelled -> request.error("record_cancelled", null, null)
            granted -> record(request)
            else -> request.error("microphone", null, null)
        }
    }

    private fun takeResult(): MethodChannel.Result? = pending.also {
        pending = null
        notifyShared()
    }

    private fun notifyShared() {
        if (pending == null && incoming.hasNext) channel?.invokeMethod("incoming", null)
    }

    fun receive(intent: Intent) {
        if (incoming.offer(intent)) {
            if (activity.intent === intent) activity.intent = Intent(Intent.ACTION_MAIN)
            notifyShared()
        }
    }

    private fun deliverNext(result: MethodChannel.Result) {
        // Dart opens one preview at a time. Signal the rest independently of
        // read success so an unreadable or revoked URI cannot stall the queue.
        val next = incoming.next()
        notifyShared()
        when (next) {
            null -> result.success(null)
            ShareInbox.Part.TooMany -> result.error("share_limit", null, null)
            ShareInbox.Part.Invalid -> result.error("document", null, null)
            is ShareInbox.Part.Stream -> inBackground(result) { readUri(next.uri, normalLimit) }
            is ShareInbox.Part.Text -> inBackground(result) {
                payload(next.mime, next.text.toByteArray())
            }
        }
    }

    private fun payload(mime: String, data: ByteArray) = mapOf("type" to mime, "bytes" to data)

    private fun validateUri(uri: Uri) {
        val authority = requireNotNull(uri.authority)
        require(uri.scheme == "content" && authority.isNotBlank())
        require(!authority.substringAfterLast('@').startsWith(activity.packageName))
        val provider = activity.packageManager.resolveContentProvider(authority, 0)
        require(provider?.applicationInfo?.uid != activity.applicationInfo.uid)
    }

    private fun readUri(uri: Uri, max: Int): Map<String, Any> {
        validateUri(uri)
        val resolver = activity.contentResolver
        val mime = resolver.getType(uri) ?: "application/octet-stream"
        require(mime.length <= 160)
        return payload(mime, requireNotNull(resolver.openInputStream(uri)).use { it.bounded(max) })
    }

    private fun InputStream.bounded(max: Int): ByteArray {
        val buf = ByteArray(32 * 1024)
        val bytes = ByteArrayOutputStream()
        while (true) {
            val n = read(buf)
            if (n < 0) break
            require(n > 0 && n <= max - bytes.size())
            bytes.write(buf, 0, n)
        }
        require(bytes.size() > 0)
        return bytes.toByteArray()
    }

    private fun inBackground(result: MethodChannel.Result, block: () -> Any?) {
        io.execute {
            try {
                result.success(block())
            } catch (_: OutOfMemoryError) {
                result.error("limit", null, null)
            } catch (_: Exception) {
                result.error("document", null, null)
            }
        }
    }

    fun attach(messenger: BinaryMessenger) {
        val cache = activity.cacheDir
        cache.listFiles()?.filter { it.name.startsWith("voice-") && it.name.endsWith(".m4a") }?.forEach { it.delete() }
        File(cache, "capture").listFiles()?.filter { System.currentTimeMillis() - it.lastModified() > 3600000L }
            ?.forEach { it.delete() }
        activity.intent?.let(::receive)
        channel = MethodChannel(messenger, "com.shocknight.finance/documents")
        channel?.setMethodCallHandler { call, result ->
            if (call.method == "cancel") {
                cancelRecording()
                result.success(null)
                return@setMethodCallHandler
            }
            if (pending != null) {
                // Pending document pickers own their result. takeResult()
                // will notify Dart when the new shared files can be read.
                if (call.method == "incoming") result.success(null)
                else result.error("busy", null, null)
                return@setMethodCallHandler
            }
            try {
                when (call.method) {
                    "incoming" -> deliverNext(result)
                    "photo" -> {
                        val dir = File(cache, "capture").also { it.mkdirs() }
                        val file = File.createTempFile("photo-", ".jpg", dir)
                        cameraFile = file
                        pending = result
                        camera.launch(FileProvider.getUriForFile(activity, "${activity.packageName}.capture", file))
                    }
                    "open" -> {
                        val kind = call.arguments as? String
                        val types = when (kind) {
                            "image" -> arrayOf("image/*")
                            "audio" -> arrayOf("audio/*", "video/mp4", "video/webm")
                            else -> arrayOf("*/*")
                        }
                        limit = if (kind == "backup") backupLimit else normalLimit
                        pending = result
                        picker.launch(types)
                    }
                    "save" -> {
                        val mime = requireNotNull(call.argument<String>("type"))
                        val name = requireNotNull(call.argument<String>("name"))
                        output = requireNotNull(call.argument<ByteArray>("bytes"))
                        require(output!!.size in 1..backupLimit)
                        pending = result
                        save.launch(Intent(Intent.ACTION_CREATE_DOCUMENT).apply {
                            addCategory(Intent.CATEGORY_OPENABLE)
                            type = mime
                            putExtra(Intent.EXTRA_TITLE, name)
                        })
                    }
                    "record" -> {
                        if (activity.checkSelfPermission(Manifest.permission.RECORD_AUDIO) == PackageManager.PERMISSION_GRANTED) {
                            record(result)
                        } else {
                            pending = result
                            microphoneRequest = result
                            microphoneCancelled = false
                            permission.launch(Manifest.permission.RECORD_AUDIO)
                        }
                    }
                    "stop" -> finishRecording(result)
                    else -> result.notImplemented()
                }
            } catch (_: Exception) {
                pending = null
                microphoneRequest = null
                output = null
                cameraFile?.delete()
                cameraFile = null
                result.error("document", null, null)
            }
        }
    }

    @Suppress("DEPRECATION")
    private fun record(result: MethodChannel.Result) {
        cancelRecording()
        try {
            val file = File.createTempFile("voice-", ".m4a", activity.cacheDir)
            audioFile = file
            val mic = if (Build.VERSION.SDK_INT >= 31) MediaRecorder(activity) else MediaRecorder()
            recorder = mic
            mic.setAudioSource(MediaRecorder.AudioSource.MIC)
            mic.setOutputFormat(MediaRecorder.OutputFormat.MPEG_4)
            mic.setAudioEncoder(MediaRecorder.AudioEncoder.AAC)
            mic.setAudioChannels(1)
            mic.setAudioSamplingRate(44100)
            mic.setAudioEncodingBitRate(96000)
            mic.setMaxDuration(185000)
            mic.setMaxFileSize(normalLimit.toLong())
            mic.setOutputFile(file.absolutePath)
            mic.prepare()
            mic.start()
            result.success(null)
        } catch (_: Exception) {
            cancelRecording()
            result.error("microphone", null, null)
        }
    }

    private fun finishRecording(result: MethodChannel.Result) {
        try {
            requireNotNull(recorder).stop()
            recorder?.release()
            recorder = null
            val file = requireNotNull(audioFile)
            audioFile = null
            inBackground(result) {
                try {
                    payload("audio/mp4", file.inputStream().use { it.bounded(normalLimit) })
                } finally {
                    file.delete()
                }
            }
        } catch (_: Exception) {
            cancelRecording()
            result.error("microphone", null, null)
        }
    }

    fun cancelRecording() {
        if (microphoneRequest != null) microphoneCancelled = true
        runCatching { recorder?.release() }
        recorder = null
        audioFile?.delete()
        audioFile = null
    }

    fun close() {
        cancelRecording()
        io.shutdown()
        channel?.setMethodCallHandler(null)
        channel = null
        incoming.clear()
        microphoneRequest = null
        pending = null
        output = null
    }
}
