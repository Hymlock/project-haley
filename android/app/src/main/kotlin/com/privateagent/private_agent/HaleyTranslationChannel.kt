package com.privateagent.private_agent

import android.content.Context
import android.os.Handler
import android.os.Looper
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.util.concurrent.Executors

/**
 * haley/translate: offline M2M100 translation (HaleyTranslator, optional
 * haleyTranslation source set, reached by name). One job at a time, off the UI thread.
 */
internal object HaleyTranslationChannel {
    private val worker = Executors.newSingleThreadExecutor()
    private val main = Handler(Looper.getMainLooper())
    private val type by lazy { runCatching { Class.forName("com.local.haley.agent.HaleyTranslator") }.getOrNull() }
    // Each asker's stop counts only for its own turns (the interpreter's Stop leaves a camera
    // translation alone). A stop with no asker stops everyone's.
    private val tickets = java.util.concurrent.ConcurrentHashMap<String, java.util.concurrent.atomic.AtomicLong>()
    @Volatile private var running = ""
    private fun ticket(owner: String) = tickets.getOrPut(owner) { java.util.concurrent.atomic.AtomicLong() }
    private val unavailable = mapOf("ok" to false, "result" to "The language pack is not on this phone.", "code" to "UNAVAILABLE")
    private val opus by lazy { runCatching { Class.forName("com.local.haley.agent.HaleyOpusTranslator") }.getOrNull() }

    private fun run(t: Class<*>, app: Context, text: String, from: String, to: String): Map<String, Any> = try {
        val inst = t.getMethod("get").invoke(null)
        val out = t.getMethod("translate", Context::class.java, String::class.java, String::class.java, String::class.java)
            .invoke(inst, app, text, from, to) as String
        mapOf("ok" to true, "result" to out)
    } catch (e: java.lang.reflect.InvocationTargetException) {
        val cause = e.targetException
        val code = runCatching { cause?.javaClass?.getField("code")?.get(cause) as? String }.getOrNull() ?: ""
        mapOf("ok" to false, "result" to (cause?.message ?: "Translation failed."), "code" to code)
    } catch (_: Throwable) {
        // Errors too (out of memory, missing native library): always answer Flutter.
        mapOf("ok" to false, "result" to "Translation failed.", "code" to "")
    }

    fun register(context: Context, messenger: BinaryMessenger) {
        val app = context.applicationContext
        MethodChannel(messenger, "haley/translate").setMethodCallHandler { call, result ->
            // A language pack for this exact direction comes first: better than the big small
            // translator for its pair, and the only offline one on a phone without it.
            val o = opus
            if (call.method == "cancel") {
                val owner = call.argument<String>("owner")
                if (owner == null) tickets.values.forEach { it.incrementAndGet() } else ticket(owner).incrementAndGet()
                // Only the turn running now, and only when it is this asker's.
                if (owner == null || owner == running) {
                    runCatching { opus?.let { o -> o.getMethod("cancel").invoke(o.getMethod("get").invoke(null)) } }
                    runCatching { type?.let { t -> t.getMethod("cancel").invoke(t.getMethod("get").invoke(null)) } }
                }
                return@setMethodCallHandler result.success(true)
            }
            if (o != null) when (call.method) {
                "packs" -> {
                    // Verifying hashes the files the first time: off the UI thread.
                    worker.execute {
                        val out = runCatching { o.getMethod("directions", Context::class.java).invoke(null, app) }.getOrDefault(emptyList<String>())
                        main.post { result.success(out) }
                    }
                    return@setMethodCallHandler
                }
                "translate" -> {
                    val text = call.argument<String>("text") ?: ""
                    val from = call.argument<String>("from") ?: ""
                    val to = call.argument<String>("to") ?: ""
                    val here = runCatching {
                        o.getMethod("has", Context::class.java, String::class.java, String::class.java).invoke(null, app, from, to) == true
                    }.getOrDefault(false)
                    // Asked for on the pack's small memory allowance: never the big translator.
                    val packOnly = call.argument<Boolean>("packOnly") == true
                    if (!here && packOnly) return@setMethodCallHandler result.success(unavailable)
                    if (here) {
                        val owner = call.argument<String>("owner") ?: ""
                        val mine = ticket(owner)
                        val ticket = mine.get()
                        val stopped = mapOf("ok" to false, "result" to "Translation stopped.", "cancelled" to true)
                        worker.execute {
                            running = owner
                            val reply = if (mine.get() != ticket) stopped else {
                                runCatching { o.getMethod("begin").invoke(o.getMethod("get").invoke(null)) }
                                run(o, app, text, from, to)
                            }
                            // Only a missing or damaged pack lets the big translator try; never a stop,
                            // a refused input, the output limit or a memory failure.
                            val final = when {
                                mine.get() != ticket -> stopped
                                reply["ok"] != true && reply["code"] == "UNAVAILABLE" && type != null && !packOnly -> run(type!!, app, text, from, to)
                                else -> reply
                            }
                            running = ""
                            main.post { result.success(if (mine.get() != ticket) stopped else final) }
                        }
                        return@setMethodCallHandler
                    }
                }
            }
            if (call.method == "packs") return@setMethodCallHandler result.success(emptyList<String>())
            if (call.method == "translate" && call.argument<Boolean>("packOnly") == true) return@setMethodCallHandler result.success(unavailable)
            val t = type ?: return@setMethodCallHandler result.success(mapOf("ok" to false, "result" to "This phone translates online. Connect an online model in Settings, Model provider."))
            when (call.method) {
                "status" -> result.success(
                    runCatching { t.getMethod("installed", Context::class.java).invoke(null, app) as Boolean }.getOrDefault(false)
                )
                "cancel" -> {
                    runCatching { t.getMethod("cancel").invoke(t.getMethod("get").invoke(null)) }
                    result.success(true)
                }
                "translate" -> {
                    val text = call.argument<String>("text") ?: ""
                    val from = call.argument<String>("from") ?: ""
                    val to = call.argument<String>("to") ?: ""
                    val owner = call.argument<String>("owner") ?: ""
                    val mine = ticket(owner)
                    val ticket = mine.get()
                    val stopped = mapOf("ok" to false, "result" to "Translation stopped.", "cancelled" to true)
                    worker.execute {
                        running = owner
                        val reply = if (mine.get() != ticket) stopped else run(t, app, text, from, to)
                        running = ""
                        main.post { result.success(if (mine.get() != ticket) stopped else reply) }
                    }
                }
                else -> result.notImplemented()
            }
        }
    }
}
