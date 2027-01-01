package com.privateagent.private_agent

import android.app.AlarmManager
import android.app.Notification
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Handler
import android.os.Looper
import android.provider.AlarmClock
import android.service.notification.StatusBarNotification
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel

/**
 * Shared Clock launch for foreground and Home. With two Clock apps and no Android default,
 * Android would put up its "Complete action using" chooser, which a voice request can never
 * answer (owner's phone, Dec 10: "set a timer" from Home ended on the chooser and no timer was
 * set). Haley keeps to one Clock app, the owner's (owner, Dec 12: "You should be using the clock
 * that I use regularly. It has my alarms already set in it"): the one they named, Android's default,
 * the one holding their alarms, the only one that may ring, the one they open most. Only when none
 * of that tells does she ask, once ("clockChoice").
 */
internal object HaleyClockCommands {
    fun register(context: Context, messenger: BinaryMessenger) {
        MethodChannel(messenger, "haley/clock_commands").setMethodCallHandler { call, result ->
            val intent = when (call.method) {
                "setAlarm" -> {
                    val hour = call.argument<Int>(AlarmClock.EXTRA_HOUR)
                    val minute = call.argument<Int>(AlarmClock.EXTRA_MINUTES)
                    if (hour == null || hour !in 0..23 || minute == null || minute !in 0..59) {
                        result.success("unavailable")
                        return@setMethodCallHandler
                    }
                    Intent(AlarmClock.ACTION_SET_ALARM)
                        .putExtra(AlarmClock.EXTRA_HOUR, hour)
                        .putExtra(AlarmClock.EXTRA_MINUTES, minute)
                        .putExtra(AlarmClock.EXTRA_SKIP_UI, true)
                        .putExtra(AlarmClock.EXTRA_MESSAGE, call.argument<String>(AlarmClock.EXTRA_MESSAGE))
                        .apply {
                            call.argument<List<Int>>(AlarmClock.EXTRA_DAYS)?.takeIf { it.isNotEmpty() }
                                ?.let { putIntegerArrayListExtra(AlarmClock.EXTRA_DAYS, ArrayList(it)) }
                        }
                }
                // What Android itself will ring next, whichever app set it: at = 0 when nothing is set.
                "nextAlarm" -> {
                    val manager = context.getSystemService(Context.ALARM_SERVICE) as? AlarmManager
                    if (manager == null) {
                        result.success(null)
                    } else {
                        val next = manager.nextAlarmClock
                        result.success(mapOf("at" to (next?.triggerTime ?: 0L),
                            "mine" to (next?.showIntent?.creatorPackage == context.packageName)))
                    }
                    return@setMethodCallHandler
                }
                "timerNote" -> {
                    timerNote(context, call.argument<String>("want") ?: "look", call.argument<String>("label")) { result.success(it) }
                    return@setMethodCallHandler
                }
                // Several Clock apps and nothing to tell whose is the owner's: they are asked once.
                "clockChoice" -> {
                    val again = call.arguments == true
                    result.success(if (!again && home(context).second) null else clocks(context).map { mapOf("package" to it, "label" to name(context, it)) })
                    return@setMethodCallHandler
                }
                "clockUse" -> {
                    val before = prefs(context).getString("chosen", null)
                    val pkg = call.arguments as? String
                    prefs(context).edit().apply { if (pkg == null) remove("chosen") else putString("chosen", pkg) }.apply()
                    result.success(before)
                    return@setMethodCallHandler
                }
                "alarmSwitch" -> {
                    HaleyClockRows.set(home(context).first, call.argument<Boolean>("on") == true,
                        call.argument<Int>("hour"), call.argument<Int>("minute"), call.argument<String>("label"), call.argument<String>("words")) { result.success(it) }
                    return@setMethodCallHandler
                }
                // The Clock app every other clock request (timers, dismiss, snooze) is sent to.
                "clockPackage" -> {
                    val action = call.arguments as? String ?: AlarmClock.ACTION_SET_ALARM
                    result.success(pick(context, Intent(action))?.packageName)
                    return@setMethodCallHandler
                }
                else -> {
                    result.notImplemented()
                    return@setMethodCallHandler
                }
            }
            result.success(launch(context, intent))
        }
    }

