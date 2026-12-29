package com.privateagent.private_agent

import com.local.haley.agent.HaleyAlarmProof
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.view.accessibility.AccessibilityNodeInfo
import com.local.haley.agent.HaleyCardCover
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit

/**
 * Some Clock apps answer "turn off the 5:30 alarm" by only showing their list (owner's phone,
 * Dec 12). Then the switch beside that alarm is pressed, the way the owner would, and looked at
 * again: what she says happened is what the switch shows.
 */
internal object HaleyClockRows {
    private val main = Handler(Looper.getMainLooper())
    private val TIME = Regex("\\b(\\d{1,2})[:.](\\d{2})\\b(?:\\s*([AaPp])\\.?\\s?[Mm]\\b)?")

    private val ALARMS = Regex("alarms?", RegexOption.IGNORE_CASE)

    /** Ends the card's last step aside, so it takes touches again at once. Main thread. */
    private var back: Runnable? = null

    private class Row(val hour: Int, val minute: Int, val words: String, val on: Boolean, val button: AccessibilityNodeInfo) {
        fun same(o: Row) = hour == o.hour && minute == o.minute && words == o.words
    }

    /** The one time in a row's words and the rest of them; null when it names none, or several. */
    private fun time(words: String): Triple<Int, Int, String>? {
        val m = TIME.findAll(words).toList().singleOrNull() ?: return null
        val h = m.groupValues[1].toInt()
        val minute = m.groupValues[2].toInt()
        val half = m.groupValues[3].lowercase()
        if (minute > 59 || h > 23 || (half.isNotEmpty() && h !in 1..12)) return null
        val hour = if (half.isEmpty()) h else h % 12 + (if (half == "p") 12 else 0)
        return Triple(hour, minute, words.removeRange(m.range).replace(Regex("\\s+"), " ").trim())
    }

    /**
     * Switches the alarm at [hour]:[minute], the one named [label], or with neither every alarm, [on] or off.
     * [words], what its row said before, tells two at one time apart.
     * state: "quiet" (the app showed nothing: it did it itself), "done", "already", "missing",
     * "shown" (its switch says so, Android could not confirm it), "several", "stuck" or "noScreen"; rows: those switched. The list stays open, so it can be seen.
     */
    fun set(clock: String?, on: Boolean, hour: Int?, minute: Int?, label: String?, words: String?, answer: (Map<String, Any>) -> Unit) {
        Thread({
            val said = runCatching { run(clock, on, hour, minute, label, words) }.getOrElse { end("stuck") }
            main.post { back?.run(); back = null; answer(said) }
        }, "haley-clock-rows").start()
    }

    private fun end(state: String, rows: List<Row> = emptyList()): Map<String, Any> =
        mapOf("state" to state, "rows" to rows.map { mapOf("hour" to it.hour, "minute" to it.minute, "words" to it.words) })

    /** The whole list, from its top; and whether its end was reached. */
    private fun survey(screen: AgentAccessibilityService, clock: String?): Pair<List<Row>, Boolean>? {
        val all = mutableListOf<Row>()
        val ended = pages(screen, clock) { rows ->
            // The new page begins with rows already read: the longest such stretch is one and the same.
            var k = minOf(all.size, rows.size)
            while (k > 0 && !all.takeLast(k).zip(rows).all { (a, b) -> a.same(b) && a.on == b.on }) k--
            all.addAll(rows.drop(k))
            true
        } ?: return null
        return all to ended
    }

    /**
     * Shows [take] each page from the top until it answers false. True: that, or the list's end, which
     * only the list itself tells (it scrolls no further): alarms that read the same are not an end.
     * False: the end was not found. Null: the app has gone.
     */
    private fun pages(screen: AgentAccessibilityService, clock: String?, take: (List<Row>) -> Boolean): Boolean? {
        for (i in 0 until 40) {
            if (!scroll(look(screen, clock, 1_000) ?: return null, false)) break
            Thread.sleep(150)
        }
        var before = ""
        var same = 0
        for (page in 0 until 40) {
            val rows = settled(screen, clock) ?: return null
            if (!take(rows)) return true
            val shown = said(settled(screen, clock) ?: return null)
            same = if (page > 0 && shown == before) same + 1 else 0
            if (same > 4) return false
            if (!scroll(look(screen, clock, 1_000) ?: return null, true)) return true
            before = shown
        }
        return false
    }

