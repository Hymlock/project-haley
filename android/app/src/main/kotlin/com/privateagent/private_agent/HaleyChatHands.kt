package com.privateagent.private_agent

import android.accessibilityservice.AccessibilityService
import android.app.KeyguardManager
import android.content.Context
import android.content.Intent
import android.graphics.Rect
import android.os.Bundle
import android.os.SystemClock
import android.view.accessibility.AccessibilityNodeInfo
import android.view.accessibility.AccessibilityWindowInfo
import com.local.haley.agent.HaleyChatEyes
import com.local.haley.agent.HaleyChatEyes.Node
import com.local.haley.agent.HaleyChatLedger

/**
 * Sends a new message in a chat app the way a person does, for apps that have no other way in:
 * opens it, finds the chat by name, types the owner's words and presses Send once. Only in apps
 * where the owner turned on "Send new messages by screen", after a yes to these words, and only
 * while the phone is unlocked. It presses the app's own controls in the app's own front window,
 * never a place on the screen. What is on the screen is judged by code alone (HaleyChatEyes); no
 * model sees it and nothing from it is kept or logged.
 *
 * Up to the press nothing can have been sent, and her words are taken out of the box again when it
 * stops. The yes is used up at the press (HaleyChatLedger), after the window, the name at the top
 * and the words were read once more. Nothing after the press is tried twice.
 */
internal object HaleyChatHands {
    private const val WHOLE_MS = 40_000L

    /** Ended before anything was sent. */
    private class Stop(val status: String, val names: List<String> = emptyList()) : Exception()

    private class Shot(val window: Int, val infos: List<AccessibilityNodeInfo>, val all: List<Node>)

    @Volatile private var stopped = false
    @Volatile private var running = false
    @Volatile private var until = 0L

    /** The message that went to another chat, for [takeBack]; a few minutes, in memory only. */
    @Volatile private var strayed: Triple<String, String, Long>? = null

    fun stop() { stopped = true }

    private fun locked(context: Context): Boolean {
        val guard = context.getSystemService(KeyguardManager::class.java) ?: return true
        return guard.isDeviceLocked || guard.isKeyguardLocked
    }

    private fun service() = AgentAccessibilityService.instance ?: throw Stop("NEEDS_CONTROL")

    /** The front window when it is [pkg]'s, read now; null when another app, or nothing, is there. Haley's own windows do not count. */
    private fun look(context: Context, pkg: String): Shot? {
        if (locked(context)) throw Stop("LOCKED")
        if (stopped) throw Stop("STOPPED")
        if (SystemClock.elapsedRealtime() > until) throw Stop("TOO_SLOW")
        val front = runCatching { service().windows }.getOrNull().orEmpty()
            .filter { it.type == AccessibilityWindowInfo.TYPE_APPLICATION }
            .mapNotNull { w -> w.root?.let { w to it } }
            .filter { it.second.packageName != context.packageName }.maxByOrNull { it.first.layer } ?: return null
        if (front.second.packageName != pkg) return null
        val infos = ArrayList<AccessibilityNodeInfo>()
        val all = ArrayList<Node>()
        fun read(n: AccessibilityNodeInfo, parent: Int, depth: Int) {
            if (infos.size >= 3000 || depth > 80) return
            var me = parent
            if (n.isVisibleToUser && !n.isPassword) {
                val box = Rect().also(n::getBoundsInScreen)
                all.add(Node().apply {
                    this.parent = parent; left = box.left; top = box.top; right = box.right; bottom = box.bottom
                    text = n.text?.toString().orEmpty(); about = n.contentDescription?.toString().orEmpty()
                    hint = n.hintText?.toString().orEmpty(); id = n.viewIdResourceName.orEmpty()
                    click = n.isClickable && n.isEnabled; edit = n.isEditable; hinting = n.isShowingHintText; scrolls = n.isScrollable
                })
                infos.add(n)
                me = infos.size - 1
            }
            for (i in 0 until n.childCount) n.getChild(i)?.let { read(it, me, depth + 1) }
        }
        read(front.second, -1, 0)
        return Shot(front.first.id, infos, all)
    }