    private val RESET = Regex("^(reset|delete|cancel|stop|dismiss|remove|end)\\b", RegexOption.IGNORE_CASE)
    private val PAUSE = Regex("^pause\\b", RegexOption.IGNORE_CASE)
    private val RESUME = Regex("^(resume|start|continue)\\b", RegexOption.IGNORE_CASE)
    private val NOT_TIMER = Regex("^(lap|share|snooze)\\b", RegexOption.IGNORE_CASE)
    private val SEVERAL = Regex("\\b([2-9]|\\d\\d) timers\\b", RegexOption.IGNORE_CASE)

    /** The Clock app's timer notifications; its stopwatch and alarms have their own and are left alone. Null without access. */
    private fun timerNotes(context: Context, expectedPackage: String? = null): List<StatusBarNotification>? {
        if (!com.local.haley.agent.HaleyNotificationGrant.granted(context)) return null
        val reader = InboxNotificationListenerService.instance ?: return null
        val clock = pick(context, Intent(AlarmClock.ACTION_SET_TIMER))?.packageName
            ?: return if (expectedPackage == null) emptyList() else null
        if (expectedPackage != null && clock != expectedPackage) return null
        val all = runCatching { reader.activeNotifications }.getOrNull() ?: return null
        return all.filter { note ->
            val channel = note.notification.channelId.orEmpty()
            note.packageName == clock && note.notification.flags and Notification.FLAG_GROUP_SUMMARY == 0 &&
                !channel.contains("stopwatch", true) && !channel.contains("alarm", true) &&
                note.notification.actions.orEmpty().let { a -> a.isNotEmpty() && a.none { NOT_TIMER.containsMatchIn(it.title?.toString().orEmpty().trim()) } }
        }
    }

    private fun words(note: StatusBarNotification): String = note.notification.extras.let {
        listOf(Notification.EXTRA_TITLE, Notification.EXTRA_TEXT, Notification.EXTRA_SUB_TEXT)
            .joinToString(" ") { key -> it.getCharSequence(key)?.toString().orEmpty() }
    }

    private fun exactLabel(note: StatusBarNotification, label: String): Boolean {
        fun comparable(raw: String) = raw.trim().replaceFirst(Regex("^(the|my|a|an)\\s+", RegexOption.IGNORE_CASE), "")
        val wanted = comparable(label)
        if (wanted.isEmpty()) return false
        return listOf(Notification.EXTRA_TITLE, Notification.EXTRA_TEXT, Notification.EXTRA_SUB_TEXT).any { key ->
            val field = note.notification.extras.getCharSequence(key)?.toString()?.trim().orEmpty()
            comparable(field).equals(wanted, true) ||
                (field.startsWith("Timer:", true) && comparable(field.substringAfter(':')).equals(wanted, true))
        }
    }

    /**
     * Whether "cancel" below could stop [note]: the same rule as [press] and the cancel branch.
     * With any Reset button there must be exactly one; with none, exactly one Pause (then Reset).
     */
    private fun cancellable(note: StatusBarNotification): Boolean {
        val resets = count(note, RESET)
        return if (resets > 0) resets == 1 else count(note, PAUSE) == 1
    }

    /** The buttons of [note] that can be pressed: one list for [cancellable], [press] and the cancel path. */
    private fun live(note: StatusBarNotification?) = note?.notification?.actions.orEmpty().filter { it.actionIntent != null }
    private fun count(note: StatusBarNotification?, button: Regex) =
        live(note).count { button.containsMatchIn(it.title?.toString().orEmpty().trim()) }

