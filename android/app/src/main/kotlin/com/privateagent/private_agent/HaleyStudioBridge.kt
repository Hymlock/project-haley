package com.privateagent.private_agent

import android.os.Handler
import android.os.Looper
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.util.concurrent.atomic.AtomicBoolean

/**
 * haley/studio_bridge: the wake card's engine asks Haley's screen engine about her own recorder
 * and player, which run only there (Dec 29: "stop recording" and "stop playing" said to the card
 * reached nothing of hers). The card calls "ask"; it is passed to the screen's Dart side, which
 * answers with its own studio. No screen engine: NO_SCREEN. No answer in time: NO_ANSWER.
 */
internal object HaleyStudioBridge {
    private val main = Handler(Looper.getMainLooper())
    @Volatile private var screen: MethodChannel? = null
    @Volatile private var screenMessenger: BinaryMessenger? = null
    /** A screen engine ran in this process: once gone, what its recorder did is not known. */
    @Volatile private var hadScreen = false
    private const val WAIT_MS = 6000L

    fun register(messenger: BinaryMessenger, side: String) {
        val channel = MethodChannel(messenger, "haley/studio_bridge")
        if (side == "screen") {
            screen = channel
            screenMessenger = messenger
            hadScreen = true
        }
        // Both engines: the sounds and songs she made play natively, in either engine's copy.
        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "ask" -> if (side == "card") ask(call.arguments, result) else result.notImplemented()
                "sounds" -> {
                    val stop = (call.arguments as? Map<*, *>)?.get("stop") == true
                    val playing = com.local.haley.agent.HaleyGeneratedAudio.soundPlaying()
                    val stopped = stop && playing && com.local.haley.agent.HaleyGeneratedAudio.stopSounds()
                    // A player that couldn't be asked: not known, so never reported as all stopped.
                    val unknown = com.local.haley.agent.HaleyGeneratedAudio.soundUnknown()
                    result.success(mapOf("status" to if (unknown) "UNKNOWN" else "OK", "playing" to playing, "stopped" to stopped))
                }
                else -> result.notImplemented()
            }
        }
    }

    /** Her screen's engine went away: the card is told there is none, not left waiting. */
    fun screenGone(messenger: BinaryMessenger) {
        if (screenMessenger === messenger) { screen = null; screenMessenger = null }
    }

    private fun ask(args: Any?, result: MethodChannel.Result) {
        val to = screen
        // NO_SCREEN only when no screen engine (the only place her recorder runs) ever ran here.
        if (to == null) { result.success(mapOf("status" to if (hadScreen) "NO_ANSWER" else "NO_SCREEN")); return }
        val done = AtomicBoolean(false)
        fun once(out: Map<String, Any?>) { if (done.compareAndSet(false, true)) result.success(out) }
        main.postDelayed({ once(mapOf("status" to "NO_ANSWER")) }, WAIT_MS)
        main.post {
            try {
                to.invokeMethod("ask", args, object : MethodChannel.Result {
                    override fun success(r: Any?) {
                        @Suppress("UNCHECKED_CAST")
                        once((r as? Map<String, Any?>) ?: mapOf("status" to "NO_ANSWER"))
                    }
                    override fun error(code: String, message: String?, details: Any?) { once(mapOf("status" to "NO_ANSWER")) }
                    override fun notImplemented() { once(mapOf("status" to "NO_ANSWER")) }
                })
            } catch (_: RuntimeException) {
                once(mapOf("status" to "NO_ANSWER"))
            }
        }
    }
}
