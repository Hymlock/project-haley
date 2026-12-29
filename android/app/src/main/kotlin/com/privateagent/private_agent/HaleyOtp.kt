package com.privateagent.private_agent

import android.app.Activity
import android.content.Context
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.text.InputType
import android.view.accessibility.AccessibilityNodeInfo
import android.widget.Toast
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel

/**
 * 2FA auto-type (haley/otp). Off unless the owner turns it on in Permissions.
 * A one-time code is picked out of an incoming SMS or email notification (the
 * Haley message reader the owner already allowed), kept only in memory for three
 * minutes, and typed into the focused text box of the app in front, through Haley
 * Screen Control. The code never goes to Dart, chat, a model, memory or a log;
 * it is forgotten once typed or expired. Never typed into Haley itself or into the
 * app the code came from. Automatic typing (second switch, also off) only fills a
 * box that looks like a code box.
 */
internal object HaleyOtp {
    private const val TTL_MS = 3 * 60 * 1000L
    private const val PREFS = "FlutterSharedPreferences"
    const val KEY_TYPE = "flutter.haley_otp_type"
    const val KEY_AUTO = "flutter.haley_otp_auto"

    private class Pending(val code: String, val fromPackage: String, val fromTitle: String, val at: Long)

    @Volatile private var pending: Pending? = null
    private val main = Handler(Looper.getMainLooper())

    private val keyword = Regex(
        "(?i)\\b(code|otp|passcode|pass code|verification|verify|2fa|two[- ]factor|one[- ]time|security code|login|log in|sign[- ]in|confirm(?:ation)?|pin|authenticat\\w*|token)\\b")
    private val token = Regex("(?<![\\d$£€.,:/-])(?:\\d{4,8}|\\d{3}[ -]\\d{3})(?![\\d%.,:/]|\\s?(?:am|pm|kg|km|mb|gb)\\b)")

    /** The code in a message, or null. Needs a code word and a 4 to 8 digit group near it. */
    fun extract(text: String): String? {
        if (text.length > 2000) return null
        val kw = keyword.findAll(text).map { it.range.first }.toList()
        if (kw.isEmpty()) return null
        return token.findAll(text)
            .filterNot { m -> Regex("^(?:19|20)\\d{2}$").matches(m.value) && text.length > 60 } // a year in a long text
            .minByOrNull { m -> kw.minOf { k -> kotlin.math.abs(k - m.range.first) } }
            ?.value?.replace(Regex("[ -]"), "")
    }

    private fun prefs(context: Context) = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
    private fun on(context: Context, key: String) = runCatching { prefs(context).getBoolean(key, false) }.getOrDefault(false)

    /** Called by the message reader for every SMS or email notification. */
    fun consider(context: Context, pkg: String, title: String, text: String) {
        if (!on(context, KEY_TYPE)) return
        val code = extract("$title $text") ?: return
        pending = Pending(code, pkg, title.take(40), SystemClock.elapsedRealtime())
        if (on(context, KEY_AUTO)) main.postDelayed({ autoType(context) }, 400)
    }

    private fun fresh(): Pending? {
        val p = pending ?: return null
        if (SystemClock.elapsedRealtime() - p.at > TTL_MS) { pending = null; return null }
        return p
    }

    private fun focused(): Pair<AccessibilityNodeInfo, String>? {
        val svc = AgentAccessibilityService.instance ?: return null
        val root = svc.rootInActiveWindow ?: return null
        val node = root.findFocus(AccessibilityNodeInfo.FOCUS_INPUT) ?: return null
        if (!node.isEditable || !node.isEnabled) return null
        return Pair(node, (root.packageName ?: "").toString())
    }

    private fun looksLikeCodeBox(n: AccessibilityNodeInfo): Boolean {
        val words = listOfNotNull(n.hintText, n.viewIdResourceName, n.contentDescription, n.text)
            .joinToString(" ").lowercase()
        if (Regex("otp|one.?time|verification|verify|code|passcode|2fa|pin|token").containsMatchIn(words)) return true
        val numeric = (n.inputType and InputType.TYPE_MASK_CLASS) == InputType.TYPE_CLASS_NUMBER
        return numeric && n.maxTextLength in 4..8
    }

    /** OK, OFF, NO_CODE, NEEDS_SCREEN_CONTROL, NO_FIELD, NOT_HERE or FAILED, plus the app it went to. */
    fun type(context: Context, auto: Boolean = false): Map<String, Any> {
        if (!on(context, KEY_TYPE)) return mapOf("status" to "OFF")
        val p = fresh() ?: return mapOf("status" to "NO_CODE")
        if (AgentAccessibilityService.instance == null) return mapOf("status" to "NEEDS_SCREEN_CONTROL")
        val (node, pkg) = focused() ?: return mapOf("status" to "NO_FIELD")
        if (pkg == context.packageName || pkg == p.fromPackage) return mapOf("status" to "NOT_HERE")
        if (auto && !looksLikeCodeBox(node)) return mapOf("status" to "NO_FIELD")
        val ok = node.performAction(AccessibilityNodeInfo.ACTION_SET_TEXT, Bundle().apply {
            putCharSequence(AccessibilityNodeInfo.ACTION_ARGUMENT_SET_TEXT_CHARSEQUENCE, p.code)
        })
        if (!ok) return mapOf("status" to "FAILED")
        pending = null
        return mapOf("status" to "OK", "app" to appLabel(context, pkg))
    }

    private fun autoType(context: Context) {
        val r = type(context, auto = true)
        if (r["status"] == "OK") Toast.makeText(context, "Haley typed your code into ${r["app"]}.", Toast.LENGTH_SHORT).show()
    }

    private fun appLabel(context: Context, pkg: String): String = runCatching {
        val pm = context.packageManager
        pm.getApplicationLabel(pm.getApplicationInfo(pkg, 0)).toString()
    }.getOrDefault(pkg)

    fun register(activity: Activity, messenger: BinaryMessenger) {
        MethodChannel(messenger, "haley/otp").setMethodCallHandler { call, result ->
            val ctx = activity.applicationContext
            when (call.method) {
                // What arrived, never the code itself.
                "status" -> {
                    val p = fresh()
                    result.success(mapOf(
                        "on" to on(ctx, KEY_TYPE), "auto" to on(ctx, KEY_AUTO),
                        "reader" to InboxNotificationListenerService.isConnected,
                        "screenControl" to (AgentAccessibilityService.instance != null),
                        "waiting" to (p != null), "from" to (p?.let { appLabel(ctx, it.fromPackage) } ?: ""),
                        "ageSeconds" to (p?.let { (SystemClock.elapsedRealtime() - it.at) / 1000 } ?: 0L)))
                }
                "type" -> result.success(type(ctx))
                "forget" -> { pending = null; result.success(true) }
                else -> result.notImplemented()
            }
        }
    }
}
