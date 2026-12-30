package dev.offlineoffice.office

import android.content.Context
import android.text.InputType
import android.view.KeyEvent
import android.view.View
import android.view.inputmethod.BaseInputConnection
import android.view.inputmethod.EditorInfo
import android.view.inputmethod.InputConnection
import android.view.inputmethod.InputMethodManager

/**
 * The keyboard for the Office page, in the app's own window (the host route). The page lives in
 * another process, and Android gives an embedded window of another process no keyboard
 * (android-12.0.0_r34 WindowManagerService.java:7692-7720: only the focused window's own process).
 * This view takes the keyboard in the app's window and passes what is typed to the same
 * editor session ([sink]: "text" with text, "delete" with before/after, "key" with an Android
 * key code), where it goes in as the page's own typing would.
 */
class OfficeTypingView(context: Context, private val sink: (kind: String, text: String?, a: Int, b: Int) -> Unit) : View(context) {
    init {
        isFocusable = true
        isFocusableInTouchMode = true
    }

    /**
     * What was typed here since the last tap in the page, as the keyboard sees it ([before]), and
     * the part of it still being composed (its last [composing] characters). Suggestions,
     * autocorrect, swipe and voice typing replace composed text; only the changed part is
     * deleted and typed again. Nothing here is ever logged.
     */
    private val text = TypingText { kind, t, a, b -> sink(kind, t, a, b) }
    private val before: StringBuilder get() = text.before
    private var composing: Int
        get() = text.composing
        set(v) { text.composing = v }
    /**
     * Which connections may type: every one made in the editing session now, the newest or not;
     * [hide] ends the session and all of them (see [TypingGate]).
     */
    private val gate = TypingGate()

    override fun onCheckIsTextEditor() = true

    override fun onCreateInputConnection(out: EditorInfo): InputConnection {
        out.inputType = InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_FLAG_MULTI_LINE or InputType.TYPE_TEXT_FLAG_CAP_SENTENCES
        out.imeOptions = EditorInfo.IME_FLAG_NO_FULLSCREEN or EditorInfo.IME_FLAG_NO_EXTRACT_UI or EditorInfo.IME_ACTION_NONE
        out.initialSelStart = before.length
        out.initialSelEnd = before.length
        val mine = gate.open()
        // A new connection mid-word is told what is being composed, as a text field tells it, so the
        // keyboard itself says what it replaces ("teh" corrected to "the", "K" to "Know"): nothing guessed.
        val end = before.length
        val start = end - composing.coerceIn(0, end)
        if (start < end) post {
            if (gate.accepts(mine) && gate.newest(mine) && composing > 0) context.getSystemService(InputMethodManager::class.java)
                ?.updateSelection(this, before.length, before.length, before.length - composing.coerceIn(0, before.length), before.length)
        }
        return object : BaseInputConnection(this, false) {
            // A connection of an ended session (Done, put away, card closed, another document) does
            // nothing. The composition is the editor's, not the connection's (as in a text field):
            // a newer connection goes on with it, and is told where it is (below).
            fun live(): Boolean = gate.accepts(mine)
            /** Android is ending this connection: not the keyboard finishing its word. */
            var closing = false
            override fun closeConnection() { closing = true; try { super.closeConnection() } finally { closing = false } }
            override fun setComposingText(text: CharSequence?, newCursorPosition: Int): Boolean { if (live()) compose(text?.toString().orEmpty(), keep = true); return true }
            override fun commitText(text: CharSequence?, newCursorPosition: Int): Boolean { if (live()) compose(text?.toString().orEmpty(), keep = false); return true }
            override fun finishComposingText(): Boolean { if (!closing && live()) text.finish(); return true }
            override fun setComposingRegion(start: Int, end: Int): Boolean { if (live()) text.region(start, end); return true }
            override fun deleteSurroundingText(beforeLength: Int, afterLength: Int): Boolean { if (live()) erase(beforeLength, afterLength); return true }
            override fun deleteSurroundingTextInCodePoints(beforeLength: Int, afterLength: Int): Boolean {
                if (!live()) return true
                var units = 0
                var points = 0
                while (points < beforeLength && units < before.length) {
                    units += Character.charCount(Character.codePointBefore(before, before.length - units)); points++
                }
                erase(units + (beforeLength - points), afterLength)
                return true
            }
            override fun sendKeyEvent(event: KeyEvent): Boolean { if (event.action == KeyEvent.ACTION_DOWN && live()) key(event); return true }
            override fun getTextBeforeCursor(n: Int, flags: Int): CharSequence = before.substring((before.length - n.coerceAtLeast(0)).coerceAtLeast(0))
            override fun getTextAfterCursor(n: Int, flags: Int): CharSequence = ""
            override fun getSelectedText(flags: Int): CharSequence? = null
            override fun performEditorAction(actionCode: Int): Boolean { if (live()) enter(); return true }
        }
    }

