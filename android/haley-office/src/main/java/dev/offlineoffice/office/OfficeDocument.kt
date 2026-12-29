// SPDX-License-Identifier: GPL-3.0-or-later
package dev.offlineoffice.office

import android.annotation.SuppressLint
import android.content.ClipboardManager
import android.content.Context
import android.content.pm.ApplicationInfo
import android.graphics.PointF
import android.net.Uri
import android.os.SystemClock
import android.util.Log
import android.view.GestureDetector
import android.view.InputDevice
import android.view.MotionEvent
import android.view.View
import android.webkit.WebView
import java.io.File
import java.io.IOException
import java.util.concurrent.atomic.AtomicReference
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.flow.MutableSharedFlow
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.SharedFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asSharedFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withTimeout
import org.json.JSONObject
import org.libreoffice.androidlib.COWebViewClient
import org.libreoffice.androidlib.LOActivity

/**
 * One Word, Excel or PowerPoint document open in the engine and shown in [webView] through
 * the Collabora front-end. Lives in the `:office` process ([OfficeService]); create it on
 * the main thread.
 *
 * The engine edits [file] in place. On Android the engine cannot close a document without
 * ending its process, so there is no close: the process is ended instead ([OfficeClient.close]).
 */
internal class OfficeDocument(private val context: Context, val file: File) {

    sealed interface State {
        data object Loading : State
        data object Ready : State
        data class Failed(val message: String) : State
    }

    private val socket = FakeSocket()
    private val pendingSave = AtomicReference<CompletableDeferred<Boolean>?>(null)
    private val pendingSelection = AtomicReference<CompletableDeferred<String>?>(null)
    private val saveLock = Mutex()

    private val _state = MutableStateFlow<State>(State.Loading)
    val state: StateFlow<State> = _state.asStateFlow()

    /** The engine's own modified flag: set by the first edit, cleared by a save. */
    private val _modified = MutableStateFlow(false)
    /** Typed since the engine last said the document changed (a cell may still be open). */
    @Volatile private var typedUnconfirmed = false

    /**
     * The spreadsheet cell of the latest typing ("sheet:col:row"), read as it happens. Every typing
     * event clears it at once and counts [typedRev]; only the read made for that very event may set
     * it, so a late or failed read never stands for newer typing (Dec 29). Each read is
     * queued on the page before anything that could enter or move the cell (detach, save), so it
     * sees the cell the letters went to.
     */
    @Volatile private var typedCell: String? = null
    @Volatile private var typedRev = 0L
    @Volatile private var cellRead: kotlinx.coroutines.CompletableDeferred<Unit>? = null
    val modified: StateFlow<Boolean> = _modified.asStateFlow()

    /** The user pressed Save inside the front-end. */
    private val _saveRequests = MutableSharedFlow<Unit>(extraBufferCapacity = 1)
    val saveRequests: SharedFlow<Unit> = _saveRequests.asSharedFlow()

    /**
     * Web, e-mail and phone links the user chose to open (after the page's own "External link"
     * confirmation). The app hands them to another app; this process never goes online.
     */
    private val _linkRequests = MutableSharedFlow<String>(extraBufferCapacity = 4)
    val linkRequests: SharedFlow<String> = _linkRequests.asSharedFlow()

    /** Writer's live word count line (null until the engine reports one). */
    private val _wordCount = MutableStateFlow<String?>(null)
    val wordCount: StateFlow<String?> = _wordCount.asStateFlow()

    /** Word only: the page mostly on screen (from 1) and the page count, reported by [PAGE_JS]. */
    private val _page = MutableStateFlow<Pair<Int, Int>?>(null)
    val page: StateFlow<Pair<Int, Int>?> = _page.asStateFlow()

    /** Match counts of find-all searches (0 when nothing matched). */
    private val _searchResults = MutableSharedFlow<Int>(extraBufferCapacity = 4)
    val searchResults: SharedFlow<Int> = _searchResults.asSharedFlow()

    private val bridge = LOActivity(object : LOActivity.Listener {
        override fun onEngineMessage(message: ByteArray) = deliver(message)
        override fun onFrontEndMessage(message: String): Boolean = handleFrontEnd(message)
    })

    /** Shown in whatever window currently hosts it; never recreated. */
    val webView: WebView = createWebView()

    /**
     * A physical keyboard is in use. The page then never asks for the on-screen keyboard, so a
     * wrong or stale value leaves the user unable to type (issue #14): it follows the app's
     * live value, and the loaded page is told about every change.
     */
    var hardwareKeyboard: Boolean
        get() = bridge.hardwareKeyboard
        set(value) {
            if (bridge.hardwareKeyboard == value) return
            bridge.hardwareKeyboard = value
            if (_state.value == State.Ready) {
                webView.post { webView.evaluateJavascript("if (window.keyboard) window.keyboard.hardwareKeyboardAttached = $value;", null) }
            }
        }

    /**
     * The user tapped the page of an editable document that is still in reading mode, where the
     * keyboard does not come up until the page's pencil button is tapped (issue #14).
     */
    private val _viewTaps = MutableSharedFlow<Unit>(extraBufferCapacity = 1)
    val viewTaps: SharedFlow<Unit> = _viewTaps.asSharedFlow()

    private var readOnly = false

    /** Starts loading. Progress and failures are reported through [state]. */
    suspend fun open(darkTheme: Boolean, readOnly: Boolean) {
        this.darkTheme = darkTheme
        this.readOnly = readOnly
        // The page's scripts need a recent WebView; an old one leaves a blank page, so say why.
        val webViewVersion = WebView.getCurrentWebViewPackage()?.versionName
        val webViewMajor = webViewVersion?.substringBefore('.')?.toIntOrNull()
        if (webViewMajor != null && webViewMajor < MIN_WEBVIEW_MAJOR) {
            _state.value = State.Failed(
                "Office documents need a newer Android System WebView (this phone has version " +
                    "$webViewMajor, and $MIN_WEBVIEW_MAJOR or newer is needed). Update \"Android System WebView\" " +
                    "in the Play Store or your app store, then tap Reload.",
            )
            return
        }
        val nativeArchive = OfficeEngine.prepare(context)
        val notebookbar = context.resources.configuration.smallestScreenWidthDp >= 600
        val fileUrl = Uri.fromFile(file).toString()
        OfficeEngine.call {
            bridge.createCOOLWSD(
                context.applicationInfo.dataDir, context.cacheDir.absolutePath,
                nativeArchive.absolutePath, context.assets, fileUrl,
                if (notebookbar) "notebookbar" else "classic", USER_NAME,
            )
        }
        val page = Uri.parse(FRONT_END).buildUpon()
            .appendQueryParameter("file_path", fileUrl)
            .appendQueryParameter("lang", "en-US")
            .appendQueryParameter("permission", if (readOnly) "readonly" else "edit")
            .apply { if (notebookbar) appendQueryParameter("userinterfacemode", "notebookbar") }
            .apply { if (darkTheme) appendQueryParameter("darkTheme", "true") }
            .build().toString()
        webView.loadUrl(page)
    }

    private var darkTheme: Boolean? = null

    /** Switches the page between light and dark, as the front-end expects from its host. */
    fun setDarkTheme(dark: Boolean) {
        if (darkTheme == dark) return
        darkTheme = dark
        deliver((if (dark) "mobile: darkthemeactivated" else "mobile: lightthemeactivated").toByteArray())
    }

    /** Saves the document to [file], in its own format. */
    suspend fun save() = saveLock.withLock {
        check(_state.value == State.Ready) { "The document is not open" }
        val result = CompletableDeferred<Boolean>()
        pendingSave.set(result)
        val savedGeneration = editGeneration
        try {
            // Text still being typed into a cell is accepted first, so the saved file has it.
            val accept = if (typedUnconfirmed) 0 else 1
            OfficeEngine.call { bridge.postMobileMessageNative("save dontTerminateEdit=$accept dontSaveIfUnmodified=0 extendedData=") }
            val ok = withTimeout(SAVE_TIMEOUT_MS) { result.await() }
            if (!ok) throw IOException("The document could not be saved")
            // Clean only if nothing was changed while it saved.
            if (editGeneration == savedGeneration) { typedUnconfirmed = false; mayBeClean(); _modified.value = false }
        } finally {
            pendingSave.compareAndSet(result, null)
        }
    }