    private fun press(note: StatusBarNotification, button: Regex): Boolean {
        val action = live(note).singleOrNull { button.containsMatchIn(it.title?.toString().orEmpty().trim()) } ?: return false
        return runCatching { action.actionIntent.send(); true }.getOrDefault(false)
    }

    /**
     * Android has no request to stop or pause a countdown, so the button on the Clock app's own
     * notification is pressed, the way the owner would. Only one timer that is certain: with a
     * [label] the notice must show it, and a notice that stands for several timers is never pressed.
     * "done" only after the notice shows it happened.
     */
    private fun timerNote(context: Context, want: String, label: String?, answer: (String) -> Unit) {
        val notes = timerNotes(context) ?: return answer("off")
        if (want == "look") {
            // "stuck": a timer is there, but none of its buttons is one Haley knows.
            val usable = notes.any(::cancellable)
            return answer(if (notes.isEmpty()) "none" else if (usable) "here" else "stuck")
        }
        if (label != null && label.isBlank()) return answer("several")
        fun matches(note: StatusBarNotification) = label == null || exactLabel(note, label)
        if (want == "find") {
            // "here": exactly one notice shows this label, for one timer, with a button Haley knows.
            val mine = notes.filter(::matches).singleOrNull()?.takeIf { !SEVERAL.containsMatchIn(words(it)) }
            return answer(if (label != null && mine != null && cancellable(mine)) "here" else "none")
        }
        val fit = notes.filter(::matches)
        if (fit.isEmpty()) return answer("none")
        if (fit.size > 1 || SEVERAL.containsMatchIn(words(fit.single()))) return answer("several")
        val key = fit.single().key
        val clock = fit.single().packageName
        fun current(rows: List<StatusBarNotification>) =
            rows.filter(::matches).singleOrNull()?.takeIf { it.key == key && !SEVERAL.containsMatchIn(words(it)) }
        fun now() = timerNotes(context, clock)?.let(::current)
        fun gone() = timerNotes(context, clock)?.none { it.key == key } == true
        // Exactly one pressable button of that kind: what [press] needs to succeed.
        fun has(note: StatusBarNotification?, button: Regex) = count(note, button) == 1
        val main = Handler(Looper.getMainLooper())
        fun wait(tries: Int, done: () -> Boolean, then: (Boolean) -> Unit) {
            if (done()) then(true) else if (tries == 0) then(false)
            else main.postDelayed({ wait(tries - 1, done, then) }, 200)
        }
        fun reset() {
            val note = now() ?: return answer("failed")
            if (!press(note, RESET)) return answer("failed")
            wait(25, ::gone) { answer(if (it) "done" else "failed") }
        }
        val ready = now() ?: return answer("failed")
        when (want) {
            "pause" -> if (!press(ready, PAUSE)) answer("failed")
                else wait(25, { has(now(), RESUME) }) { answer(if (it) "done" else "failed") }
            "resume" -> if (!press(ready, RESUME)) answer("failed")
                else wait(25, { has(now(), PAUSE) }) { answer(if (it) "done" else "failed") }
            "cancel" -> when {
                !cancellable(ready) -> answer("failed") // the same rule find used: never guess a button
                has(ready, RESET) -> reset()
                // Clock offers Reset only on a paused timer.
                press(ready, PAUSE) -> wait(25, { has(now(), RESET) }) { if (it) reset() else answer("failed") }
                else -> answer("failed")
            }
            else -> answer("failed")
        }
    }

    @Suppress("DEPRECATION") // Also covers Android API < 33.
    private fun pick(context: Context, intent: Intent): ComponentName? {
        val pm = context.packageManager
        val infos = pm.queryIntentActivities(intent, PackageManager.MATCH_DEFAULT_ONLY).mapNotNull { it.activityInfo }
        // A request the owner's Clock does not know goes nowhere: another Clock has other alarms and timers.
        val home = home(context).first
        return infos.firstOrNull { it.packageName == home }?.let { ComponentName(it.packageName, it.name) }
    }

