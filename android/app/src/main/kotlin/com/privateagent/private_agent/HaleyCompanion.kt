package com.privateagent.private_agent

import android.app.KeyguardManager
import android.app.Notification
import android.app.Person
import android.os.Build
import android.telecom.TelecomManager
import android.os.Handler
import android.os.Looper
import android.service.notification.StatusBarNotification
import java.util.UUID
import android.os.SystemClock
import android.view.accessibility.AccessibilityNodeInfo
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel

/**
 * Companion-app commands that need Android calls (haley/companion):
 * who is calling (from the dialer's own call notification, seen by the Haley message
 * reader the owner allowed; no phone-state or call-log permission), clearing
 * notifications (the same reader), and pasting into the box the owner tapped
 * (Haley Screen Control). Each answers NEEDS_READER or NEEDS_SCREEN_CONTROL when
 * the owner has not turned that on. Copy and read the clipboard (ClipboardManager) are
 * here too, so Haley's screen and the wake card (no window, no Flutter platform plugin)
 * use the same code.
 */
internal object HaleyCompanion {
    private data class IncomingCall(val identity: Notice, val label: String?)
    private data class Notice(val key: String, val posted: Long)
    private data class ClearReview(val token: String, val until: Long,
        val reader: InboxNotificationListenerService, val notices: List<Notice>)

    private fun dismissible(n: StatusBarNotification) = n.isClearable && !n.isOngoing &&
        n.notification.flags and Notification.FLAG_GROUP_SUMMARY == 0 &&
        n.notification.category != Notification.CATEGORY_CALL

    /** Only a current incoming CallStyle notification from the phone's dialer
     * can name a caller. An active/missed/VoIP notice is not that evidence. */
    private fun incomingCall(row: StatusBarNotification, dialers: Set<String>): IncomingCall? {
        if (row.packageName !in dialers) return null
        if (Build.VERSION.SDK_INT < 31) return null
        val n = row.notification
        val extras = n.extras ?: return null
        if (n.category != Notification.CATEGORY_CALL ||
            n.flags and Notification.FLAG_GROUP_SUMMARY != 0 ||
            extras.getString(Notification.EXTRA_TEMPLATE) != Notification.CallStyle::class.java.name ||
            extras.getInt(Notification.EXTRA_CALL_TYPE) != Notification.CallStyle.CALL_TYPE_INCOMING) return null
        val person = if (Build.VERSION.SDK_INT >= 33) {
            extras.getParcelable(Notification.EXTRA_CALL_PERSON, Person::class.java)
        } else {
            @Suppress("DEPRECATION")
            extras.getParcelable<Person>(Notification.EXTRA_CALL_PERSON)
        }
        val label = person?.name?.toString()?.trim()?.take(80)?.takeIf { it.isNotBlank() }
        return IncomingCall(Notice(row.key, row.postTime), label)
    }

    /** The apps in sight, the one under Haley's card before her own windows. */
    private fun apps(svc: AgentAccessibilityService): List<AccessibilityNodeInfo> =
        svc.windows.filter { it.type == android.view.accessibility.AccessibilityWindowInfo.TYPE_APPLICATION }
            .mapNotNull { it.root }.ifEmpty { listOfNotNull(svc.rootInActiveWindow) }
            .sortedBy { it.packageName?.toString() == svc.packageName }

    private fun board(app: android.content.Context) =
        app.getSystemService(android.content.Context.CLIPBOARD_SERVICE) as android.content.ClipboardManager

