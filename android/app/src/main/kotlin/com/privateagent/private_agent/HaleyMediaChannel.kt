package com.privateagent.private_agent

import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.media.MediaMetadata
import android.media.session.MediaController
import android.media.session.MediaSession
import android.media.session.MediaSessionManager
import android.media.session.PlaybackState
import android.os.Bundle
import android.os.SystemClock
import android.provider.MediaStore
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.util.UUID

/**
 * Media controls for whatever app is playing (Pandora, VLC, Spotify, ...), on channel haley/media.
 *
 * Reads and drives the apps' own media sessions through MediaSessionManager. Android allows that
 * only to an app whose notification listener is switched on, so this reuses the existing
 * "Haley message reader" (InboxNotificationListenerService) grant; no screen control needed.
 * Without that grant nothing is sent: a media key would go to whichever app played last, which
 * may not be the one meant. Only a named app's own session, or the one session that is playing,
 * is ever given an action. Deciding (which app, how long to wait, whether it worked) is done in
 * Dart (HaleyMediaControl), where it is tested against a pretend player; this file only reads
 * and sends.
 */
internal object HaleyMediaChannel {
    /** Works from any Context: Haley's screen and the engine without a screen both register it. */
    /** The card had asked a playing app to wait, and the owner then said pause. */
    @Volatile private var waited = false

    fun register(from: Context, messenger: BinaryMessenger) {
        val context = from.applicationContext
        MethodChannel(messenger, "haley/media").setMethodCallHandler { call, result ->
            try {
                // What the card asked to wait while it listens: a pause keeps it stopped, any
                // other player command or look gets it back first, so the phone is read as it is.
                val act = call.argument<String>("action") ?: ""
                when (call.method) {
                    "mediaKey", "control" ->
                        if (act == "pause" || act == "stop") waited = com.local.haley.agent.HaleyListenFocus.keepStopped(context) || waited
                        else { waited = false; com.local.haley.agent.HaleyListenFocus.giveBack(context, 450) }
                    // A look on the way to a pause: given back here, the player started again just as it
                    // was told to pause, and went on playing (emulator, Dec 13).
                    "state" -> if (call.argument<String>("for") == "pause") waited = com.local.haley.agent.HaleyListenFocus.keepStopped(context)
                        else com.local.haley.agent.HaleyListenFocus.giveBack(context, 450)
                    "button", "queue", "playQueueItem", "playFromSearch" -> com.local.haley.agent.HaleyListenFocus.giveBack(context, 450)
                }
                when (call.method) {
                    "setSleepTimer" -> {
                        // The wake card may have temporarily paused the player while listening.
                        // Return its focus first, just as for a read, never keep it stopped here.
                        if (!HaleyMediaSleepTimer.unlocked(context)) {
                            result.success(mapOf("status" to "LOCKED"))
                        } else {
                            com.local.haley.agent.HaleyListenFocus.giveBack(context, 450)
                            result.success(HaleyMediaSleepTimer.schedule(context,
                                (call.argument<Number>("ms"))?.toLong() ?: 0L, sessions(context)))
                        }
                    }
                    "cancelSleepTimer" -> result.success(HaleyMediaSleepTimer.cancel(context))
                    "state" -> result.success(state(context) + mapOf("waited" to (waited && call.argument<String>("for") == "pause")))
                    "control" -> result.success(
                        control(context, call.argument<String>("action") ?: "", call.argument<String>("package"),
                            (call.argument<Number>("ms"))?.toLong() ?: 0L))
                    "queue" -> result.success(queue(context, call.argument<String>("package")))
                    "playQueueItem" -> result.success(
                        playQueueItem(context, call.argument<String>("package"), (call.argument<Number>("id"))?.toLong() ?: -1L))
                    "appsNamed" -> result.success(appsNamed(context, call.argument<String>("package"), call.argument<String>("app") ?: ""))
                    "launch" -> result.success(launch(context, call.argument<String>("package"), call.argument<Boolean>("fresh") == true))
                    "volumeTarget" -> result.success(
                        context.getSystemService(android.media.AudioManager::class.java)?.let { defaultStream(it) })
                    "volume" -> result.success(volume(context, call.argument<String>("action") ?: "", call.argument<Number>("percent")?.toInt(), call.argument<String>("stream")))
                    // Waits a moment for the player: off the main thread.
                    "mediaKey" -> {
                        val action = call.argument<String>("action") ?: ""
                        val main = android.os.Handler(android.os.Looper.getMainLooper())
                        Thread {
                            val out = try { mediaKey(context, action) } catch (_: Exception) { mapOf("status" to "ERROR") }
                            main.post { result.success(out) }
                        }.start()
                    }
                    "button" -> result.success(button(context, call.argument<String>("name") ?: "", call.argument<Boolean>("on") != false))
                    "buttonState" -> result.success(buttonState(context, call.argument<String>("receipt") ?: ""))
                    "playFromSearch" -> result.success(
                        playFromSearch(context, call.argument<String>("package"), call.argument<String>("query") ?: "", call.argument<String>("focus")))
                    else -> result.notImplemented()
                }
            } catch (e: SecurityException) {
                result.success(mapOf("status" to "NEEDS_ACCESS"))
            }
        }
    }