    /**
     * Finds [query] through the front-end's own search (which scrolls to and selects the match).
     * With [all] every match is highlighted and counted, reported through [searchResults].
     */
    fun find(query: String, backward: Boolean, all: Boolean) {
        val js = "app.searchService.search(${JSONObject.quote(query)}, $backward, '', ${if (all) 1 else 0})"
        webView.post { webView.evaluateJavascript(js, null) }
    }

    /** Drops search highlights. */
    fun clearFind() = webView.post { webView.evaluateJavascript("app.searchService.resetSelection()", null) }

    /** The current selection as plain text ("" when nothing is selected). */
    suspend fun selectedText(): String {
        check(_state.value == State.Ready) { "The document is still loading" }
        val result = CompletableDeferred<String>()
        pendingSelection.getAndSet(result)?.cancel()
        try {
            OfficeEngine.call { bridge.postMobileMessageNative("gettextselection mimetype=text/plain;charset=utf-8") }
            return withTimeout(SELECTION_TIMEOUT_MS) { result.await() }
        } finally {
            pendingSelection.compareAndSet(result, null)
        }
    }

    /** The page is ready: adds zoom buttons to its toolbar (styled by branding.css). */
    private fun onReady() {
        if (_state.compareAndSet(State.Loading, State.Ready)) {
            addZoomButtons()
            webView.post {
                webView.evaluateJavascript(OPEN_LINKS_JS, null)
                webView.evaluateJavascript(VIEW_TAPS_JS, null)
                webView.evaluateJavascript(PAGE_JS, null)
                webView.evaluateJavascript(BUTTON_TIPS_JS, null)
                webView.evaluateJavascript(KEEP_CONNECTION_JS, null)
                // Opened to view only: the page's own pencil and every way into edit mode are gone,
                // so nothing offers an editor that is not there (32-bit slides, Dec 29).
                if (readOnly) webView.evaluateJavascript(VIEW_ONLY_JS, null)
                // The value may have changed while the page loaded.
                webView.evaluateJavascript("if (window.keyboard) window.keyboard.hardwareKeyboardAttached = ${bridge.hardwareKeyboard};", null)
            }
        }
    }

    private fun addZoomButtons() = webView.post { webView.evaluateJavascript(ZOOM_BUTTONS_JS, null) }

    /**
     * Haley: the owner's own input reached the page (typing, taps, the page's toolbar). Haley's
     * voice commands go straight to the engine through [uno] and never pass through here, so
     * this is the takeover signal for the shared live session.
     */
    // Buffer > 1 (seq652): a tap emitted while the service collector is
    // busy must not vanish silently; takeover is idempotent downstream.
    private val _ownerInput = MutableSharedFlow<Unit>(extraBufferCapacity = 8)
    val ownerInput: SharedFlow<Unit> = _ownerInput.asSharedFlow()
    @Volatile private var ownerHolds = false
    /**
     * The owner's own hand or key reached the page since Haley last had control. The front-end
     * sends some of the same messages by itself while it loads and when the page gains focus;
     * only these count as taking over (Motorola, Dec 27: "You have control" on open).
     */
    @Volatile private var ownerTouched = false

    fun resumeAssistant() {
        check(_state.value == State.Ready) { "The document is not open" }
        ownerHolds = false
        ownerTouched = false
        ownerChoseEdit = false
        _pageTouches.tryEmit(KEYBOARD_HIDE)
        // The page goes back to its view mode only if Edit took it out of it (a pending cell edit
        // is kept: the page accepts it as it leaves edit mode).
        if (editModeByOwner) { editModeByOwner = false; webView.post { webView.evaluateJavascript(LEAVE_EDIT_JS, null) } }
    }

    /**
     * Before a copy is written: a cell still being typed in is entered, and the copy waits until the
     * page has left the cell. The engine's saveAs writes only what is entered, so a cell it refuses
     * (an invalid formula keeps the cell open) stops the copy, and the document stays open with the
     * text (Dec 29). Writer and Impress have no pending cell: the page answers 0.
     */
    private suspend fun acceptTyping() {
        if (!typedUnconfirmed) return
        // The rule is about the cell typed in, not whether any cell is open: on the Motorola the page
        // opens the next cell after Enter, and an open empty cell refused every save (Dec 29).
        // Fails closed: a page that does not answer saves nothing (Dot, Dec 29). The wait is bounded.
        // The read for the latest typing comes first (bounded); unknown falls back to the cautious
        // rule: the open cell is entered and the copy waits for the page to leave it.
        kotlinx.coroutines.withTimeoutOrNull(3_000) { cellRead?.await() }
        val rev = typedRev
        val typed = typedCell
        // Typing during any wait below is newer than what is judged: nothing is copied (Dec 29).
        fun same() { if (typedRev != rev) throw IOException(OfficeProtocol.CELL_NOT_ENTERED) }
        var now = cellState() ?: throw IOException(OfficeProtocol.CELL_NOT_ENTERED)
        same()
        // With the typed cell unknown, only a page that is not editing at all counts as entered.
        if (entered(now, typed)) return
        // Still typing in that cell: entered once, as the page does; a retry with nothing waiting
        // never gets here, so it enters and moves nothing.
        acceptPendingEdit()
        repeat(14) {
            kotlinx.coroutines.delay(150)
            same()
            now = cellState() ?: throw IOException(OfficeProtocol.CELL_NOT_ENTERED)
            same()
            if (entered(now, typed)) return
        }
        // Still in the same cell after the wait (an invalid formula keeps it open): the text stays.
        throw IOException(OfficeProtocol.CELL_NOT_ENTERED)
    }

    /** "0" for Writer and Impress (no pending cell); else "sheet:col:row:editing". */
    private fun entered(state: String, typed: String?): Boolean {
        if (state == "0") return true
        val editing = state.endsWith(":1")
        val cell = state.substringBeforeLast(':')
        // Not editing, or editing another cell than the one typed in: that text was entered.
        return !editing || (typed != null && cell != typed)
    }

    /** Where the selection is and whether a cell is open; null when the page could not say. */
    private suspend fun cellState(): String? = kotlinx.coroutines.withTimeoutOrNull(3_000) {
        kotlinx.coroutines.withContext(kotlinx.coroutines.Dispatchers.Main) {
            kotlinx.coroutines.suspendCancellableCoroutine<String?> { done ->
                webView.evaluateJavascript(CELL_STATE_JS) { v ->
                    val got = v?.trim()?.removeSurrounding("\"")
                    val ok = got == "0" || (got != null && Regex("\\d+:\\d+:\\d+:[01]").matches(got))
                    if (done.isActive) done.resumeWith(Result.success(if (ok) got else null))
                }
            }
        }
    }

    /** Remembers the cell the owner is typing in, as they type; see [typedCell]. */
    private fun noteTypedCell() {
        val rev = ++typedRev
        typedCell = null
        val read = kotlinx.coroutines.CompletableDeferred<Unit>()
        cellRead = read
        webView.post {
            webView.evaluateJavascript(CELL_STATE_JS) { v ->
                val got = v?.trim()?.removeSurrounding("\"")
                if (rev == typedRev && got != null && Regex("\\d+:\\d+:\\d+:[01]").matches(got)) typedCell = got.substringBeforeLast(':')
                read.complete(Unit)
            }
        }
    }

    /** A cell still being typed in is entered, as the page does when it leaves edit mode. */
    fun acceptPendingEdit() = webView.post { webView.evaluateJavascript(ACCEPT_CELL_JS, null) }

