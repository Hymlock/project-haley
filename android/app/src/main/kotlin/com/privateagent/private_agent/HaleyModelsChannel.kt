package com.privateagent.private_agent

import android.content.Context
import com.local.haley.agent.HaleyListener
import com.local.haley.agent.HaleyModelCatalog
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel

/**
 * haley/models: the model selection screen. "list" gives every model by job with whether it is on
 * the phone and which slot it holds; "pick" sets Primary, Secondary or Fallback for a job;
 * "delete" removes one model's files after the owner confirmed it; "compare" switches the
 * side-by-side speech log.
 */
internal object HaleyModelsChannel {
    private val dartJobs = java.util.concurrent.ConcurrentHashMap<String, com.local.haley.agent.HaleyProgress>()

    fun register(context: Context, messenger: BinaryMessenger) {
        val app = context.applicationContext
        MethodChannel(messenger, "haley/models").setMethodCallHandler { call, result ->
            when (call.method) {
                "list" -> Thread {
                    val out = runCatching { HaleyModelCatalog.describe(app) }.getOrNull()
                    android.os.Handler(android.os.Looper.getMainLooper()).post { result.success(out) }
                }.start()
                // What else can do a job, as words; changes nothing (capability-aware model choice).
                "offer" -> {
                    val job = call.argument<String>("job") ?: ""
                    Thread {
                        val out = runCatching { com.local.haley.agent.HaleyModelNeed.offer(app, job) }.getOrDefault("")
                        android.os.Handler(android.os.Looper.getMainLooper()).post { result.success(out) }
                    }.start()
                }
                "pick" -> {
                    val job = call.argument<String>("job") ?: ""
                    val slot = call.argument<String>("slot") ?: ""
                    val id = call.argument<String>("id") ?: ""
                    result.success(HaleyModelCatalog.setPick(app, job, slot, id))
                }
                // The walkthrough's own suggestion, downloaded: it leads when it is here, and is no pick.
                "take" -> result.success(HaleyModelCatalog.take(app, call.argument<String>("job") ?: "", call.argument<String>("id") ?: ""))
                // Only from the owner's confirmed tap on the model selection screen.
                "delete" -> {
                    val job = call.argument<String>("job") ?: ""
                    val id = call.argument<String>("id") ?: ""
                    Thread {
                        val freed = runCatching { HaleyModelCatalog.delete(app, job, id) }.getOrDefault(-1L)
                        android.os.Handler(android.os.Looper.getMainLooper()).post { result.success(freed) }
                    }.start()
                }
                // Every choice as it stands, what a re-run would change, and putting choices back.
                "picks" -> result.success(HaleyModelCatalog.picks(app))
                "putBack" -> result.success(HaleyModelCatalog.putBack(app, (call.arguments as? Map<*, *>).orEmpty().entries.associate { "${it.key}" to "${it.value}" }))
                "putBackCleared" -> result.success(HaleyModelCatalog.putBackCleared(app))
                "rerunPlan" -> result.success(HaleyModelCatalog.rerunPlan(app))
                // The model a job uses now ("online" when the owner put the online model first).
                "first" -> result.success(HaleyModelCatalog.first(app, call.arguments as? String ?: ""))
                "line" -> result.success(HaleyModelCatalog.line(app, call.arguments as? String ?: ""))
                // "Re-run model picker", after the owner confirmed: their picks are cleared and
                // every job follows the best order for this phone again (owner, Dec 8).
                "rerunPicker" -> result.success(HaleyModelCatalog.clearPicks(app))
                // The long job in progress, for a working indicator on Haley's screen ({} when none).
                "progress" -> result.success(com.local.haley.agent.HaleyProgress.current())
                "jobProgress" -> result.success(com.local.haley.agent.HaleyProgress.current(call.arguments as? String))
                // A long job that runs in Dart (a translation) shows the same indicator.
                "progressStart" -> {
                    val key = call.argument<String>("key") ?: ""
                    dartJobs.remove(key)?.close()
                    dartJobs[key] = com.local.haley.agent.HaleyProgress.start(app, call.argument<String>("title") ?: "Working")
                    result.success(null)
                }
                "progressSet" -> {
                    dartJobs[call.argument<String>("key") ?: ""]?.set(call.argument<Int>("done") ?: 0, call.argument<Int>("total") ?: 0, call.argument<String>("text") ?: "")
                    result.success(null)
                }
                "progressClose" -> {
                    dartJobs.remove(call.arguments as? String ?: "")?.close()
                    result.success(null)
                }
                // Everything else with a progress bar, for the queue card.
                "others" -> Thread {
                    val out = runCatching { com.local.haley.agent.HaleyProgress.others(app) }.getOrDefault(emptyList())
                    android.os.Handler(android.os.Looper.getMainLooper()).post { result.success(out) }
                }.start()
                "stopOther" -> {
                    val key = call.arguments as? String
                    Thread { runCatching { com.local.haley.agent.HaleyProgress.stopOther(app, key) } }.start()
                    result.success(null)
                }
                "compare" -> {
                    HaleyListener.setCompare(app, call.arguments == true)
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }
    }
}