    /**
     * One of the phone's volumes, from any engine, the wake card and the lock screen too (no
     * permission): raise or lower by a percent, set, mute, unmute or read. No [stream] is the call
     * while there is one, otherwise media. Returns the level Android reports afterwards, -1 when it
     * could not be read, -3 when Android wants Do Not Disturb access for it.
     */
    private fun defaultStream(audio: android.media.AudioManager): String =
        if (audio.mode == android.media.AudioManager.MODE_IN_CALL) "call" else "media"

    private fun volume(context: Context, action: String, percent: Int?, stream: String?): Int {
        val audio = context.getSystemService(android.media.AudioManager::class.java) ?: return -1
        val s = when (if (stream.isNullOrEmpty()) defaultStream(audio) else stream) {
            "media" -> android.media.AudioManager.STREAM_MUSIC
            "ring" -> android.media.AudioManager.STREAM_RING
            "notification" -> android.media.AudioManager.STREAM_NOTIFICATION
            "alarm" -> android.media.AudioManager.STREAM_ALARM
            "system" -> android.media.AudioManager.STREAM_SYSTEM
            "call" -> android.media.AudioManager.STREAM_VOICE_CALL
            else -> return -1
        }
        val max = audio.getStreamMaxVolume(s).coerceAtLeast(1)
        // Android 8 (API 26 and 27) clamps to the platform minimum on write.
        val min = if (android.os.Build.VERSION.SDK_INT >= 28) audio.getStreamMinVolume(s) else 0
        // At least one step of the phone's own, however few it has.
        fun steps(p: Int) = ((p.coerceIn(1, 100) * max + 50) / 100).coerceAtLeast(1)
        // A muted volume reads its old level: louder starts from silence, as it sounds.
        fun to(level: Int) {
            if (level > 0 && audio.isStreamMute(s)) audio.adjustStreamVolume(s, android.media.AudioManager.ADJUST_UNMUTE, 0)
            audio.setStreamVolume(s, level.coerceIn(min, max), 0)
        }
        val now = if (audio.isStreamMute(s)) 0 else audio.getStreamVolume(s)
        try {
            when (action) {
                "raise" -> to(now + steps(percent ?: 20))
                "lower" -> to(now - steps(percent ?: 20))
                "mute" -> audio.adjustStreamVolume(s, android.media.AudioManager.ADJUST_MUTE, 0)
                "unmute" -> {
                    audio.adjustStreamVolume(s, android.media.AudioManager.ADJUST_UNMUTE, 0)
                    // Turned down to nothing rather than muted: there is no level to come back to.
                    if (audio.getStreamVolume(s) == 0) to(steps(30))
                }
                "set" -> to(((percent ?: return -1).coerceIn(0, 100) * max + 50) / 100)
                "read" -> {}
                else -> return -1
            }
        } catch (_: SecurityException) {
            return -3
        }
        if (audio.isStreamMute(s)) return 0
        return (audio.getStreamVolume(s) * 100 + max / 2) / max
    }

