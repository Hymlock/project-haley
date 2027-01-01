package com.privateagent.private_agent

import android.accessibilityservice.AccessibilityService
import android.accessibilityservice.GestureDescription
import android.graphics.Bitmap
import android.graphics.Path
import android.graphics.Rect
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.util.Base64
import android.view.Display
import android.view.accessibility.AccessibilityEvent
import android.view.accessibility.AccessibilityNodeInfo
import io.flutter.plugin.common.MethodChannel
import java.io.ByteArrayOutputStream

/**
 * PrivateAgent Accessibility Service.
 *
 * Dumps the visible screen hierarchy for the LLM and emulates user
 * interactions (tap, swipe, scroll, type, global keys, screenshots).
 * Flutter talks to it through MainActivity's MethodChannel bridge using
 * the [instance] companion reference.
 */
class AgentAccessibilityService : AccessibilityService() {

    companion object {
        const val OWN_TAP = "Android wants your own tap on this one."
        const val UNREADABLE = "I can't see what's on this screen, so that one needs your own tap."

        /** "Tap Allow" (owner, Dec 12): only in the owner's own copy, and only with the switch on. */
        fun mayAnswer(c: android.content.Context): Boolean = c.resources.getBoolean(R.bool.haley_own_copy) &&
            c.getSharedPreferences("FlutterSharedPreferences", android.content.Context.MODE_PRIVATE).getBoolean("flutter.haley_tap_allow", false)

        @Volatile private var recording: Boolean = false
        private val recorded = mutableListOf<Map<String, Any>>()

        @Volatile
        var instance: AgentAccessibilityService? = null
            private set

        /** True while the service is bound and connected by the system. */
        val isConnected: Boolean get() = instance != null
    }

    private val mainHandler by lazy { Handler(Looper.getMainLooper()) }

    override fun onServiceConnected() {
        super.onServiceConnected()
        instance = this
    }

    // ------------------------------------------------------------------
    // Autonomous Macro Recording
    // ------------------------------------------------------------------
    // Kept for the whole app, not for one instance of this service: Android can restart the
    // service in the middle of a demonstration, and what was shown so far must not be lost.
    var isRecordingMacro: Boolean
        get() = recording
        private set(value) { recording = value }

    private val macroEvents get() = recorded

    fun startMacroRecording() {
        synchronized(macroEvents) {
            macroEvents.clear()
        }
        isRecordingMacro = true
    }

    fun stopMacroRecording(): List<Map<String, Any>> {
        isRecordingMacro = false
        synchronized(macroEvents) {
            return ArrayList(macroEvents)
        }
    }

    fun getMacroRecordingStatus(): Boolean = isRecordingMacro

    /** The app in front right now (never Haley's own overlay when another app is behind it). */
    fun frontPackage(): String? = try {
        rootInActiveWindow?.packageName?.toString()
    } catch (_: Exception) {
        null
    }

    /** The app whose own window is on top, whatever panel or keyboard is over it. */
    fun topApplication(): String? = try {
        windows.filter { it.type == android.view.accessibility.AccessibilityWindowInfo.TYPE_APPLICATION }
            .maxByOrNull { it.layer }?.root?.packageName?.toString()
    } catch (_: Exception) {
        null
    }

    /** The app window the owner means: never Haley's own card over it, nor the bars and the keyboard. */
    private fun appWindow() = try {
        windows.filter { it.type == android.view.accessibility.AccessibilityWindowInfo.TYPE_APPLICATION && it.root?.packageName != packageName }
            .maxByOrNull { it.layer }
    } catch (_: Exception) {
        null
    }

    /** What screen steps act on: the active window, or the app under Haley's card when the card is the active one. */
    private fun appRoot(): AccessibilityNodeInfo? {
        val active = rootInActiveWindow
        if (active != null && active.packageName != packageName) return active
        return appWindow()?.root ?: active
    }

    /** [frontPackage] for a request made on the card: the app under it, or null when none can be seen. */
    fun packageUnderCard(): String? = appRoot()?.packageName?.toString()?.takeIf { it != packageName }

