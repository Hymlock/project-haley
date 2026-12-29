package com.privateagent.private_agent

import android.Manifest
import android.app.Activity
import android.app.KeyguardManager
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.PackageManager
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.telephony.SmsManager

/**
 * One text the owner dictated, sent only after they said yes to Haley's read-back ("To Alary:
 * ... Send it?"), from her screen and from the wake card alike. Needs the SMS grant from setup
 * and an unlocked phone. Answers "sent" only when Android reports the text as sent, "failed" when
 * none of it went, "partial" when only some parts of a long one did, and "pending" when nothing was heard in time: then "Sent" is not said, and a
 * failure reported later arrives as a notification.
 */
object HaleySms {
    private const val SENT = "com.local.haley.SMS_SENT"
    private const val CHANNEL = "haley_text_failed"
    private var next = 0
    /** Each yes sends at most once: its attempt is remembered before anything is handed over. */
    private val used = LinkedHashSet<String>()

    private fun tellFailed(app: Context, who: String, how: String) {
        val n = app.getSystemService(android.app.NotificationManager::class.java) ?: return
        n.createNotificationChannel(android.app.NotificationChannel(CHANNEL, "Texts that did not go out",
            android.app.NotificationManager.IMPORTANCE_HIGH))
        runCatching {
            n.notify(CHANNEL, next, android.app.Notification.Builder(app, CHANNEL)
                .setSmallIcon(R.drawable.ic_haley).setAutoCancel(true)
                .setVisibility(android.app.Notification.VISIBILITY_PRIVATE)
                .setContentTitle(when (how) { "partial" -> "Part of your text may be missing"; "unsure" -> "Your text may not be complete"; else -> "Your text was not sent" })
                .setContentText(when (how) {
                    "partial" -> "Some of the text to $who went out and some did not. Nothing was sent again."
                    "unsure" -> "Part of the text to $who failed and the phone never reported the rest. Nothing was sent again."
                    else -> "The text to $who did not go out. Nothing was sent again."
                }).build())
        }
    }

    fun send(context: Context, toRaw: String?, body: String?, who: String?, attempt: String?, done: (String) -> Unit) {
        val app = context.applicationContext
        val to = (toRaw ?: "").filter { it.isDigit() || it == '+' }
        val guard = app.getSystemService(KeyguardManager::class.java)
        val locked = guard == null || guard.isDeviceLocked || guard.isKeyguardLocked
        if (to.isEmpty() || body.isNullOrEmpty() || body.length > 1600 || locked ||
            app.checkSelfPermission(Manifest.permission.SEND_SMS) != PackageManager.PERMISSION_GRANTED
        ) return done("failed")
        if (attempt.isNullOrEmpty() || !used.add(attempt)) return done("failed")
        if (used.size > 200) used.remove(used.first())
        val main = Handler(Looper.getMainLooper())
        var answered = false
        var over = false
        var parts = 1
        val went = HashSet<Int>()
        val lost = HashSet<Int>()
        // Nobody else can guess it, also where Android has no private receivers.
        val action = SENT + "." + (next++) + "." + java.util.UUID.randomUUID()
        lateinit var heard: BroadcastReceiver
        fun finish(how: String) {
            if (over) return
            over = true
            runCatching { app.unregisterReceiver(heard) }
            if (!answered) { answered = true; done(how) }
            else if (how != "sent") tellFailed(app, who?.takeIf { it.isNotBlank() } ?: to, how)
        }
        heard = object : BroadcastReceiver() {
            override fun onReceive(c: Context, i: Intent) {
                // Each part reports for itself; one lost part does not mean none went.
                val part = i.getIntExtra("part", -1)
                if (part !in 0 until parts || part in went || part in lost) return
                if (resultCode == Activity.RESULT_OK) went.add(part) else lost.add(part)
                if (went.size + lost.size < parts) return
                finish(if (lost.isEmpty()) "sent" else if (went.isEmpty()) "failed" else "partial")
            }
        }
        try {
            if (Build.VERSION.SDK_INT >= 33) app.registerReceiver(heard, IntentFilter(action), Context.RECEIVER_NOT_EXPORTED)
            else @Suppress("UnspecifiedRegisterReceiverFlag") app.registerReceiver(heard, IntentFilter(action))
            val sms = if (Build.VERSION.SDK_INT >= 31) app.getSystemService(SmsManager::class.java)
                else @Suppress("DEPRECATION") SmsManager.getDefault()
            val pieces = sms.divideMessage(body)
            parts = pieces.size
            val told = ArrayList(pieces.indices.map {
                PendingIntent.getBroadcast(app, it, Intent(action).setPackage(app.packageName).putExtra("part", it),
                    PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_ONE_SHOT)
            })
            if (parts > 1) sms.sendMultipartTextMessage(to, null, pieces, told, null)
            else sms.sendTextMessage(to, null, body, told[0], null)
            // Nothing heard yet: not a failure (a second draft could send it twice), and not sent.
            main.postDelayed({ if (!answered) { answered = true; done("pending") } }, 8000)
            main.postDelayed({ if (!over) {
                // Some parts never reported: only a known loss is worth a notice.
                if (lost.isNotEmpty()) finish(if (went.isEmpty()) "unsure" else "partial") else { over = true; runCatching { app.unregisterReceiver(heard) } }
            } }, 30 * 60_000L)
        } catch (e: Exception) {
            finish("failed")
        }
    }
}