    private fun said(rows: List<Row>) = rows.joinToString { "${it.hour}:${it.minute} ${it.words} ${it.on}" }

    /** The rows once the list has stopped moving. */
    private fun settled(screen: AgentAccessibilityService, clock: String?): List<Row>? {
        var last: List<Row>? = null
        for (i in 0 until 8) {
            val rows = rows(look(screen, clock, 1_000) ?: return null)
            if (last != null && said(rows) == said(last)) return rows
            last = rows
            Thread.sleep(150)
        }
        return last
    }

    /** Words of an alarm that rings the next time the clock shows its time. */
    private val SOON = Regex("\\b(once|today|tomorrow|every ?day|daily)\\b", RegexOption.IGNORE_CASE)

    /** What Android's own next alarm says about [row]'s switch being [on]; see HaleyAlarmProof. */
    private fun proof(screen: AgentAccessibilityService, clock: String?, row: Row, on: Boolean, alone: Boolean, was: Boolean): Int {
        val alarms = screen.getSystemService(android.content.Context.ALARM_SERVICE) as? android.app.AlarmManager ?: return HaleyAlarmProof.UNKNOWN
        val next = alarms.nextAlarmClock ?: return HaleyAlarmProof.of(on, false, 0, 0, false, false, was)
        val due = java.util.Calendar.getInstance().apply {
            set(java.util.Calendar.HOUR_OF_DAY, row.hour); set(java.util.Calendar.MINUTE, row.minute)
            set(java.util.Calendar.SECOND, 0); set(java.util.Calendar.MILLISECOND, 0)
            if (timeInMillis <= System.currentTimeMillis()) add(java.util.Calendar.DAY_OF_YEAR, 1)
        }
        val at = java.util.Calendar.getInstance().apply { timeInMillis = next.triggerTime }
        val same = at.get(java.util.Calendar.HOUR_OF_DAY) == row.hour && at.get(java.util.Calendar.MINUTE) == row.minute
        return HaleyAlarmProof.of(on, SOON.containsMatchIn(row.words), due.timeInMillis, next.triggerTime, same,
            alone && clock != null && next.showIntent?.creatorPackage == clock, was)
    }

    /** The same once Android has caught up with a switch just pressed: a no is only believed after three seconds. */
    private fun proven(screen: AgentAccessibilityService, clock: String?, row: Row, on: Boolean, alone: Boolean, was: Boolean): Int {
        var last = HaleyAlarmProof.UNKNOWN
        for (i in 0 until 15) {
            last = proof(screen, clock, row, on, alone, was)
            if (last == HaleyAlarmProof.YES || last == HaleyAlarmProof.UNKNOWN && i >= 3) return last
            Thread.sleep(200)
        }
        return last
    }

    /**
     * Presses a switch and makes sure the app took it; the row, and whether Android confirms it. A Clock
     * still starting up can show the switch moved and keep the alarm as it was: it showed off and would
     * have rung (owner's phone, Dec 12). Only then, with Android saying so of this very alarm, is it
     * pressed back and once more. Null when Android still says otherwise.
     */
    private fun press(screen: AgentAccessibilityService, clock: String?, page: List<Row>, row: Row, on: Boolean): Pair<Row, Boolean>? {
        // Another alarm of the same time that is on rings then too: Android cannot tell them apart.
        val alone = page.count { it.hour == row.hour && it.minute == row.minute && it.on } <= (if (on) 0 else 1)
        // "Still on" of a row about to be turned off: it is the one Android rings next.
        val was = !on && proof(screen, clock, row, false, alone, false) == HaleyAlarmProof.NO
        val now = flip(screen, clock, page, row, on) ?: return null
        val first = proven(screen, clock, row, on, alone, was)
        if (first != HaleyAlarmProof.NO) return now to (first == HaleyAlarmProof.YES)
        val shown = settled(screen, clock) ?: return null
        val back = flip(screen, clock, shown, shown.singleOrNull { it.same(now) && it.on == on } ?: return null, !on) ?: return null
        Thread.sleep(500)
        val again = settled(screen, clock) ?: return null
        val last = flip(screen, clock, again, again.singleOrNull { it.same(back) && it.on != on } ?: return null, on) ?: return null
        val second = proven(screen, clock, row, on, alone, was)
        return if (second == HaleyAlarmProof.NO) null else last to (second == HaleyAlarmProof.YES)
    }

