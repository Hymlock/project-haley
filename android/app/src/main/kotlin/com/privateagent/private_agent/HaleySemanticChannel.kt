package com.privateagent.private_agent

import android.content.Context
import android.os.Handler
import android.os.Looper
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.util.concurrent.Executors

/**
 * haley/semantic: MiniLM similarity for live owner-memory entries.
 * :haley-semantic is optional, so it is reached by name; without it the
 * channel answers "unavailable" and memory stays lexical.
 */
internal object HaleySemanticChannel {
    private val worker = Executors.newSingleThreadExecutor()
    private val main = Handler(Looper.getMainLooper())
    private val bridge by lazy { runCatching { Class.forName("com.local.haley.agent.HaleySemanticBridge") }.getOrNull() }

    fun register(context: Context, messenger: BinaryMessenger) {
        val app = context.applicationContext
        MethodChannel(messenger, "haley/semantic").setMethodCallHandler { call, result ->
            val type = bridge ?: return@setMethodCallHandler result.error("UNAVAILABLE", "No semantic encoder in this build.", null)
            when (call.method) {
                "score" -> {
                    val query = call.argument<String>("query") ?: ""
                    val keys = call.argument<List<String>>("keys")?.toTypedArray() ?: emptyArray()
                    val texts = call.argument<List<String>>("texts")?.toTypedArray() ?: emptyArray()
                    val until = call.argument<Number>("budgetMs")?.toLong()?.coerceIn(1, 600)
                        ?.let { System.nanoTime() + it * 1_000_000L }
                    worker.execute {
                        val reply = runCatching {
                            if (until == null) {
                                type.getMethod("score", Context::class.java, String::class.java,
                                    Array<String>::class.java, Array<String>::class.java)
                                    .invoke(null, app, query, keys, texts) as DoubleArray
                            } else {
                                type.getMethod("scoreWithin", Context::class.java, String::class.java,
                                    Array<String>::class.java, Array<String>::class.java, Long::class.javaPrimitiveType!!)
                                    .invoke(null, app, query, keys, texts, until) as DoubleArray
                            }
                        }
                        main.post {
                            reply.fold({ result.success(it.toList()) }, { result.error("FAILED", "Semantic scoring failed.", null) })
                        }
                    }
                }
                "clear" -> worker.execute {
                    runCatching { type.getMethod("clear").invoke(null) }
                    main.post { result.success(true) }
                }
                else -> result.notImplemented()
            }
        }
    }
}