    private fun compose(next: String, keep: Boolean) = text.compose(next, keep)

    private fun erase(units: Int, after: Int) = text.erase(units, after)

    private fun enter() = text.enter()

    private fun key(e: KeyEvent): Boolean {
        if (e.keyCode == KeyEvent.KEYCODE_BACK) return false
        when (e.keyCode) {
            KeyEvent.KEYCODE_DEL -> { erase(1, 0); return true }
            KeyEvent.KEYCODE_ENTER, KeyEvent.KEYCODE_NUMPAD_ENTER -> { enter(); return true }
        }
        if (e.keyCode in KEYS) { composing = 0; before.setLength(0); sink("key", null, e.keyCode, 0); return true }
        val c = e.unicodeChar
        if (c == 0) return false
        composing = 0 // a key adds to the text, it never replaces what is being composed
        compose(String(Character.toChars(c)), keep = false)
        return true
    }

    // A physical keyboard types here too; Back is never taken (it closes the keyboard, then leaves).
    override fun onKeyDown(keyCode: Int, event: KeyEvent): Boolean = key(event) || super.onKeyDown(keyCode, event)
    override fun onKeyUp(keyCode: Int, event: KeyEvent): Boolean =
        keyCode != KeyEvent.KEYCODE_BACK && (keyCode in KEYS || event.unicodeChar != 0) || super.onKeyUp(keyCode, event)

    /** The owner tapped somewhere else in the page: the keyboard starts afresh there. */
    fun restart() {
        // A tap elsewhere in the same page: typing starts afresh there, in the same session, so a
        // connection the keyboard is still using keeps typing (nothing older is ended here).
        composing = 0
        before.setLength(0)
        context.getSystemService(InputMethodManager::class.java)?.restartInput(this)
    }

    /** Asked for by a tap in the page and not put away since: the keyboard is this view's. */
    private var armed = false
    /** Focus taken back at most once per tap, so two views can never pass it back and forth. */
    private var reclaimed = false
    /** The keyboard's connection restarted at most once per tap. */
    private var restarted = false

    /** Which tap the keyboard retries belong to: a new tap, Done or closing ends the old ones. */
    private var tap = 0

    fun show() {
        armed = true
        gate.arm()
        reclaimed = false
        restarted = false
        requestFocus()
        ask()
        confirm(++tap, 0)
    }

    /**
     * Checks a little later that the keyboard really came up for this tap, and asks again a few times
     * if it did not (about 1 in 5 taps missed it on the emulator, Dec 28). It stops for good once the
     * keyboard has shown, or when the person taps elsewhere, presses Done, closes the card or taps
     * again, so it never brings back a keyboard the person put away.
     */
    private fun confirm(forTap: Int, tries: Int) {
        postDelayed({
            if (forTap != tap || !armed || !isAttachedToWindow) return@postDelayed
            if (tries >= 5) return@postDelayed
            // Focus can be away for a moment while the card's surfaces swap (Edit): check again,
            // and take it back only if nothing else has it, never from a field the person chose.
            if (!hasFocus() || !hasWindowFocus()) {
                if (!hasFocus() && lostToNobody()) requestFocus()
                confirm(forTap, tries + 1)
                return@postDelayed
            }
            if (keyboardShown()) return@postDelayed
            val imm = context.getSystemService(InputMethodManager::class.java) ?: return@postDelayed
            if (!imm.isActive(this)) imm.restartInput(this)
            imm.showSoftInput(this, 0)
            confirm(forTap, tries + 1)
        }, 200L)
    }