    /** Without notification access: the media key Android sends to the player in use (no
     *  permission), then whether any sound plays. It cannot tell which app or track. */
    private fun mediaKey(context: Context, action: String): Map<String, Any> {
        val code = when (action) {
            "play" -> android.view.KeyEvent.KEYCODE_MEDIA_PLAY
            "pause" -> android.view.KeyEvent.KEYCODE_MEDIA_PAUSE
            "next" -> android.view.KeyEvent.KEYCODE_MEDIA_NEXT
            "previous" -> android.view.KeyEvent.KEYCODE_MEDIA_PREVIOUS
            else -> return mapOf("status" to "UNSUPPORTED")
        }
        val audio = context.getSystemService(android.media.AudioManager::class.java) ?: return mapOf("status" to "ERROR")
        val before = audio.isMusicActive || (action == "pause" && waited)
        waited = false
        audio.dispatchMediaKeyEvent(android.view.KeyEvent(android.view.KeyEvent.ACTION_DOWN, code))
        audio.dispatchMediaKeyEvent(android.view.KeyEvent(android.view.KeyEvent.ACTION_UP, code))
        Thread.sleep(1200)
        return mapOf("status" to "OK", "before" to before, "active" to audio.isMusicActive)
    }

    internal fun sessions(context: Context): List<MediaController>? {
        val msm = context.getSystemService(MediaSessionManager::class.java) ?: return null
        return try {
            msm.getActiveSessions(ComponentName(context, InboxNotificationListenerService::class.java))
        } catch (_: SecurityException) {
            null
        }
    }

    /** The session for [pkg] when given, else the one playing, else the most recent one. */
    private fun pick(list: List<MediaController>, pkg: String?): MediaController? {
        if (!pkg.isNullOrEmpty()) return list.firstOrNull { it.packageName == pkg }
        return list.firstOrNull { it.playbackState?.state == PlaybackState.STATE_PLAYING } ?: list.firstOrNull { !idle(it) }
    }

    /** Open with nothing in it, as Google's own search app always is: not a player in use. */
    private fun idle(c: MediaController): Boolean {
        val s = c.playbackState?.state
        return (s == null || s == PlaybackState.STATE_NONE || s == PlaybackState.STATE_ERROR) &&
            c.metadata?.description?.title.isNullOrEmpty()
    }

    private fun stateName(s: Int?): String = when (s) {
        PlaybackState.STATE_PLAYING -> "playing"
        PlaybackState.STATE_PAUSED -> "paused"
        PlaybackState.STATE_STOPPED, PlaybackState.STATE_NONE, null -> "stopped"
        PlaybackState.STATE_BUFFERING, PlaybackState.STATE_CONNECTING -> "buffering"
        PlaybackState.STATE_SKIPPING_TO_NEXT, PlaybackState.STATE_SKIPPING_TO_PREVIOUS,
        PlaybackState.STATE_SKIPPING_TO_QUEUE_ITEM -> "skipping"
        PlaybackState.STATE_ERROR -> "error"
        else -> "other"
    }

    internal fun label(context: Context, pkg: String): String = try {
        val pm = context.packageManager
        pm.getApplicationLabel(pm.getApplicationInfo(pkg, 0)).toString()
    } catch (_: Exception) {
        pkg
    }

    private fun describe(context: Context, c: MediaController): Map<String, Any?> {
        val m = c.metadata
        val p = c.playbackState
        var pos = p?.position ?: -1L
        if (p != null && p.state == PlaybackState.STATE_PLAYING && p.lastPositionUpdateTime > 0) {
            pos += ((SystemClock.elapsedRealtime() - p.lastPositionUpdateTime) * p.playbackSpeed).toLong()
        }
        return mapOf(
            "package" to c.packageName,
            "app" to label(context, c.packageName),
            "state" to stateName(p?.state),
            "idle" to idle(c),
            "title" to (m?.getString(MediaMetadata.METADATA_KEY_TITLE) ?: m?.getString(MediaMetadata.METADATA_KEY_DISPLAY_TITLE)),
            "artist" to (m?.getString(MediaMetadata.METADATA_KEY_ARTIST) ?: m?.getString(MediaMetadata.METADATA_KEY_ALBUM_ARTIST)),
            "album" to m?.getString(MediaMetadata.METADATA_KEY_ALBUM),
            "duration" to (m?.getLong(MediaMetadata.METADATA_KEY_DURATION) ?: -1L),
            "position" to pos,
            "actions" to (p?.actions ?: 0L),
        )
    }