    /**
     * The words the owner selected in the app in front. Boxes and text views say what is selected.
     * A web page does not, but it copies its own selection when asked, and the clipboard's time
     * tells whether it did.
     */
    private fun copySelected(svc: AgentAccessibilityService, app: android.content.Context, then: (String) -> Unit) {
        var page: AccessibilityNodeInfo? = null
        var left = 3000
        val queue = ArrayDeque(apps(svc))
        while (queue.isNotEmpty() && left-- > 0) {
            val n = queue.removeFirst()
            if (n.isVisibleToUser) {
                val text = n.text
                val from = minOf(n.textSelectionStart, n.textSelectionEnd)
                val to = maxOf(n.textSelectionStart, n.textSelectionEnd)
                if (text != null && from >= 0 && to > from && to <= text.length && !n.isShowingHintText) {
                    if (n.isPassword) return then("PROTECTED_INPUT")
                    board(app).setPrimaryClip(android.content.ClipData.newPlainText("Haley", text.subSequence(from, to).toString()))
                    return then("OK")
                }
                if (page == null && n.className?.toString() == "android.webkit.WebView") page = n
            }
            for (i in 0 until n.childCount) n.getChild(i)?.let { queue.addLast(it) }
        }
        val web = page ?: return then("NOTHING")
        // Null when it is empty; without her card in use also when Android does not let her see it.
        fun copiedAt() = runCatching { board(app).primaryClipDescription?.timestamp }.getOrNull()
        val before = copiedAt()
        val took = web.performAction(AccessibilityNodeInfo.ACTION_COPY)
        android.os.Handler(android.os.Looper.getMainLooper())
            .postDelayed({
                val after = copiedAt()
                then(if (after != null && after > (before ?: 0L)) "OK" else if (took && after == null && !com.local.haley.agent.HaleyCardCover.up()) "ASKED" else "NOTHING")
            }, 400)
    }

    private fun paste(svc: AgentAccessibilityService, app: android.content.Context): String {
        val node = apps(svc).firstNotNullOfOrNull { it.findFocus(AccessibilityNodeInfo.FOCUS_INPUT)?.takeIf { f -> f.isEditable } }
        if (node == null || !node.isEnabled || !node.isVisibleToUser || !node.isFocused) return "NO_FIELD"
        if (node.isPassword || svc.ownerOnlyScreen()) return "PROTECTED_INPUT"
        // Android lets only the window in use read the clipboard. With her card open that is the card
        // and the app's own paste does nothing, so the words are put in from here.
        val words = runCatching { board(app).primaryClip?.takeIf { it.itemCount > 0 }?.getItemAt(0)?.text?.toString() }.getOrNull()
        // Putting words in this way would take the bold and the links out of a formatted box.
        val formatted = formatted(node)
        if (!formatted && !words.isNullOrEmpty() && svc.pasteWords(node, words)) return "OK"
        return if (node.performAction(AccessibilityNodeInfo.ACTION_PASTE)) "OK" else if (formatted) "FORMATTED" else "FAILED"
    }

    private fun formatted(node: AccessibilityNodeInfo): Boolean {
        val text = node.text as? android.text.Spanned ?: return false
        return text.getSpans(0, text.length, Any::class.java).any {
            it is android.text.style.StyleSpan && it.style != android.graphics.Typeface.NORMAL ||
                it is android.text.style.ClickableSpan || it is android.text.style.BulletSpan || it is android.text.style.QuoteSpan
        }
    }

    private fun richOrComposing(node: AccessibilityNodeInfo): Boolean {
        val text = node.text as? android.text.Spanned ?: return false
        return text.getSpans(0, text.length, Any::class.java).any {
            it is android.text.style.CharacterStyle || it is android.text.style.ParagraphStyle ||
                text.getSpanFlags(it) and android.text.Spanned.SPAN_COMPOSING != 0
        }
    }