    /** Looks until [found] gives something, for [ms]. Another app staying in front ends it. */
    private fun <T> await(context: Context, pkg: String, ms: Long, away: Long = 2000, found: (Shot) -> T?): T? {
        val end = SystemClock.elapsedRealtime() + ms
        var gone = 0L
        while (true) {
            val shot = look(context, pkg)
            if (shot != null) {
                gone = 0
                found(shot)?.let { return it }
            } else if (gone == 0L) gone = SystemClock.elapsedRealtime()
            else if (SystemClock.elapsedRealtime() - gone > away) throw Stop("LEFT")
            if (SystemClock.elapsedRealtime() > end) return null
            Thread.sleep(250)
        }
    }

    private fun Shot.press(node: Int) = infos[node].performAction(AccessibilityNodeInfo.ACTION_CLICK)

    private fun Shot.type(node: Int, text: String): Boolean {
        infos[node].performAction(AccessibilityNodeInfo.ACTION_FOCUS)
        return infos[node].performAction(AccessibilityNodeInfo.ACTION_SET_TEXT, Bundle().apply {
            putCharSequence(AccessibilityNodeInfo.ACTION_ARGUMENT_SET_TEXT_CHARSEQUENCE, text)
        })
    }

    private fun open(context: Context, pkg: String) {
        val launch = context.packageManager.getLaunchIntentForPackage(pkg) ?: throw Stop("GONE_APP")
        service().startActivity(launch.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
        await(context, pkg, 8000, away = 8000) { if (it.all.size > 3) it else null } ?: throw Stop("GONE_APP")
    }

    /** From wherever the app is to [name]'s open chat. */
    private fun find(context: Context, pkg: String, name: String) {
        open(context, pkg)
        fun there(s: Shot) = HaleyChatEyes.composer(s.all) >= 0 && HaleyChatEyes.under(s.all, name)
        var box: Shot? = null
        for (back in 0..4) {
            // In some chat already: the one wanted, or the way out of it. Its own search is for words, not people.
            val at = await(context, pkg, 2500) { s ->
                if (HaleyChatEyes.composer(s.all) >= 0 || HaleyChatEyes.searchBox(s.all) >= 0 || HaleyChatEyes.searchButton(s.all) >= 0) s else null
            }
            if (at != null && there(at)) return
            if (at != null && HaleyChatEyes.composer(at.all) < 0) {
                if (HaleyChatEyes.searchBox(at.all) < 0) at.press(HaleyChatEyes.searchButton(at.all))
                box = await(context, pkg, 4000) { if (HaleyChatEyes.searchBox(it.all) >= 0) it else null }
                if (box != null) break
            }
            if (back == 4 || look(context, pkg) == null) break
            service().performGlobalAction(AccessibilityService.GLOBAL_ACTION_BACK)
            Thread.sleep(600)
            if (look(context, pkg) == null) open(context, pkg) // that way out left the app: it starts on its first page
        }
        val ready = box ?: throw Stop("NO_WAY")
        if (!ready.type(HaleyChatEyes.searchBox(ready.all), name)) throw Stop("NO_WAY")
        // The list fills in as it searches: the same rows twice, a little apart, are what it found.
        var last = ""
        var since = 0L
        val rows = await(context, pkg, 8000) { s ->
            val now = HaleyChatEyes.rows(s.all, name)
            val key = now.joinToString("\u0000") { it.all() }
            if (key != last) { last = key; since = SystemClock.elapsedRealtime() }
            val calm = SystemClock.elapsedRealtime() - since
            if (now.isNotEmpty() && calm > (if (now[0].exact()) 700 else 1500)) s to now else null
        } ?: throw Stop("NOT_FOUND")
        val (shot, found) = rows
        if (!found[0].exact()) throw Stop("PICK", found.map { it.name() }.distinct().take(3))
        if (found.size > 1) throw Stop("TWINS")
        if (!shot.press(found[0].node())) throw Stop("NO_WAY")
        inChat(context, pkg, name, 7000)
    }

    private fun inChat(context: Context, pkg: String, name: String, ms: Long) {
        var other: String? = null
        await(context, pkg, ms) { s ->
            other = if (HaleyChatEyes.composer(s.all) < 0) null else HaleyChatEyes.titles(s.all).firstOrNull()
            if (HaleyChatEyes.composer(s.all) >= 0 && HaleyChatEyes.under(s.all, name)) s else null
        } ?: throw if (other == null) Stop("NO_WAY") else Stop("OTHER_CHAT", listOf(other!!))
    }

    /** Types [text] for [name] and presses Send once. [here]: the owner opened the chat. */
    fun send(context: Context, ledger: HaleyChatLedger, id: String, pkg: String, name: String, text: String, here: Boolean): Map<String, Any> {
        synchronized(this) {
            if (running) return mapOf("status" to "BUSY")
            running = true; stopped = false
        }
        until = SystemClock.elapsedRealtime() + WHOLE_MS
        var typed = false
        var pressed = false
        try {
            if (!ledger.begin(id, SystemClock.elapsedRealtime(), WHOLE_MS)) return mapOf("status" to "EXPIRED")
            service()
            if (here) {
                if (look(context, pkg) == null) open(context, pkg)
                inChat(context, pkg, name, 4000)
            } else find(context, pkg, name)

            val empty = await(context, pkg, 2000) { s -> if (HaleyChatEyes.composer(s.all) >= 0) s else null } ?: throw Stop("NO_WAY")
            val box = HaleyChatEyes.composer(empty.all)
            if (HaleyChatEyes.typed(empty.all[box]).isNotEmpty()) throw Stop("DRAFT")
            typed = true
            if (!empty.type(box, text)) throw Stop("NO_WAY")
            val ready = await(context, pkg, 4000) { s ->
                val c = HaleyChatEyes.composer(s.all)
                if (c >= 0 && HaleyChatEyes.holds(s.all[c], text) && HaleyChatEyes.send(s.all) >= 0) s else null
            } ?: throw Stop("NO_SEND")
            val before = HaleyChatEyes.said(ready.all, text).size

            var why = "FAILED"
            val done = ledger.commit(id, SystemClock.elapsedRealtime(), System.currentTimeMillis()) { _, words ->
                val now = try { look(context, pkg) } catch (s: Stop) { why = s.status; null }
                val c = now?.let { HaleyChatEyes.composer(it.all) } ?: -1
                when {
                    now == null -> { if (why == "FAILED") why = "LEFT"; false }
                    now.window != ready.window || c < 0 || !HaleyChatEyes.under(now.all, name) -> { why = "OTHER_CHAT"; false }
                    !now.infos[c].refresh() || !HaleyChatEyes.holds(now.all[c], words) -> { why = "CHANGED"; false }
                    HaleyChatEyes.send(now.all) < 0 -> { why = "NO_SEND"; false }
                    else -> { pressed = true; now.press(HaleyChatEyes.send(now.all)).also { if (!it) { pressed = false; why = "NO_SEND" } } }
                }
            }
            if (done != "OK") throw Stop(if (done == "FAILED") why else done)

            // Pressed. Only looking from here on.
            until = SystemClock.elapsedRealtime() + 7000
            val title = runCatching {
                await(context, pkg, 6000) { s ->
                    val c = HaleyChatEyes.composer(s.all)
                    if (c < 0 || HaleyChatEyes.holds(s.all[c], text) || HaleyChatEyes.said(s.all, text).size <= before) null
                    else if (HaleyChatEyes.under(s.all, name)) "" else HaleyChatEyes.titles(s.all).firstOrNull()
                }
            }.getOrNull()
            if (!title.isNullOrEmpty()) strayed = Triple(pkg, text, SystemClock.elapsedRealtime() + 180_000)
            return when {
                title == null -> mapOf("status" to "UNSEEN")
                title.isEmpty() -> mapOf("status" to "OK")
                else -> mapOf("status" to "STRAYED", "names" to listOf(title))
            }
        } catch (s: Stop) {
            if (typed && !pressed) clean(context, pkg, text)
            return mapOf("status" to s.status, "names" to s.names)
        } catch (e: Exception) {
            if (typed && !pressed) clean(context, pkg, text)
            return mapOf("status" to if (pressed) "UNSEEN" else "FAILED")
        } finally {
            running = false
        }
    }

    /** Takes her own unsent words out of the box, and nobody else's. */
    private fun clean(context: Context, pkg: String, text: String) {
        runCatching {
            stopped = false
            until = SystemClock.elapsedRealtime() + 2000
            val s = look(context, pkg) ?: return
            val c = HaleyChatEyes.composer(s.all)
            if (c >= 0 && HaleyChatEyes.holds(s.all[c], text)) s.type(c, "")
        }
    }

    /**
     * After a yes of its own: takes the message that went to the wrong chat back, through its own menu.
     * GONE: the app offered that for everyone and it left the chat. HERE: it left the chat on this
     * phone, and no more is known. STILL: it is still there.
     */
    fun takeBack(context: Context): Map<String, Any> {
        val (pkg, text, good) = strayed ?: return mapOf("status" to "EXPIRED")
        strayed = null
        if (SystemClock.elapsedRealtime() > good) return mapOf("status" to "EXPIRED")
        synchronized(this) {
            if (running) return mapOf("status" to "BUSY")
            running = true; stopped = false
        }
        until = SystemClock.elapsedRealtime() + 20_000
        fun marks(s: Shot) = s.all.map { "${it.text}|${it.about}|${it.id}|${it.left},${it.top}" }
        try {
            val chat = await(context, pkg, 3000) { if (HaleyChatEyes.said(it.all, text).isNotEmpty()) it else null } ?: return mapOf("status" to "STILL")
            val mine = HaleyChatEyes.said(chat.all, text)
            var hold = mine.last()
            while (hold >= 0 && !chat.infos[hold].isLongClickable) hold = chat.all[hold].parent
            if (hold < 0 || !chat.infos[hold].performAction(AccessibilityNodeInfo.ACTION_LONG_CLICK)) return mapOf("status" to "STILL")
            var everyone = false
            var had = marks(chat).toSet()
            for (step in 0 until 4) {
                // Only what the message's own menu brought up counts, never a button the chat already had.
                val next = await(context, pkg, 2500) { s ->
                    val fresh = s.all.mapIndexed { i, n ->
                        if (marks(s)[i] !in had) n else Node().apply { parent = n.parent; left = n.left; top = n.top; right = n.right; bottom = n.bottom; click = n.click }
                    }
                    val i = HaleyChatEyes.takeBack(fresh)
                    val gone = HaleyChatEyes.composer(s.all) >= 0 && HaleyChatEyes.said(s.all, text).size < mine.size
                    if (gone) s to -1 else if (i >= 0) s to i else null
                } ?: break
                val (shot, i) = next
                if (i < 0) return mapOf("status" to if (everyone) "GONE" else "HERE")
                everyone = everyone || HaleyChatEyes.forEveryone(shot.all, i)
                had = marks(shot).toSet()
                if (!shot.press(i)) break
            }
            val left = await(context, pkg, 2500) { if (HaleyChatEyes.composer(it.all) >= 0 && HaleyChatEyes.said(it.all, text).size < mine.size) true else null }
            return mapOf("status" to if (left != true) "STILL" else if (everyone) "GONE" else "HERE")
        } catch (e: Exception) {
            return mapOf("status" to "STILL")
        } finally {
            running = false
        }
    }
}
