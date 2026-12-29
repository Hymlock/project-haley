package com.privateagent.private_agent

import android.app.Activity
import android.app.KeyguardManager
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.util.concurrent.Executors
import java.util.concurrent.Future

/**
 * Pipeline Studio's Script step. The script and its one input go to the
 * optional :haley-code module's isolated QuickJS worker (separate isolated UID,
 * no permissions, no files or network). Reached by name so builds without that
 * module still compile; the Studio's "Allow Script steps" switch is checked in Dart.
 */
internal object HaleyStudioScript {
    private const val RUNNER = "com.local.haley.agent.HaleyScriptRunner"
    private val worker = Executors.newSingleThreadExecutor()

    private fun runner(): java.lang.reflect.Method? = runCatching {
        Class.forName(RUNNER).getMethod("run", android.content.Context::class.java, String::class.java, String::class.java)
    }.getOrNull()

    private fun canRunCode(activity: Activity): Boolean {
        val lock = activity.getSystemService(KeyguardManager::class.java)
        return lock != null && !lock.isDeviceLocked && !lock.isKeyguardLocked &&
            activity.hasWindowFocus() && !activity.isFinishing && !activity.isDestroyed
    }

    fun register(activity: Activity, messenger: BinaryMessenger) {
        data class CodeRun(val job: Future<*>, val reply: MethodChannel.Result)
        var codeRun: CodeRun? = null
        MethodChannel(messenger, "com.local.haley/studio_script").setMethodCallHandler { call, result ->
            when (call.method) {
                "available" -> result.success(runner() != null)
                "stopCode" -> {
                    val run = codeRun
                    codeRun = null
                    run?.job?.cancel(true)
                    run?.reply?.error("STOPPED", "The code run was stopped.", null)
                    result.success(run != null)
                }
                "runCode" -> {
                    if (!canRunCode(activity)) {
                        result.error("INACTIVE", "Keep the selected JavaScript file in front.", null)
                        return@setMethodCallHandler
                    }
                    if (codeRun != null) {
                        result.error("BUSY", "Code is already running.", null)
                        return@setMethodCallHandler
                    }
                    val method = runner()
                    val script = call.argument<String>("script") ?: ""
                    if (method == null || script.isBlank() || script.length > 8000) {
                        result.error("UNAVAILABLE", "The isolated JavaScript worker or source is unavailable.", null)
                        return@setMethodCallHandler
                    }
                    val job = worker.submit {
                        val outcome = runCatching { method.invoke(null, activity.applicationContext, script, "") as String }
                        activity.runOnUiThread {
                            if (codeRun?.reply !== result) return@runOnUiThread
                            codeRun = null
                            if (!canRunCode(activity)) {
                                result.error("INACTIVE", "The code result was not shown.", null)
                            } else {
                                outcome.fold(
                                    { result.success(it) },
                                    { result.error("SCRIPT", "The script did not finish.", null) },
                                )
                            }
                        }
                    }
                    codeRun = CodeRun(job, result)
                }
                "run" -> {
                    val script = call.argument<String>("script") ?: ""
                    val input = call.argument<String>("input") ?: ""
                    val method = runner()
                    if (method == null) { result.error("UNAVAILABLE", "The sealed JavaScript worker is not in this build.", null); return@setMethodCallHandler }
                    if (script.isBlank() || script.length > 8000 || input.length > 32000) {
                        result.error("LIMIT", "Code or input exceeded its limit.", null); return@setMethodCallHandler
                    }
                    worker.execute {
                        val outcome = runCatching { method.invoke(null, activity.applicationContext, script, input) as String }
                        activity.runOnUiThread {
                            outcome.fold(
                                { result.success(it) },
                                { e -> result.error("SCRIPT", (e.cause ?: e).message ?: "The script failed.", null) },
                            )
                        }
                    }
                }
                else -> result.notImplemented()
            }
        }
    }
}