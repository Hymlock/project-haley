package com.privateagent.private_agent

import android.app.AlarmManager
import android.app.KeyguardManager
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.media.session.MediaController
import android.media.session.MediaSession
import android.media.session.PlaybackState
import android.net.Uri
import android.os.Build
import android.os.SystemClock
import java.util.UUID

/** A silent alarm for one Android media session. Never dispatches a global media key. */
class HaleyMediaSleepTimer : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        val id = intent.data?.lastPathSegment ?: return
        val due = intent.getLongExtra("due", 0L)
        val prefs = prefs(context)
        if (!HaleyMediaSleepProof.ready(prefs.getString("id", null), id, due,
                SystemClock.elapsedRealtime())) return
        // Consume authority before issuing the action, so a duplicate delivery never pauses twice.
        if (!prefs.edit().remove("id").commit()) return
        val token = token(intent) ?: return
        val players = HaleyMediaChannel.sessions(context) ?: return
        val player = HaleyMediaSleepProof.exact(players, token, { it.sessionToken }, ::canPause)
        try {
            player?.transportControls?.pause()
        } catch (_: RuntimeException) {
            // The app can close or withdraw its controls between the read and the pause.
            // Do not send a global key or retry with another session.
        }
    }

    companion object {
        private fun prefs(c: Context) = c.getSharedPreferences("haley_media_sleep", Context.MODE_PRIVATE)
        private fun intent(c: Context, id: String) = Intent(c, HaleyMediaSleepTimer::class.java)
            .setData(Uri.Builder().scheme("haley-media-sleep").authority("timer").appendPath(id).build())
        @Suppress("DEPRECATION")
        private fun token(i: Intent): MediaSession.Token? =
            if (Build.VERSION.SDK_INT >= 33) i.getParcelableExtra("session", MediaSession.Token::class.java)
            else i.getParcelableExtra("session")

        private fun scheduled(c: Context, id: String): PendingIntent? =
            PendingIntent.getBroadcast(c, 0, intent(c, id), PendingIntent.FLAG_NO_CREATE or
                PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_ONE_SHOT)

        internal fun unlocked(c: Context): Boolean {
            val guard = c.getSystemService(KeyguardManager::class.java) ?: return false
            return !guard.isDeviceLocked && !guard.isKeyguardLocked
        }

        private fun playing(player: MediaController): Boolean = when (player.playbackState?.state) {
            PlaybackState.STATE_PLAYING, PlaybackState.STATE_BUFFERING, PlaybackState.STATE_CONNECTING -> true
            else -> false
        }

        private fun canPause(player: MediaController): Boolean =
            playing(player) && ((player.playbackState?.actions ?: 0L) and PlaybackState.ACTION_PAUSE != 0L)

        private fun status(code: String) = mapOf("status" to code)

        // Method channel handlers and the receiver run on the app's main thread in one process.
        internal fun schedule(c: Context, delay: Long, players: List<MediaController>?): Map<String, String> {
            if (!unlocked(c)) return status("LOCKED")
            if (delay !in 1000L..86_400_000L) return status("ERROR")
            if (players == null) return status("NEEDS_ACCESS")
            val active = players.filter(::playing)
            if (active.isEmpty()) return status("NO_PLAYER")
            val player = active.singleOrNull() ?: return status("MULTIPLE")
            if (!canPause(player)) return status("UNSUPPORTED")

            val alarms = c.getSystemService(AlarmManager::class.java) ?: return status("ERROR")
            if (Build.VERSION.SDK_INT >= 31 && !alarms.canScheduleExactAlarms()) return status("NEEDS_EXACT_ALARM")
            val store = prefs(c)
            val old = store.getString("id", null)
            val id = UUID.randomUUID().toString()
            val due = SystemClock.elapsedRealtime() + delay
            val pending = PendingIntent.getBroadcast(c, 0, intent(c, id)
                .putExtra("session", player.sessionToken).putExtra("due", due),
                PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_ONE_SHOT)
            try {
                alarms.setExactAndAllowWhileIdle(AlarmManager.ELAPSED_REALTIME_WAKEUP, due, pending)
            } catch (_: SecurityException) {
                pending.cancel()
                return status("NEEDS_EXACT_ALARM")
            }
            if (!store.edit().putString("id", id).commit()) {
                // SharedPreferences may change its in-memory state before a failed disk write.
                val restore = store.edit()
                if (old == null) restore.remove("id") else restore.putString("id", old)
                restore.commit()
                pending.cancel()
                return status("ERROR")
            }
            if (old != null) scheduled(c, old)?.let { alarms.cancel(it); it.cancel() }
            return mapOf("status" to "SCHEDULED", "app" to HaleyMediaChannel.label(c, player.packageName))
        }

        internal fun cancel(c: Context): Map<String, String> {
            if (!unlocked(c)) return status("LOCKED")
            val store = prefs(c)
            val id = store.getString("id", null) ?: return status("NONE")
            val pending = scheduled(c, id)
            if (!store.edit().remove("id").commit()) {
                store.edit().putString("id", id).commit()
                return status("ERROR")
            }
            if (pending == null) return status("NONE")
            c.getSystemService(AlarmManager::class.java)?.cancel(pending)
            pending.cancel()
            return status("CANCELED")
        }
    }
}
