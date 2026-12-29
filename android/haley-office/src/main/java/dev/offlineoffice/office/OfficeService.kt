// SPDX-License-Identifier: GPL-3.0-or-later
package dev.offlineoffice.office

import android.app.Service
import android.content.Intent
import android.hardware.display.DisplayManager
import android.os.Bundle
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.os.Message
import android.os.Messenger
import android.os.Process
import android.util.Log
import android.view.SurfaceControlViewHost
import android.webkit.WebView
import dev.offlineoffice.office.OfficeProtocol as P
import java.io.File
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock

/**
 * Hosts the engine and one document in the `:office` process. The document's page is drawn
 * into the app's window through a [SurfaceControlViewHost], so the app keeps its own tab bar
 * while the engine lives in a process that can be ended when the document closes.
 */
class OfficeService : Service() {
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)
    /** The owner's typing, one piece after another in the order typed. */
    private val typing = Mutex()
    private val messenger = Messenger(Handler(Looper.getMainLooper()) { handle(it); true })
    private var client: Messenger? = null
    private var document: OfficeDocument? = null
    private var host: SurfaceControlViewHost? = null
    /** The app window and display [host] was made for; it is reused when the same window comes back. */
    private var hostToken: IBinder? = null
    private var hostDisplay = -1

    /**
     * Haley: Libreon sets this in its Application for the `:office` process. Haley's Application
     * is Flutter's, so the service sets it, before any WebView exists in this process.
     */
    override fun onCreate() {
        super.onCreate()
        runCatching { WebView.setDataDirectorySuffix("office") }
    }

    override fun onBind(intent: Intent): IBinder = messenger.binder

    private fun handle(msg: Message) {
        when (msg.what) {
            P.OPEN -> open(msg.replyTo, msg.data)
            P.ATTACH -> attach(msg.data, msg.arg1, msg.arg2)
            P.RESIZE -> { OfficeTrace.log("service-resize", "w" to msg.arg1, "h" to msg.arg2, "host" to (host != null)); host?.relayout(msg.arg1, msg.arg2) }
            P.DETACH -> detach(msg.arg1)
            P.SAVE -> save(msg.arg1)
            P.THEME -> document?.setDarkTheme(msg.arg1 == 1)
            P.FIND -> document?.find(
                msg.data.getString(P.KEY_QUERY).orEmpty(),
                backward = msg.arg1 and P.FIND_BACKWARD != 0,
                all = msg.arg1 and P.FIND_ALL != 0,
            )
            P.FIND_CLEAR -> document?.clearFind()
            P.GET_SELECTION -> selection(msg.arg1)
            P.EXPORT_PDF -> exportPdf(msg.arg1, File(checkNotNull(msg.data.getString(P.KEY_PATH))))
            P.UNO -> uno(msg.arg1, msg.data.getString(P.KEY_COMMAND).orEmpty(), msg.data.getString(P.KEY_ARGS))
            P.RESUME_ASSISTANT -> {
                val error = runCatching {
                    checkNotNull(document) { "The document is not open" }.resumeAssistant()
                }.exceptionOrNull()
                send(P.UNO_DONE, arg1 = msg.arg1, data = error?.let { messageBundle(it.message ?: "Resume failed") })
            }
            P.PAUSE_ASSISTANT -> {
                val id = msg.arg1
                scope.launch {
                    val error = runCatching {
                        checkNotNull(document) { "The document is not open" }.pauseForOwner()
                    }.exceptionOrNull()
                    send(P.UNO_DONE, arg1 = id, data = error?.let { messageBundle(it.message ?: "Pause failed") })
                }
            }
            P.TYPE -> {
                val kind = msg.data.getString(P.KEY_INPUT).orEmpty()
                val text = msg.data.getString(P.KEY_TEXT)
                val a = msg.arg1
                val b = msg.arg2
                val lease = msg.data.getInt(P.KEY_ATTACH_ID)
                // Only for the attach shown now, checked again when its turn comes (a detach or a
                // newer attach in between drops it); in order, one typing job after another.
                if (lease != 0 && lease == shownAttach) scope.launch {
                    typing.withLock { if (lease == shownAttach) document?.ownerType(kind, text, a, b) }
                }
            }
            P.SAVE_AS -> saveAs(msg.arg1, File(checkNotNull(msg.data.getString(P.KEY_PATH))), msg.data.getString(P.KEY_FORMAT).orEmpty())
        }
    }

    private fun open(replyTo: Messenger, data: Bundle) {
        check(document == null) { "This process already holds a document" }
        client = replyTo
        val doc = OfficeDocument(this, File(checkNotNull(data.getString(P.KEY_PATH))))
        document = doc
        scope.launch {
            doc.state.collect { state ->
                send(P.STATE, arg1 = when (state) {
                    OfficeDocument.State.Loading -> P.STATE_LOADING
                    OfficeDocument.State.Ready -> P.STATE_READY
                    is OfficeDocument.State.Failed -> P.STATE_FAILED
                }, data = (state as? OfficeDocument.State.Failed)?.let { messageBundle(it.message) })
            }
        }
        scope.launch { doc.modified.collect { send(P.MODIFIED, arg1 = if (it) 1 else 0) } }
        scope.launch { doc.saveRequests.collect { send(P.SAVE_REQUESTED) } }
        scope.launch { doc.linkRequests.collect { send(P.OPEN_LINK, data = messageBundle(it)) } }
        scope.launch { doc.viewTaps.collect { send(P.VIEW_TAP) } }
        scope.launch { doc.ownerInput.collect { send(P.OWNER_INPUT) } }
        scope.launch { doc.pageTouches.collect { send(P.PAGE_TOUCH, arg1 = it) } }
        scope.launch { doc.searchResults.collect { send(P.FOUND, arg1 = it) } }
        scope.launch { doc.wordCount.collect { if (it != null) send(P.WORD_COUNT, data = messageBundle(it)) } }
        scope.launch {
            doc.page.collect { page ->
                if (page != null) send(P.PAGE, arg1 = page.first, data = Bundle().apply { putInt(P.KEY_PAGES, page.second) })
            }
        }
        scope.launch {
            try {
                doc.open(darkTheme = data.getBoolean(P.KEY_DARK), readOnly = data.getBoolean(P.KEY_READ_ONLY))
            } catch (e: Exception) {
                Log.e(TAG, "open", e)
                send(P.STATE, arg1 = P.STATE_FAILED, data = messageBundle(e.message ?: e.javaClass.simpleName))
            } catch (e: LinkageError) {
                // The engine's native code could not load on this phone.
                Log.e(TAG, "open: engine did not load", e)
                send(P.STATE, arg1 = P.STATE_FAILED, data = messageBundle(e.message ?: e.javaClass.simpleName)
                    .apply { putString(P.KEY_CODE, "ENGINE_UNAVAILABLE") })
            } catch (e: OutOfMemoryError) {
                Log.e(TAG, "open: out of memory", e)
                send(P.STATE, arg1 = P.STATE_FAILED, data = messageBundle("Not enough memory to start the Office engine.")
                    .apply { putString(P.KEY_CODE, "LOW_MEMORY") })
            }
        }
        send(P.OPENED, arg1 = Process.myPid())
    }

    private fun attach(data: Bundle, width: Int, height: Int) {
        val doc = document ?: return
        doc.hardwareKeyboard = data.getBoolean(P.KEY_KEYBOARD)
        val token = data.getBinder(P.KEY_HOST_TOKEN)
        val displayId = data.getInt(P.KEY_DISPLAY)
        val attachId = data.getInt(P.KEY_ATTACH_ID)
        val viewId = data.getInt(P.KEY_VIEW_ID)
        shownAttach = attachId
        doc.webView.visibility = android.view.View.VISIBLE
        try {
            // The app shows the page again in the same window (back from the background, a
            // tab switch): hand it a new package of the same surface. Moving the page into a
            // fresh host each time can leave it blank on some devices.
            // Android 12 (API 31/32): one page layer must never move between two views of the
            // app's window, because the old view can take it back or drop it (AOSP
            // android-12.0.0_r34 SurfaceView.java:564-570, :982-984). There each view gets its
            // own host; the same document, edits and undo stay in this one WebView.
            val existing = host?.takeIf {
                token == hostToken && displayId == hostDisplay &&
                    (android.os.Build.VERSION.SDK_INT > 32 || viewId == hostView)
            }
            OfficeTrace.log("service-attach", "attach" to attachId, "w" to width, "h" to height, "token" to OfficeTrace.id(token),
                "display" to displayId, "reused" to (existing != null), "pageVisible" to doc.webView.visibility)
            if (existing != null) {
                existing.relayout(width, height)
                doc.webView.post { doc.webView.requestFocus() }
                send(P.SURFACE, data = Bundle().apply { putParcelable(P.KEY_SURFACE, existing.surfacePackage); putInt(P.KEY_ATTACH_ID, attachId); putInt(P.KEY_HOST_GEN, hostGen) })
                return
            }
            releaseHost()
            val display = getSystemService(DisplayManager::class.java).getDisplay(displayId) ?: return
            val newHost = SurfaceControlViewHost(createDisplayContext(display), display, token)
            newHost.setView(doc.webView, width, height)
            // With the host's SurfaceView focused, Android hands focus to this embedded window;
            // the WebView then needs focus itself so a tap in text opens the soft keyboard.
            doc.webView.post { doc.webView.requestFocus() }
            host = newHost
            hostGen++
            hostView = viewId
            hostToken = token
            hostDisplay = displayId
            send(P.SURFACE, data = Bundle().apply { putParcelable(P.KEY_SURFACE, newHost.surfacePackage); putInt(P.KEY_ATTACH_ID, attachId); putInt(P.KEY_HOST_GEN, hostGen) })
        } catch (e: RuntimeException) {
            Log.e(TAG, "attach", e)
            releaseHost()
            send(P.STATE, arg1 = P.STATE_FAILED, data = messageBundle("The document could not be shown (${e.message ?: e.javaClass.simpleName})"))
        }
    }

    /** The app's surface went away. The host is kept so the same window can show it again. */
    /**
     * Haley's window stops showing the page (screen off, folder revoked, another card): the
     * page goes blank inside the package itself, so a host still holding it shows nothing.
     * The document, its edits and undo stay as they are.
     */
    private fun detach(ended: Int) {
        OfficeTrace.log("service-detach", "ended" to ended, "shown" to shownAttach)
        // Only the attach that is showing the page may hide it; a detach of an older one is ignored.
        if (ended != shownAttach) return
        shownAttach = 0
        // What is typed in an open cell stays when the page leaves the screen (64-bit, Dec 27:
        // "Key" typed full screen was gone after leaving with the arrow).
        document?.acceptPendingEdit()
        document?.webView?.visibility = android.view.View.INVISIBLE
    }

    /** The app view [host] was made for (see [P.KEY_VIEW_ID]). */
    private var hostView = 0

    /** Counts page hosts made in this process (see [P.KEY_HOST_GEN]). */
    private var hostGen = 0

    /** The attach whose package shows the page now (0: none). */
    private var shownAttach = 0

    private fun releaseHost() {
        host?.release()
        host = null
        hostToken = null
        hostDisplay = -1
    }

    private fun save(requestId: Int) {
        val doc = document ?: return
        scope.launch {
            val error = runCatching { doc.save() }.exceptionOrNull()
            send(P.SAVED, arg1 = requestId, data = error?.let { messageBundle(it.message ?: it.javaClass.simpleName) })
        }
    }

    private fun selection(requestId: Int) {
        val doc = document ?: return
        scope.launch {
            val text = runCatching { doc.selectedText() }.onFailure { Log.w(TAG, "selection", it) }.getOrNull()
            send(P.SELECTION, arg1 = requestId, data = text?.let(::messageBundle))
        }
    }

    private fun exportPdf(requestId: Int, target: File) {
        val doc = document ?: return
        scope.launch {
            val error = runCatching { doc.exportPdf(target) }.onFailure { Log.w(TAG, "export", it) }.exceptionOrNull()
            send(P.EXPORTED, arg1 = requestId, data = error?.let { messageBundle(it.message ?: it.javaClass.simpleName) })
        }
    }

    private fun uno(requestId: Int, command: String, args: String?) {
        val doc = document ?: return
        scope.launch {
            val outcome = runCatching { doc.uno(command, args) }.onFailure { Log.w(TAG, "uno", it) }
            val error = outcome.exceptionOrNull()?.let { it.message ?: it.javaClass.simpleName }
                ?: if (outcome.getOrNull() == false) P.UNCONFIRMED else null
            send(P.UNO_DONE, arg1 = requestId, data = error?.let { messageBundle(it) })
        }
    }

    private fun saveAs(requestId: Int, target: File, format: String) {
        val doc = document ?: return
        scope.launch {
            val error = runCatching { doc.saveAs(target, format) }.onFailure { Log.w(TAG, "saveAs", it) }.exceptionOrNull()
            send(P.SAVED, arg1 = requestId, data = error?.let { messageBundle(it.message ?: it.javaClass.simpleName) })
        }
    }

    private fun send(what: Int, arg1: Int = 0, data: Bundle? = null) {
        val msg = Message.obtain(null, what, arg1, 0)
        data?.let { msg.data = it }
        runCatching { client?.send(msg) }.onFailure { Log.w(TAG, "client gone", it) }
    }

    private fun messageBundle(message: String) = Bundle().apply { putString(P.KEY_MESSAGE, message) }

    private companion object {
        const val TAG = "OfficeService"
    }
}
