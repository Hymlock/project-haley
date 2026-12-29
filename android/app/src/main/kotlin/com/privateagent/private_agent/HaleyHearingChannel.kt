package com.privateagent.private_agent

import android.content.Context
import com.local.haley.agent.memory.HaleyHearing
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel

/**
 * haley/hearing: what the speech filter's model stage (lib/services/haley_repair.dart) needs
 * from this side for one utterance: the unknown words, the owner's names near them, taught
 * words and the recogniser's other readings. "note" writes one line to Haley's diagnostics file.
 */
internal object HaleyHearingChannel {
    fun register(context: Context, messenger: BinaryMessenger) {
        val app = context.applicationContext
        MethodChannel(messenger, "haley/hearing").setMethodCallHandler { call, result ->
            when (call.method) {
                "look" -> {
                    val said = call.arguments as? String ?: ""
                    Thread {
                        val out = runCatching { HaleyHearing.look(app, said) }.getOrNull()
                        android.os.Handler(android.os.Looper.getMainLooper()).post { result.success(out) }
                    }.start()
                }
                "note" -> {
                    val line = call.arguments as? String
                    if (line != null && line.length <= 400) com.local.haley.agent.HaleyDiagnosticsBridge.line(app, line)
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }
    }
}
