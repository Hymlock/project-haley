package com.privateagent.private_agent

import android.accessibilityservice.AccessibilityService
import android.accessibilityservice.GestureDescription
import android.app.ActivityManager
import android.app.KeyguardManager
import android.content.Context
import android.graphics.Path
import android.graphics.Rect
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.view.accessibility.AccessibilityNodeInfo
import java.util.function.Consumer

/**
 * Closes apps the way the owner's finger does: from the recent apps page, with its own Clear all
 * button or by taking one app's card away. Says it is done only when the button was taken and the
 * card is gone. Needs Screen Control and an unlocked phone. Main thread only.
 */
object HaleyRecents {
    private val main = Handler(Looper.getMainLooper())
    private val clear = Regex("(?:clear|close|end|dismiss|remove) all(?: (?:apps|recent apps|tasks))?", RegexOption.IGNORE_CASE)
    private val clearId = Regex("clear_?all|close_?all|clear_?button|clean_?button|recents?_?clear", RegexOption.IGNORE_CASE)

    /** [label] null: every app. [done] gets whether it is closed, once. */
    @JvmStatic
    fun close(context: Context, pkg: String?, label: String?, done: Consumer<Boolean>) {
        val service = AgentAccessibilityService.instance
        val lock = context.getSystemService(KeyguardManager::class.java)
        if (service == null || lock == null || lock.isKeyguardLocked) return done.accept(false)
        // From the home screen: opened over an app, the page is not shown to Screen Control until it is touched (Motorola, Dec 14).
        if (!service.performGlobalAction(AccessibilityService.GLOBAL_ACTION_HOME)) return done.accept(false)
        val known = if (label == null) emptyList() else labels(context)
        val until = SystemClock.elapsedRealtime() + 9000
        var turns = 0
        fun over(closed: Boolean) {
            service.performGlobalAction(AccessibilityService.GLOBAL_ACTION_HOME)
            // What is left running of it in the background ends too; its alarms and messages stay.
            if (closed && pkg != null) try {
                context.getSystemService(ActivityManager::class.java)?.killBackgroundProcesses(pkg)
            } catch (_: RuntimeException) { }
            main.postDelayed({ done.accept(closed) }, 300)
        }
        fun look() {
            if (SystemClock.elapsedRealtime() > until) return over(false)
            val pages = pages(service)
            val found = if (label == null) clearAll(pages) else card(pages, label, known)
            if (found == null) {
                // Further along the row, on phones that keep the button or the card there.
                if (turns < 12 && scroll(pages, turns)) turns++ else if (pages.isNotEmpty() && turns > 0) return over(false)
                main.postDelayed(::look, 450)
                return
            }
            if (label == null) {
                if (!press(service, found)) return over(false)
                main.postDelayed({ over(clearAll(pages(service)) == null || !found.refresh() || !found.isVisibleToUser) }, 1200)
                return
            }
            away(service, found) { taken ->
                if (!taken) over(false) else main.postDelayed({ over(card(pages(service), label, known) == null) }, 700)
            }
        }
        main.postDelayed({
            if (service.performGlobalAction(AccessibilityService.GLOBAL_ACTION_RECENTS)) main.postDelayed(::look, 900) else over(false)
        }, 900)
    }

    private fun labels(context: Context): List<String> = try {
        val open = android.content.Intent(android.content.Intent.ACTION_MAIN).addCategory(android.content.Intent.CATEGORY_LAUNCHER)
        context.packageManager.queryIntentActivities(open, 0).map { it.loadLabel(context.packageManager).toString().trim() }
    } catch (_: RuntimeException) { emptyList() }

    /** "Chrome", "Chrome, unlocked" and "Chrome New tab" are Chrome's card; "Google Maps" is not Google's. */
    private fun names(said: String, label: String, known: List<String>): Boolean {
        if (said.equals(label, true) || said.startsWith("$label,", true)) return true
        return said.startsWith("$label ", true) &&
            known.none { it.length > label.length && (said.equals(it, true) || said.startsWith("$it ", true) || said.startsWith("$it,", true)) }
    }