    /** {status: OK|NEEDS_ACCESS, sessions: [...]} with the active one first. */
    @JvmStatic
    fun screenControls(context: Context, foreground: String): List<String> {
        val current = pick(sessions(context) ?: return emptyList(), null) ?: return emptyList()
        if (current.packageName != foreground) return emptyList()
        val state = current.playbackState ?: return emptyList()
        return buildList {
            fun has(action: Long) = state.actions and action != 0L
            if (state.state == PlaybackState.STATE_PLAYING && has(PlaybackState.ACTION_PAUSE)) add("pause")
            if (state.state == PlaybackState.STATE_PAUSED && has(PlaybackState.ACTION_PLAY)) add("resume")
            if (has(PlaybackState.ACTION_SKIP_TO_NEXT)) add("next")
            if (has(PlaybackState.ACTION_SKIP_TO_PREVIOUS)) add("previous")
            val audio = context.getSystemService(android.media.AudioManager::class.java)
            if (audio != null && !audio.isVolumeFixed && audio.getStreamVolume(android.media.AudioManager.STREAM_MUSIC) > 0) add("volume")
        }
    }

    private fun state(context: Context): Map<String, Any?> {
        val list = sessions(context) ?: return mapOf("status" to "NEEDS_ACCESS", "sessions" to emptyList<Any>())
        val first = pick(list, null)
        val ordered = listOfNotNull(first) + list.filter { it !== first }
        return mapOf("status" to "OK", "sessions" to ordered.map { describe(context, it) })
    }

    /**
     * Sends one transport action. Returns {status, package}: OK (sent to a session; the Dart side
     * confirms by reading the state again), NO_SESSION, UNSUPPORTED, KEY_SENT (no access: a media key
     * went to the last player, unconfirmed), NEEDS_ACCESS or BAD_REQUEST.
     */
    private fun control(context: Context, action: String, pkg: String?, ms: Long): Map<String, Any?> {
        val list = sessions(context)
        if (list == null) return mapOf("status" to "NEEDS_ACCESS")
        if (!pkg.isNullOrEmpty() && list.count { it.packageName == pkg } > 1) return mapOf("status" to "AMBIGUOUS")
        val c = pick(list, pkg) ?: return mapOf("status" to "NO_SESSION")
        val t = c.transportControls
        val actions = c.playbackState?.actions ?: 0L
        fun can(flag: Long) = actions == 0L || actions and flag != 0L
        val ok = try { when (action) {
            "play" -> can(PlaybackState.ACTION_PLAY or PlaybackState.ACTION_PLAY_PAUSE).also { if (it) t.play() }
            "pause" -> { t.pause(); true }
            "toggle" -> { if (c.playbackState?.state == PlaybackState.STATE_PLAYING) t.pause() else t.play(); true }
            "stop" -> { t.stop(); true }
            "next" -> can(PlaybackState.ACTION_SKIP_TO_NEXT).also { if (it) t.skipToNext() }
            "previous" -> can(PlaybackState.ACTION_SKIP_TO_PREVIOUS).also { if (it) t.skipToPrevious() }
            "replay" -> can(PlaybackState.ACTION_SEEK_TO).also { if (it) t.seekTo(0) }
            "seek_by" -> can(PlaybackState.ACTION_SEEK_TO).also {
                if (it) {
                    val now = (describe(context, c)["position"] as Long).coerceAtLeast(0L)
                    val dur = c.metadata?.getLong(MediaMetadata.METADATA_KEY_DURATION) ?: 0L
                    var to = (now + ms).coerceAtLeast(0L)
                    if (dur > 0) to = to.coerceAtMost((dur - 1000L).coerceAtLeast(0L))
                    t.seekTo(to)
                }
            }
            "seek_to" -> can(PlaybackState.ACTION_SEEK_TO).also { if (it) t.seekTo(ms.coerceAtLeast(0L)) }
            else -> return mapOf("status" to "BAD_REQUEST")
        } } catch (_: RuntimeException) {
            // A session that died between listing and sending: the outcome is not known.
            return mapOf("status" to "UNKNOWN", "package" to c.packageName)
        }
        return mapOf("status" to if (ok) "OK" else "UNSUPPORTED", "package" to c.packageName)
    }

