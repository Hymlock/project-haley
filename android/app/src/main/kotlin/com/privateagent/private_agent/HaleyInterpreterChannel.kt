package com.privateagent.private_agent

import android.content.Context
import android.os.Handler
import android.os.Looper
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicLong
import java.util.function.BooleanSupplier

/**
 * haley/interpreter: the two-way interpreter's ear (HaleyInterpreterEar, in the voice bundle, reached
 * by name). One turn at a time, off the UI thread. Nothing leaves the phone.
 */
internal object HaleyInterpreterChannel {
    private val worker = Executors.newSingleThreadExecutor()
    private val main = Handler(Looper.getMainLooper())
    private val talker = Executors.newSingleThreadExecutor()
    private val listenRequests = AtomicLong()
    private val own by lazy { runCatching { Class.forName("com.local.haley.agent.HaleyOwnVoiceAbroad") }.getOrNull() }
    private val type by lazy { runCatching { Class.forName("com.local.haley.agent.HaleyInterpreterEar") }.getOrNull() }

    fun register(context: Context, messenger: BinaryMessenger) {
        val app = context.applicationContext
        // Two people talk with nobody touching the phone: its screen stays on until they are done.
        fun awake(on: Boolean) {
            val window = (context as? android.app.Activity)?.window ?: return
            if (on) window.addFlags(android.view.WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
            else window.clearFlags(android.view.WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        }
        fun canSpeak(): Boolean {
            val keyguard = app.getSystemService(android.app.KeyguardManager::class.java) ?: return false
            return !keyguard.isDeviceLocked && !keyguard.isKeyguardLocked
        }
        val deviceSpeech = HaleyInterpreterDeviceVoice(app)
        MethodChannel(messenger, "haley/interpreter").setMethodCallHandler { call, result ->
            if (call.method == "sayDeviceOffline") {
                deviceSpeech.say(call.argument<String>("text") ?: "", call.argument<String>("locale") ?: "") {
                    result.success(it)
                }
                return@setMethodCallHandler
            }
            if (call.method == "voices") {
                // Which languages can be spoken offline: Haley's own voice, and the phone's installed voices.
                val hers = runCatching {
                    @Suppress("UNCHECKED_CAST")
                    own?.getMethod("speaks", Context::class.java)?.invoke(null, app) as? List<String>
                }.getOrNull() ?: emptyList()
                deviceSpeech.offlineLanguages { phone -> result.success(mapOf("haley" to hers, "phone" to phone)) }
                return@setMethodCallHandler
            }
            if (call.method == "installVoices") {
                // Android's own voice installer: the person picks and downloads there.
                val ok = runCatching {
                    app.startActivity(android.content.Intent(android.speech.tts.TextToSpeech.Engine.ACTION_INSTALL_TTS_DATA)
                        .addFlags(android.content.Intent.FLAG_ACTIVITY_NEW_TASK))
                }.isSuccess
                result.success(ok)
                return@setMethodCallHandler
            }
            if (call.method == "stop" || call.method == "close") {
                listenRequests.incrementAndGet()
            }
            if (call.method == "stop") deviceSpeech.stop()
            if (call.method == "close") deviceSpeech.close()
            val t = type ?: return@setMethodCallHandler result.notImplemented()
            when (call.method) {
                "model" -> result.success(runCatching { t.getMethod("model", Context::class.java).invoke(null, app) }.getOrDefault(""))
                "state" -> result.success(runCatching { t.getMethod("state").invoke(null) }.getOrDefault(""))
                "awake" -> { awake(call.arguments == true); result.success(null) }
                "stop" -> {
                    runCatching { own?.getMethod("stop")?.invoke(null) }
                    result.success(null)
                }
                // Haley's own voice in the other language; false when the phone's voice has to say it.
                "voiceReady", "say" -> {
                    val v = own ?: return@setMethodCallHandler result.success(false)
                    val language = call.argument<String>("language") ?: ""
                    val text = call.argument<String>("text") ?: ""
                    if (call.method == "say" && !canSpeak()) return@setMethodCallHandler result.success(false)
                    if (call.method == "say") runCatching { v.getMethod("begin").invoke(null) }
                    talker.execute {
                        val done = runCatching {
                            if (call.method == "say") canSpeak() &&
                                (v.getMethod("say", Context::class.java, String::class.java, String::class.java).invoke(null, app, text, language) == true)
                            else v.getMethod("ready", Context::class.java, String::class.java).invoke(null, app, language)
                        }.getOrNull() == true
                        main.post { result.success(done) }
                    }
                }
                "close" -> {
                    runCatching { own?.getMethod("stop")?.invoke(null) }
                    talker.execute { runCatching { own?.getMethod("close")?.invoke(null) } }
                    worker.execute { runCatching { t.getMethod("close").invoke(null) }; main.post { result.success(null) } }
                }
                "listen" -> {
                    val one = call.argument<String>("one") ?: "en"
                    val two = call.argument<String>("two") ?: "es"
                    val quiet = call.argument<Int>("quietMs") ?: 20_000
                    // Capture before queuing. A newer turn cannot revive the stopped one.
                    val receipt = listenRequests.incrementAndGet()
                    val current = BooleanSupplier { listenRequests.get() == receipt }
                    val cancelled = mapOf("problem" to "cancelled")
                    worker.execute {
                        val heard = if (!current.asBoolean) cancelled else runCatching {
                            t.getMethod(
                                "listen", Context::class.java, String::class.java, String::class.java,
                                Int::class.javaPrimitiveType, BooleanSupplier::class.java
                            ).invoke(null, app, one, two, quiet, current)
                        }.getOrElse { mapOf("problem" to "failed") }
                        main.post {
                            result.success(if (current.asBoolean) heard else cancelled)
                        }
                    }
                }
                else -> result.notImplemented()
            }
        }
    }
}