    /**
     * Presses one switch; the row as it reads afterwards, or null when it did not work. It worked only
     * when this page shows as many alarms of that time as before, one fewer that read as this one did
     * and one more [on]: another alarm at the same time never vouches for this one.
     */
    private fun flip(screen: AgentAccessibilityService, clock: String?, page: List<Row>, row: Row, on: Boolean): Row? {
        fun twins(rows: List<Row>) = rows.filter { it.hour == row.hour && it.minute == row.minute }
        val before = twins(page)
        if (!row.button.performAction(AccessibilityNodeInfo.ACTION_CLICK)) return null
        for (i in 0 until 10) {
            Thread.sleep(200)
            val now = look(screen, clock, 500)?.let { twins(rows(it)) } ?: continue
            if (now.size != before.size || now.count { it.on == on } != before.count { it.on == on } + 1 ||
                now.count { it.same(row) && it.on == row.on } != before.count { it.same(row) && it.on == row.on } - 1) continue
            // Its words may have changed with the switch: they are what an undo has to find.
            val left = before.filter { it.on == on }.toMutableList()
            return now.filter { n -> n.on == on && left.indexOfFirst { it.same(n) }.let { if (it >= 0) left.removeAt(it); it < 0 } }.singleOrNull() ?: row
        }
        return null
    }

    private fun run(clock: String?, on: Boolean, hour: Int?, minute: Int?, label: String?, words: String?): Map<String, Any> {
        val screen = AgentAccessibilityService.instance ?: return end("noScreen")
        look(screen, clock, 2_500) ?: return end("quiet")
        alarmsTab(screen, clock)
        if (hour == null && label == null) {
            val done = mutableListOf<Row>()
            var already = false
            var stuck = false
            var sure = true
            val ended = pages(screen, clock) { first ->
                var rows = first
                already = already || rows.any { it.on == on }
                while (!stuck) {
                    val row = rows.firstOrNull { it.on != on } ?: break
                    press(screen, clock, rows, row, on)?.let { done.add(it.first); sure = sure && it.second } ?: run { stuck = true }
                    rows = settled(screen, clock) ?: emptyList()
                }
                !stuck
            }
            return end(if (stuck || ended != true) "stuck" else if (done.isNotEmpty()) (if (sure) "done" else "shown") else if (already) "already" else "missing", done)
        }
        // Nothing is touched before the whole list has been read.
        val (all, ended) = survey(screen, clock) ?: return end("stuck")
        if (!ended) return end("stuck")
        // With [words] (an undo) only that very alarm will do, whatever else is set for the same time.
        val fit = all.filter { (if (hour != null) it.hour == hour && it.minute == minute else it.words.contains(label!!, true)) && (words == null || it.words == words) }
        // One already as asked is not the one meant when another is not: only that one can be switched.
        val left = fit.filter { it.on != on }
        if (fit.isEmpty()) return end(if (all.isEmpty() && loose(look(screen, clock, 500))) "stuck" else "missing")
        // Which one it is goes back too: the app may have switched it itself a moment ago.
        if (left.isEmpty()) return end("already", if (fit.size == 1) fit else emptyList())
        if (left.size > 1) return end("several", left)
        val want = left.single()
        var state = "stuck"
        var now = want
        pages(screen, clock) { rows ->
            val here = rows.filter { it.same(want) && it.on != on }
            if (here.size == 1) press(screen, clock, rows, here.single(), on)?.let { now = it.first; state = if (it.second) "done" else "shown" }
            here.isEmpty()
        }
        return end(state, if (state != "stuck") listOf(now) else emptyList())
    }

    /** Switches are there, but no time is written beside them. */
    private fun loose(root: AccessibilityNodeInfo?): Boolean {
        var any = false
        if (root != null) each(root) { any = any || it.isCheckable }
        return any
    }

