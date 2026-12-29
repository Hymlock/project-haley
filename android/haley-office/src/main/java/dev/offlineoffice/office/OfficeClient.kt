// SPDX-License-Identifier: GPL-3.0-or-later
package dev.offlineoffice.office

import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.ServiceConnection
import android.content.res.Configuration
import android.hardware.input.InputManager
import android.view.InputDevice
import android.os.Bundle
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.os.Message
import android.os.Messenger
import android.os.Process
import android.view.SurfaceControlViewHost.SurfacePackage
import androidx.core.os.BundleCompat
import android.view.SurfaceView
import android.view.View
import android.view.SurfaceHolder
import dev.offlineoffice.office.OfficeProtocol as P
import java.io.File
import java.io.IOException
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.MutableSharedFlow
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.SharedFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asSharedFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeout
import kotlinx.coroutines.withTimeoutOrNull

/**
 * The app-process side of one Office document. Starts a fresh `:office` process
 * ([OfficeService]) for the document, shows its page in a [SurfaceView] of ours, and ends
 * that process on [close]. Call everything on the main thread.
 */
class OfficeClient(context: Context) {

    sealed interface State {
        data object Loading : State
        data object Ready : State
        /** [code]: ENGINE_UNAVAILABLE, LOW_MEMORY or ENGINE_STOPPED when known (Haley). */
        data class Failed(val message: String, val code: String? = null) : State
    }

    private val app = context.applicationContext
    private val main = Handler(Looper.getMainLooper())
    private val incoming = Messenger(Handler(Looper.getMainLooper()) { onMessage(it); true })

    private val _state = MutableStateFlow<State>(State.Loading)
    val state: StateFlow<State> = _state.asStateFlow()

    /** The engine's modified flag: set by the first edit, cleared by any save. */
    private val _modified = MutableStateFlow(false)
    val modified: StateFlow<Boolean> = _modified.asStateFlow()

    /** The user pressed Save inside the document page. */
    private val _saveRequests = MutableSharedFlow<Unit>(extraBufferCapacity = 1)
    val saveRequests: SharedFlow<Unit> = _saveRequests.asSharedFlow()

    /** Links the user chose to open from the document; see [OfficeDocument.linkRequests]. */
    private val _linkRequests = MutableSharedFlow<String>(extraBufferCapacity = 4)
    val linkRequests: SharedFlow<String> = _linkRequests.asSharedFlow()

    /** Taps on the page: 1 bring up the keyboard, 0 not, 2 put it away ([P.PAGE_TOUCH]). */
    private val _pageTouches = MutableSharedFlow<Int>(extraBufferCapacity = 8)
    val pageTouches: SharedFlow<Int> = _pageTouches.asSharedFlow()

    /** The owner's typing from the app's keyboard ([OfficeTypingView]); in the order typed. */
    fun type(kind: String, text: String?, a: Int, b: Int) {
        // Only into the attach the page is really shown in; the service drops it for any other.
        if (surfaceView == null || delivered != attachId) return
        send(P.TYPE, a, b, Bundle().apply {
            putString(P.KEY_INPUT, kind); putString(P.KEY_TEXT, text); putInt(P.KEY_ATTACH_ID, attachId)
        })
    }

    /** Taps on the page of an editable document in reading mode; see [OfficeDocument.viewTaps]. */
    private val _viewTaps = MutableSharedFlow<Unit>(extraBufferCapacity = 1)
    val viewTaps: SharedFlow<Unit> = _viewTaps.asSharedFlow()

    /** Haley: the owner touched or typed in the page; voice work pauses (takeover). */
    private val _ownerInput = MutableSharedFlow<Unit>(extraBufferCapacity = 8) // seq652: never drop a tap silently
    val ownerInput: SharedFlow<Unit> = _ownerInput.asSharedFlow()

    /** Writer's live word count line, e.g. "Selected: 3 of 1,204 words, 17 of 6,880 characters". */
    private val _wordCount = MutableStateFlow<String?>(null)
    val wordCount: StateFlow<String?> = _wordCount.asStateFlow()

    /** Word only: the page mostly on screen (from 1) and the page count. */
    private val _page = MutableStateFlow<Pair<Int, Int>?>(null)
    val page: StateFlow<Pair<Int, Int>?> = _page.asStateFlow()

