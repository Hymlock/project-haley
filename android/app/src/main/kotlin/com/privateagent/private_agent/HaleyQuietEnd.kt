package com.privateagent.private_agent

import android.app.AlarmManager
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.media.AudioManager
import android.os.Build

/**
 * The end of "do not disturb until 7 AM". The end is kept on the phone, so a restart does not lose
 * it, and any later sound mode asked for through Haley replaces it. At its time the mode is ended
 * only when it is still the one Haley set.
 */
class HaleyQuietEnd : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        val kept = prefs(context)
        val at = kept.getLong("at", 0)
        if (at == 0L) return
        // After a restart the time may still be ahead.
        if (System.currentTimeMillis() < at) { arm(context, at); return }
        val mode = kept.getString("mode", "") ?: ""
        val before = kept.getInt("before", AudioManager.RINGER_MODE_NORMAL)
        kept.edit().clear().apply()
        if (HaleyPhoneCommands.ringer(context, "read") != "is_$mode") return
        if (mode == "dnd_on") { HaleyPhoneCommands.ringer(context, "dnd_off"); return }
        try {
            context.getSystemService(AudioManager::class.java)?.ringerMode = before
        } catch (_: SecurityException) {
            // Do Not Disturb access was taken away since: the mode is the owner's to change.
        }
    }

    companion object {
        private fun prefs(context: Context) = context.getSharedPreferences("haley_quiet_end", Context.MODE_PRIVATE)

        private fun pending(context: Context): PendingIntent = PendingIntent.getBroadcast(context, 7290,
            Intent(context, HaleyQuietEnd::class.java), PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)

        private fun arm(context: Context, at: Long): Boolean {
            val alarms = context.getSystemService(AlarmManager::class.java) ?: return false
            return try {
                if (Build.VERSION.SDK_INT >= 31 && !alarms.canScheduleExactAlarms()) {
                    alarms.setAndAllowWhileIdle(AlarmManager.RTC_WAKEUP, at, pending(context))
                } else {
                    alarms.setExactAndAllowWhileIdle(AlarmManager.RTC_WAKEUP, at, pending(context))
                }
                true
            } catch (_: SecurityException) {
                false
            }
        }

        /** The sound mode, with its end when [until] is given: then OK_UNTIL when the end is set too. */
        fun ringer(from: Context, mode: String, until: Long?): String {
            if (mode == "read") return HaleyPhoneCommands.ringer(from, mode)
            val context = from.applicationContext
            val audio = context.getSystemService(AudioManager::class.java)
            val kept = prefs(context)
            // Asked again with another end: what it goes back to is still what it was at first.
            val before = if (kept.getLong("at", 0) != 0L && kept.getString("mode", "") == mode) kept.getInt("before", AudioManager.RINGER_MODE_NORMAL)
                else audio?.ringerMode ?: AudioManager.RINGER_MODE_NORMAL
            val said = HaleyPhoneCommands.ringer(from, mode)
            if (said != "OK") return said
            kept.edit().clear().commit()
            context.getSystemService(AlarmManager::class.java)?.cancel(pending(context))
            if (until == null || until <= System.currentTimeMillis()) return said
            val back = if (mode != "dnd_on" && before == audio?.ringerMode) AudioManager.RINGER_MODE_NORMAL else before
            kept.edit().putLong("at", until).putString("mode", mode).putInt("before", back).commit()
            if (arm(context, until)) return "OK_UNTIL"
            kept.edit().clear().commit()
            return said
        }
    }
}