    private fun prefs(context: Context) = context.getSharedPreferences("haley_clock", Context.MODE_PRIVATE)

    /** The apps that set alarms. */
    @Suppress("DEPRECATION")
    private fun clocks(context: Context): List<String> = context.packageManager
        .queryIntentActivities(Intent(AlarmClock.ACTION_SET_ALARM), PackageManager.MATCH_DEFAULT_ONLY)
        .mapNotNull { it.activityInfo?.packageName }.distinct()

    /** Two apps called "Clock" are told apart by who made them. */
    private fun name(context: Context, pkg: String): String {
        val pm = context.packageManager
        val info = runCatching { pm.getApplicationInfo(pkg, 0) }.getOrNull() ?: return pkg
        val label = pm.getApplicationLabel(info).toString()
        return when {
            label.contains(' ') -> label
            pkg.startsWith("com.google.") -> "Google's $label"
            info.flags and android.content.pm.ApplicationInfo.FLAG_SYSTEM != 0 -> "Phone's own $label"
            else -> label
        }
    }

    /** The owner's Clock app, and whether that is sure. */
    @Suppress("DEPRECATION")
    private fun home(context: Context): Pair<String?, Boolean> {
        val all = clocks(context)
        if (all.size < 2) return all.firstOrNull() to true
        val prefs = prefs(context)
        prefs.getString("chosen", null)?.takeIf { it in all }?.let { return it to true }
        // Android's own default: the owner chose "Always".
        context.packageManager.resolveActivity(Intent(AlarmClock.ACTION_SET_ALARM), PackageManager.MATCH_DEFAULT_ONLY)
            ?.activityInfo?.packageName?.takeIf { it in all }?.let { return it to true }
        // No default: the one the phone's maker put on it (owner, Dec 30), the same one "open clock" opens.
        com.local.haley.agent.HaleyVoiceApps.phonesOwn(context, Intent(AlarmClock.ACTION_SET_ALARM), true)
            ?.takeIf { it in all }?.let { return it to true }
        // The one whose alarm rings next holds their alarms; kept for when none is set.
        val holder = runCatching { (context.getSystemService(Context.ALARM_SERVICE) as AlarmManager)
            .nextAlarmClock?.showIntent?.creatorPackage }.getOrNull()
        if (holder != null && holder in all) {
            if (prefs.getString("held", null) != holder) prefs.edit().putString("held", holder).apply()
            return holder to true
        }
        prefs.getString("held", null)?.takeIf { it in all }?.let { return it to true }
        // One that may not show a notice cannot ring properly (owner's phone, Dec 12: Google Clock).
        val may = if (android.os.Build.VERSION.SDK_INT < 33) all else all.filter {
            context.packageManager.checkPermission(android.Manifest.permission.POST_NOTIFICATIONS, it) == PackageManager.PERMISSION_GRANTED ||
                runCatching { context.packageManager.getApplicationInfo(it, 0).uid < 10_000 }.getOrDefault(false)
        }
        if (may.size == 1) return may.single() to true
        val left = may.ifEmpty { all }
        val used = runCatching {
            val now = System.currentTimeMillis()
            val stats = (context.getSystemService(Context.USAGE_STATS_SERVICE) as android.app.usage.UsageStatsManager)
                .queryAndAggregateUsageStats(now - 30L * 86_400_000, now)
            left.associateWith { stats[it]?.totalTimeInForeground ?: 0L }.maxByOrNull { it.value }?.takeIf { it.value > 0 }?.key
        }.getOrNull()
        if (used != null) return used to true
        return left.first() to false
    }

    private fun launch(context: Context, intent: Intent): String = try {
        val target = pick(context, intent)
        if (target == null) {
            "unavailable"
        } else {
            intent.component = target
            context.startActivity(intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
            "handedOff"
        }
    } catch (_: RuntimeException) {
        "unavailable"
    }
}