    /** The recent apps page belongs to the home app or to Android's own interface. */
    private fun pages(service: AgentAccessibilityService): List<AccessibilityNodeInfo> = try {
        val homes = service.homePackages()
        service.windows.mapNotNull { it.root }.filter {
            val p = it.packageName?.toString() ?: ""
            p in homes || p == "com.android.systemui" || p.contains("launcher") || p.contains("recents") || p.contains("quickstep")
        }
    } catch (_: RuntimeException) { emptyList() }

    private fun all(roots: List<AccessibilityNodeInfo>): Sequence<AccessibilityNodeInfo> = sequence {
        val next = ArrayDeque(roots)
        var seen = 0
        while (next.isNotEmpty() && seen++ < 1500) {
            val node = next.removeFirst()
            yield(node)
            for (i in 0 until node.childCount) node.getChild(i)?.let(next::add)
        }
    }

    private fun words(node: AccessibilityNodeInfo) = listOfNotNull(node.text, node.contentDescription).map { it.toString().trim() }

    private fun clearAll(roots: List<AccessibilityNodeInfo>): AccessibilityNodeInfo? {
        val seen = all(roots).filter { it.isVisibleToUser }.toList()
        return seen.firstOrNull { n -> words(n).any(clear::matches) }
            ?: seen.firstOrNull { n -> (n.isClickable || n.parent?.isClickable == true) && clearId.containsMatchIn(n.viewIdResourceName?.substringAfter('/') ?: "") }
    }

    /** The app's card: it names the app, or something in it does, and it is as big as a page of it. */
    private fun card(roots: List<AccessibilityNodeInfo>, label: String, known: List<String>): AccessibilityNodeInfo? {
        val whole = Rect()
        roots.firstOrNull()?.getBoundsInScreen(whole) ?: return null
        for (named in all(roots)) {
            if (!named.isVisibleToUser || words(named).none { names(it, label, known) }) continue
            var node: AccessibilityNodeInfo? = named
            while (node != null) {
                val at = Rect().also(node::getBoundsInScreen)
                if (dismisses(node) != null || at.height() > whole.height() / 4 && at.width() < whole.width()) return node
                node = node.parent
            }
        }
        return null
    }

    private fun dismisses(node: AccessibilityNodeInfo): Int? = node.actionList.firstOrNull {
        it.id == AccessibilityNodeInfo.ACTION_DISMISS || it.label?.toString()?.let { l -> Regex("close|dismiss|remove", RegexOption.IGNORE_CASE).matches(l) } == true
    }?.id

    private fun away(service: AgentAccessibilityService, card: AccessibilityNodeInfo, then: (Boolean) -> Unit) {
        dismisses(card)?.let { if (card.performAction(it)) return then(true) }
        val at = Rect().also(card::getBoundsInScreen)
        val path = Path().apply { moveTo(at.exactCenterX(), at.exactCenterY()); lineTo(at.exactCenterX(), 10f) }
        gesture(service, path, 180, then)
    }

    private fun press(service: AgentAccessibilityService, found: AccessibilityNodeInfo): Boolean {
        var node: AccessibilityNodeInfo? = found
        repeat(3) {
            if (node?.isClickable == true && node?.performAction(AccessibilityNodeInfo.ACTION_CLICK) == true) return true
            node = node?.parent
        }
        val at = Rect().also(found::getBoundsInScreen)
        gesture(service, Path().apply { moveTo(at.exactCenterX(), at.exactCenterY()) }, 60) { }
        return true // looked at afterwards
    }

    private fun gesture(service: AgentAccessibilityService, path: Path, ms: Long, then: (Boolean) -> Unit) {
        val sent = service.dispatchGesture(
            GestureDescription.Builder().addStroke(GestureDescription.StrokeDescription(path, 0, ms)).build(),
            object : AccessibilityService.GestureResultCallback() {
                override fun onCompleted(g: GestureDescription?) = then(true)
                override fun onCancelled(g: GestureDescription?) = then(false)
            }, main)
        if (!sent) then(false)
    }

    private fun scroll(roots: List<AccessibilityNodeInfo>, turns: Int): Boolean {
        val row = all(roots).firstOrNull { it.isScrollable && it.isVisibleToUser } ?: return false
        // The first two looks wait for the page to come up.
        return turns < 2 || row.performAction(AccessibilityNodeInfo.ACTION_SCROLL_FORWARD) || row.performAction(AccessibilityNodeInfo.ACTION_SCROLL_BACKWARD)
    }
}
