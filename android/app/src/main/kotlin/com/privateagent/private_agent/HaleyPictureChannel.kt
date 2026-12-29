package com.privateagent.private_agent

import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Color
import android.graphics.Matrix
import android.os.Handler
import android.os.Looper
import com.google.zxing.BarcodeFormat
import com.google.zxing.BinaryBitmap
import com.google.zxing.DecodeHintType
import com.google.zxing.EncodeHintType
import com.google.zxing.MultiFormatReader
import com.google.zxing.NotFoundException
import com.google.zxing.RGBLuminanceSource
import com.google.zxing.common.GlobalHistogramBinarizer
import com.google.zxing.common.HybridBinarizer
import com.google.zxing.qrcode.QRCodeWriter
import com.google.zxing.qrcode.decoder.ErrorCorrectionLevel
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.io.ByteArrayOutputStream
import java.util.concurrent.Executors

/**
 * Picture tools without the model (haley/picture): crop, rotate, and QR/barcode read and make.
 * Bytes in, PNG bytes out; nothing is saved or sent here (the picture viewer's Save and Share
 * stay the owner's taps). Works without a screen. QR uses ZXing core (Apache-2.0), offline.
 */
internal object HaleyPictureChannel {
    private const val MAX_IN = 32 * 1024 * 1024
    private const val MAX_SIDE = 4096
    private val worker = Executors.newSingleThreadExecutor()
    private val main = Handler(Looper.getMainLooper())

    fun register(@Suppress("UNUSED_PARAMETER") context: Context, messenger: BinaryMessenger) {
        MethodChannel(messenger, "haley/picture").setMethodCallHandler { call, result ->
            fun reply(work: () -> Any?) = worker.execute {
                val out = try { work() } catch (_: Exception) { mapOf("status" to "FAILED") } catch (_: OutOfMemoryError) { mapOf("status" to "TOO_LARGE") }
                main.post { result.success(out) }
            }
            val bytes = call.argument<ByteArray>("bytes")
            when (call.method) {
                "crop" -> {
                    val box = listOf("left", "top", "right", "bottom").map { call.argument<Double>(it) }
                    if (bytes == null || bytes.size > MAX_IN || box.any { it == null }) { result.success(mapOf("status" to "BAD_REQUEST")); return@setMethodCallHandler }
                    reply { crop(bytes, box.map { it!! }) }
                }
                "rotate" -> {
                    val deg = call.argument<Int>("degrees")
                    if (bytes == null || bytes.size > MAX_IN || deg !in setOf(90, 180, 270, -90)) { result.success(mapOf("status" to "BAD_REQUEST")); return@setMethodCallHandler }
                    reply { rotate(bytes, deg!!) }
                }
                "qrScan" -> {
                    if (bytes == null || bytes.size > MAX_IN) { result.success(mapOf("status" to "BAD_REQUEST")); return@setMethodCallHandler }
                    reply { scan(bytes) }
                }
                "qrMake" -> {
                    val text = call.argument<String>("text")
                    if (text.isNullOrEmpty() || text.length > 1200) { result.success(mapOf("status" to "BAD_REQUEST")); return@setMethodCallHandler }
                    reply { make(text) }
                }
                else -> result.notImplemented()
            }
        }
    }

    private fun decode(bytes: ByteArray): Bitmap? {
        val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        BitmapFactory.decodeByteArray(bytes, 0, bytes.size, bounds)
        if (bounds.outWidth <= 0 || bounds.outHeight <= 0) return null
        var sample = 1
        while (maxOf(bounds.outWidth, bounds.outHeight) / sample > MAX_SIDE) sample *= 2
        return BitmapFactory.decodeByteArray(bytes, 0, bytes.size, BitmapFactory.Options().apply { inSampleSize = sample })
    }

    private fun png(bitmap: Bitmap): Map<String, Any> {
        val out = ByteArrayOutputStream()
        bitmap.compress(Bitmap.CompressFormat.PNG, 100, out)
        return mapOf("status" to "OK", "bytes" to out.toByteArray(), "width" to bitmap.width, "height" to bitmap.height)
    }

    /** [box] is left, top, right, bottom as fractions of the picture (0 to 1). */
    private fun crop(bytes: ByteArray, box: List<Double>): Map<String, Any> {
        val src = decode(bytes) ?: return mapOf("status" to "NOT_PICTURE")
        val (l, t, r, b) = box.map { it.coerceIn(0.0, 1.0) }
        val x = (l * src.width).toInt(); val y = (t * src.height).toInt()
        val w = ((r - l) * src.width).toInt(); val h = ((b - t) * src.height).toInt()
        if (w < 8 || h < 8) return mapOf("status" to "TOO_SMALL")
        return png(Bitmap.createBitmap(src, x, y, minOf(w, src.width - x), minOf(h, src.height - y)))
    }

    private fun rotate(bytes: ByteArray, degrees: Int): Map<String, Any> {
        val src = decode(bytes) ?: return mapOf("status" to "NOT_PICTURE")
        val m = Matrix().apply { postRotate(degrees.toFloat()) }
        return png(Bitmap.createBitmap(src, 0, 0, src.width, src.height, m, true))
    }

    private fun scan(bytes: ByteArray): Map<String, Any> {
        val src = decode(bytes) ?: return mapOf("status" to "NOT_PICTURE")
        val hints = mapOf(DecodeHintType.TRY_HARDER to true, DecodeHintType.ALSO_INVERTED to true)
        val reader = MultiFormatReader().apply { setHints(hints) }
        // Try as is, then turned a quarter (sideways codes), each with two binarizers.
        for (turn in listOf(0, 90)) {
            val bmp = if (turn == 0) src else Bitmap.createBitmap(src, 0, 0, src.width, src.height, Matrix().apply { postRotate(90f) }, true)
            val px = IntArray(bmp.width * bmp.height)
            bmp.getPixels(px, 0, bmp.width, 0, 0, bmp.width, bmp.height)
            val lum = RGBLuminanceSource(bmp.width, bmp.height, px)
            for (bin in listOf(HybridBinarizer(lum), GlobalHistogramBinarizer(lum))) {
                try {
                    val r = reader.decodeWithState(BinaryBitmap(bin))
                    return mapOf("status" to "OK", "text" to r.text, "format" to r.barcodeFormat.name)
                } catch (_: NotFoundException) {
                } catch (_: com.google.zxing.ReaderException) {
                } finally {
                    reader.reset()
                }
            }
        }
        return mapOf("status" to "NOT_FOUND")
    }

    private fun make(text: String): Map<String, Any> {
        val size = 768
        val matrix = QRCodeWriter().encode(text, BarcodeFormat.QR_CODE, size, size,
            mapOf(EncodeHintType.ERROR_CORRECTION to ErrorCorrectionLevel.M, EncodeHintType.MARGIN to 2, EncodeHintType.CHARACTER_SET to "UTF-8"))
        val px = IntArray(size * size) { i -> if (matrix.get(i % size, i / size)) Color.BLACK else Color.WHITE }
        return png(Bitmap.createBitmap(px, size, size, Bitmap.Config.ARGB_8888))
    }
}