    /** Edit put the page itself in edit mode, as its pencil does. */
    @Volatile private var editModeByOwner = false

    /** Until when the engine's "not modified" is believed: once, just after a save or an undo, and only if nothing changed since. */
    @Volatile private var cleanUntil = 0L
    @Volatile private var cleanGeneration = -1L
    /** Counts changes: the engine's "modified", the owner's typing, Haley's edits. */
    @Volatile private var editGeneration = 0L
    private fun mayBeClean() { cleanGeneration = editGeneration; cleanUntil = android.os.SystemClock.uptimeMillis() + CLEAN_WINDOW_MS }
    private fun changed() { editGeneration++; cleanUntil = 0L }

    /** The owner chose Edit (the card's Edit, "let me edit"): a tap on the page brings up the keyboard. */
    @Volatile private var ownerChoseEdit = false

    private val _pageTouches = MutableSharedFlow<Int>(extraBufferCapacity = 8)
    /** A tap on the page ([KEYBOARD_SHOW] when it should bring up the keyboard, else [KEYBOARD_NO]), or [KEYBOARD_HIDE]. */
    val pageTouches: SharedFlow<Int> = _pageTouches.asSharedFlow()

    /**
     * The owner's typing from the app's keyboard (see OfficeTypingView): sent to the engine as the
     * page's own typing is (textinput, removetextcontext, key), through the same owner-input path.
     * What is typed is never logged.
     */
    suspend fun ownerType(kind: String, text: String?, a: Int, b: Int) {
        // Only while the owner is editing (the page's edit mode, or Edit chosen) and has the page
        // since their own touch or Edit: Resume ends that, so typing queued before it is dropped.
        if (_state.value != State.Ready || readOnly || !(editing || ownerChoseEdit) || !(ownerTouched || ownerChoseEdit)) return
        val messages = when (kind) {
            "text" -> if (text.isNullOrEmpty()) emptyList() else listOf("textinput id=0 text=" + Uri.encode(text))
            "remove" -> if (a > 0 || b > 0) listOf("removetextcontext id=0 before=${a.coerceAtLeast(0)} after=${b.coerceAtLeast(0)}") else emptyList()
            "key" -> UNO_KEYS[a]?.let { (char, key) -> listOf("key type=input char=$char key=$key", "key type=up char=0 key=$key") }.orEmpty()
            else -> emptyList()
        }
        if (messages.isEmpty()) return
        OfficeEngine.call {
            if (!(editing || ownerChoseEdit) || !(ownerTouched || ownerChoseEdit)) return@call
            ownerTouched = true
            ownerInputs++
            changed()
            // As for Haley's own edits: the page's view mode marks this view read-only in the engine.
            if (!editing) bridge.postMobileMessageNative("setviewreadonly value=false")
            for (m in messages) if (handleFrontEnd(m)) bridge.postMobileMessageNative(m)
        }
    }

    /** The owner chose Edit: returns once Haley's command in flight (if any) has finished. */
    suspend fun pauseForOwner() {
        check(_state.value == State.Ready) { "The document is not open" }
        readback.withLock { OfficeEngine.call { ownerTouched = true; ownerHolds = true; ownerChoseEdit = true } }
        _ownerInput.tryEmit(Unit)
        // Edit is the page's own edit mode, exactly as its pencil: in view mode the page takes no
        // letters, only moves (64-bit card, Dec 27: Enter moved D6 to D7, K E Y left D6 empty).
        if (!editing && !readOnly) { editModeByOwner = true; webView.post { webView.evaluateJavascript(ENTER_EDIT_JS, null) } }
    }

    private fun beginOwnerControl() {
        if (!ownerTouched) return
        ownerHolds = true
        _ownerInput.tryEmit(Unit)
    }

    /**
     * Haley: runs one UNO command (for example `.uno:GoToCell` with `{"ToPoint":{"type":"string","value":"B7"}}`)
     * in this same document and view, exactly as the page's own toolbar would. Macros and
     * script URLs are refused.
     */
    /** Returns true only when the engine showed this exact edit (typed text read back); false when unconfirmed. */
    suspend fun uno(command: String, argsJson: String?): Boolean {
        check(_state.value == State.Ready) { "The document is not open" }
        require(UNO_NAME.matches(command)) { "Not a plain UNO command" }
        val args = argsJson?.trim().orEmpty()
        if (args.isNotEmpty()) JSONObject(args) // must be one JSON object
        val changes = command in CHANGING_UNO
        // A document opened read-only stays read-only, for Haley too.
        check(!(changes && readOnly)) { OfficeProtocol.NO_CHANGE }
        var before = contentChanges
        var charsBefore: Long? = null
        OfficeEngine.call {
            check(!ownerHolds) { OfficeProtocol.TAKEN_OVER }
            before = contentChanges
            charsBefore = characters(_wordCount.value)
            // On a phone the page opens in its view mode, which marks this view read-only in
            // the engine, and the engine then ignores edits (Motorola, Dec 27: "Typed it." with
            // nothing typed). Haley's own edits make the view editable in the engine only; the
            // page stays in view mode, so touch and keyboard are still not the owner's.
            if (changes && !editing) bridge.postMobileMessageNative("setviewreadonly value=false")
            if (changes) changed()
            if (command == ".uno:Undo") mayBeClean()
            bridge.postMobileMessageNative(if (args.isEmpty()) "uno $command" else "uno $command $args")
        }
        if (!changes) return true
        // Haley never says she typed what is not there: no sign of a change at all is NO_CHANGE.
        val until = android.os.SystemClock.uptimeMillis() + CHANGE_WAIT_MS
        while (contentChanges == before && android.os.SystemClock.uptimeMillis() < until) kotlinx.coroutines.delay(50)
        check(contentChanges != before) { OfficeProtocol.NO_CHANGE }
        // Typed text is read back: select what is just left of the cursor, compare, step back.
        // Other edits have no exact read-back here and are reported as unconfirmed.
        val typed = if (command == ".uno:InsertText" && args.isNotEmpty())
            runCatching { JSONObject(args).getJSONObject("Text").getString("value") }.getOrNull() else null
        // Only in a text document: in a spreadsheet the same keys would move between cells.
        val textDocument = file.extension.lowercase() in setOf("docx", "doc", "odt", "rtf", "fodt")
        if (!textDocument || typed == null || typed.isEmpty() || typed.length > 200 || '\n' in typed) return false
        val n = typed.length
        // The read-back moves the cursor: never while, or once, the owner has the document.
        return readback.withLock {
        if (ownerHolds) return@withLock false
        // The text left of the cursor can match without this insertion (the same word typed
        // twice): where the engine reports its character count, it must have grown by as much.
        val grown = charsBefore?.let { b ->
            val want = b + typed.codePointCount(0, typed.length)
            val end = android.os.SystemClock.uptimeMillis() + COUNT_WAIT_MS
            while ((characters(_wordCount.value) ?: b) < want && android.os.SystemClock.uptimeMillis() < end) kotlinx.coroutines.delay(50)
            (characters(_wordCount.value) ?: b) >= want
        } ?: false // no count reported: the read-back alone cannot rule out an earlier identical word
        if (!grown) return@withLock false
        val inputs = ownerInputs
        val selected = OfficeEngine.call {
            if (ownerHolds) return@call false
            bridge.postMobileMessageNative("uno .uno:GoLeft {\"Count\":{\"type\":\"short\",\"value\":$n},\"Select\":{\"type\":\"boolean\",\"value\":true}}")
            true
        }
        if (!selected) return@withLock false
        // Read at once and put the cursor back right after, even if the owner touched meanwhile.
        val back = runCatching { selectedText() }.getOrNull()
        // Put the cursor back only if the owner has not touched or typed since: then it is theirs.
        val untouched = OfficeEngine.call {
            if (ownerInputs != inputs) return@call false
            bridge.postMobileMessageNative("uno .uno:GoRight {\"Count\":{\"type\":\"short\",\"value\":$n},\"Select\":{\"type\":\"boolean\",\"value\":false}}")
            true
        }
        untouched && back == typed
        }
    }