    /** The page was installed in the view of the newest attach (the card or screen may show it). */
    private val _hostReady = MutableSharedFlow<SurfaceView>(extraBufferCapacity = 4)
    val hostReady: SharedFlow<SurfaceView> = _hostReady.asSharedFlow()

    /** Match counts of [find] with `all` (0: no match). */
    private val _found = MutableSharedFlow<Int>(extraBufferCapacity = 4)
    val found: SharedFlow<Int> = _found.asSharedFlow()

    private var service: Messenger? = null
    private var binder: IBinder? = null
    private var bound = false
    private var closing = false
    private var pid = 0
    private val connected = CompletableDeferred<Unit>()
    private val opened = CompletableDeferred<Unit>()
    private val died = CompletableDeferred<Unit>()
    private var surfaceView: SurfaceView? = null
    /** Counts attaches and detaches: a page package answering an older one is released, not shown. */
    private var attachId = 0
    private var nextSaveId = 0
    private val saves = mutableMapOf<Int, CompletableDeferred<String?>>()
    private val selections = mutableMapOf<Int, CompletableDeferred<String?>>()

    private val death = IBinder.DeathRecipient { main.post(::onDeath) }

    private val connection = object : ServiceConnection {
        override fun onServiceConnected(name: ComponentName, service: IBinder) {
            // A service restarted after a crash is empty; onDeath has already reported it.
            if (binder != null) return
            binder = service
            // Already gone by the time it connected: report it like any other engine loss.
            try { service.linkToDeath(death, 0) } catch (_: android.os.RemoteException) { main.post(::onDeath); return }
            this@OfficeClient.service = Messenger(service)
            connected.complete(Unit)
        }

        override fun onServiceDisconnected(name: ComponentName) = Unit
    }

    /** Starts the engine process and begins loading [file], which the engine edits in place. */
    suspend fun open(file: File, darkTheme: Boolean, readOnly: Boolean = false) = withContext(Dispatchers.Main) {
        bound = app.bindService(Intent(app, OfficeService::class.java), connection, Context.BIND_AUTO_CREATE)
        if (!bound) throw IOException("The Office engine could not be started")
        withTimeout(START_TIMEOUT_MS) { connected.await() }
        send(P.OPEN, data = Bundle().apply {
            putString(P.KEY_PATH, file.absolutePath)
            putBoolean(P.KEY_DARK, darkTheme)
            putBoolean(P.KEY_READ_ONLY, readOnly)
        })
        // An attach sent from here on reaches the service after OPEN (one ordered channel), so
        // the service has the document when it answers it.
        openSent = true
        withTimeout(START_TIMEOUT_MS) { opened.await() }
    }

    /** The attach id the service will answer with a page (0: sent before it connected or before OPEN). */
    private var delivered = 0
    private var openSent = false

    /** True when [view]'s current attach reached the service, so its page package is on the way. */
    fun attachedTo(view: SurfaceView?): Boolean = view != null && view === surfaceView && delivered == attachId

    /**
     * Android 12 (API 31/32): SurfaceView.setChildSurfacePackage on a view that already holds a
     * package detaches the old one and never attaches the new one (AOSP android-12.0.0_r34
     * SurfaceView.java:1880-1891; fixed in Android 13, android-13.0.0_r1 :1735-1749). The page
     * then shows no live content and takes no touch. Public API only:
     * - the service gives each view its own page host there, so a layer never moves between views;
     * - the same layer again in the same view: the view keeps the package it holds, which
     *   Android re-attaches whenever the view's surface changes (:981), and the copy is released;
     * - a different layer in a view that held one: it is set, then the view's surface size is
     *   nudged and restored, the change that makes Android 12 attach it (:1110-1158, :981-983).
     */
    private fun showPackage(view: SurfaceView, surface: SurfacePackage, layer: String, ready: (Boolean) -> Unit) {
        if (android.os.Build.VERSION.SDK_INT > 32) {
            view.setChildSurfacePackage(surface)
            ready(true)
            return
        }
        // Fully leaving its window clears a view's package (:564-570): it starts afresh.
        if (TRACKED.put(view, true) == null) view.addOnAttachStateChangeListener(object : View.OnAttachStateChangeListener {
            override fun onViewAttachedToWindow(v: View) = Unit
            override fun onViewDetachedFromWindow(v: View) { HELD.remove(v) }
        })
        val before = HELD.put(view, layer)
        if (before == null) {
            view.setChildSurfacePackage(surface)
            ready(true)
            return
        }
        if (before == layer) {
            surface.release()
            ready(true)
            return
        }
        view.setChildSurfacePackage(surface)
        nudge(view, ready)
    }