    private val buttons = mapOf(
        "shuffle" to Regex("shuffle", RegexOption.IGNORE_CASE),
        "repeat" to Regex("repeat|loop", RegexOption.IGNORE_CASE),
        "repeat_one" to Regex("repeat|loop", RegexOption.IGNORE_CASE),
        "repeat_all" to Regex("repeat|loop", RegexOption.IGNORE_CASE),
        "like" to Regex("(?<!dis)like|thumbs?[ _]?up|favou?rite|heart|\\blove", RegexOption.IGNORE_CASE),
        "dislike" to Regex("dislike|thumbs?[ _]?down", RegexOption.IGNORE_CASE),
    )

    private data class ButtonReceipt(
        val token: MediaSession.Token, val name: String, val on: Boolean, val until: Long
    )
    private val buttonReceipts = LinkedHashMap<String, ButtonReceipt>()

    private fun modeOn(controller: MediaController, name: String, on: Boolean): Boolean {
        val labels = controller.playbackState?.customActions.orEmpty().map { it.name.toString() }
        fun explicit(wanted: Boolean) = labels.any {
            HaleyMediaButtonProof.decide(name, wanted, it) == HaleyMediaButtonProof.Decision.ALREADY
        }
        return explicit(on) && !explicit(!on)
    }

    private fun buttonState(context: Context, receipt: String): Map<String, Any?> {
        val check = buttonReceipts[receipt] ?: return mapOf("status" to "UNKNOWN")
        if (SystemClock.elapsedRealtime() > check.until) {
            buttonReceipts.remove(receipt)
            return mapOf("status" to "UNKNOWN")
        }
        val controller = sessions(context)?.singleOrNull { it.sessionToken == check.token }
        if (controller == null) {
            buttonReceipts.remove(receipt)
            return mapOf("status" to "PLAYER_CHANGED")
        }
        if (!modeOn(controller, check.name, check.on)) return mapOf("status" to "UNKNOWN")
        buttonReceipts.remove(receipt)
        return mapOf("status" to "VERIFIED")
    }