    /** Each finger-down or key from the owner on the page. */
    @Volatile private var ownerInputs = 0L

    /** "12 words, 60 characters" -> 60 (the whole document, while nothing is selected). */
    private fun characters(count: String?): Long? =
        count?.let { Regex("""([\d][\d,.\u00a0 ]*)\s*characters""").find(it) }
            ?.groupValues?.get(1)?.filter(Char::isDigit)?.toLongOrNull()

    /** Held through a read-back; the owner's Edit waits for it, so their cursor is never moved. */
    private val readback = Mutex()

    /** Counts the engine's reports that the document's content changed (repainted parts, modified). */
    @Volatile private var contentChanges = 0L

    /** Haley: writes the document, with unsaved edits, to [target] in [format]; the original file is untouched. */
    suspend fun saveAs(target: File, format: String) {
        check(_state.value == State.Ready) { "The document is not open" }
        require(format in SAVE_FORMATS) { "Unsupported format" }
        acceptTyping()
        target.delete()
        OfficeEngine.call { bridge.saveAs(Uri.fromFile(target).toString(), format, null) }
        if (target.length() == 0L) throw IOException("The copy could not be written")
    }

    /** Writes the document as a PDF to [target], leaving the document itself as it is. */
    suspend fun exportPdf(target: File) {
        check(_state.value == State.Ready) { "The document is not open" }
        acceptTyping()
        target.delete()
        OfficeEngine.call { bridge.saveAs(Uri.fromFile(target).toString(), "pdf", null) }
        if (target.length() == 0L) throw IOException("The PDF could not be written")
    }

    @SuppressLint("SetJavaScriptEnabled")
    private fun createWebView(): WebView {
        if (context.applicationInfo.flags and ApplicationInfo.FLAG_DEBUGGABLE != 0) {
            WebView.setWebContentsDebuggingEnabled(true)
        }
        return WebView(context).apply {
            settings.javaScriptEnabled = true
            settings.domStorageEnabled = true
            // The front-end comes from file:///android_asset, which these do not affect.
            settings.allowFileAccess = false
            settings.allowContentAccess = false
            settings.blockNetworkLoads = true
            webViewClient = COWebViewClient(socket)
            // Embedded in Haley's window: it must be able to take focus for the soft keyboard.
            isFocusable = true
            isFocusableInTouchMode = true
            addJavascriptInterface(bridge, "COOLMessageHandler")
            // Looked up per touch: the listener is initialised after this view.
            setOnTouchListener { v, e ->
                // View only: no tap, double-tap or long press ever reaches the page, in the card or
                // full screen; only scrolling, zooming and swiping slides do (32-bit slides, Dec 29).
                if (readOnly) return@setOnTouchListener viewOnlyTouch.onTouch(v, e)
                if (e.actionMasked == MotionEvent.ACTION_DOWN) { ownerTouched = true; ownerInputs++ }
                tapped(v, e)
                val used = longPressSelects.onTouch(v, e)
                if (OfficeTrace.ON && (e.actionMasked == MotionEvent.ACTION_DOWN || e.actionMasked == MotionEvent.ACTION_UP))
                    OfficeTrace.log("page-touch", "action" to e.actionMasked, "x" to e.x.toInt(), "y" to e.y.toInt(),
                        "w" to v.width, "h" to v.height, "visible" to v.visibility, "focused" to v.isFocused,
                        "windowFocus" to v.hasWindowFocus(), "editing" to editing, "consumed" to used)
                used
            }
            if (OfficeTrace.ON) {
                setOnFocusChangeListener { _, has -> OfficeTrace.log("page-focus", "focused" to has) }
                viewTreeObserver.addOnWindowFocusChangeListener { has -> OfficeTrace.log("page-window-focus", "focused" to has) }
            }
            setOnKeyListener { _, _, e ->
                // View only: no key reaches the page (Back is handled by the window, not the page).
                if (readOnly) return@setOnKeyListener e.keyCode != android.view.KeyEvent.KEYCODE_BACK
                if (e.action == android.view.KeyEvent.ACTION_DOWN) { ownerTouched = true; ownerInputs++; beginOwnerControl() }
                false
            }
        }
    }

    /**
     * Opened to view only. A touch is held back until it is plainly a drag or a pinch (it moved past
     * the touch slop, or a second finger came down); then the page gets it from its first point on,
     * so it scrolls, zooms or changes the slide. A tap, a double-tap (two taps) or a long press
     * (held still) never reaches the page, so neither the page's pencil nor a slide's text can be
     * opened for editing.
     */
    private val viewOnlyTouch = object : View.OnTouchListener {
        private var start: MotionEvent? = null
        private var passing = false
        private var dead = false
        private var synthesizing = false

        @SuppressLint("ClickableViewAccessibility")
        override fun onTouch(v: View, e: MotionEvent): Boolean {
            if (synthesizing) return false
            when (e.actionMasked) {
                MotionEvent.ACTION_DOWN -> {
                    start?.recycle()
                    start = MotionEvent.obtain(e)
                    passing = false
                    dead = false
                    return true
                }
                MotionEvent.ACTION_CANCEL -> {
                    val was = passing
                    reset()
                    return !was
                }
            }
            if (dead) {
                if (e.actionMasked == MotionEvent.ACTION_UP) reset()
                return true
            }
            if (passing) {
                if (e.actionMasked == MotionEvent.ACTION_UP) reset()
                return false
            }
            val s = start ?: return true
            val held = e.eventTime - s.eventTime >= android.view.ViewConfiguration.getLongPressTimeout()
            val slop = android.view.ViewConfiguration.get(v.context).scaledTouchSlop
            val moved = Math.hypot((e.x - s.x).toDouble(), (e.y - s.y).toDouble()) > slop
            when {
                e.actionMasked == MotionEvent.ACTION_UP -> { reset(); return true } // a tap: dropped
                held -> { dead = true; return true } // a long press: dropped, and the rest of it too
                e.actionMasked == MotionEvent.ACTION_POINTER_DOWN || moved -> {
                    passing = true
                    synthesizing = true
                    v.dispatchTouchEvent(s)
                    synthesizing = false
                    return false // the page sees the first finger, then this event
                }
            }
            return true
        }

        private fun reset() {
            start?.recycle()
            start = null
            passing = false
            dead = false
        }
    }

    // A tap, not a scroll, a pinch or a long press: only a tap brings up the keyboard.
    private var downX = 0f
    private var downY = 0f
    private var downAt = 0L
    private var multi = false

    private fun tapped(v: View, e: MotionEvent) {
        when (e.actionMasked) {
            MotionEvent.ACTION_DOWN -> { downX = e.x; downY = e.y; downAt = e.eventTime; multi = false }
            MotionEvent.ACTION_POINTER_DOWN -> multi = true
            MotionEvent.ACTION_UP -> {
                val slop = android.view.ViewConfiguration.get(v.context).scaledTouchSlop
                val tap = !multi && Math.hypot((e.x - downX).toDouble(), (e.y - downY).toDouble()) <= slop &&
                    e.eventTime - downAt < android.view.ViewConfiguration.getLongPressTimeout()
                if (tap) _pageTouches.tryEmit(if (!readOnly && (editing || ownerChoseEdit)) KEYBOARD_SHOW else KEYBOARD_NO)
            }
        }
    }

    /** The front-end is in edit mode (it says so with EDITMODE messages). */
    @Volatile private var editing = false