    /**
     * Makes Android 12 attach a view's stored package: a real surface size change runs its
     * surface transaction, which reparents the package (:1110-1158, :981-983). The size is
     * restored only after the changed size has actually been applied, or after a short wait.
     */
    private fun nudge(view: SurfaceView, ready: (Boolean) -> Unit) {
        val w = view.width
        val h = view.height
        if (w <= 1 || h <= 1) { ready(false); return }
        val holder = view.holder
        lateinit var restore: Runnable
        var attached = false
        val watch = object : SurfaceHolder.Callback {
            override fun surfaceCreated(sh: SurfaceHolder) = Unit
            override fun surfaceChanged(sh: SurfaceHolder, format: Int, width: Int, height: Int) {
                // The changed size was applied: its surface transaction attached the package.
                if (height == h - 1) { attached = true; restore.run() }
            }
            override fun surfaceDestroyed(sh: SurfaceHolder) = restore.run()
        }
        var done = false
        restore = Runnable {
            if (done) return@Runnable
            done = true
            // Timed out or destroyed: not attached, so not reported ready.
            ready(attached)
            view.removeCallbacks(restore)
            // Removing a callback during its own dispatch is allowed: SurfaceView copies the list.
            holder.removeCallback(watch)
            holder.setSizeFromLayout()
        }
        holder.addCallback(watch)
        holder.setFixedSize(w, h - 1)
        view.postDelayed(restore, NUDGE_TIMEOUT_MS)
    }

    /** Shows the page in [view]; call once its surface exists. */
    fun attach(view: SurfaceView) {
        surfaceView = view
        val id = ++attachId
        delivered = if (service != null && openSent) id else 0
        send(P.ATTACH, view.width, view.height, Bundle().apply {
            putInt(P.KEY_ATTACH_ID, id)
            putBinder(P.KEY_HOST_TOKEN, view.hostToken)
            putInt(P.KEY_VIEW_ID, VIEW_IDS.getOrPut(view) { ++nextViewId })
            putInt(P.KEY_DISPLAY, view.display.displayId)
            putBoolean(P.KEY_KEYBOARD, hasHardwareKeyboard(view.context))
        })
    }

    fun resize(view: SurfaceView, width: Int, height: Int) {
        if (view === surfaceView) send(P.RESIZE, width, height)
    }

    /** Follows a change of the system theme. */
    fun setDarkTheme(dark: Boolean) = send(P.THEME, if (dark) 1 else 0)

    fun detach(view: SurfaceView) {
        if (view !== surfaceView) return
        surfaceView = null
        // The detach names the attach it ends: the service never hides a page a newer attach shows.
        val ended = attachId
        attachId++
        send(P.DETACH, ended)
    }

    /** Has the engine save the document file, in its own format. */
    suspend fun save() = withContext(Dispatchers.Main) {
        val id = ++nextSaveId
        val result = CompletableDeferred<String?>()
        saves[id] = result
        try {
            send(P.SAVE, id)
            withTimeout(SAVE_TIMEOUT_MS) { result.await() }?.let { throw IOException(it) }
        } finally {
            saves.remove(id)
        }
    }

    /**
     * Finds [query] in the document, scrolling to and selecting the next (or previous) match.
     * With [all], every match is highlighted and the count is reported through [found].
     */
    fun find(query: String, backward: Boolean = false, all: Boolean = false) {
        val flags = (if (backward) P.FIND_BACKWARD else 0) or (if (all) P.FIND_ALL else 0)
        send(P.FIND, flags, data = Bundle().apply { putString(P.KEY_QUERY, query) })
    }

    fun clearFind() = send(P.FIND_CLEAR)

    /** The current selection as plain text ("" when nothing is selected). */
    suspend fun selectedText(): String = withContext(Dispatchers.Main) {
        val id = ++nextSaveId
        val result = CompletableDeferred<String?>()
        selections[id] = result
        try {
            send(P.GET_SELECTION, id)
            withTimeout(SELECTION_TIMEOUT_MS) { result.await() } ?: throw IOException("The selection could not be read")
        } finally {
            selections.remove(id)
        }
    }

