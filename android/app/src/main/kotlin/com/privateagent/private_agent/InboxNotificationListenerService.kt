package com.privateagent.private_agent

import android.app.Notification
import android.service.notification.NotificationListenerService
import android.service.notification.StatusBarNotification
import java.util.concurrent.CopyOnWriteArrayList

/**
 * Captures email and SMS notifications from Gmail, Outlook, Yahoo, and native messengers
 * so J.A.R.V.I.S. can triage and read inboxes in real-time.
 */
class InboxNotificationListenerService : NotificationListenerService() {

    companion object {
        @Volatile
        var isConnected: Boolean = false
            private set

        /** The connected reader, for clearing notifications on the owner's request (HaleyCompanion). */
        @Volatile
        var instance: InboxNotificationListenerService? = null
            private set

        val capturedEmailNotifications = CopyOnWriteArrayList<Map<String, Any>>()
        val capturedSmsNotifications = CopyOnWriteArrayList<Map<String, Any>>()

        private const val MAX_SAVED = 40

        fun getRecentEmails(context: android.content.Context): List<Map<String, Any>> =
            recent(context, capturedEmailNotifications)
        fun getRecentSms(context: android.content.Context): List<Map<String, Any>> =
            recent(context, capturedSmsNotifications)

        private fun recent(
            context: android.content.Context, rows: List<Map<String, Any>>,
        ): List<Map<String, Any>> {
            if (!com.local.haley.agent.HaleyNotificationGrant.granted(context)) return emptyList()
            val snapshot = rows.toList()
            return if (com.local.haley.agent.HaleyNotificationGrant.granted(context)) snapshot else emptyList()
        }
    }

    override fun onListenerConnected() {
        super.onListenerConnected()
        isConnected = true
        instance = this
        HaleyChatReply.watchLock(applicationContext)
        try {
            val active = activeNotifications
            if (active != null) {
                for (sbn in active) {
                    processNotification(sbn)
                    runCatching { HaleyChatReply.consider(applicationContext, sbn) }
                }
            }
        } catch (_: Exception) {}
    }

    override fun onNotificationRemoved(sbn: StatusBarNotification?) {
        super.onNotificationRemoved(sbn)
        HaleyChatReply.removed(sbn?.key)

    }

    override fun onListenerDisconnected() {
        super.onListenerDisconnected()
        isConnected = false
        instance = null
        HaleyChatReply.forget() // reply buttons from a disconnected reader can't be trusted to be current
    }

    override fun onNotificationPosted(sbn: StatusBarNotification?) {
        super.onNotificationPosted(sbn)
        if (sbn == null) return
        processNotification(sbn, fresh = true)
        // Notification digest log, only while the owner's switch is on (HaleyDigest).
        runCatching { HaleyDigest.add(applicationContext, sbn) }
        // Chat apps, with their own reply button, only while the owner's switch is on (HaleyChatReply).
        runCatching { HaleyChatReply.consider(applicationContext, sbn) }
    }

    private fun processNotification(sbn: StatusBarNotification, fresh: Boolean = false) {
        val pkg = sbn.packageName ?: ""
        val extras = sbn.notification?.extras ?: return

        val title = extras.getCharSequence(Notification.EXTRA_TITLE)?.toString() ?: ""
        val text = extras.getCharSequence(Notification.EXTRA_TEXT)?.toString()
            ?: extras.getCharSequence(Notification.EXTRA_BIG_TEXT)?.toString() ?: ""
        val subText = extras.getCharSequence(Notification.EXTRA_SUB_TEXT)?.toString() ?: ""
        val postTime = sbn.postTime

        if (title.isBlank() && text.isBlank()) return
        StudioTriggerEvents.notification(pkg, title, text) // only when the owner turned the Studio trigger on

        // Call status is read live by HaleyCompanion; do not cache caller identity.
        if (sbn.notification?.category == Notification.CATEGORY_CALL) return

        val item = mapOf(
            "package" to pkg,
            "title" to title,
            "text" to text,
            "subText" to subText,
            "timestamp" to postTime,
            "id" to sbn.id.toString()
        )

        val isEmail = pkg.contains("mail", ignoreCase = true) ||
                pkg.contains("outlook", ignoreCase = true) ||
                pkg == "com.google.android.gm" ||
                pkg == "com.microsoft.office.outlook" ||
                pkg == "com.yahoo.mobile.client.android.mail" ||
                pkg == "com.samsung.android.email.provider"

        val isSms = pkg.contains("messaging", ignoreCase = true) ||
                pkg.contains("mms", ignoreCase = true) ||
                pkg == "com.google.android.apps.messaging" ||
                pkg == "com.samsung.android.messaging"

        // 2FA auto-type: only new messages, only when the owner turned it on (HaleyOtp).
        if (fresh && (isEmail || isSms)) HaleyOtp.consider(applicationContext, pkg, title, text)

        if (isEmail) {
            capturedEmailNotifications.removeIf { it["title"] == title && it["text"] == text }
            capturedEmailNotifications.add(0, item)
            if (capturedEmailNotifications.size > MAX_SAVED) {
                capturedEmailNotifications.removeAt(capturedEmailNotifications.size - 1)
            }
        } else if (isSms) {
            capturedSmsNotifications.removeIf { it["title"] == title && it["text"] == text }
            capturedSmsNotifications.add(0, item)
            if (capturedSmsNotifications.size > MAX_SAVED) {
                capturedSmsNotifications.removeAt(capturedSmsNotifications.size - 1)
            }
        }
    }
}

