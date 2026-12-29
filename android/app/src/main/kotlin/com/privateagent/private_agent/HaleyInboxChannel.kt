package com.privateagent.private_agent

import android.Manifest
import android.app.KeyguardManager
import android.content.Context
import android.content.pm.PackageManager
import android.net.Uri
import com.local.haley.agent.HaleyNotificationGrant
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel

/**
 * haley/headless_inbox: the owner's texts and email notifications, the same for her own screen and
 * the wake card. "recentMessages" reads the phone's own texts when that is allowed, else the message
 * notifications; "recent" the email notifications. Nothing is read while the phone is locked.
 */
object HaleyInboxChannel {
    @JvmStatic
    fun register(context: Context, messenger: BinaryMessenger) {
        val app = context.applicationContext
        MethodChannel(messenger, "haley/headless_inbox").setMethodCallHandler { call, result ->
            val limit = (call.argument<Number>("limit") ?: 15).toInt().coerceIn(1, 50)
            when (call.method) {
                "recentMessages" -> result.success(read(app, limit, true))
                "recent" -> result.success(read(app, limit, false))
                "unlocked" -> result.success(!locked(app))
                else -> result.notImplemented()
            }
        }
    }

    private fun locked(app: Context): Boolean {
        val keyguard = app.getSystemService(KeyguardManager::class.java)
        return keyguard == null || keyguard.isKeyguardLocked || keyguard.isDeviceLocked
    }

    private fun read(app: Context, limit: Int, messages: Boolean): Map<String, Any> {
        if (locked(app)) return mapOf("status" to "locked")
        val texts = if (messages) texts(app, limit) else null
        if (!texts.isNullOrEmpty()) return ready(app, texts, "inbox")
        if (!HaleyNotificationGrant.granted(app)) {
            // The texts themselves were read and there are none: that is an answer, not a missing grant.
            return if (texts != null) ready(app, texts, "inbox") else mapOf("status" to "needs_access")
        }
        if (!InboxNotificationListenerService.isConnected) {
            return if (texts != null) ready(app, texts, "inbox") else mapOf("status" to "unavailable")
        }
        val rows = if (messages) InboxNotificationListenerService.getRecentSms(app)
            else InboxNotificationListenerService.getRecentEmails(app)
        if (!HaleyNotificationGrant.granted(app)) return mapOf("status" to "needs_access")
        return ready(app, rows.take(limit), "notifications")
    }

    private fun ready(app: Context, rows: List<Map<String, Any>>, source: String): Map<String, Any> =
        if (locked(app)) mapOf("status" to "locked") else mapOf("status" to "ready", "rows" to rows, "source" to source)

    /** Null when reading texts is not allowed or failed, so it is never mistaken for an empty inbox. */
    private fun texts(app: Context, limit: Int): List<Map<String, Any>>? {
        if (app.checkSelfPermission(Manifest.permission.READ_SMS) != PackageManager.PERMISSION_GRANTED) return null
        return runCatching {
            app.contentResolver.query(
                Uri.parse("content://sms/inbox"), arrayOf("_id", "address", "body", "date", "read"), null, null, "date DESC",
            )?.use {
                val rows = mutableListOf<Map<String, Any>>()
                while (rows.size < limit && it.moveToNext()) {
                    rows.add(mapOf(
                        "id" to (it.getString(0) ?: ""), "sender" to (it.getString(1) ?: ""),
                        "body" to (it.getString(2) ?: ""), "date" to it.getLong(3), "isRead" to (it.getInt(4) == 1),
                    ))
                }
                rows
            }
        }.getOrNull()
    }
}