    /** Has the engine write the document, with any unsaved edits, as a PDF to [target]. */
    suspend fun exportPdf(target: File) = withContext(Dispatchers.Main) {
        val id = ++nextSaveId
        val result = CompletableDeferred<String?>()
        saves[id] = result
        try {
            send(P.EXPORT_PDF, id, data = Bundle().apply { putString(P.KEY_PATH, target.absolutePath) })
            withTimeout(SAVE_TIMEOUT_MS) { result.await() }?.let { throw IOException(it) }
        } finally {
            saves.remove(id)
        }
    }

    /** Haley: one UNO command in the live document, as the page's toolbar would send it. */
    suspend fun uno(command: String, argsJson: String? = null) = withContext(Dispatchers.Main) {
        val id = ++nextSaveId
        val result = CompletableDeferred<String?>()
        saves[id] = result
        try {
            send(P.UNO, id, data = Bundle().apply { putString(P.KEY_COMMAND, command); putString(P.KEY_ARGS, argsJson) })
            withTimeout(SELECTION_TIMEOUT_MS) { result.await() }?.let { throw IOException(it) }
        } finally {
            saves.remove(id)
        }
    }

    /** The owner chose Edit: Haley pauses after her command in flight; touch and keyboard are the owner's. */
    suspend fun pauseAssistant() = withContext(Dispatchers.Main) {
        val id = ++nextSaveId
        val result = CompletableDeferred<String?>()
        saves[id] = result
        try {
            send(P.PAUSE_ASSISTANT, id)
            withTimeout(SELECTION_TIMEOUT_MS) { result.await() }?.let { throw IOException(it) }
        } finally {
            saves.remove(id)
        }
    }

    suspend fun resumeAssistant() = withContext(Dispatchers.Main) {
        val id = ++nextSaveId
        val result = CompletableDeferred<String?>()
        saves[id] = result
        try {
            send(P.RESUME_ASSISTANT, id)
            withTimeout(SELECTION_TIMEOUT_MS) { result.await() }?.let { throw IOException(it) }
        } finally {
            saves.remove(id)
        }
    }

    /** Haley: writes a copy of the document, unsaved edits included, to [target] in [format]. */
    suspend fun saveAs(target: File, format: String) = withContext(Dispatchers.Main) {
        val id = ++nextSaveId
        val result = CompletableDeferred<String?>()
        saves[id] = result
        try {
            send(P.SAVE_AS, id, data = Bundle().apply { putString(P.KEY_PATH, target.absolutePath); putString(P.KEY_FORMAT, format) })
            withTimeout(SAVE_TIMEOUT_MS) { result.await() }?.let { throw IOException(it) }
        } finally {
            saves.remove(id)
        }
    }

    /** Ends the engine process. Unsaved edits in it are lost; checkpoint first. */
    suspend fun close() = withContext(Dispatchers.Main) {
        if (closing) return@withContext
        closing = true
        surfaceView = null
        if (bound) runCatching { app.unbindService(connection) }
        bound = false
        if (pid > 0) Process.killProcess(pid)
        if (binder != null) withTimeoutOrNull(EXIT_TIMEOUT_MS) { died.await() }
    }