    /** The keyboard is on screen (Android 11 and later can tell); earlier versions count it as shown. */
    private fun keyboardShown(): Boolean =
        if (android.os.Build.VERSION.SDK_INT >= 30) rootWindowInsets?.isVisible(android.view.WindowInsets.Type.ime()) == true
        else true

    /**
     * Shown once this view has both view focus and window focus. With both, Android 12 can still
     * leave the keyboard with no view connected (input method client MainActivity, served view
     * null): then the connection is restarted once, and the keyboard asked for after it.
     */
    private fun ask() = post {
        if (!armed || !hasFocus() || !hasWindowFocus()) return@post
        val imm = context.getSystemService(InputMethodManager::class.java) ?: return@post
        if (!imm.isActive(this) && !restarted) {
            // Android only connects a view on a real focus change (InputMethodManager checkFocus):
            // one bounded focus transition, then the keyboard only once this view is connected.
            restarted = true
            clearFocus()
            requestFocus()
            post {
                if (!armed || !hasFocus()) return@post
                if (!imm.isActive(this)) imm.restartInput(this)
                post { if (armed && hasFocus() && imm.isActive(this)) imm.showSoftInput(this, 0) }
            }
        } else imm.showSoftInput(this, 0)
    }

    /** Focus that is now nowhere, or on this view's own page surface: the keyboard was this view's. */
    private fun lostToNobody(): Boolean {
        val now = rootView.findFocus()
        return now == null || (now is android.view.SurfaceView && now.parent === parent)
    }

    private fun reclaim() {
        if (!armed || reclaimed || hasFocus() || !isAttachedToWindow || !isShown || !lostToNobody()) return
        reclaimed = true
        composing = 0
        if (requestFocus()) ask()
    }

    override fun onWindowFocusChanged(hasWindowFocus: Boolean) {
        super.onWindowFocusChanged(hasWindowFocus)
        if (!hasWindowFocus || !armed) return
        if (hasFocus()) ask() else reclaim()
    }

    /** Focus taken by anything else, a text field included, is left there. */
    override fun onFocusChanged(gainFocus: Boolean, direction: Int, previouslyFocusedRect: android.graphics.Rect?) {
        super.onFocusChanged(gainFocus, direction, previouslyFocusedRect)
        if (!gainFocus && armed) post { reclaim() }
    }

    fun hide() {
        armed = false
        tap++
        gate.end()
        composing = 0
        before.setLength(0)
        if (windowToken != null) context.getSystemService(InputMethodManager::class.java)?.hideSoftInputFromWindow(windowToken, 0)
    }

    companion object {
        /** What the keyboard may see of what was typed here (it only needs the last words). */
        const val MAX_KEPT = 200
        /** Keys passed to the editor as keys (see [OfficeDocument.ownerType]). */
        val KEYS = setOf(
            KeyEvent.KEYCODE_DEL, KeyEvent.KEYCODE_FORWARD_DEL, KeyEvent.KEYCODE_ENTER, KeyEvent.KEYCODE_NUMPAD_ENTER,
            KeyEvent.KEYCODE_TAB, KeyEvent.KEYCODE_DPAD_UP, KeyEvent.KEYCODE_DPAD_DOWN, KeyEvent.KEYCODE_DPAD_LEFT,
            KeyEvent.KEYCODE_DPAD_RIGHT, KeyEvent.KEYCODE_MOVE_HOME, KeyEvent.KEYCODE_MOVE_END, KeyEvent.KEYCODE_PAGE_UP,
            KeyEvent.KEYCODE_PAGE_DOWN, KeyEvent.KEYCODE_ESCAPE,
        )
    }
}