    /**
     * In view mode the front-end selects a word on a double-tap and ignores a long-press, which
     * is where Android users try first. A long-press there is turned into a double-tap.
     */
    private val longPressSelects = object : View.OnTouchListener {
        private var pressedAt: PointF? = null
        private var synthesizing = false
        private val detector = GestureDetector(context, object : GestureDetector.SimpleOnGestureListener() {
            override fun onLongPress(e: MotionEvent) {
                pressedAt = PointF(e.x, e.y)
            }
        })

        @SuppressLint("ClickableViewAccessibility")
        override fun onTouch(v: View, event: MotionEvent): Boolean {
            if (synthesizing) return false
            if (event.actionMasked == MotionEvent.ACTION_DOWN) {
                pressedAt = null
                beginOwnerControl()
            }
            detector.onTouchEvent(event)
            val at = pressedAt
            if (event.actionMasked == MotionEvent.ACTION_UP && at != null && !editing) {
                pressedAt = null
                v.post { doubleTap(v, at) }
            }
            return false
        }

        private fun doubleTap(v: View, at: PointF) {
            synthesizing = true
            val t = SystemClock.uptimeMillis()
            for ((offset, action) in listOf(0L to MotionEvent.ACTION_DOWN, 40L to MotionEvent.ACTION_UP, 120L to MotionEvent.ACTION_DOWN, 160L to MotionEvent.ACTION_UP)) {
                val down = if (offset < 100) t else t + 120
                val e = MotionEvent.obtain(down, t + offset, action, at.x, at.y, 0)
                e.source = InputDevice.SOURCE_TOUCHSCREEN
                v.dispatchTouchEvent(e)
                e.recycle()
            }
            synthesizing = false
        }
    }

    /** Engine to front-end: queue the message and have the page fetch the queue. */
    private fun deliver(message: ByteArray) {
        // A tile request the engine could not parse (seen while zooming PowerPoint slides) costs
        // only that tile, which the page asks for again, but the page would cover the document
        // with an error dialog. Keep it to the log.
        if (isRejectedTileRequest(message)) {
            Log.w(TAG, "engine rejected a tile request: ${String(message, 0, minOf(message.size, 120))}")
            return
        }
        socket.enqueue(message)
        if (message.startsWithAscii("invalidatetiles:")) contentChanges++
        when (val event = EngineMessages.parse(message)) {
            is EngineEvent.Modified -> {
                // Unsaved stays unsaved: only a save of the original or an undo makes it clean
                // again. The engine also says "not modified" on a refresh, a refused edit or a
                // saved copy, and Close trusts this flag (64-bit emulator, Dec 27).
                // Typing stays unconfirmed until a save of the original takes it: another edit's
                // "modified" is not that, and nothing typed is ever marked clean.
                if (event.modified) { contentChanges++; changed(); _modified.value = true }
                else if (!typedUnconfirmed && android.os.SystemClock.uptimeMillis() <= cleanUntil && editGeneration == cleanGeneration) {
                    cleanUntil = 0L
                    _modified.value = false
                }
            }
            is EngineEvent.SaveResult -> pendingSave.get()?.complete(event.success)
            EngineEvent.Loaded -> onReady()
            is EngineEvent.LoadFailed -> _state.value = State.Failed("The engine could not open this document (${event.kind})")
            is EngineEvent.WordCount -> _wordCount.value = event.text
            is EngineEvent.SearchResults -> _searchResults.tryEmit(event.count)
            EngineEvent.SearchNotFound -> _searchResults.tryEmit(0)
            is EngineEvent.TextSelection -> pendingSelection.get()?.complete(event.text)
            null -> Unit
        }
        webView.post { webView.evaluateJavascript("window.socket.doSend();", null) }
    }

    private val clipboard = context.getSystemService(ClipboardManager::class.java)

    /** What the system clipboard held just after the last copy or cut inside this document. */
    @Volatile private var lastInternalCopy: CharSequence? = null

    /**
     * The engine pastes from its own clipboard, which only knows what was copied inside this
     * document. When the system clipboard holds something else (copied in another app), that is
     * pasted instead. Returns true when it handled the paste.
     */
    private fun pasteFromSystem(): Boolean {
        val item = clipboard.primaryClip?.takeIf { it.itemCount > 0 }?.getItemAt(0) ?: return false
        val text = item.coerceToText(context)
        if (text.isNullOrEmpty() || text.toString() == lastInternalCopy?.toString()) return false
        val html = item.htmlText
        if (html != null) bridge.paste("text/html", html.toByteArray()) else bridge.paste("text/plain;charset=utf-8", text.toString().toByteArray())
        return true
    }

    private fun isRejectedTileRequest(message: ByteArray): Boolean {
        if (message.size > 120 || !message.startsWithAscii("error:")) return false
        val head = String(message)
        return ("cmd=tile " in head || "cmd=tilecombine " in head) && "kind=invalid" in head
    }

    private fun ByteArray.startsWithAscii(prefix: String): Boolean =
        size >= prefix.length && prefix.indices.all { this[it] == prefix[it].code.toByte() }

    /** Front-end to engine. Returns true to pass the message on. */
    private fun handleFrontEnd(message: String): Boolean {
        val command = message.substringBefore(' ')
        if (command in OWNER_INPUT) beginOwnerControl()
        // Typing counts as a change at once, before the engine accepts the cell (OfficeInput): a
        // close then asks, and a save first accepts what is still being typed (see save).
        // It also ends any clean window an Undo opened: a late "not modified" for the Undo never
        // clears this newer typing (Dec 29).
        if (OfficeInput.types(message)) { typedUnconfirmed = true; noteTypedCell(); changed(); _modified.value = true }
        if (message.startsWith("uno .uno:Undo")) mayBeClean()
        if (command == "uno") {
            when (message.trim()) {
                // The copy reaches the system clipboard shortly after; remember it to recognise it.
                "uno .uno:Copy", "uno .uno:Cut" -> webView.postDelayed({
                    lastInternalCopy = clipboard.primaryClip?.takeIf { it.itemCount > 0 }?.getItemAt(0)?.coerceToText(context)
                }, CLIPBOARD_SETTLE_MS)
                "uno .uno:Paste" -> if (pasteFromSystem()) return false
            }
        }
        when (command) {
            // The page's own Save button. The app's save (which has the engine save, then writes
            // the original) runs instead, so the message is not passed on.
            "save" -> _saveRequests.tryEmit(Unit)
            // The page closed its document view (its "close" button is hidden by branding.css,
            // but this is the safety net). The engine keeps running, so offer Reload rather than
            // leave a blank page.
            "BYE" -> _state.value = State.Failed("The document view was closed.")
            "hideProgressbar" -> onReady()
            OPEN_LINK -> {
                val url = message.substringAfter(' ', "").trim()
                if (LINK_SCHEMES.any { url.startsWith(it, ignoreCase = true) }) _linkRequests.tryEmit(url)
                return false
            }
            PAGE -> {
                val numbers = message.substringAfter(' ', "").trim().split(' ').mapNotNull { it.toIntOrNull() }
                if (numbers.size == 2 && numbers[1] > 0) _page.value = numbers[0].coerceIn(1, numbers[1]) to numbers[1]
                return false
            }
            "EDITMODE" -> {
                editing = message.substringAfter(' ', "").trim() == "on"
                _pageTouches.tryEmit(if (editing) PAGE_EDITING else PAGE_VIEWING)
                if (!editing && !ownerChoseEdit) _pageTouches.tryEmit(KEYBOARD_HIDE)
            }
            VIEW_TAP -> {
                // Give a tap on the pencil button time to switch to edit mode first.
                if (!editing && !readOnly) webView.postDelayed({ if (!editing) _viewTaps.tryEmit(Unit) }, VIEW_TAP_SETTLE_MS)
                return false
            }
            "LIGHT_SCREEN", "DIM_SCREEN" -> webView.post { webView.keepScreenOn = command == "LIGHT_SCREEN" }
            // Not offered yet: printing, export, and opening links (the app is offline).
            "PRINT", "downloadas", "exportfile", "HYPERLINK", "REQUESTFILECOPY" ->
                Log.i(TAG, "ignored front-end request: $message")
        }
        // Closing the document would end the process (see class comment); the rest only
        // concern upstream's own Activity.
        return command != "save" && command !in BLOCKED
    }