    /**
     * A button of the player's own (shuffle, repeat, like, dislike), which Android lets others press
     * but not read. Its label is returned: many players name what the press will do ("Turn off
     * shuffle", "Unlike"), and [on] then leaves one alone that is already as asked.
     */
    private fun button(context: Context, name: String, on: Boolean): Map<String, Any?> {
        var ambiguous = false
        fun onlyPlayer(list: List<MediaController>): MediaController? {
            val playing = list.filter { it.playbackState?.state == PlaybackState.STATE_PLAYING }
            val chosen = playing.ifEmpty { list.filterNot { idle(it) } }
            ambiguous = chosen.size > 1
            return chosen.singleOrNull()
        }
        val c = onlyPlayer(sessions(context) ?: return mapOf("status" to "NEEDS_ACCESS"))
            ?: return mapOf("status" to if (ambiguous) "AMBIGUOUS_PLAYER" else "NO_SESSION")
        val app = label(context, c.packageName)
        val look = buttons[name] ?: return mapOf("status" to "BAD_REQUEST")
        fun matches(controller: MediaController) =
            controller.playbackState?.customActions?.filter { look.containsMatchIn("${it.name}") || look.containsMatchIn(it.action) }.orEmpty()
        val options = matches(c)
        if (options.isEmpty()) return mapOf("status" to "UNSUPPORTED", "app" to app)
        val b = if (name.startsWith("repeat") || name == "shuffle") {
            val commands = options.filter {
                HaleyMediaButtonProof.decide(name, on, "${it.name}") == HaleyMediaButtonProof.Decision.ASK
            }
            if (modeOn(c, name, on)) return mapOf("status" to "ALREADY", "app" to app)
            commands.singleOrNull() ?: return mapOf("status" to "MODE_UNKNOWN", "app" to app)
        } else {
            val choice = options.singleOrNull() ?: return mapOf("status" to "MODE_UNKNOWN", "app" to app)
            val undoes = Regex("\\b(?:off|disable|stop|unlike|remove|undo|unfavou?rite)\\b", RegexOption.IGNORE_CASE).containsMatchIn("${choice.name}")
            val does = Regex("\\b(?:on|enable|start|add)\\b", RegexOption.IGNORE_CASE).containsMatchIn("${choice.name}")
            if (if (on) undoes else does) return mapOf("status" to "ALREADY", "app" to app)
            choice
        }
        val current = onlyPlayer(sessions(context) ?: return mapOf("status" to "NEEDS_ACCESS"))
        if (current == null || current.sessionToken != c.sessionToken)
            return mapOf("status" to "PLAYER_CHANGED", "app" to app)
        val action = matches(current).singleOrNull { it.action == b.action && it.name.toString() == b.name.toString() }
            ?: return mapOf("status" to "PLAYER_CHANGED", "app" to app)
        try { current.transportControls.sendCustomAction(action, null) } catch (_: RuntimeException) {
            return mapOf("status" to "UNKNOWN", "app" to app)
        }
        if (name.startsWith("repeat") || name == "shuffle") {
            val now = SystemClock.elapsedRealtime()
            buttonReceipts.entries.removeAll { it.value.until < now }
            if (buttonReceipts.size >= 8) buttonReceipts.remove(buttonReceipts.keys.first())
            val receipt = UUID.randomUUID().toString()
            buttonReceipts[receipt] = ButtonReceipt(current.sessionToken, name, on, now + 3000)
            return mapOf("status" to "OK", "app" to app, "label" to "${action.name}", "receipt" to receipt)
        }
        return mapOf("status" to "OK", "app" to app, "label" to "${action.name}")
    }

    /** The playing queue (VLC playlists, albums), for "play track 5" or "play <title>". */
    private fun queue(context: Context, pkg: String?): Map<String, Any?> {
        val list = sessions(context) ?: return mapOf("status" to "NEEDS_ACCESS")
        val c = pick(list, pkg) ?: return mapOf("status" to "NO_SESSION")
        val items = c.queue?.map { mapOf("id" to it.queueId, "title" to it.description.title?.toString()) } ?: emptyList()
        return mapOf("status" to "OK", "package" to c.packageName, "items" to items)
    }

    private fun playQueueItem(context: Context, pkg: String?, id: Long): Map<String, Any?> {
        val list = sessions(context) ?: return mapOf("status" to "NEEDS_ACCESS")
        val c = pick(list, pkg) ?: return mapOf("status" to "NO_SESSION")
        if (id < 0) return mapOf("status" to "BAD_REQUEST")
        c.transportControls.skipToQueueItem(id)
        return mapOf("status" to "OK", "package" to c.packageName)
    }

