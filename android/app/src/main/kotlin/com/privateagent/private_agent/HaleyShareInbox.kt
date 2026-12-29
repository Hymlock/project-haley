package com.privateagent.private_agent

import android.content.Intent
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel

// Adapted from the staged Haley share inbox. No files, disk, or model access.
internal class HaleyShareInbox {
    private var pending: String? = null
    private var channel: MethodChannel? = null

    fun register(messenger: BinaryMessenger) {
        channel?.setMethodCallHandler(null)
        channel = MethodChannel(messenger, "haley/share").apply {
            setMethodCallHandler { call, result ->
                if (call.method == "take") {
                    val text = pending
                    pending = null
                    result.success(text)
                } else result.notImplemented()
            }
        }
    }

    fun accept(intent: Intent?) {
        if (intent?.action != Intent.ACTION_SEND || intent.type != "text/plain") return
        val text = try {
            val content = intent.getCharSequenceExtra(Intent.EXTRA_TEXT) ?: return
            if (content.length !in 1..20000) return
            content.toString().takeIf { it.isNotBlank() } ?: return
        } catch (_: RuntimeException) {
            return
        }
        pending = text
        intent.removeExtra(Intent.EXTRA_TEXT)
        channel?.invokeMethod("arrived", null)
    }

    fun close() {
        pending = null
        channel?.setMethodCallHandler(null)
        channel = null
    }
}