    /** That app's window as it is now. */
    fun underCard(): AccessibilityNodeInfo? {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) clearCache()
        return appRoot()?.takeIf { it.packageName != packageName }
    }

    /** The home-screen apps: a tap there opens something, it is not a step of its own. */
    fun homePackages(): List<String> = try {
        packageManager.queryIntentActivities(
            android.content.Intent(android.content.Intent.ACTION_MAIN).addCategory(android.content.Intent.CATEGORY_HOME), 0)
            // Settings holds Android's own stand-in home screen, at the lowest priority: not a home screen to the owner.
            .filter { it.priority >= 0 }.mapNotNull { it.activityInfo?.packageName }.distinct()
    } catch (_: Exception) {
        emptyList()
    }

    private val privateField = Regex("passw|pwd|passcode|pin.?code|(^|[^a-z])pin$|verif|one.?time|2fa|two.?factor|(enter|auth|sms|login|access).{0,5}code|credit.?card|cc.?num|otp|cvv|cvc|card.?num|security.?code|ssn|account.?num|routing.?num", RegexOption.IGNORE_CASE)

    /** A password, payment or code field: what is typed there is never recorded. */
    private fun isPrivate(event: AccessibilityEvent, node: android.view.accessibility.AccessibilityNodeInfo?): Boolean {
        if (event.isPassword || node?.isPassword == true) return true
        val hints = listOfNotNull(node?.viewIdResourceName, node?.hintText?.toString(), node?.contentDescription?.toString())
        return hints.any { privateField.containsMatchIn(it) }
    }

    private fun addSecret(pkg: String) {
        synchronized(macroEvents) {
            if (macroEvents.lastOrNull()?.get("type") != "secret") {
                macroEvents.add(mapOf("type" to "secret", "package" to pkg, "timestamp" to System.currentTimeMillis()))
            }
        }
    }

    override fun onAccessibilityEvent(event: AccessibilityEvent?) {
        if (event == null) return
        HaleySettingsTaps.look(this, event)
        if (!isRecordingMacro) return
        val pkg = event.packageName?.toString() ?: ""
        if (pkg == packageName) return // Ignore self-interactions inside PrivateAgent

        when (event.eventType) {
            AccessibilityEvent.TYPE_VIEW_CLICKED -> {
                val node = event.source
                if (event.isPassword || node?.isPassword == true) { addSecret(pkg); return }
                val rect = Rect()
                node?.getBoundsInScreen(rect)
                // The tapped thing's own name first. The event's text list is every label inside
                // it, which for a folder or a whole home-screen row is a jumble of names.
                val own = node?.text?.toString()?.trim().orEmpty()
                    .ifEmpty { node?.contentDescription?.toString()?.trim().orEmpty() }
                val text = event.text?.joinToString(" ")?.trim() ?: ""
                val desc = event.contentDescription?.toString()?.trim() ?: ""
                val label = if (own.isNotEmpty()) own else if (desc.isNotEmpty() && (event.text?.size ?: 0) > 1) desc
                    else if (text.isNotEmpty()) text else desc
                val viewId = node?.viewIdResourceName ?: ""

                val map = mutableMapOf<String, Any>(
                    "type" to "click",
                    "label" to label,
                    "x" to rect.centerX(),
                    "y" to rect.centerY(),
                    "package" to pkg,
                    "viewId" to viewId,
                    "timestamp" to System.currentTimeMillis()
                )
                synchronized(macroEvents) {
                    macroEvents.add(map)
                }
            }
            AccessibilityEvent.TYPE_VIEW_TEXT_CHANGED -> {
                if (isPrivate(event, event.source)) { addSecret(pkg); return }
                val text = event.text?.joinToString("") ?: ""
                if (text.isNotEmpty()) {
                    val map = mutableMapOf<String, Any>(
                        "type" to "type",
                        "text" to text,
                        "package" to pkg,
                        "timestamp" to System.currentTimeMillis()
                    )
                    synchronized(macroEvents) {
                        if (macroEvents.isNotEmpty() && macroEvents.last()["type"] == "type") {
                            macroEvents[macroEvents.size - 1] = map
                        } else {
                            macroEvents.add(map)
                        }
                    }
                }
            }
            AccessibilityEvent.TYPE_VIEW_SCROLLED -> {
                // Pages also "scroll" by nothing while they open: only a real move is a step.
                val moved = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) event.scrollDeltaY else 1
                if (moved == 0 || moved == -1 && event.scrollY <= 0) return
                val map = mutableMapOf<String, Any>(
                    "type" to "scroll",
                    "direction" to if (moved < -1) "up" else "down",
                    "package" to pkg,
                    "timestamp" to System.currentTimeMillis()
                )
                synchronized(macroEvents) {
                    val last = macroEvents.lastOrNull()
                    val lastTime = (last?.get("timestamp") as? Long) ?: 0L
                    if (last?.get("type") != "scroll" || last["direction"] != map["direction"] || (System.currentTimeMillis() - lastTime > 600)) {
                        macroEvents.add(map)
                    }
                }
            }
        }
    }

    override fun onInterrupt() {
        // No-op: automation is driven explicitly by the Dart side.
    }

    override fun onUnbind(intent: android.content.Intent?): Boolean {
        if (instance === this) instance = null
        return super.onUnbind(intent)
    }

    override fun onDestroy() {
        if (instance === this) instance = null
        super.onDestroy()
    }

    // ------------------------------------------------------------------
    // Screen dump
    // ------------------------------------------------------------------

    /**
     * Recursively traverses the foreground app's window tree and flattens
     * "interesting" nodes (visible nodes with a label or an interaction
     * affordance) into a list of maps.
     *
     * Window selection strategy, in order:
     * 1. [rootInActiveWindow], unless it belongs to PrivateAgent itself while
     *    another app is visibly in front (our own task never feeds the LLM —
     *    otherwise the agent reads its own transcript and gets confused).
     * 2. Otherwise the active/focused window from [windows].
     * 3. Otherwise the first non-PrivateAgent application window.
     *
     * Our own package is only dumped as a last resort (e.g. the user runs a
     * task that stays inside PrivateAgent).
     */
    private fun reviewedFormWindow(root: AccessibilityNodeInfo, expected: String): Boolean {
        val guard = getSystemService(android.app.KeyguardManager::class.java) ?: return false
        return !guard.isDeviceLocked && !guard.isKeyguardLocked && !ownerOnlyScreen() &&
            expected == "${root.windowId}:${root.packageName}"
    }

    fun dumpScreen(formWindow: String? = null): List<Map<String, Any>> {
        if (formWindow != null) {
            val root = underCard() ?: return emptyList()
            return if (reviewedFormWindow(root, formWindow)) traverseAll(listOf(root)) else emptyList()
        }
        val self = packageName
        // As the screen is now: a page that moved or changed since the last look is read again.
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) clearCache()

        val active = rootInActiveWindow
        if (active != null && active.packageName != self) {
            return traverseAll(listOf(active))
        }

        val wins = try {
            windows?.toList() ?: emptyList()
        } catch (_: Exception) {
            emptyList() // windows may throw SecurityException on some OEM builds.
        }

        val foreign = wins.mapNotNull { it.root }
            .filter { it.packageName != self }
        val focused = wins.firstOrNull { it.isActive || it.isFocused }?.root
            ?.takeIf { it.packageName != self }

        // The app first: the status bar is a window of its own, and comes before it in the list.
        val chosen = focused ?: appWindow()?.root ?: foreign.firstOrNull() ?: active
        return if (chosen != null) traverseAll(listOf(chosen)) else emptyList()
    }

    private fun traverseAll(
        roots: List<AccessibilityNodeInfo>
    ): List<Map<String, Any>> {
        val out = mutableListOf<Map<String, Any>>()
        var index = 0
        for (root in roots) {
            index = traverse(root, index, out)
        }
        return out
    }
    private fun traverse(
        node: AccessibilityNodeInfo?,
        startIndex: Int,
        out: MutableList<Map<String, Any>>
    ): Int {
        if (node == null) return startIndex
        var index = startIndex

        val rect = Rect()
        node.getBoundsInScreen(rect)

        val text = node.text?.toString().orEmpty()
        val desc = node.contentDescription?.toString().orEmpty()
        val className = node.className?.toString().orEmpty()
        val viewId = node.viewIdResourceName.orEmpty()

        val interactive =
            node.isClickable || node.isEditable || node.isScrollable ||
                node.isCheckable || node.isLongClickable
        val hasLabel = text.isNotBlank() || desc.isNotBlank()
        val onScreen = rect.width() > 0 && rect.height() > 0

        if (node.isVisibleToUser && onScreen && (interactive || hasLabel)) {
            out.add(
                hashMapOf(
                    "index" to index,
                    "text" to text,
                    "contentDescription" to desc,
                    "className" to className,
                    "viewId" to viewId,
                    "isClickable" to node.isClickable,
                    "isEditable" to node.isEditable,
                    "isScrollable" to node.isScrollable,
                    "isCheckable" to node.isCheckable,
                    "isChecked" to node.isChecked,
                    "isEnabled" to node.isEnabled,
                    "isSelected" to node.isSelected,
                    "hint" to node.hintText?.toString().orEmpty(),
                    "isPassword" to node.isPassword,
                    "left" to rect.left,
                    "top" to rect.top,
                    "right" to rect.right,
                    "bottom" to rect.bottom,
                    "centerX" to rect.centerX(),
                    "centerY" to rect.centerY()
                )
            )
            index++
        }

        for (i in 0 until node.childCount) {
            val child = node.getChild(i) ?: continue
            index = traverse(child, index, out)
        }
        return index
    }

    // ------------------------------------------------------------------
    // Gestures
    // ------------------------------------------------------------------

    /** Short tap at absolute screen coordinates. */
    fun clickAt(x: Float, y: Float, result: MethodChannel.Result) {
        // Android's permission and install dialogs are for the owner's own finger (security sweep, Dec 9).
        if (ownerOnlyScreen()) { result.success(false); return }
        val path = Path().apply { moveTo(x, y) }
        val stroke = GestureDescription.StrokeDescription(path, 0L, 80L)
        dispatch(GestureDescription.Builder().addStroke(stroke).build(), result)
    }

    /**
     * Presses the thing whose middle is at that spot through its own click action, which no card
     * or moving page gets in the way of; a tap on the spot when it has none.
     */
    fun press(x: Int, y: Int, result: MethodChannel.Result) {
        if (ownerOnlyScreen()) { result.success(false); return }
        val at = Rect()
        var found: AccessibilityNodeInfo? = null
        val nodes = ArrayDeque<AccessibilityNodeInfo>()
        appRoot()?.let { nodes.add(it) }
        while (nodes.isNotEmpty()) {
            val node = nodes.removeFirst()
            if (!node.isVisibleToUser) continue
            node.getBoundsInScreen(at)
            if (at.centerX() == x && at.centerY() == y) found = node // the innermost last
            for (i in 0 until node.childCount) node.getChild(i)?.let { nodes.add(it) }
        }
        var target = found
        while (target != null && !target.isClickable) target = target.parent
        if (target != null && target.isEnabled && !target.isPassword && target.performAction(AccessibilityNodeInfo.ACTION_CLICK)) {
            result.success(true)
            return
        }
        clickAt(x.toFloat(), y.toFloat(), result)
    }

    /**
     * A number for what the app on the screen shows now: another number after a press means the
     * press did something. The keyboard coming up and a text field taking the focus count too;
     * a button that only got the focus did nothing. Null
     * when it cannot be read.
     */
    fun screenMark(): Int? {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) clearCache()
        val root = appRoot()?.takeIf { it.packageName != packageName } ?: return null
        var mark = root.packageName.hashCode() * 31 + root.windowId
        mark = mark * 31 + (try { windows.count { it.type == android.view.accessibility.AccessibilityWindowInfo.TYPE_INPUT_METHOD } } catch (_: Exception) { 0 })
        val at = Rect()
        val nodes = ArrayDeque<AccessibilityNodeInfo>()
        nodes.add(root)
        var seen = 0
        while (nodes.isNotEmpty() && seen++ < 1500) {
            val node = nodes.removeFirst()
            node.getBoundsInScreen(at)
            val state = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) node.stateDescription?.toString() else null
            mark = mark * 31 + java.util.Objects.hash(node.text?.toString(), node.contentDescription?.toString(), state, at.left, at.top, at.right, at.bottom,
                node.isChecked, node.isSelected, node.isEditable && node.isFocused, node.isEnabled)
            for (i in 0 until node.childCount) node.getChild(i)?.let { nodes.add(it) }
        }
        return mark
    }

    /** Linear swipe between two points over [durationMs] milliseconds. */
    fun swipe(
        startX: Float,
        startY: Float,
        endX: Float,
        endY: Float,
        durationMs: Long,
        result: MethodChannel.Result
    ) {
        val path = Path().apply {
            moveTo(startX, startY)
            lineTo(endX, endY)
        }
        val clamped = durationMs.coerceIn(50L, 5000L)
        val stroke = GestureDescription.StrokeDescription(path, 0L, clamped)
        dispatch(GestureDescription.Builder().addStroke(stroke).build(), result)
    }
    /**
     * Scrolls the screen. Semantics: [direction] is the content direction to
     * reveal, so "down" reveals content further down the page (finger swipes
     * up). Prefers a native scroll action on the first scrollable node and
     * falls back to a swipe gesture.
     */
    fun scroll(direction: String, result: MethodChannel.Result) {
        val forward = direction.lowercase() == "down" || direction.lowercase() == "right"
        val vertical =
            direction.lowercase() == "down" || direction.lowercase() == "up"

        val scrollable = findFirstScrollable(appRoot())
        if (scrollable != null) {
            val action = if (forward) {
                AccessibilityNodeInfo.ACTION_SCROLL_FORWARD
            } else {
                AccessibilityNodeInfo.ACTION_SCROLL_BACKWARD
            }
            if (scrollable.performAction(action)) {
                result.success(true)
                return
            }
        }

        // Gesture fallback.
        val metrics = resources.displayMetrics
        val w = metrics.widthPixels.toFloat()
        val h = metrics.heightPixels.toFloat()
        val cx = w / 2f
        val cy = h / 2f
        val dy = h * 0.30f
        val dx = w * 0.30f
        when (direction.lowercase()) {
            "down" -> swipe(cx, cy + dy / 2, cx, cy - dy / 2, 380, result)
            "up" -> swipe(cx, cy - dy / 2, cx, cy + dy / 2, 380, result)
            "left" -> swipe(cx - dx / 2, cy, cx + dx / 2, cy, 380, result)
            "right" -> swipe(cx + dx / 2, cy, cx - dx / 2, cy, 380, result)
            else -> {
                if (vertical) swipe(cx, cy + dy / 2, cx, cy - dy / 2, 380, result)
                else result.success(false)
            }
        }
    }

    private fun dispatch(gesture: GestureDescription, result: MethodChannel.Result) {
        val accepted = dispatchGesture(
            gesture,
            object : GestureResultCallback() {
                override fun onCompleted(gestureDescription: GestureDescription?) {
                    mainHandler.post { result.success(true) }
                }

                override fun onCancelled(gestureDescription: GestureDescription?) {
                    mainHandler.post { result.success(false) }
                }
            },
            mainHandler
        )
        if (!accepted) result.success(false)
    }

    private fun findFirstScrollable(node: AccessibilityNodeInfo?): AccessibilityNodeInfo? {
        if (node == null) return null
        if (node.isScrollable && node.isVisibleToUser) return node
        for (i in 0 until node.childCount) {
            val found = findFirstScrollable(node.getChild(i))
            if (found != null) return found
        }
        return null
    }
    // ------------------------------------------------------------------
    // Text input
    // ------------------------------------------------------------------

    /**
     * Sets [text] into the currently focused editable node, or the first
     * editable node found on screen. Returns false when no input exists.
     */
    fun typeText(text: String): Boolean {
        val root = appRoot() ?: return false
        var target = root.findFocus(AccessibilityNodeInfo.FOCUS_INPUT)
        if (target == null || !target.isEditable) {
            target = findFirstEditable(root)
        }
        if (target == null) return false
        // Never types into a password field or onto Android's permission and install dialogs (security sweep, Dec 9).
        if (target.isPassword || ownerOnlyScreen()) return false

        target.performAction(AccessibilityNodeInfo.ACTION_FOCUS)
        val args = Bundle().apply {
            putCharSequence(
                AccessibilityNodeInfo.ACTION_ARGUMENT_SET_TEXT_CHARSEQUENCE,
                text
            )
        }
        return target.performAction(AccessibilityNodeInfo.ACTION_SET_TEXT, args)
    }

    /** Where dictation may type: the box with the cursor, or why there is none. */
    class Dictated(val node: AccessibilityNodeInfo?, val app: String, val why: String)

    /** The box the owner's cursor is in, never the first one found, and never a private one (HaleyDictation). */
    fun dictationBox(): Dictated {
        ownerOnlyWhy()?.let { return Dictated(null, "", it) }
        val node = findFocus(AccessibilityNodeInfo.FOCUS_INPUT)
        val app = node?.packageName?.toString().orEmpty()
        if (node == null || !node.isEditable || !node.isEnabled || app == packageName) return Dictated(null, app, "Tap the box you want me to type in.")
        val named = listOf(node.viewIdResourceName?.substringAfterLast('/'), node.hintText, node.contentDescription)
        if (node.isPassword || named.any { it != null && privateField.containsMatchIn(it) })
            return Dictated(null, app, "I don't type into password, card or code boxes.")
        return Dictated(node, app, "")
    }

    /** What the box holds now; its greyed-out hint is not text. */
    fun dictationText(node: AccessibilityNodeInfo): String =
        if (!node.refresh() || node.isShowingHintText) "" else node.text?.toString().orEmpty()

    private fun dictated(node: AccessibilityNodeInfo, text: String, cursor: Int): Boolean {
        if (!node.performAction(AccessibilityNodeInfo.ACTION_SET_TEXT, Bundle().apply {
                putCharSequence(AccessibilityNodeInfo.ACTION_ARGUMENT_SET_TEXT_CHARSEQUENCE, text) })) return false
        node.performAction(AccessibilityNodeInfo.ACTION_SET_SELECTION, Bundle().apply {
            putInt(AccessibilityNodeInfo.ACTION_ARGUMENT_SELECTION_START_INT, cursor)
            putInt(AccessibilityNodeInfo.ACTION_ARGUMENT_SELECTION_END_INT, cursor) })
        return true
    }

    /** Types [piece] at the cursor, over what is selected. The text as it went in, or null when the box took nothing. */
    fun dictate(node: AccessibilityNodeInfo, piece: String): String? {
        val old = dictationText(node)
        val ends = listOf(node.textSelectionStart, node.textSelectionEnd).map { if (it in 0..old.length) it else old.length }
        val from = ends.min()
        val put = com.local.haley.agent.HaleyDictationWords.join(old.substring(0, from), piece)
        return if (dictated(node, old.substring(0, from) + put + old.substring(ends.max()), from + put.length)) put else null
    }

    /** Puts [words] in exactly as they are, at the cursor or over what is selected. */
    fun pasteWords(node: AccessibilityNodeInfo, words: String): Boolean {
        val old = dictationText(node)
        val ends = listOf(node.textSelectionStart, node.textSelectionEnd).map { if (it in 0..old.length) it else old.length }
        return dictated(node, old.replaceRange(ends.min(), ends.max(), words), ends.min() + words.length)
    }

    /** One shot has an exact cursor/selection. Do not replace at an inferred position. */
    fun typeFocusedWords(node: AccessibilityNodeInfo, words: String, before: String, from: Int, to: Int): Boolean {
        if (isRecordingMacro) return false
        val now = dictationBox().node ?: return false
        if (now != node || !now.isFocused || !now.isVisibleToUser ||
            (if (now.isShowingHintText) "" else now.text?.toString().orEmpty()) != before ||
            minOf(now.textSelectionStart, now.textSelectionEnd) != from ||
            maxOf(now.textSelectionStart, now.textSelectionEnd) != to) return false
        if (from !in 0..before.length || to !in from..before.length) return false
        return dictated(now, before.replaceRange(from, to, words), from + words.length)
    }

    /** Takes [tail] out again, only where it still stands right before the cursor. */
    fun dictateErase(node: AccessibilityNodeInfo, tail: String): Boolean {
        val old = dictationText(node)
        val at = node.textSelectionEnd.takeIf { it in 0..old.length } ?: old.length
        if (!old.substring(0, at).endsWith(tail)) return false
        return dictated(node, old.removeRange(at - tail.length, at), at - tail.length)
    }

    /** The box as it was before dictation, only if nothing else has changed it. */
    fun dictateBack(node: AccessibilityNodeInfo, now: String, before: String): Boolean =
        node.refresh() && !ownerOnlyScreen() && dictationText(node) == now && dictated(node, before, before.length)

    /** [node] is the box the owner was shown: its own words, what it holds, and the words beside it, read live. */
    private fun stillSays(node: AccessibilityNodeInfo, root: AccessibilityNodeInfo, box: Map<String, Any?>, x0: Int, y0: Int): Boolean {
        if (!node.refresh()) return false // gone
        val mine = Rect().also { node.getBoundsInScreen(it) }
        // The keyboard may have moved the page: the words beside the box moved with it.
        val movedX = mine.centerX() - x0
        val movedY = mine.centerY() - y0
        fun same(now: CharSequence?, key: String) = now?.toString().orEmpty() == (box[key] as? String).orEmpty()
        if (!node.isEditable || !node.isEnabled || node.isPassword || !same(node.viewIdResourceName, "id") || !same(node.hintText, "hint") ||
            !same(node.contentDescription, "about") || !same(node.text, "text")) return false
        val beside = box["beside"] as? String ?: return true
        val x = (box["besideX"] as? Number)?.toInt()?.plus(movedX)
        val y = (box["besideY"] as? Number)?.toInt()?.plus(movedY)
        val at = Rect()
        val nodes = ArrayDeque<AccessibilityNodeInfo>().apply { add(root) }
        while (nodes.isNotEmpty()) {
            val n = nodes.removeFirst()
            n.getBoundsInScreen(at)
            if (at.centerX() == x && at.centerY() == y && n.isVisibleToUser &&
                (n.text?.toString()?.takeIf { it.isNotEmpty() } ?: n.contentDescription?.toString().orEmpty()) == beside) return true
            for (i in 0 until n.childCount) n.getChild(i)?.let { nodes.add(it) }
        }
        return false
    }

    /** Puts [text] into the box whose middle is at that spot; no other box is ever written to. */
    fun typeAt(x: Int, y: Int, text: String, box: Map<String, Any?>? = null, formWindow: String? = null): Boolean {
        if (ownerOnlyScreen()) return false
        val at = Rect()
        val nodes = ArrayDeque<AccessibilityNodeInfo>()
        val root = underCard()?.takeIf { box == null || it.packageName?.toString() == box["app"] } ?: return false
        if (formWindow != null && (box == null || !reviewedFormWindow(root, formWindow))) return false
        nodes.add(root)
        while (nodes.isNotEmpty()) {
            val node = nodes.removeFirst()
            node.getBoundsInScreen(at)
            if (node.isEditable && node.isVisibleToUser && node.isEnabled && !node.isPassword && at.centerX() == x && at.centerY() == y) {
                // Another box has come to that place since the owner said yes: nothing is typed.
                if (box != null && !stillSays(node, root, box, x, y)) return false
                node.performAction(AccessibilityNodeInfo.ACTION_FOCUS)
                // Looked at once more after the focus, which can open another window or change the box.
                if (box != null) {
                    if (ownerOnlyScreen()) return false
                    val now = underCard()?.takeIf { it.packageName?.toString() == box["app"] && it.windowId == node.windowId } ?: return false
                    if (formWindow != null && !reviewedFormWindow(now, formWindow)) return false
                    if (!stillSays(node, now, box, x, y) || !node.isVisibleToUser) return false
                }
                val args = Bundle().apply { putCharSequence(AccessibilityNodeInfo.ACTION_ARGUMENT_SET_TEXT_CHARSEQUENCE, text) }
                return node.performAction(AccessibilityNodeInfo.ACTION_SET_TEXT, args)
            }
            for (i in 0 until node.childCount) node.getChild(i)?.let { nodes.add(it) }
        }
        return false
    }

    /** Android's permission, install and uninstall dialogs: screen control never acts on these. */
    fun ownerOnlyScreen(): Boolean = ownerOnlyWhy() != null

    /** What to say when the screen in front is left to the owner's own hand; null when it is not. */
    fun ownerOnlyWhy(): String? {
        val top = appWindow()
        // Android 14 and up show nothing of the permission box to Screen Control: a window that
        // cannot be read is left to the owner too.
        if (top != null && top.root == null) return UNREADABLE
        val pkg = appRoot()?.packageName?.toString() ?: return null
        if (pkg.contains("permissioncontroller") && mayAnswer(this)) return null
        return if (pkg.contains("permissioncontroller") || pkg.contains("packageinstaller")) OWN_TAP else null
    }

    private fun findFirstEditable(node: AccessibilityNodeInfo?): AccessibilityNodeInfo? {
        if (node == null) return null
        if (node.isEditable && node.isVisibleToUser && node.isEnabled && !node.isPassword) return node
        for (i in 0 until node.childCount) {
            val found = findFirstEditable(node.getChild(i))
            if (found != null) return found
        }
        return null
    }

    // ------------------------------------------------------------------
    // Global keys
    // ------------------------------------------------------------------

    /** Handles back/home/recents/notifications/lock plus IME enter. */
    fun pressKey(key: String): Boolean = when (key.lowercase()) {
        "back" -> performGlobalAction(GLOBAL_ACTION_BACK)
        "home" -> performGlobalAction(GLOBAL_ACTION_HOME)
        "recents", "recent" -> performGlobalAction(GLOBAL_ACTION_RECENTS)
        // Recents twice is Android's own switch to the app used before this one.
        "last_app" -> performGlobalAction(GLOBAL_ACTION_RECENTS) && Handler(Looper.getMainLooper()).postDelayed(
            { performGlobalAction(GLOBAL_ACTION_RECENTS) }, 400)
        "notifications" -> performGlobalAction(GLOBAL_ACTION_NOTIFICATIONS)
        "quick_settings" -> performGlobalAction(GLOBAL_ACTION_QUICK_SETTINGS)
        "power_dialog" -> performGlobalAction(GLOBAL_ACTION_POWER_DIALOG)
        "lock" -> Build.VERSION.SDK_INT >= Build.VERSION_CODES.P &&
            performGlobalAction(GLOBAL_ACTION_LOCK_SCREEN)
        "enter" -> pressImeEnter()
        // A short wait lets Haley's card close first, so the shot shows the screen, not her.
        "screenshot" -> Build.VERSION.SDK_INT >= Build.VERSION_CODES.P && Handler(Looper.getMainLooper()).postDelayed(
            { performGlobalAction(GLOBAL_ACTION_TAKE_SCREENSHOT) }, 900)
        else -> false
    }

    private fun pressImeEnter(): Boolean {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.R) return false
        val root = appRoot() ?: return false
        val target = root.findFocus(AccessibilityNodeInfo.FOCUS_INPUT) ?: return false
        return target.performAction(
            AccessibilityNodeInfo.AccessibilityAction.ACTION_IME_ENTER.id
        )
    }

    // ------------------------------------------------------------------
    // Screenshot (Android 11+ / API 30+)
    // ------------------------------------------------------------------

    /** Captures the screen and delivers a Base64-encoded PNG via [result]. */
    fun takeScreenshotBase64(result: MethodChannel.Result) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.R) {
            result.error(
                "UNSUPPORTED",
                "Screenshots require Android 11 (API 30) or newer",
                null
            )
            return
        }
        shot { soft, code ->
            if (soft == null) {
                result.error("FAILED", "takeScreenshot failed with code $code", null)
                return@shot
            }
            Thread {
                try {
                    val stream = ByteArrayOutputStream()
                    soft.compress(Bitmap.CompressFormat.PNG, 85, stream)
                    soft.recycle()
                    val b64 = Base64.encodeToString(stream.toByteArray(), Base64.NO_WRAP)
                    mainHandler.post { result.success(b64) }
                } catch (e: Exception) {
                    mainHandler.post { result.error("FAILED", e.message, null) }
                }
            }.start()
        }
    }

    /** The whole screen as it is now, or null and Android's reason; once, on the main thread. Android 11 or newer. */
    @androidx.annotation.RequiresApi(Build.VERSION_CODES.R)
    internal fun shot(then: (Bitmap?, Int) -> Unit) {
        try {
            takeScreenshot(
                Display.DEFAULT_DISPLAY,
                mainExecutor,
                object : TakeScreenshotCallback {
                    override fun onSuccess(screenshotResult: ScreenshotResult) {
                        val soft = try {
                            val buffer = screenshotResult.hardwareBuffer
                            val hard = Bitmap.wrapHardwareBuffer(buffer, screenshotResult.colorSpace)
                            buffer.close()
                            hard?.copy(Bitmap.Config.ARGB_8888, false).also { hard?.recycle() }
                        } catch (e: RuntimeException) {
                            null
                        }
                        then(soft, 0)
                    }

                    override fun onFailure(errorCode: Int) = then(null, errorCode)
                }
            )
        } catch (e: RuntimeException) {
            then(null, 0)
        }
    }

    /** The pulled-down shade goes up, so that the app under it is in sight. */
    fun shadeAway() {
        performGlobalAction(if (Build.VERSION.SDK_INT >= 31) GLOBAL_ACTION_DISMISS_NOTIFICATION_SHADE else GLOBAL_ACTION_BACK)
    }
}
