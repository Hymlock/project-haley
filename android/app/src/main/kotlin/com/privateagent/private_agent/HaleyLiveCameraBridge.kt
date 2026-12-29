package com.privateagent.private_agent

import android.content.Context
import android.os.PowerManager
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.util.function.BiConsumer
import java.util.function.Consumer

/**
 * haley/live_camera: Haley's own camera (HaleyLiveCamera in the optional document feature,
 * reached by name). open {mode}, frame, readText, photo, startVideo, stopVideo, caption {text},
 * held, close, status, say {text}; a choice tapped on the camera comes back as ask {which}. A build without the document feature answers "not in this build".
 */
internal object HaleyLiveCameraBridge : HaleyPictureBridge("com.local.haley.agent.camera.HaleyLiveCamera", "haley/live_camera", "Haley's camera")

/**
 * haley/circle: circle to search (HaleyCircle, in the same feature). The picture of the screen is
 * taken here, with the card out of sight, and handed over; while the screen stands still the card
 * stays out of the way, still listening and speaking.
 */
internal object HaleyCircleBridge : HaleyPictureBridge("com.local.haley.agent.camera.HaleyCircle", "haley/circle", "Circle to search") {
    private var capture = 0L
    private fun privateScreen(app: Context): Boolean {
        val guard = app.getSystemService(android.app.KeyguardManager::class.java) ?: return false
        val power = app.getSystemService(PowerManager::class.java) ?: return false
        return power.isInteractive && !guard.isKeyguardLocked && !guard.isDeviceLocked
    }
    override fun starting(method: String) {
        if (method == "open" || method == "close") capture++
    }
    override fun opening(app: Context, then: (Map<String, Any?>?, Map<String, Any?>?) -> Unit) {
        val request = capture
        fun no(status: String, message: String) = then(mapOf("ok" to false, "status" to status, "message" to message), null)
        fun cancelled() = no("CANCELLED", "That screen request ended.")
        if (!privateScreen(app)) return no("LOCKED", "Unlock your phone first, then ask again.")
        if (android.os.Build.VERSION.SDK_INT < 30) return no("VERSION", "Holding the screen still needs Android 11 or newer.")
        val screen = AgentAccessibilityService.instance
            ?: return no("OFF", "Turn on Haley Screen Control in Permissions to circle something on your screen.")
        com.local.haley.agent.HaleyCardCover.around { back ->
            if (request != capture || !privateScreen(app)) {
                back.run()
                return@around cancelled()
            }
            screen.shot { picture, error ->
                back.run()
                if (request != capture || !privateScreen(app)) {
                    picture?.recycle()
                    cancelled()
                } else if (picture == null) {
                    android.util.Log.i("flutter", "[HaleyCircle] no picture, code $error")
                    no("FAILED", if (error == 6) "Android protects this screen, so I can't hold it still." else "I couldn't take a picture of the screen. Ask me again.")
                } else {
                    then(null, mapOf("privateHeldFrame" to picture))
                }
            }
        }
    }

    override fun shown(open: Boolean) = com.local.haley.agent.HaleyCardCover.away(open)
}

/** Something of Haley's that shows a picture and answers about it, opened by her screen or by the card. */
internal abstract class HaleyPictureBridge(private val typeName: String, private val channelName: String, private val what: String) {
    protected val type: Class<*>? by lazy { runCatching { Class.forName(typeName) }.getOrNull() }
    private val entry by lazy {
        runCatching {
            type!!.getMethod("handle", Context::class.java, String::class.java, Map::class.java, Consumer::class.java)
        }.getOrNull()
    }

    protected open fun starting(method: String) {}

    /** Returns an error, or private Android-only arguments for the exact open. */
    protected open fun opening(app: Context, then: (Map<String, Any?>?, Map<String, Any?>?) -> Unit) = then(null, null)

    protected open fun shown(open: Boolean) {}

    /** Haley's screen and the card both follow whether the camera is open, whoever opened or closed it. */
    private val told = mutableMapOf<String, MethodChannel>()

    /** The side that opened the camera last answers its buttons. */
    private var opener = ""

    private fun tapped(ask: String, done: Consumer<String?>) {
        val to = told[opener] ?: told["screen"] ?: told["card"] ?: return done.accept(null)
        to.invokeMethod("ask", ask, object : MethodChannel.Result {
            override fun success(result: Any?) = done.accept(result as? String)
            override fun error(code: String, message: String?, details: Any?) = done.accept(null)
            override fun notImplemented() = done.accept(null)
        })
    }

    fun register(context: Context, messenger: BinaryMessenger, who: String) {
        val app = context.applicationContext
        val channel = MethodChannel(messenger, channelName)
        told[who] = channel
        runCatching {
            type!!.getField("showing").set(null, Consumer<Boolean> { open ->
                shown(open)
                for (c in told.values) c.invokeMethod("showing", open)
            })
            type!!.getField("picked").set(null, BiConsumer<String, Consumer<String?>> { ask, done -> tapped(ask, done) })
        }
        // Only the camera films; told to both sides, like showing.
        runCatching {
            type?.getField("filming")?.set(null, Consumer<Boolean> { on ->
                com.local.haley.agent.HaleyCardCover.filming = on
                for (c in told.values) c.invokeMethod("filming", on)
            })
        }
        // Only Circle has region changes. Its new-selection event reaches
        // both surfaces before another action can bind to the new crop.
        runCatching {
            type?.getField("selectionChanged")?.set(null, Runnable {
                for (c in told.values) c.invokeMethod("selectionChanged", null)
            })
        }
        channel.setMethodCallHandler { call, result ->
            // An answer to something tapped there, when nobody else is there to say it.
            if (call.method == "say") {
                com.local.haley.agent.HaleySay.say(app, call.argument<String>("text"))
                return@setMethodCallHandler result.success(true)
            }
            val handle = entry ?: return@setMethodCallHandler result.success(
                mapOf("ok" to false, "status" to "MISSING", "message" to "$what is not in this build."))
            starting(call.method)
            if (call.method == "open") opener = who
            var answered = false
            fun go(privateArgs: Map<String, Any?>? = null) = runCatching {
                val args = call.arguments as? Map<*, *>
                handle.invoke(null, app, call.method, if (privateArgs == null) args else args.orEmpty() + privateArgs, Consumer<Any?> {
                    if (!answered) {
                        answered = true
                        result.success(it)
                    }
                })
            }.onFailure {
                if (!answered) {
                    answered = true
                    result.success(mapOf("ok" to false, "status" to "FAILED", "message" to "$what did not answer."))
                }
            }
            if (call.method != "open") {
                go()
                return@setMethodCallHandler
            }
            opening(app) { no, privateArgs ->
                if (no == null) go(privateArgs) else if (!answered) {
                    answered = true
                    result.success(no)
                }
            }
        }
    }

    fun close(who: String) { told.remove(who) }
}
