package com.privateagent.private_agent

import android.content.Context
import android.os.Handler
import android.os.Looper
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.util.concurrent.Executors

/**
 * haley/recording_notes: transcribes a recording on the phone with Haley's own
 * speech recogniser (HaleyRecordingTranscriber, in the optional voice bundle,
 * reached by name). One job at a time, off the UI thread. Nothing leaves the phone.
 */
internal object HaleyRecordingNotesChannel {
    private val worker = Executors.newSingleThreadExecutor()
    private val main = Handler(Looper.getMainLooper())
    private val type by lazy { runCatching { Class.forName("com.local.haley.agent.HaleyRecordingTranscriber") }.getOrNull() }

    fun register(context: Context, messenger: BinaryMessenger) {
        val app = context.applicationContext
        MethodChannel(messenger, "haley/recording_notes").setMethodCallHandler { call, result ->
            val t = type
            when (call.method) {
                "available" -> result.success(t != null)
                "progress" -> result.success(runCatching { (t?.getMethod("progress")?.invoke(null) as Float).toDouble() }.getOrDefault(0.0))
                "cancel" -> {
                    runCatching { t?.getMethod("cancel")?.invoke(null) }
                    result.success(true)
                }
                "transcribe" -> {
                    if (t == null) return@setMethodCallHandler result.success(mapOf("ok" to false, "text" to "Transcribing needs Haley's offline voice, which is not in this build."))
                    val path = call.argument<String>("path") ?: ""
                    worker.execute {
                        val reply = try {
                            val text = t.getMethod("transcribe", Context::class.java, String::class.java).invoke(null, app, path) as String
                            mapOf("ok" to true, "text" to text)
                        } catch (e: java.lang.reflect.InvocationTargetException) {
                            mapOf("ok" to false, "text" to (e.targetException?.message ?: "Transcribing failed."))
                        } catch (_: Throwable) {
                            mapOf("ok" to false, "text" to "Transcribing failed.")
                        }
                        main.post { result.success(reply) }
                    }
                }
                else -> result.notImplemented()
            }
        }
    }
}
