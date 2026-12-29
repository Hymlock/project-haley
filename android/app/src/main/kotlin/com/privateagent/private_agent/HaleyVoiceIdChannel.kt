package com.privateagent.private_agent

import android.content.Context
import android.os.Handler
import android.os.Looper
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.util.concurrent.Executors

/** haley/voice_id: whose voice made the latest request (HaleyVoiceId, in the voice bundle, by name). */
internal object HaleyVoiceIdChannel {
    private val worker = Executors.newSingleThreadExecutor()
    private val main = Handler(Looper.getMainLooper())
    private val type by lazy { runCatching { Class.forName("com.local.haley.agent.HaleyVoiceId") }.getOrNull() }

    fun register(context: Context, messenger: BinaryMessenger) {
        val app = context.applicationContext
        MethodChannel(messenger, "haley/voice_id").setMethodCallHandler { call, result ->
            val t = type ?: return@setMethodCallHandler result.notImplemented()
            if (call.method !in setOf("who", "status", "confirm", "forget")) return@setMethodCallHandler result.notImplemented()
            val sample = if (call.method == "confirm") (call.arguments as? Number)?.toLong() else null
            worker.execute {
                val out = runCatching {
                    when (call.method) {
                        "who" -> t.getMethod("who", Context::class.java, Int::class.javaPrimitiveType)
                            .invoke(null, app, 1500)
                        "confirm" -> sample != null && t.getMethod("confirm", Context::class.java,
                            Long::class.javaPrimitiveType).invoke(null, app, sample) == true
                        else -> t.getMethod(call.method, Context::class.java).invoke(null, app)
                    }
                }.getOrNull()
                main.post { result.success(out) }
            }
        }
    }
}