    private fun onMessage(msg: Message) {
        when (msg.what) {
            P.OPENED -> {
                pid = msg.arg1
                opened.complete(Unit)
            }
            P.SURFACE -> {
                // BundleCompat: Bundle.getParcelable(key, Class) only exists on Android 13+ (issue #15).
                val surface = BundleCompat.getParcelable(msg.data, P.KEY_SURFACE, SurfacePackage::class.java) ?: return
                // The card and Haley's screen hand the page back and forth: only the newest
                // attach may show it.
                val view = surfaceView
                OfficeTrace.log("client-surface", "attach" to msg.data.getInt(P.KEY_ATTACH_ID, -1), "current" to attachId,
                    "view" to OfficeTrace.id(view), "w" to view?.width, "h" to view?.height, "shown" to view?.isShown,
                    "valid" to view?.holder?.surface?.isValid)
                if (view == null || msg.data.getInt(P.KEY_ATTACH_ID, -1) != attachId) surface.release()
                else {
                    val id = attachId
                    // Ready only once the page is really attached to the view (on Android 12 that
                    // can wait for the size nudge), and only for the attach still current.
                    showPackage(view, surface, "$pid/${msg.data.getInt(P.KEY_HOST_GEN, -1)}") { attached ->
                        if (attached && id == attachId && surfaceView === view) _hostReady.tryEmit(view)
                    }
                }
            }
            P.STATE -> _state.value = when (msg.arg1) {
                P.STATE_READY -> State.Ready
                P.STATE_FAILED -> State.Failed(msg.data.getString(P.KEY_MESSAGE) ?: "The document could not be opened",
                    msg.data.getString(P.KEY_CODE))
                else -> State.Loading
            }
            P.MODIFIED -> _modified.value = msg.arg1 == 1
            P.SAVE_REQUESTED -> _saveRequests.tryEmit(Unit)
            P.SAVED, P.EXPORTED, P.UNO_DONE -> saves[msg.arg1]?.complete(msg.peekData()?.getString(P.KEY_MESSAGE))
            P.OWNER_INPUT -> _ownerInput.tryEmit(Unit)
            P.FOUND -> _found.tryEmit(msg.arg1)
            P.OPEN_LINK -> msg.data.getString(P.KEY_MESSAGE)?.let { _linkRequests.tryEmit(it) }
            P.VIEW_TAP -> _viewTaps.tryEmit(Unit)
            P.PAGE_TOUCH -> _pageTouches.tryEmit(msg.arg1)
            P.WORD_COUNT -> _wordCount.value = msg.data.getString(P.KEY_MESSAGE)
            P.PAGE -> _page.value = msg.arg1 to msg.data.getInt(P.KEY_PAGES)
            P.SELECTION -> selections[msg.arg1]?.complete(msg.peekData()?.getString(P.KEY_MESSAGE))
        }
    }

    private fun onDeath() {
        died.complete(Unit)
        if (closing) return
        _state.value = State.Failed("The Office engine stopped unexpectedly.", "ENGINE_STOPPED")
        saves.values.forEach { it.complete("The Office engine stopped") }
        selections.values.forEach { it.complete(null) }
        opened.completeExceptionally(IOException("The Office engine stopped"))
        connected.completeExceptionally(IOException("The Office engine stopped"))
        if (bound) runCatching { app.unbindService(connection) }
        bound = false
    }

    private fun send(what: Int, arg1: Int = 0, arg2: Int = 0, data: Bundle? = null) {
        val target = service ?: return
        val msg = Message.obtain(null, what, arg1, arg2)
        msg.replyTo = incoming
        data?.let { msg.data = it }
        runCatching { target.send(msg) }
    }

    private companion object {
        /** The page layer each view holds, across clients (see [showPackage]); main thread only. */
        val HELD = java.util.WeakHashMap<SurfaceView, String>()
        /** Views whose window detach clears [HELD]. */
        val TRACKED = java.util.WeakHashMap<SurfaceView, Boolean>()
        /** Stable small ids for the app's views (see [P.KEY_VIEW_ID]). */
        val VIEW_IDS = java.util.WeakHashMap<SurfaceView, Int>()
        var nextViewId = 0
        const val NUDGE_TIMEOUT_MS = 500L

        const val START_TIMEOUT_MS = 20_000L
        const val SAVE_TIMEOUT_MS = 130_000L
        const val SELECTION_TIMEOUT_MS = 15_000L
        const val EXIT_TIMEOUT_MS = 5_000L
    }
}

/**
 * A physical keyboard (Bluetooth or USB) is connected, so the page need not ask for the
 * on-screen one. The configuration alone is not enough: some phones (and the emulator) report
 * a built-in "keyboard" while the on-screen keyboard is the only one, and the page then never
 * brings it up (issue #14). Connecting or removing a keyboard recreates the activity, which
 * attaches again with a fresh answer.
 */
internal fun hasHardwareKeyboard(context: Context): Boolean {
    val configuration = context.resources.configuration
    if (configuration.keyboard != Configuration.KEYBOARD_QWERTY ||
        configuration.hardKeyboardHidden != Configuration.HARDKEYBOARDHIDDEN_NO
    ) return false
    val input = context.getSystemService(InputManager::class.java) ?: return false
    return input.inputDeviceIds.any { id ->
        val device = input.getInputDevice(id) ?: return@any false
        device.isExternal && !device.isVirtual &&
            device.keyboardType == InputDevice.KEYBOARD_TYPE_ALPHABETIC &&
            device.supportsSource(InputDevice.SOURCE_KEYBOARD)
    }
}
