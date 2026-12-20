package com.shocknight.finance

import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Color
import android.graphics.Matrix
import android.graphics.pdf.PdfRenderer
import android.os.Build
import android.os.ParcelFileDescriptor
import androidx.exifinterface.media.ExifInterface
import com.google.zxing.BinaryBitmap
import com.google.zxing.DecodeHintType
import com.google.zxing.RGBLuminanceSource
import com.google.zxing.ReaderException
import com.google.zxing.common.HybridBinarizer
import com.google.zxing.qrcode.QRCodeReader
import com.googlecode.tesseract.android.TessBaseAPI
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.StandardMethodCodec
import java.io.File
import kotlin.math.min
import kotlin.math.sqrt

/** Performs local, bounded decoding on a background queue for both UI and mail. */
internal class PaperReader(private val context: Context) {
    private companion object {
        const val pixelLimit = 4_000_000L
        const val maxText = 2_000_000
        val lock = Any()
    }

    fun attach(messenger: BinaryMessenger) {
        MethodChannel(messenger, "com.shocknight.finance/paper", StandardMethodCodec.INSTANCE,
            messenger.makeBackgroundTaskQueue()).setMethodCallHandler { call, result ->
            try {
                val input = requireNotNull(call.argument<ByteArray>("bytes"))
                require(input.size in 1..16_777_216)
                val qrOnly = call.argument<Boolean>("qrOnly") == true
                val output = synchronized(lock) {
                    when (call.method) {
                        "image" -> decodePhoto(input, qrOnly)
                        "pdf" -> decodePdf(input)
                        else -> throw IllegalArgumentException()
                    }
                }
                result.success(output)
            } catch (_: OutOfMemoryError) {
                result.error("limit", null, null)
            } catch (_: Exception) {
                result.error("document", null, null)
            } catch (_: LinkageError) {
                result.error("decoder", null, null)
            }
        }
    }

    private fun decodePhoto(data: ByteArray, qrOnly: Boolean): Map<String, Any?> {
        val options = BitmapFactory.Options().apply { inJustDecodeBounds = true; inSampleSize = 1 }
        BitmapFactory.decodeByteArray(data, 0, data.size, options)
        require(options.outWidth in 1..18000 && options.outHeight in 1..18000)
        while ((options.outWidth.toLong() / options.inSampleSize) *
            (options.outHeight / options.inSampleSize) > pixelLimit) options.inSampleSize *= 2
        options.inJustDecodeBounds = false
        options.inPreferredConfig = Bitmap.Config.ARGB_8888
        val exif = runCatching { ExifInterface(data.inputStream()) }.getOrNull()
        val bitmap = requireNotNull(BitmapFactory.decodeByteArray(data, 0, data.size, options))
        try {
            val transform = Matrix()
            if (exif?.isFlipped == true) transform.postScale(-1f, 1f)
            transform.postRotate((exif?.rotationDegrees ?: 0).toFloat())
            val image = Bitmap.createBitmap(bitmap, 0, 0, bitmap.width, bitmap.height, transform, true)
            try {
                val code = qr(image)
                val text = if (qrOnly) "" else recognize(image)
                return mapOf("text" to text, "qr" to code, "ocr" to !qrOnly)
            } finally {
                if (image !== bitmap) image.recycle()
            }
        } finally {
            bitmap.recycle()
        }
    }

    private fun decodePdf(data: ByteArray): Map<String, Any?> {
        val file = File.createTempFile("sheet-", ".pdf", context.cacheDir)
        try {
            file.writeBytes(data)
            ParcelFileDescriptor.open(file, ParcelFileDescriptor.MODE_READ_ONLY).use { fd ->
                file.delete()
                PdfRenderer(fd).use { pdf ->
                    require(pdf.pageCount in 1..100)
                    val output = StringBuilder()
                    var qr: String? = null
                    var rasterized = 0
                    for (index in 0 until pdf.pageCount) {
                        pdf.openPage(index).use { page ->
                            require(page.width in 1..32000 && page.height in 1..32000)
                            val text = if (Build.VERSION.SDK_INT >= 35) {
                                page.textContents.joinToString("\n") { it.text }.trim()
                            } else ""
                            if (text.length >= 24) {
                                output.append(text).append('\n')
                            } else {
                                require(++rasterized <= 12)
                                val scale = min(3.0, sqrt(pixelLimit.toDouble() / page.width / page.height))
                                val bitmap = Bitmap.createBitmap((page.width * scale).toInt(),
                                    (page.height * scale).toInt(), Bitmap.Config.ARGB_8888)
                                try {
                                    bitmap.eraseColor(Color.WHITE)
                                    page.render(bitmap, null, null, PdfRenderer.Page.RENDER_MODE_FOR_DISPLAY)
                                    if (pdf.pageCount == 1) qr = qr(bitmap)
                                    output.append(recognize(bitmap)).append('\n')
                                } finally {
                                    bitmap.recycle()
                                }
                            }
                            require(output.length <= maxText)
                        }
                    }
                    return mapOf("text" to output.toString(), "qr" to qr, "ocr" to (rasterized > 0))
                }
            }
        } finally {
            file.delete()
        }
    }

    private fun qr(image: Bitmap): String? {
        val w = image.width
        val h = image.height
        val pixels = IntArray(w * h)
        image.getPixels(pixels, 0, w, 0, 0, w, h)
        val source = RGBLuminanceSource(w, h, pixels)
        val reader = QRCodeReader()
        for (frame in listOf(source, source.invert())) {
            try {
                val scan = reader.decode(BinaryBitmap(HybridBinarizer(frame)),
                    mapOf(DecodeHintType.TRY_HARDER to true))
                return scan.text?.takeIf { it.length <= 2048 }
            } catch (_: ReaderException) {
                // A receipt photo need not have a QR code.
            } finally {
                reader.reset()
            }
        }
        return null
    }

    private fun recognize(bitmap: Bitmap): String {
        val base = File(context.noBackupFilesDir, "ocr-v1")
        val dir = File(base, "tessdata")
        dir.mkdirs()
        for (lang in listOf("rus", "eng")) {
            val model = File(dir, "$lang.traineddata")
            if (!model.exists()) {
                val temp = File(dir, "$lang.tmp")
                context.assets.open("tessdata/${model.name}").use { input ->
                    temp.outputStream().use { input.copyTo(it) }
                }
                check(temp.renameTo(model))
            }
        }
        val api = TessBaseAPI()
        try {
            check(api.init(base.absolutePath + "/", "rus+eng"))
            api.setPageSegMode(TessBaseAPI.PageSegMode.PSM_SINGLE_BLOCK)
            api.setImage(bitmap)
            return api.getUTF8Text().orEmpty().take(maxText)
        } finally {
            api.recycle()
        }
    }
}