    /** The Clock app's window, under Haley's card if that is open; null when it does not show within [limit]. */
    private fun look(screen: AgentAccessibilityService, clock: String?, limit: Long): AccessibilityNodeInfo? {
        val until = SystemClock.elapsedRealtime() + limit
        while (true) {
            val seen = CountDownLatch(1)
            val root = arrayOfNulls<AccessibilityNodeInfo>(1)
            main.post {
                HaleyCardCover.aside(false, { screen.packageUnderCard() == clock }) { ends ->
                    back = ends
                    root[0] = screen.underCard()?.takeIf { it.packageName == clock }
                    seen.countDown()
                }
            }
            seen.await(1_500, TimeUnit.MILLISECONDS)
            root[0]?.let { return it }
            if (SystemClock.elapsedRealtime() >= until) return null
            Thread.sleep(100)
        }
    }

    /** Every switch with the one time written beside it. */
    private fun rows(root: AccessibilityNodeInfo): List<Row> {
        val buttons = mutableListOf<AccessibilityNodeInfo>()
        each(root) { if (it.isCheckable && it.isVisibleToUser) buttons.add(it) }
        return buttons.mapNotNull(::row)
    }

    private fun row(button: AccessibilityNodeInfo): Row? {
        var box = button.parent
        while (box != null && !box.isScrollable) {
            var switches = 0
            val words = StringBuilder()
            each(box) { n ->
                val said = n.text ?: n.contentDescription?.takeIf { n.childCount == 0 }
                if (n.isCheckable) switches++ else if (said != null) words.append(said).append(' ')
            }
            if (switches > 1) return null
            val t = time(words.toString())
            if (t != null) return Row(t.first, t.second, t.third, button.isChecked, button)
            // Words with no time beside the switch: it belongs to those, not to a time further off.
            if (words.isNotBlank()) return null
            box = box.parent
        }
        return null
    }

    private fun each(node: AccessibilityNodeInfo, depth: Int = 0, take: (AccessibilityNodeInfo) -> Unit) {
        take(node)
        if (depth < 40) for (i in 0 until node.childCount) node.getChild(i)?.let { each(it, depth + 1, take) }
    }

    /**
     * Moves the list itself: the innermost thing that scrolls and holds the alarms. Never what holds
     * the whole page: at the list's end that turned the app over to its World clock (owner's phone, Dec 12).
     */
    private fun scroll(root: AccessibilityNodeInfo, forward: Boolean): Boolean {
        val action = if (forward) AccessibilityNodeInfo.AccessibilityAction.ACTION_SCROLL_FORWARD
            else AccessibilityNodeInfo.AccessibilityAction.ACTION_SCROLL_BACKWARD
        var list: AccessibilityNodeInfo? = null
        each(root) { if (it.isScrollable && rows(it).isNotEmpty()) list = it }
        return list?.takeIf { !sideways(it) && action in it.actionList }?.performAction(action.id) == true
    }

    /** Pages turned from side to side, like the tabs of a Clock app. */
    private fun sideways(node: AccessibilityNodeInfo): Boolean =
        node.className?.contains("Pager") == true || node.className?.contains("HorizontalScroll") == true ||
            node.actionList.any { it == AccessibilityNodeInfo.AccessibilityAction.ACTION_SCROLL_LEFT ||
                it == AccessibilityNodeInfo.AccessibilityAction.ACTION_SCROLL_RIGHT }

    /**
     * A Clock that was left on another tab stays there when asked for its alarms: its Alarm tab is
     * pressed then, and only then.
     */
    private fun alarmsTab(screen: AgentAccessibilityService, clock: String?) {
        val root = look(screen, clock, 1_000) ?: return
        if (rows(root).isNotEmpty()) return
        var tab: AccessibilityNodeInfo? = null
        each(root) { n ->
            if (tab != null || !n.isVisibleToUser || !ALARMS.matches((n.text ?: n.contentDescription ?: "").toString().trim())) return@each
            var box: AccessibilityNodeInfo? = n
            for (up in 0 until 3) {
                val here = box ?: break
                if (here.isSelected) return@each // it is the tab in front: there are no alarms
                if (here.isClickable) { tab = here; break }
                box = here.parent
            }
        }
        if (tab?.performAction(AccessibilityNodeInfo.ACTION_CLICK) != true) return
        for (i in 0 until 10) {
            Thread.sleep(200)
            if (look(screen, clock, 500)?.let { rows(it).isNotEmpty() } == true) return
        }
    }
}