    fun register(context: android.content.Context, messenger: BinaryMessenger) {
        val app = context.applicationContext
        fun locked(): Boolean {
            val guard = app.getSystemService(KeyguardManager::class.java) ?: return true
            return guard.isDeviceLocked || guard.isKeyguardLocked
        }
        var review: ClearReview? = null  // A token belongs only to this engine.
        val main = Handler(Looper.getMainLooper())
        fun reader() = if (com.local.haley.agent.HaleyNotificationGrant.granted(app))
            InboxNotificationListenerService.instance else null
        fun list(svc: InboxNotificationListenerService) =
            if (reader() === svc) runCatching { svc.activeNotifications }.getOrNull() else null
        fun key(n: StatusBarNotification) = Notice(n.key, n.postTime)
        MethodChannel(messenger, "haley/companion").setMethodCallHandler { call, result ->
            when (call.method) {
                "copy" -> {
                    val text = call.arguments as? String
                    val board = app.getSystemService(android.content.Context.CLIPBOARD_SERVICE) as? android.content.ClipboardManager
                    val ok = text != null && board != null &&
                        runCatching { board.setPrimaryClip(android.content.ClipData.newPlainText("Haley", text)); true }.getOrDefault(false)
                    result.success(mapOf("status" to if (ok) "OK" else "FAILED"))
                }
                "typeFocused" -> {
                    fun say(status: String) = result.success(mapOf("status" to status))
                    if (locked()) { say("LOCKED"); return@setMethodCallHandler }
                    if (!com.local.haley.agent.HaleyCardCover.up()) { say("NO_CARD"); return@setMethodCallHandler }
                    val svc = AgentAccessibilityService.instance
                    if (svc == null) { say("NEEDS_SCREEN_CONTROL"); return@setMethodCallHandler }
                    if (svc.isRecordingMacro) { say("RECORDING_MACRO"); return@setMethodCallHandler }
                    val words = call.arguments as? String
                    if (words.isNullOrBlank() || words.length > 1000 ||
                        words.any { it.isISOControl() || it == '\u2028' || it == '\u2029' }) {
                        say("FAILED"); return@setMethodCallHandler
                    }
                    val node = runCatching { svc.dictationBox().node }.getOrNull()
                    if (node == null || !node.isFocused || !node.isVisibleToUser ||
                        node.packageName.isNullOrBlank()) { say("NO_FIELD"); return@setMethodCallHandler }
                    if (richOrComposing(node)) { say("PROTECTED"); return@setMethodCallHandler }
                    val before = if (node.isShowingHintText) "" else node.text?.toString().orEmpty()
                    val from = minOf(node.textSelectionStart, node.textSelectionEnd)
                    val to = maxOf(node.textSelectionStart, node.textSelectionEnd)
                    if (before.length > 30000 || from !in 0..before.length || to !in from..before.length) {
                        say("NO_FIELD"); return@setMethodCallHandler
                    }
                    val expected = before.replaceRange(from, to, words)
                    if (locked()) { say("LOCKED"); return@setMethodCallHandler }
                    if (!runCatching { svc.typeFocusedWords(node, words, before, from, to) }
                            .getOrDefault(false)) { say("UNKNOWN"); return@setMethodCallHandler }
                    main.postDelayed({
                        if (locked()) say("LOCKED")
                        else {
                            val readBack = runCatching {
                                if (!com.local.haley.agent.HaleyCardCover.up() ||
                                    AgentAccessibilityService.instance !== svc) return@runCatching false
                                val now = svc.dictationBox().node ?: return@runCatching false
                                now == node && now.isFocused && now.isVisibleToUser && !now.isShowingHintText &&
                                    now.text?.toString() == expected && now.textSelectionStart == from + words.length &&
                                    now.textSelectionEnd == from + words.length
                            }.getOrDefault(false)
                            say(if (readBack) "OK" else "UNKNOWN")
                        }
                    }, 350L)
                }
                "clipboard" -> {
                    if (locked()) { result.success(mapOf("status" to "LOCKED")); return@setMethodCallHandler }
                    // Android hides the clipboard from apps in the background: then this is empty.
                    val board = app.getSystemService(android.content.Context.CLIPBOARD_SERVICE) as? android.content.ClipboardManager
                    val text = runCatching {
                        val clip = board?.primaryClip
                        if (clip == null || clip.itemCount == 0) "" else clip.getItemAt(0).coerceToText(app)?.toString() ?: ""
                    }.getOrDefault("")
                    result.success(mapOf("status" to "OK", "text" to text))
                }
                "whoIsCalling" -> {
                    fun tell(status: String) = result.success(mapOf("status" to status))
                    if (locked()) { tell("LOCKED"); return@setMethodCallHandler }
                    val svc = reader()
                    if (svc == null) { tell("NEEDS_READER"); return@setMethodCallHandler }
                    if (Build.VERSION.SDK_INT < 31) { tell("UNVERIFIED"); return@setMethodCallHandler }
                    fun dialers() = runCatching {
                        val telecom = app.getSystemService(TelecomManager::class.java)
                        setOfNotNull(telecom?.defaultDialerPackage, telecom?.systemDialerPackage)
                    }.getOrDefault(emptySet())
                    val trusted = dialers()
                    if (trusted.isEmpty()) { tell("UNVERIFIED"); return@setMethodCallHandler }
                    val before = list(svc)
                    if (before == null) { tell("UNVERIFIED"); return@setMethodCallHandler }
                    val calls = before.mapNotNull { incomingCall(it, trusted) }
                    val who = calls.singleOrNull()
                    val sameDialers = dialers() == trusted
                    val after = list(svc)?.mapNotNull { incomingCall(it, trusted) }
                    when {
                        locked() -> tell("LOCKED")
                        reader() !== svc -> tell("NEEDS_READER")
                        !sameDialers || after == null || after.toSet() != calls.toSet() -> tell("CHANGED")
                        calls.isEmpty() -> tell("NO_CALL")
                        who?.label == null -> tell("UNVERIFIED")
                        else -> result.success(mapOf("status" to "OK", "caller" to who.label))
                    }
                }
                "prepareNotificationClear" -> {
                    review = null
                    if (locked()) {
                        result.success(mapOf("status" to "LOCKED")); return@setMethodCallHandler
                    }
                    val svc = reader()
                    if (svc == null) {
                        result.success(mapOf("status" to "NEEDS_READER")); return@setMethodCallHandler
                    }
                    val seen = list(svc)?.filter(::dismissible)?.map(::key)
                    if (seen == null || locked()) {
                        result.success(mapOf("status" to if (locked()) "LOCKED" else "FAILED")); return@setMethodCallHandler
                    }
                    if (seen.isEmpty()) {
                        result.success(mapOf("status" to "EMPTY")); return@setMethodCallHandler
                    }
                    val token = UUID.randomUUID().toString()
                    review = ClearReview(token, SystemClock.elapsedRealtime() + 45_000, svc, seen)
                    result.success(mapOf("status" to "CONFIRM", "count" to seen.size, "token" to token))
                }
                "clearNotifications" -> {
                    val approved = review
                    review = null // consume before any result or system action
                    fun tell(status: String, count: Int = 0) = result.success(mapOf("status" to status, "count" to count))
                    if (locked()) { tell("LOCKED"); return@setMethodCallHandler }
                    if (approved == null || call.argument<String>("token") != approved.token ||
                        SystemClock.elapsedRealtime() >= approved.until) {
                        tell("CHANGED"); return@setMethodCallHandler
                    }
                    val svc = approved.reader
                    if (reader() !== svc) { tell("NEEDS_READER"); return@setMethodCallHandler }
                    val current = list(svc)?.filter(::dismissible)?.map(::key)?.toSet()
                    if (current == null || !current.containsAll(approved.notices)) {
                        tell("CHANGED"); return@setMethodCallHandler
                    }
                    val issued = mutableSetOf<String>()
                    // A newly arrived notification is not in the approved list.
                    for (notice in approved.notices) {
                        if (locked() || reader() !== svc) break
                        val exact = list(svc)?.firstOrNull { key(it) == notice && dismissible(it) }
                        if (exact != null && runCatching { svc.cancelNotification(notice.key); true }.getOrDefault(false)) {
                            issued.add(notice.key)
                        }
                    }
                    fun observe(remaining: Int) {
                        // An unavailable or changed listener is not proof of an empty shade.
                        val after = if (locked()) null else list(svc)
                        if (after == null) { tell("UNCONFIRMED"); return }
                        val still = after.map { it.key }.toSet()
                        val gone = issued.count { it !in still }
                        if (gone == approved.notices.size) tell("OK", gone)
                        else if (remaining == 0 || issued.isEmpty()) {
                            tell(if (gone > 0) "PARTIAL" else "UNCONFIRMED", gone)
                        } else main.postDelayed({ observe(remaining - 1) }, 160)
                    }
                    observe(5)
                }
                "paste", "copySelected" -> {
                    if (locked()) { result.success(mapOf("status" to "LOCKED")); return@setMethodCallHandler }
                    if (AgentAccessibilityService.instance == null) { result.success(mapOf("status" to "NEEDS_SCREEN_CONTROL")); return@setMethodCallHandler }
                    // Android does not show Screen Control an app that Haley's card covers.
                    com.local.haley.agent.HaleyCardCover.seen(app, true) { done ->
                        fun say(status: String) { done.run(); result.success(mapOf("status" to status)) }
                        val svc = AgentAccessibilityService.instance
                        when {
                            svc == null -> say("NEEDS_SCREEN_CONTROL")
                            locked() -> say("LOCKED")
                            svc.ownerOnlyScreen() -> say("PROTECTED_INPUT")
                            call.method == "paste" -> say(runCatching { paste(svc, app) }.getOrDefault("FAILED"))
                            else -> runCatching { copySelected(svc, app, ::say) }.onFailure { say("FAILED") }
                        }
                    }
                }
                else -> result.notImplemented()
            }
        }
    }
}
