package com.privateagent.private_agent

import android.app.KeyguardManager
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.media.AudioAttributes
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.speech.tts.TextToSpeech
import android.speech.tts.UtteranceProgressListener
import android.speech.tts.Voice
import java.util.Locale

/** A private interpreter fallback: no default voice or network speech is allowed. Main-thread only. */
internal class HaleyInterpreterDeviceVoice(private val context: Context) {
    private val main = Handler(Looper.getMainLooper())
    private data class Request(val id: String, val words: String, val locale: Locale, val reply: (String) -> Unit)
    private var pending: Request? = null
    private var engine: TextToSpeech? = null
    private var ready: Boolean? = null
    private var generation = 0L
    private var serial = 0L
    private var watching = false
    private val screen = object : BroadcastReceiver() {
        override fun onReceive(theContext: Context, intent: Intent) {
            if (intent.action != Intent.ACTION_SCREEN_OFF) return
            val request = pending ?: return
            runCatching { engine?.stop() }
            settle(request.id, "LOCKED")
        }
    }

    private fun watch(): Boolean = runCatching {
        val filter = IntentFilter(Intent.ACTION_SCREEN_OFF)
        if (Build.VERSION.SDK_INT >= 33) context.registerReceiver(screen, filter, Context.RECEIVER_NOT_EXPORTED)
        else {
            @Suppress("DEPRECATION")
            context.registerReceiver(screen, filter)
        }
        watching = true
        true
    }.getOrDefault(false)

    private fun unwatch() {
        if (!watching) return
        watching = false
        runCatching { context.unregisterReceiver(screen) }
    }

    private fun unlocked(): Boolean {
        val guard = context.getSystemService(KeyguardManager::class.java) ?: return false
        return !guard.isDeviceLocked && !guard.isKeyguardLocked
    }

    fun say(words: String, tag: String, reply: (String) -> Unit) {
        if (!unlocked()) { reply("LOCKED"); return }
        val locale = Locale.forLanguageTag(tag)
        if (words.isBlank() || words.length > 4000 || locale.language.isEmpty()) {
            reply("FAILED"); return
        }
        stop()
        val request = Request("haley-interpreter-" + (++serial), words, locale, reply)
        pending = request
        if (!watch()) { settle(request.id, "FAILED"); return }
        if (engine == null) boot() else if (ready != null) speak(request)
        val limit = (12_000L + words.length * 330L).coerceAtMost(90_000L)
        val id = request.id
        main.postDelayed({
            if (pending?.id == id) {
                runCatching { engine?.stop() }
                settle(id, "FAILED")
            }
        }, limit)
    }

    private fun boot() {
        val expected = ++generation
        ready = null
        try {
            engine = TextToSpeech(context) { code ->
                main.post {
                    if (expected != generation) return@post
                    ready = code == TextToSpeech.SUCCESS
                    pending?.let(::speak)
                    flushAsked()
                }
            }
        } catch (_: RuntimeException) {
            pending?.let { settle(it.id, "NO_OFFLINE_VOICE") }
        }
    }

    private var asked = mutableListOf<(List<String>) -> Unit>()

    /** The languages (ISO 639 codes) the phone can speak with no network, for the vault's Languages list. */
    fun offlineLanguages(reply: (List<String>) -> Unit) {
        if (ready != null && engine != null) { reply(listed()); return }
        asked.add(reply)
        if (asked.size > 1) return
        if (engine == null) boot()
        main.postDelayed({ flushAsked() }, 8_000L)
    }

    private fun listed(): List<String> = runCatching {
        if (ready != true) emptyList()
        else engine?.voices.orEmpty().filter(::local).map { it.locale.language }.distinct().sorted()
    }.getOrDefault(emptyList())

    private fun flushAsked() {
        if (asked.isEmpty()) return
        val waiting = asked
        asked = mutableListOf()
        val out = listed()
        waiting.forEach { it(out) }
    }

    private fun local(voice: Voice): Boolean =
        !voice.isNetworkConnectionRequired &&
            !voice.features.contains(TextToSpeech.Engine.KEY_FEATURE_NOT_INSTALLED)

    private fun speak(request: Request) {
        val tts = engine
        if (tts == null || ready != true) { settle(request.id, "NO_OFFLINE_VOICE"); return }
        if (!unlocked()) { settle(request.id, "LOCKED"); return }
        val status = runCatching {
            val voice = tts.voices.orEmpty().filter { local(it) && it.locale.language == request.locale.language }
                .sortedWith(compareByDescending<Voice> { it.locale == request.locale }
                    .thenByDescending { it.quality }.thenBy { it.latency }.thenBy { it.name })
                .firstOrNull() ?: return@runCatching "NO_OFFLINE_VOICE"
            if (tts.setVoice(voice) != TextToSpeech.SUCCESS ||
                tts.voice?.let { it.name == voice.name && it.locale == voice.locale && local(it) } != true) {
                return@runCatching "NO_OFFLINE_VOICE"
            }
            val listener = object : UtteranceProgressListener() {
                override fun onStart(utteranceId: String) {
                    main.post {
                        if (pending?.id == utteranceId && !unlocked()) {
                            runCatching { tts.stop() }
                            settle(utteranceId, "LOCKED")
                        }
                    }
                }
                override fun onDone(utteranceId: String) {
                    main.post { settle(utteranceId, if (unlocked()) "OK" else "LOCKED") }
                }
                @Deprecated("Android fallback callback")
                override fun onError(utteranceId: String) {
                    main.post { settle(utteranceId, "FAILED") }
                }
                override fun onStop(utteranceId: String, interrupted: Boolean) {
                    main.post { settle(utteranceId, "CANCELLED") }
                }
            }
            if (tts.setOnUtteranceProgressListener(listener) != TextToSpeech.SUCCESS) return@runCatching "FAILED"
            tts.setAudioAttributes(AudioAttributes.Builder()
                .setUsage(AudioAttributes.USAGE_ASSISTANT).setContentType(AudioAttributes.CONTENT_TYPE_SPEECH).build())
            if (!unlocked()) return@runCatching "LOCKED"
            if (tts.speak(request.words, TextToSpeech.QUEUE_FLUSH, null, request.id) == TextToSpeech.SUCCESS) null else "FAILED"
        }.getOrElse { "FAILED" }
        if (status != null) settle(request.id, status)
    }

    private fun settle(id: String, status: String) {
        val request = pending?.takeIf { it.id == id } ?: return
        pending = null
        unwatch()
        request.reply(status)
    }

    fun stop() {
        val request = pending
        pending = null
        unwatch()
        runCatching { engine?.stop() }
        request?.reply?.invoke("CANCELLED")
    }

    fun close() {
        stop()
        generation++
        runCatching { engine?.shutdown() }
        engine = null
        ready = null
    }
}
