package com.privateagent.private_agent

import android.content.ContentValues
import android.content.Context
import android.os.Build
import android.os.Environment
import android.provider.MediaStore
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale

/**
 * haley/diagnostics "save": copies Haley's own diagnostics log (files/diagnostics) into one text
 * file in Downloads, only when the owner taps Save diagnostics in Settings. Nothing is sent
 * anywhere; the owner chooses whether to share the file. Returns the file name, or null when
 * there is no log yet.
 */
internal object HaleyDiagnosticsSave {
    fun register(context: Context, messenger: BinaryMessenger) {
        val app = context.applicationContext
        MethodChannel(messenger, "haley/diagnostics").setMethodCallHandler { call, result ->
            if (call.method != "save") { result.notImplemented(); return@setMethodCallHandler }
            Thread {
                val outcome = runCatching { save(app) }
                android.os.Handler(android.os.Looper.getMainLooper()).post {
                    outcome.fold({ result.success(it) }, { result.error("SAVE_FAILED", "The diagnostics file could not be saved.", null) })
                }
            }.start()
        }
    }

    private fun save(app: Context): String? {
        val dir = File(app.filesDir, "diagnostics")
        val logs = listOf("haley-diag.old.log", "haley-diag.log").map { File(dir, it) }.filter { it.isFile && it.length() > 0 }
        if (logs.isEmpty()) return null
        val name = "haley-diagnostics-" + SimpleDateFormat("yyyyMMdd-HHmmss", Locale.US).format(Date()) + ".txt"
        val version = runCatching { app.packageManager.getPackageInfo(app.packageName, 0).versionName }.getOrNull() ?: "?"
        val header = "Haley $version, Android ${Build.VERSION.RELEASE}, ${Build.MODEL}\n"
        fun write(out: java.io.OutputStream) {
            out.write(header.toByteArray())
            for (log in logs) log.inputStream().use { it.copyTo(out) }
        }
        if (Build.VERSION.SDK_INT >= 29) {
            val values = ContentValues().apply {
                put(MediaStore.MediaColumns.DISPLAY_NAME, name)
                put(MediaStore.MediaColumns.MIME_TYPE, "text/plain")
                put(MediaStore.MediaColumns.RELATIVE_PATH, Environment.DIRECTORY_DOWNLOADS)
            }
            val uri = app.contentResolver.insert(MediaStore.Downloads.EXTERNAL_CONTENT_URI, values) ?: error("no file")
            app.contentResolver.openOutputStream(uri)?.use(::write) ?: error("no stream")
        } else {
            @Suppress("DEPRECATION")
            val folder = Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_DOWNLOADS)
            folder.mkdirs()
            File(folder, name).outputStream().use(::write)
        }
        return name
    }
}