    /**
     * "Play <query>" inside an app: the app's own search when its session offers it (Pandora
     * stations, VLC's library), else Android's MEDIA_PLAY_FROM_SEARCH intent aimed at that app.
     * Returns OK (session), LAUNCHED (intent started), NO_APP or UNSUPPORTED.
     */
    private fun playFromSearch(activity: Context, pkg: String?, query: String, focus: String?): Map<String, Any?> {
        // Android reads an empty query as "play anything": never sent.
        if (query.isBlank()) return mapOf("status" to "BAD_REQUEST")
        val extras = Bundle().apply {
            putString(MediaStore.EXTRA_MEDIA_FOCUS, when (focus) {
                "genre" -> "vnd.android.cursor.item/genre"
                "playlist" -> "vnd.android.cursor.item/playlist"
                else -> "vnd.android.cursor.item/*"
            })
            if (focus == "genre") putString("android.intent.extra.genre", query)
            if (focus == "playlist") putString("android.intent.extra.playlist", query)
        }
        val list = sessions(activity.applicationContext)
        val c = list?.let { pick(it, pkg) }
        if (c != null && (pkg == null || c.packageName == pkg)) {
            val actions = c.playbackState?.actions ?: 0L
            if (actions == 0L || actions and PlaybackState.ACTION_PLAY_FROM_SEARCH != 0L) {
                c.transportControls.playFromSearch(query, extras)
                return mapOf("status" to "OK", "package" to c.packageName)
            }
        }
        if (pkg.isNullOrEmpty()) return mapOf("status" to "UNSUPPORTED")
        val intent = Intent(MediaStore.INTENT_ACTION_MEDIA_PLAY_FROM_SEARCH).apply {
            setPackage(pkg)
            putExtra(android.app.SearchManager.QUERY, query)
            putExtras(extras)
            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        }
        if (intent.resolveActivity(activity.packageManager) == null) {
            return mapOf("status" to if (isInstalled(activity, pkg)) "UNSUPPORTED" else "NO_APP")
        }
        return try {
            activity.startActivity(intent)
            mapOf("status" to "LAUNCHED", "package" to pkg)
        } catch (_: Exception) {
            mapOf("status" to "UNSUPPORTED")
        }
    }

    /**
     * The installed apps a spoken name could mean, by launcher label: {apps: [{package, label}]}.
     * A known package that is installed is the only answer. Otherwise every app whose label is
     * exactly the name; only when there is none, every app whose label starts with it. The
     * caller asks when there is more than one.
     */
    private fun appsNamed(context: Context, pkgGiven: String?, spoken: String): Map<String, Any?> {
        if (!pkgGiven.isNullOrEmpty() && isInstalled(context, pkgGiven)) {
            return mapOf("apps" to listOf(mapOf("package" to pkgGiven, "label" to label(context, pkgGiven))))
        }
        val want = spoken.trim().lowercase()
        if (want.isEmpty()) return mapOf("apps" to emptyList<Any>())
        val pm = context.packageManager
        val exact = LinkedHashMap<String, String>()
        val starts = LinkedHashMap<String, String>()
        for (info in pm.queryIntentActivities(Intent(Intent.ACTION_MAIN).addCategory(Intent.CATEGORY_LAUNCHER), 0)) {
            val shown = info.loadLabel(pm).toString().trim()
            val label = shown.lowercase()
            if (label == want) exact[info.activityInfo.packageName] = shown
            else if (label.startsWith("$want ") || label.startsWith("$want:")) starts[info.activityInfo.packageName] = shown
        }
        val found = if (exact.isNotEmpty()) exact else starts
        return mapOf("apps" to found.map { mapOf("package" to it.key, "label" to it.value) })
    }

    /**
     * Brings [pkg] to the front by its own launch intent: OK, NOT_INSTALLED or LAUNCH_FAILED.
     * [fresh]: on its first page, the pages opened above it closed; the app itself is not restarted.
     */
    private fun launch(activity: Context, pkg: String?, fresh: Boolean = false): Map<String, Any?> {
        if (pkg.isNullOrEmpty() || !isInstalled(activity, pkg)) return mapOf("status" to "NOT_INSTALLED")
        val intent = activity.packageManager.getLaunchIntentForPackage(pkg) ?: return mapOf("status" to "LAUNCH_FAILED")
        return try {
            activity.startActivity(intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or (if (fresh) Intent.FLAG_ACTIVITY_CLEAR_TOP else 0)))
            mapOf("status" to "OK", "package" to pkg)
        } catch (_: Exception) {
            mapOf("status" to "LAUNCH_FAILED")
        }
    }

    private fun isInstalled(context: Context, pkg: String): Boolean = try {
        context.packageManager.getApplicationInfo(pkg, 0); true
    } catch (_: Exception) {
        false
    }
}
