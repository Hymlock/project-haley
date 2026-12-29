package com.privateagent.private_agent

import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Canvas
import android.graphics.ColorMatrix
import android.graphics.ColorMatrixColorFilter
import android.graphics.Matrix
import android.graphics.Paint
import android.os.Handler
import android.os.Looper
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.io.ByteArrayOutputStream
import java.util.concurrent.Executors
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt

/**
 * haley/picture_edit: picture edits without any model, on Android's own Bitmap and
 * ColorMatrix (no new library). Works on bytes in memory: it reads no path and writes
 * no file, so it reaches nothing the caller did not hand it. apply(bytes, ops) returns
 * the edited bytes; Dart decides where they are kept.
 */
internal object HaleyPictureEdit {
    private const val MAX_BYTES = 32 * 1024 * 1024
    private const val MAX_SIDE = 8192
    private val worker = Executors.newSingleThreadExecutor()
    private val main = Handler(Looper.getMainLooper())

    fun register(messenger: BinaryMessenger) {
        MethodChannel(messenger, "haley/picture_edit").setMethodCallHandler { call, result ->
            when (call.method) {
                "apply" -> {
                    val bytes = call.argument<ByteArray>("bytes")
                    val ops = call.argument<List<Map<String, Any?>>>("ops") ?: emptyList()
                    if (bytes == null || bytes.size < 8 || bytes.size > MAX_BYTES || ops.isEmpty() || ops.size > 20) {
                        result.success(mapOf("status" to "BAD_REQUEST"))
                        return@setMethodCallHandler
                    }
                    worker.execute {
                        val out = try {
                            apply(bytes, ops)
                        } catch (_: OutOfMemoryError) {
                            mapOf("status" to "TOO_BIG")
                        } catch (_: Exception) {
                            mapOf("status" to "FAILED")
                        }
                        main.post { result.success(out) }
                    }
                }
                else -> result.notImplemented()
            }
        }
    }

    private fun apply(bytes: ByteArray, ops: List<Map<String, Any?>>): Map<String, Any?> {
        val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        BitmapFactory.decodeByteArray(bytes, 0, bytes.size, bounds)
        if (bounds.outWidth <= 0 || bounds.outHeight <= 0) return mapOf("status" to "BAD_IMAGE")
        if (bounds.outWidth > MAX_SIDE || bounds.outHeight > MAX_SIDE) return mapOf("status" to "TOO_BIG")
        val jpeg = bounds.outMimeType == "image/jpeg"
        var bmp = BitmapFactory.decodeByteArray(bytes, 0, bytes.size, BitmapFactory.Options().apply {
            inMutable = false
            inPreferredConfig = Bitmap.Config.ARGB_8888
        }) ?: return mapOf("status" to "BAD_IMAGE")
        for (op in ops) {
            val next = step(bmp, op) ?: return mapOf("status" to "BAD_OP", "op" to op["op"])
            if (next !== bmp) bmp.recycle()
            bmp = next
        }
        val stream = ByteArrayOutputStream()
        bmp.compress(if (jpeg) Bitmap.CompressFormat.JPEG else Bitmap.CompressFormat.PNG, if (jpeg) 92 else 100, stream)
        val w = bmp.width
        val h = bmp.height
        bmp.recycle()
        return mapOf("status" to "OK", "bytes" to stream.toByteArray(), "width" to w, "height" to h,
            "format" to if (jpeg) "jpg" else "png")
    }

    private fun num(op: Map<String, Any?>, key: String): Double? = (op[key] as? Number)?.toDouble()

