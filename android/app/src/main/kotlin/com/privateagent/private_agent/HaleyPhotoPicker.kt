package com.privateagent.private_agent

import android.app.Activity
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.provider.MediaStore
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.util.concurrent.Executors

/**
 * Pipeline Studio's "Pick pictures": Android's own photo picker (no storage
 * permission; Haley only receives the pictures the owner chooses). Android 13+
 * uses ACTION_PICK_IMAGES; older phones get the system document picker for images.
 */
internal class HaleyPhotoPicker(private val activity: Activity) {
    companion object {
        const val REQUEST = 7341
        private const val MAX_BYTES = 12 * 1024 * 1024
    }

    private var pending: MethodChannel.Result? = null
    private var max = 1
    private val worker = Executors.newSingleThreadExecutor()

    fun register(messenger: BinaryMessenger) {
        MethodChannel(messenger, "com.local.haley/photo_picker").setMethodCallHandler { call, result ->
            when (call.method) {
                "pick" -> pick((call.argument<Int>("max") ?: 1).coerceIn(1, 10), result)
                else -> result.notImplemented()
            }
        }
    }

    private fun pick(count: Int, result: MethodChannel.Result) {
        if (pending != null) { result.error("BUSY", "The photo picker is already open.", null); return }
        max = count
        val intent = if (Build.VERSION.SDK_INT >= 33) {
            Intent(MediaStore.ACTION_PICK_IMAGES).apply {
                type = "image/*"
                if (count > 1) putExtra(MediaStore.EXTRA_PICK_IMAGES_MAX, count)
            }
        } else {
            Intent(Intent.ACTION_GET_CONTENT).apply {
                type = "image/*"
                addCategory(Intent.CATEGORY_OPENABLE)
                putExtra(Intent.EXTRA_ALLOW_MULTIPLE, count > 1)
            }
        }
        pending = result
        try {
            activity.startActivityForResult(intent, REQUEST)
        } catch (e: Exception) {
            pending = null
            result.error("NO_PICKER", "This phone has no photo picker.", null)
        }
    }

    fun finish(resultCode: Int, data: Intent?) {
        val result = pending ?: return
        pending = null
        if (resultCode != Activity.RESULT_OK || data == null) { result.success(emptyList<ByteArray>()); return }
        val uris = mutableListOf<Uri>()
        data.clipData?.let { clip -> for (i in 0 until clip.itemCount) uris.add(clip.getItemAt(i).uri) }
        if (uris.isEmpty()) data.data?.let { uris.add(it) }
        val chosen = uris.take(max)
        worker.execute {
            val out = chosen.mapNotNull { uri ->
                runCatching {
                    activity.contentResolver.openInputStream(uri)?.use { input ->
                        val bytes = input.readBytes()
                        if (bytes.isEmpty() || bytes.size > MAX_BYTES) null else bytes
                    }
                }.getOrNull()
            }
            activity.runOnUiThread { result.success(out) }
        }
    }
}