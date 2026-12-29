package com.privateagent.private_agent

import android.app.Activity
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Bundle
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel

/**
 * The way back from a service's sign-in page (haley/return): https://<site>/haley/return, the one
 * address in Haley's published client document. The site is a build setting (-PhaleySite); without
 * it there is no such address and nothing is claimed. Nothing is kept here: an answer that no
 * sign-in is waiting for is dropped, and Dart checks the state before it uses one.
 */
internal object HaleyReturn {
    /** Haley's screen and the card each have an engine. The state in the answer says whose it is. */
    private val channels = mutableMapOf<String, MethodChannel>()
    const val SCREEN = "screen"
    const val CARD = "card"

    fun register(context: Context, messenger: BinaryMessenger, who: String) {
        val site = site(context)
        channels[who] = MethodChannel(messenger, "haley/return").apply {
            setMethodCallHandler { call, result -> if (call.method == "site") result.success(site) else result.notImplemented() }
        }
    }

    fun close(who: String) {
        channels.remove(who)?.setMethodCallHandler(null)
    }

    fun site(context: Context): String = runCatching {
        context.packageManager.getApplicationInfo(context.packageName, PackageManager.GET_META_DATA).metaData.getString("haley.site")
    }.getOrNull()?.takeUnless { it.endsWith(".invalid") } ?: ""

    // Only a current, matching attempt on the screen may resume the app.
    // A card attempt completes on the card. No engine means nothing to resume.
    fun deliver(uri: Uri, done: (Boolean) -> Unit) {
        val targets = channels.toMap()
        var remaining = targets.size
        if (remaining == 0) return done(false)
        for ((who, channel) in targets) {
            channel.invokeMethod("arrived", uri.toString(), object : MethodChannel.Result {
                override fun success(result: Any?) {
                    if (result == true && channels[who] === channel) done(who == SCREEN)
                    else if (--remaining == 0) done(false)
                }
                override fun error(code: String, message: String?, details: Any?) = success(false)
                override fun notImplemented() = success(false)
            })
        }
    }
}

/** Takes the answer and puts Haley, as she was, back in front; for the card, which tells the owner itself, nothing opens. */
class HaleyReturnActivity : Activity() {
    override fun onCreate(saved: Bundle?) {
        super.onCreate(saved)
        val uri = intent?.data
        val site = HaleyReturn.site(this)
        if (intent?.action == Intent.ACTION_VIEW && uri != null && site.isNotEmpty() && uri.scheme == "https" &&
            uri.encodedAuthority == site && uri.encodedPath == "/haley/return" &&
            uri.fragment == null && uri.toString().length < 8192) {
            intent = null
            val handler = android.os.Handler(mainLooper)
            val timeout = Runnable { if (!isFinishing && !isDestroyed) finish() }
            handler.postDelayed(timeout, 2000)
            HaleyReturn.deliver(uri) { resume ->
                handler.removeCallbacks(timeout)
                if (!isFinishing && !isDestroyed) {
                    if (resume) com.local.haley.agent.HaleyScreen.intent(this)?.let(::startActivity)
                    finish()
                }
            }
            return
        }
        intent = null
        finish()
    }
}