    private fun step(src: Bitmap, op: Map<String, Any?>): Bitmap? = when (op["op"]) {
        "rotate" -> {
            val deg = num(op, "degrees") ?: return null
            Bitmap.createBitmap(src, 0, 0, src.width, src.height, Matrix().apply { postRotate(deg.toFloat()) }, true)
        }
        "flip" -> {
            val m = if (op["axis"] == "vertical") Matrix().apply { preScale(1f, -1f) } else Matrix().apply { preScale(-1f, 1f) }
            Bitmap.createBitmap(src, 0, 0, src.width, src.height, m, true)
        }
        "crop" -> {
            // Either an aspect ratio, centred, or fractions to keep (left, top, right, bottom).
            val aw = num(op, "aspectW")
            val ah = num(op, "aspectH")
            if (aw != null && ah != null && aw > 0 && ah > 0) {
                val target = aw / ah
                val cur = src.width.toDouble() / src.height
                val (w, h) = if (cur > target) Pair((src.height * target).roundToInt(), src.height)
                else Pair(src.width, (src.width / target).roundToInt())
                Bitmap.createBitmap(src, (src.width - w) / 2, (src.height - h) / 2, max(1, w), max(1, h))
            } else {
                val l = (num(op, "left") ?: 0.0).coerceIn(0.0, 0.9)
                val t = (num(op, "top") ?: 0.0).coerceIn(0.0, 0.9)
                val r = (num(op, "right") ?: 1.0).coerceIn(l + 0.05, 1.0)
                val b = (num(op, "bottom") ?: 1.0).coerceIn(t + 0.05, 1.0)
                val x = (src.width * l).roundToInt()
                val y = (src.height * t).roundToInt()
                Bitmap.createBitmap(src, x, y, max(1, (src.width * r).roundToInt() - x), max(1, (src.height * b).roundToInt() - y))
            }
        }
        "resize" -> {
            val width = num(op, "width")
            val scale = num(op, "scale") ?: (width?.let { it / src.width })
            if (scale == null || scale <= 0) null else {
                val s = min(scale, MAX_SIDE.toDouble() / max(src.width, src.height))
                Bitmap.createScaledBitmap(src, max(1, (src.width * s).roundToInt()), max(1, (src.height * s).roundToInt()), true)
            }
        }
        "brightness" -> {
            val a = ((num(op, "amount") ?: return null).coerceIn(-1.0, 1.0) * 100).toFloat()
            filtered(src, ColorMatrix(floatArrayOf(1f, 0f, 0f, 0f, a, 0f, 1f, 0f, 0f, a, 0f, 0f, 1f, 0f, a, 0f, 0f, 0f, 1f, 0f)))
        }
        "contrast" -> {
            val c = (num(op, "factor") ?: return null).coerceIn(0.2, 3.0).toFloat()
            val t = 128f * (1f - c)
            filtered(src, ColorMatrix(floatArrayOf(c, 0f, 0f, 0f, t, 0f, c, 0f, 0f, t, 0f, 0f, c, 0f, t, 0f, 0f, 0f, 1f, 0f)))
        }
        "saturation" -> filtered(src, ColorMatrix().apply { setSaturation((num(op, "factor") ?: return null).coerceIn(0.0, 3.0).toFloat()) })
        "grayscale" -> filtered(src, ColorMatrix().apply { setSaturation(0f) })
        "ocr_clean" -> {
            // Grey, then strong contrast: what OCR reads best on a photographed page.
            val grey = ColorMatrix().apply { setSaturation(0f) }
            val c = 1.6f
            val t = 128f * (1f - c)
            grey.postConcat(ColorMatrix(floatArrayOf(c, 0f, 0f, 0f, t, 0f, c, 0f, 0f, t, 0f, 0f, c, 0f, t, 0f, 0f, 0f, 1f, 0f)))
            filtered(src, grey)
        }
        else -> null
    }

    private fun filtered(src: Bitmap, m: ColorMatrix): Bitmap {
        val out = Bitmap.createBitmap(src.width, src.height, Bitmap.Config.ARGB_8888)
        Canvas(out).drawBitmap(src, 0f, 0f, Paint(Paint.FILTER_BITMAP_FLAG).apply { colorFilter = ColorMatrixColorFilter(m) })
        return out
    }
}