    private companion object {
        const val TAG = "OfficeDocument"
        const val FRONT_END = "file:///android_asset/dist/cool.html"
        /** The front-end uses class static blocks (94) and structuredClone (98). */
        const val MIN_WEBVIEW_MAJOR = 98
        const val USER_NAME = "Me"
        const val SAVE_TIMEOUT_MS = 120_000L
        const val SELECTION_TIMEOUT_MS = 10_000L
        const val CLIPBOARD_SETTLE_MS = 600L
        /** Haley: plain dispatch names only; no macro:, vnd.sun.star.script: or service URLs. */
        val UNO_NAME = Regex("^\\.uno:[A-Za-z][A-Za-z0-9]{0,63}$")
        val SAVE_FORMATS = setOf("docx", "xlsx", "pptx", "doc", "xls", "ppt", "odt", "ods", "odp", "rtf", "pdf", "csv", "txt")
        /** Front-end messages that only the owner's own touch, typing or toolbar use send. */
        /** Haley's commands that change the document; each must show a change before it counts as done. */
        /** The page's own switch to and from edit mode (its pencil), both only when needed. */
        // The pencil itself: on a phone the page's setPermission('edit') keeps a view in its
        // read-only stage (Permission.js setPermission, stayReadOnly), only the pencil's click
        // (_switchToEditMode) leaves it (64-bit card, Dec 27).
        const val ENTER_EDIT_JS = "if (window.app && app.map && app.map.isEditMode && !app.map.isEditMode()) { var b = document.getElementById('mobile-edit-button'); if (b) b.click(); }"
        // Back to the read-only stage as the page opens in it, the pencil still working; an open
        // cell is accepted first.
        const val LEAVE_EDIT_JS = "if (window.app && app.map && app.map.isEditMode && app.map.isEditMode()) { var m = app.map; if (m.acceptPendingCellEdit) m.acceptPendingCellEdit(); m._enterReadOnlyMode('readonly'); var b = $('#mobile-edit-button'); b.off('click'); b.css('display', 'flex'); b.on('click', function () { m._switchToEditMode(); }); }"
        const val VIEW_ONLY_JS = "(function(){var s=document.createElement('style');" +
            "s.textContent='#mobile-edit-button,.mobile-edit-button,#mobile-edit-button *{display:none!important;visibility:hidden!important;pointer-events:none!important}';" +
            "document.head.appendChild(s);var hide=function(){var b=document.getElementById('mobile-edit-button');" +
            "if(b&&!(b.style.display==='none'&&b.style.getPropertyPriority('display')==='important')){b.style.setProperty('display','none','important');b.style.setProperty('pointer-events','none','important');}};hide();" +
            "new MutationObserver(hide).observe(document.body,{subtree:true,childList:true,attributes:true,attributeFilter:['style','class']});" +
            "var m=window.app&&app.map;if(!m)return;var no=function(){};" +
            "m._switchToEditMode=no;m._enterEditMode=no;m._requestFileCopy=no;if(m.setPermission){var sp=m.setPermission;m.setPermission=function(p){return sp.call(this,'readonly');};}})()"
        const val ACCEPT_CELL_JS = "if (window.app && app.map && app.map.acceptPendingCellEdit) app.map.acceptPendingCellEdit();"
        /** "0" outside spreadsheets; else "sheet:col:row:editing", editing by the very test of the page's
         *  acceptPendingCellEdit (cell text cursor, or the formula bar focused or editing); "-1" unknown. */
        const val CELL_STATE_JS = "(function(){try{var m=window.app&&app.map;if(!m||!m.getDocType)return '-1';if(m.getDocType()!=='spreadsheet')return '0';" +
            "if(!app.file||!app.file.textCursor||!app.calc||!app.calc.cellAddress||!m.getCurrentPartNumber)return '-1';var f=m.formulabar;" +
            "var e=(app.file.textCursor.visible||(f&&((f.hasFocus&&f.hasFocus())||(f.isInEditMode&&f.isInEditMode()))))?1:0;" +
            "return m.getCurrentPartNumber()+':'+app.calc.cellAddress.x+':'+app.calc.cellAddress.y+':'+e;}catch(x){return '-1';}})()"
        const val CLEAN_WINDOW_MS = 3_000L
        val CHANGING_UNO = setOf(".uno:InsertText", ".uno:EnterString", ".uno:InsertRowsAfter", ".uno:Undo", ".uno:Redo")
        const val CHANGE_WAIT_MS = 4_000L
        const val COUNT_WAIT_MS = 1_500L
        const val KEYBOARD_NO = 0
        const val KEYBOARD_SHOW = 1
        const val KEYBOARD_HIDE = 2
        /** The page itself is in its edit mode ([PAGE_EDITING]) or its view mode ([PAGE_VIEWING]). */
        const val PAGE_EDITING = 3
        const val PAGE_VIEWING = 4
        /** Android key code to the engine's (char, UNO key code), as the page's own keyboard sends them. */
        val UNO_KEYS = mapOf(
            android.view.KeyEvent.KEYCODE_DEL to (8 to 1283), android.view.KeyEvent.KEYCODE_FORWARD_DEL to (0 to 1286),
            android.view.KeyEvent.KEYCODE_ENTER to (13 to 1280), android.view.KeyEvent.KEYCODE_NUMPAD_ENTER to (13 to 1280),
            android.view.KeyEvent.KEYCODE_TAB to (9 to 1282), android.view.KeyEvent.KEYCODE_ESCAPE to (27 to 1281),
            android.view.KeyEvent.KEYCODE_DPAD_DOWN to (0 to 1024), android.view.KeyEvent.KEYCODE_DPAD_UP to (0 to 1025),
            android.view.KeyEvent.KEYCODE_DPAD_LEFT to (0 to 1026), android.view.KeyEvent.KEYCODE_DPAD_RIGHT to (0 to 1027),
            android.view.KeyEvent.KEYCODE_MOVE_HOME to (0 to 1028), android.view.KeyEvent.KEYCODE_MOVE_END to (0 to 1029),
            android.view.KeyEvent.KEYCODE_PAGE_UP to (0 to 1030), android.view.KeyEvent.KEYCODE_PAGE_DOWN to (0 to 1031),
        )
        val OWNER_INPUT = setOf("key", "textinput", "mouse", "uno", "paste", "removetextcontext", "windowkey", "windowmouse", "dialogevent", "selectclientpart", "moveselectedclientparts")
        val BLOCKED = setOf(
            "BYE", "PRINT", "SAVE", "downloadas", "exportfile", "DIM_SCREEN", "LIGHT_SCREEN",
            "MOBILEWIZARD", "HYPERLINK", "EDITMODE", "SLIDESHOW", "hideProgressbar", "REQUESTFILECOPY",
        )

        /**
         * Zoom controls in the page's own toolbar, next to its (hidden in view mode) close button:
         * zoom out, the zoom level (a menu of fit width and preset levels; 100% is true size) and
         * zoom in. Zooms jump straight to the new level: the front-end's animated zoom can send
         * tile requests from an in-between zoom, which the engine rejects. Icons follow the page's
         * light or dark theme; branding.css styles them.
         */
        /** Front-end message (made up by [OPEN_LINKS_JS]) asking to open a link elsewhere. */
        const val OPEN_LINK = "LIBREON_OPENLINK"
        val LINK_SCHEMES = listOf("http://", "https://", "mailto:", "tel:")

        /** Front-end message (made up by [VIEW_TAPS_JS]): a tap on the page itself. */
        const val VIEW_TAP = "LIBREON_VIEWTAP"
        const val VIEW_TAP_SETTLE_MS = 700L

        /**
         * Long-pressing a toolbar button shows what it does in a small label next to it, without
         * pressing it. The names come from the page's own hover tooltips, tidied up (no keyboard
         * shortcuts, plain words), with our own for buttons that have none or an unclear one.
         */
        val BUTTON_TIPS_JS = """
            (function () {
              if (window.__libreonTips) return;
              window.__libreonTips = true;
              const NAMES = {
                'toolbar-mobile-back': 'Done: back to reading',
                'mobile_wizard': 'Format: text, paragraph and styles',
                'insertion_mobile_wizard': 'Insert: picture, table, shape, link and more',
                'comment_wizard': 'Comments',
                'main-menu-btn': 'Menu: document, edit, view and more',
                'showsearchbar': 'Search',
                'fontcolor': 'Text colour',
                'setborderstyle': 'Borders',
                'aligntext': 'Align text',
                'aligntable': 'Align text',
                'defaultnumbering': 'Numbered list',
                'defaultbullet': 'Bulleted list',
                'incrementindent': 'Increase indent',
                'decrementindent': 'Decrease indent',
                'insertrowsbefore': 'Insert row above',
                'insertrowsafter': 'Insert row below',
                'insertcolumnsbefore': 'Insert column before',
                'insertcolumnsafter': 'Insert column after',
                'deleterows': 'Delete row',
                'deletecolumns': 'Delete column',
                'togglemergecells': 'Merge or split cells',
                'mergecells': 'Merge cells',
                'wrapmenu': 'Text wrap around the object',
                'aligncenter': 'Centre',
                'arrangemenu': 'Bring forward or send back',
                'flipvertical': 'Flip vertically',
                'fliphorizontal': 'Flip horizontally',
                'crop': 'Crop',
                'numberformatcurrency': 'Currency format',
                'numberformatpercent': 'Percent format',
                'numberformatdecimal': 'Number format',
                'numberformatdate': 'Date format',
                'wraptext': 'Wrap text in the cell',
                'autosum': 'Sum',
                'insertgraphic': 'Insert picture',
                'inserttable': 'Insert table',
                'insertpage': 'New slide',
                'duplicatepage': 'Duplicate slide',
                'deletepage': 'Delete slide',
                'presentation': 'Start the slide show',
                'transformdialog': 'Position and size',
                'functiondialog': 'Insert a function',
                'sheetlist': 'List of sheets',
                'fullscreen-presentation-toolbar-mobile': 'Start the slide show',
                'fullscreen': 'Start the slide show',
              };
              // By the page's own wording, where one button means different things in Word,
              // Excel and PowerPoint (or its wording is unclear).
              const BY_TEXT = {
                'Character Highlighting Color': 'Highlight colour',
                'Background Color': 'Cell colour',
                'Merge and center or unmerge cells depending on the current toggle state': 'Merge or unmerge cells',
                'Conditional': 'Conditional formatting',
                'Number format standard': 'General number format',
                'Add Decimal Place': 'More decimal places',
                'Delete Decimal Place': 'Fewer decimal places',
                'New Page': 'New slide',
                'Duplicate Page': 'Duplicate slide',
                'Delete Page': 'Delete slide',
              };
              const key = (id) => (id || '').replace(/-button$/, '').replace(/[-_]?(text)?\d*$/, '');
              const tidy = (text) => {
                text = (text || '').replace(/\s*\((Ctrl|Alt|Shift|Cmd)[^)]*\)/g, '').trim();
                // Command names like "InsertRowsBefore" become words.
                if (/^[A-Z][a-z]+([A-Z][a-z]+)+$/.test(text)) {
                  text = text.replace(/([a-z])([A-Z])/g, '$1 $2').toLowerCase().replace(/^./, (c) => c.toUpperCase());
                }
                // Title Case ("Sort Ascending") becomes sentence case, like the rest.
                if (/^[A-Z][a-z]+( [A-Z][a-z]+)+$/.test(text)) {
                  text = text.charAt(0) + text.slice(1).toLowerCase();
                }
                return text;
              };
              const BUTTON = '[data-cooltip], button[aria-label], button[title], #main-menu-btn, #toolbar-mobile-back';
              const describe = (el) => {
                const box = el.closest('[data-cooltip]') || el;
                const own = tidy((box.dataset && box.dataset.cooltip) || el.getAttribute('aria-label') || el.getAttribute('title'));
                if (BY_TEXT[own]) return BY_TEXT[own];
                for (const id of [box.id, el.id]) {
                  if (NAMES[id]) return NAMES[id];
                  if (NAMES[key(id)]) return NAMES[key(id)];
                }
                return own;
              };
              const inToolbar = (el) => !!(el && el.closest && el.closest(BUTTON) && !el.closest('#document-container, .jsdialog-window, #mobile-wizard-content, [id^=preview-img-part]'));

              const tip = document.createElement('div');
              tip.id = 'libreon-tip';
              tip.setAttribute('role', 'status');
              tip.style.cssText = 'position:fixed;z-index:100000;max-width:70vw;padding:6px 10px;border-radius:8px;' +
                'background:rgba(32,33,36,.94);color:#fff;font:500 14px/1.3 sans-serif;pointer-events:none;' +
                'box-shadow:0 2px 8px rgba(0,0,0,.3);display:none';
              document.body.appendChild(tip);
              let hideTimer = 0;
              const show = (el, text) => {
                tip.textContent = text;
                tip.style.display = 'block';
                const r = el.getBoundingClientRect();
                const w = tip.offsetWidth, h = tip.offsetHeight;
                const left = Math.max(6, Math.min(innerWidth - w - 6, r.left + r.width / 2 - w / 2));
                // Below buttons in the top half of the screen, above those in the bottom half.
                const top = r.top < innerHeight / 2 ? r.bottom + 8 : r.top - h - 8;
                tip.style.left = left + 'px';
                tip.style.top = Math.max(6, top) + 'px';
                clearTimeout(hideTimer);
              };
              const hideSoon = () => { clearTimeout(hideTimer); hideTimer = setTimeout(() => { tip.style.display = 'none'; }, 1800); };

              let press = null, shown = false, swallowUntil = 0;
              const block = (e) => { e.preventDefault(); e.stopImmediatePropagation(); };
              document.addEventListener('pointerdown', (e) => {
                if (Date.now() < swallowUntil) { block(e); return; }
                if (!e.isPrimary || !inToolbar(e.target)) return;
                const el = e.target.closest(BUTTON);
                const text = describe(el);
                if (!text) return;
                const p = { x: e.clientX, y: e.clientY };
                p.timer = setTimeout(() => { shown = true; show(el, text); }, 450);
                press = p;
              }, true);
              document.addEventListener('pointermove', (e) => {
                if (press && Math.hypot(e.clientX - press.x, e.clientY - press.y) > 12) { clearTimeout(press.timer); press = null; }
              }, true);
              const release = () => {
                if (press) clearTimeout(press.timer);
                press = null;
                if (!shown) return false;
                shown = false;
                // The press only asked what the button does, so the button is not pressed. (While
                // reading, the app turns a long-press into a double-tap; that is swallowed too.)
                swallowUntil = Date.now() + 700;
                hideSoon();
                return true;
              };
              const swallowing = () => shown || Date.now() < swallowUntil;
              document.addEventListener('pointerup', (e) => { if (release() || swallowing()) block(e); }, true);
              document.addEventListener('pointercancel', release, true);
              for (const type of ['click', 'mousedown', 'mouseup', 'touchstart', 'touchend']) {
                document.addEventListener(type, (e) => { if (swallowing()) block(e); }, true);
              }
              document.addEventListener('contextmenu', (e) => { if (inToolbar(e.target)) e.preventDefault(); }, true);
            })();
        """.trimIndent()

        /**
         * The page talks to the engine through its "proxy socket", whose watchdog closes the
         * connection when 4 messages are waiting and nothing has come back for 30 seconds. With
         * the engine inside the app, 30 quiet seconds only means the user was reading: the first
         * thing they then did (usually tapping the pencil) queued a few messages at once, the
         * watchdog fired, and the page showed "The server has been disconnected" until the
         * document was reopened. While the connection is healthy (fewer than 4 messages waiting)
         * its "last heard from" time is kept fresh, so only a genuinely stuck engine (4 or more
         * messages unanswered for 30 seconds) still trips the watchdog.
         */
        val KEEP_CONNECTION_JS = """
            (function () {
              if (window.__libreonKeepConnection) return;
              window.__libreonKeepConnection = true;
              setInterval(function () {
                const s = window.socket;
                if (s && typeof s.lastDataTimestamp === 'number' && s.readyState === 1 && s.msgInflight < 4) {
                  s.lastDataTimestamp = performance.now();
                }
              }, 2000);
            })();
        """.trimIndent()

        /** Front-end message (made up by [PAGE_JS]): "LIBREON_PAGE <page> <count>". */
        const val PAGE = "LIBREON_PAGE"

        /**
         * Word documents: reports the page that fills most of the screen, and the page count,
         * whenever either changes. (The engine's own page number follows the cursor, not scrolling.)
         * Page and view rectangles are in twips: [x, y, width, height].
         */
        val PAGE_JS = """
            (function () {
              if (window.__libreonPage) return;
              window.__libreonPage = true;
              let last = '';
              setInterval(function () {
                try {
                  const layer = app.map && app.map._docLayer;
                  if (!layer || layer._docType !== 'text') return;
                  const pages = app.file && app.file.writer && app.file.writer.pageRectangleList;
                  const viewed = app.activeDocument && app.activeDocument.activeLayout && app.activeDocument.activeLayout.viewedRectangle;
                  if (!pages || !pages.length || !viewed) return;
                  const v = viewed.toArray ? viewed.toArray() : viewed;
                  const top = v[1], bottom = v[1] + v[3];
                  let best = 0, bestSeen = -Infinity;
                  for (let i = 0; i < pages.length; i++) {
                    const p = pages[i];
                    const seen = Math.min(bottom, p[1] + p[3]) - Math.max(top, p[1]);
                    if (seen > bestSeen) { bestSeen = seen; best = i; }
                  }
                  const now = (best + 1) + ' ' + pages.length;
                  if (now !== last) {
                    last = now;
                    window.COOLMessageHandler.postMobileMessage('$PAGE ' + now);
                  }
                } catch (e) {}
              }, 400);
            })();
        """.trimIndent()

        /**
         * Reports short, still taps on the document (not its toolbars or buttons), so the app
         * can point out the pencil button while the page is in reading mode.
         */
        val VIEW_TAPS_JS = """
            (function () {
              if (window.__libreonTaps) return;
              window.__libreonTaps = true;
              let down = null;
              document.addEventListener('pointerdown', function (e) {
                down = e.isPrimary ? { x: e.clientX, y: e.clientY, t: e.timeStamp } : null;
              }, true);
              document.addEventListener('pointerup', function (e) {
                const d = down;
                down = null;
                if (!d || !e.isPrimary || e.timeStamp - d.t > 400) return;
                if (Math.abs(e.clientX - d.x) > 12 || Math.abs(e.clientY - d.y) > 12) return;
                const t = e.target;
                if (!t || !t.closest || !t.closest('#document-container')) return;
                if (t.closest('#mobile-edit-button, button, [role=button], .jsdialog, .ui-dialog, input, textarea')) return;
                window.COOLMessageHandler.postMobileMessage('$VIEW_TAP');
              }, true);
            })();
        """.trimIndent()

        /**
         * The page opens links with window.open, which does nothing in a WebView. Pass web,
         * e-mail and phone links to the app instead; anything else is left as it was.
         */
        val OPEN_LINKS_JS = """
            (function () {
              if (window.__libreonLinks) return;
              window.__libreonLinks = true;
              const original = window.open;
              window.open = function (url) {
                if (typeof url === 'string' && /^(https?:|mailto:|tel:)/i.test(url.trim())) {
                  window.COOLMessageHandler.postMobileMessage('$OPEN_LINK ' + url.trim());
                  return null;
                }
                return original.apply(window, arguments);
              };
            })();
        """.trimIndent()

        val ZOOM_BUTTONS_JS = """
            (function install(attempts) {
              const after = document.getElementById('toolbar-mobile-back');
              if (document.getElementById('libreon-zoom')) return;
              // Right after loading, the toolbar or the document model may not be set up yet.
              if (!after || !app.activeDocument || !app.zoomControl) {
                if (attempts > 0) setTimeout(() => install(attempts - 1), 500);
                return;
              }
              try {
              const map = app.map;
              const zoomTo = (level) => app.zoomControl.zoomTo(
                Math.max(map.getMinZoom(), Math.min(map.getMaxZoom(), level)), undefined, false);
              // The largest zoom step at which the page fits the screen width. (The front-end's own
              // fit often lands a step lower.) A spreadsheet has no page width, so it keeps that one.
              const fitWidth = () => {
                const doc = app.activeDocument;
                if (map._docLayer._docType === 'spreadsheet' || !doc.fileSize || !doc.fileSize.pX) {
                  app.dispatcher.dispatch('fitwidthzoom');
                  return;
                }
                const screen = innerWidth * devicePixelRatio + 1;
                const current = map.getZoom();
                let best = map.getMinZoom();
                for (let z = best; z <= map.getMaxZoom(); z++) {
                  if (doc.fileSize.pX * doc.getZoomScale(z, current) <= screen) best = z;
                }
                zoomTo(best);
              };
              const box = document.createElement('div');
              box.id = 'libreon-zoom';
              const iconButton = (icon, label, run) => {
                const button = document.createElement('button');
                button.className = 'libreon-zoom-btn';
                button.title = label;
                button.setAttribute('aria-label', label);
                const img = document.createElement('img');
                img.alt = '';
                app.LOUtil.setImage(img, icon, map);
                button.appendChild(img);
                button.addEventListener('click', (e) => { e.preventDefault(); run(); });
                return button;
              };

              const level = document.createElement('button');
              level.className = 'libreon-zoom-level';
              level.setAttribute('aria-haspopup', 'menu');
              const showLevel = () => {
                level.textContent = app.activeDocument.getZoomPercent() + '%';
                level.setAttribute('aria-label', 'Zoom ' + level.textContent + '. Choose a zoom level');
              };
              map.on('zoomend', showLevel);
              showLevel();

              const menu = document.createElement('div');
              menu.id = 'libreon-zoom-menu';
              menu.setAttribute('role', 'menu');
              menu.hidden = true;
              const item = (text, run) => {
                const b = document.createElement('button');
                b.setAttribute('role', 'menuitem');
                b.textContent = text;
                b.addEventListener('click', (e) => { e.preventDefault(); menu.hidden = true; run(); });
                menu.appendChild(b);
              };
              item('Fit width', fitWidth);
              for (const percent of [50, 100, 150, 200, 400]) {
                item(percent + '%', () => zoomTo(app.activeDocument.getZoomIndex(percent)));
              }
              level.addEventListener('click', (e) => {
                e.preventDefault();
                const r = level.getBoundingClientRect();
                menu.style.left = r.left + 'px';
                menu.style.top = (r.bottom + 4) + 'px';
                menu.hidden = !menu.hidden;
              });
              document.addEventListener('pointerdown', (e) => {
                if (!menu.hidden && !menu.contains(e.target) && !level.contains(e.target)) menu.hidden = true;
              }, true);
              document.body.appendChild(menu);

              box.appendChild(iconButton('lc_zoomout.svg', 'Zoom out', () => zoomTo(map.getZoom() - 1)));
              box.appendChild(level);
              box.appendChild(iconButton('lc_zoomin.svg', 'Zoom in', () => zoomTo(map.getZoom() + 1)));
              after.after(box);
              } catch (e) {
                if (attempts > 0) setTimeout(() => install(attempts - 1), 500);
              }
            })(40)
        """.trimIndent()
    }
}
