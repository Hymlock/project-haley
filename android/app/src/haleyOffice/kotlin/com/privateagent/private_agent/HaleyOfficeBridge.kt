package com.privateagent.private_agent

import android.app.KeyguardManager
import android.content.Context
import android.content.res.Configuration
import android.net.Uri
import android.os.Build
import android.provider.DocumentsContract
import android.view.SurfaceHolder
import android.view.SurfaceView
import android.view.View
import dev.offlineoffice.office.OfficeClient
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.StandardMessageCodec
import io.flutter.plugin.platform.PlatformView
import io.flutter.plugin.platform.PlatformViewFactory
import java.io.File
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import kotlinx.coroutines.TimeoutCancellationException
import kotlinx.coroutines.withTimeout
import org.json.JSONObject

/**
 * haley/office: one live Office document (docx, xlsx, pptx, legacy and OpenDocument) that
 * Haley's voice and the owner's own hands share. Haley sends plain UNO commands into the
 * same document and view the screen shows (`haley/office_view`); the owner's first touch or
 * key in that page is reported on `haley/office_events` as `ownerInput`, and the Dart session
 * stops Haley's queue (takeover). The engine is Libreon's LibreOfficeKit build in its own
 * `:office` process (module haley-office, GPL-3.0).
 *
 * Files: opened by exact name from the owner-approved folder (copied to private storage, which
 * the engine edits); copies are written back into that folder under a new name only. The
 * original is never changed and nothing is deleted. Android 12+ only.
 */
internal object HaleyOfficeBridge {
    /**
     * Folder approvals and the app's own context, without an Activity: the same session serves
     * Haley's screen and her card with the app closed (one implementation, owner Dec 27).
     */
    internal class Access(context: Context) {
        val ctx: Context = context.applicationContext
        private val folders = HaleyFolderAccess(ctx, null)
        fun approvedReadableTree(): Uri? = folders.currentReadableTree()
        fun approvedReadSelection(path: String, key: String) = folders.resolveReadableSelection(path, key)
        fun approvedSelectionStillReadable(selection: HaleyFolderAccess.ReadSelection) = folders.stillReadable(selection)
        fun approvedWritableTree(): Uri? = folders.currentImageExportFolder()?.tree()?.let(Uri::parse)
        fun locked(): Boolean = ctx.getSystemService(KeyguardManager::class.java)
            ?.let { it.isDeviceLocked || it.isKeyguardLocked } ?: true ||
            ctx.getSystemService(android.os.PowerManager::class.java)?.isInteractive != true

        // Held here: SharedPreferences keeps listeners weakly.
        private val folderListener = android.content.SharedPreferences.OnSharedPreferenceChangeListener { _, _ ->
            if (client == null) return@OnSharedPreferenceChangeListener
            if (!stillApproved()) suspendHosts() else if (!locked()) resumeHosts()
        }

        init {
            val receiver = object : android.content.BroadcastReceiver() {
                override fun onReceive(c: Context, intent: android.content.Intent) {
                    when (intent.action) {
                        android.content.Intent.ACTION_SCREEN_OFF -> suspendHosts()
                        android.content.Intent.ACTION_USER_PRESENT, android.content.Intent.ACTION_SCREEN_ON -> resumeHosts()
                    }
                }
            }
            val filter = android.content.IntentFilter().apply {
                addAction(android.content.Intent.ACTION_SCREEN_OFF)
                addAction(android.content.Intent.ACTION_USER_PRESENT)
                addAction(android.content.Intent.ACTION_SCREEN_ON)
            }
            if (Build.VERSION.SDK_INT >= 33) ctx.registerReceiver(receiver, filter, Context.RECEIVER_NOT_EXPORTED)
            else ctx.registerReceiver(receiver, filter)
            // The approved folder changed or was revoked: hide the document at once.
            ctx.getSharedPreferences("haley-folder-access", Context.MODE_PRIVATE)
                .registerOnSharedPreferenceChangeListener(folderListener)
        }
    }

    private const val OPEN_TIMEOUT_MS = 120_000L
    private const val MAX_COPY_BYTES = 200L * 1024 * 1024
    private const val MIN_FREE_BYTES = 64L * 1024 * 1024
    private val OFFICE_TYPES = setOf(
        "docx", "xlsx", "pptx", "doc", "xls", "ppt", "odt", "ods", "odp", "rtf", "fodt", "fods", "fodp",
    )
    /** The bridge calls a 32-bit view-only presentation answers; every other call is refused. */
    private val VIEW_ONLY_ALLOWED = setOf("setSurfaceDialogBlocked", "setSurfaceEngaged", "available", "open", "session", "freeName", "close")

    private val MIME = mapOf(
        "docx" to "application/vnd.openxmlformats-officedocument.wordprocessingml.document",
        "xlsx" to "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet",
        "pptx" to "application/vnd.openxmlformats-officedocument.presentationml.presentation",
        "doc" to "application/msword", "xls" to "application/vnd.ms-excel",
        "ppt" to "application/vnd.ms-powerpoint", "odt" to "application/vnd.oasis.opendocument.text",
        "ods" to "application/vnd.oasis.opendocument.spreadsheet",
        "odp" to "application/vnd.oasis.opendocument.presentation", "rtf" to "application/rtf",
        "pdf" to "application/pdf", "csv" to "text/csv", "txt" to "text/plain",
    )

    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)
    private var client: OfficeClient? = null
    private var name: String? = null
    private var watchers: Job? = null
    /** Every engine listening (Haley's screen and the headless card engine) hears every event. */
    private val sinks = LinkedHashMap<Any, EventChannel.EventSink>()
    private var access: Access? = null
    /** The open document's session: 0 when none. Commands and hosts naming another are refused. */
    private var sessionId = 0L
    private var nextSessionId = 0L
    /** The approved source the open copy came from (exact document, not its name). */
    private var identity: String? = null
    /** The approval the open copy came from, rechecked before any surface shows it again. */
    private var sourceTree: Uri? = null
    private var sourceSelection: HaleyFolderAccess.ReadSelection? = null
    /** The owner has taken over by hand (Edit); Haley's edits wait until she is resumed. */
    private var ownerHold = false
    /** Screen off or locked: no surface shows the document until the phone is unlocked again. */
    private var suspended = false
    private var activeOfficeSurface: SurfaceView? = null
    /** This session's own scratch folder; never shared with another open or save. */
    private var workDir: File? = null
    /** open, saveCopy and close run one at a time, so a save never races a new open. */
    private val ops = Mutex()

    /** Called by MainActivity through reflection, so builds without Office need no change. */
    @JvmStatic
    fun register(activity: MainActivity, engine: FlutterEngine) {
        engine.platformViewsController.registry.registerViewFactory("haley/office_view", ViewFactory())
        registerChannels(activity, engine)
    }

    /** Called by HaleyHeadless through reflection: the card's engine drives the same session. */
    @JvmStatic
    fun registerHeadless(context: Context, engine: FlutterEngine) = registerChannels(context, engine)

    private fun registerChannels(context: Context, engine: FlutterEngine) {
        val activity = access ?: Access(context).also { access = it }
        val messenger = engine.dartExecutor.binaryMessenger
        EventChannel(messenger, "haley/office_events").setStreamHandler(object : EventChannel.StreamHandler {
            override fun onListen(arguments: Any?, sink: EventChannel.EventSink) { sinks[engine] = sink }
            override fun onCancel(arguments: Any?) { sinks.remove(engine) }
        })
        MethodChannel(messenger, "haley/office").setMethodCallHandler { call, result ->
            scope.launch {
                val reply: Any? = try {
                    // 32-bit slides: only what never asks the slide engine (Dec 29, Motorola: copies,
                    // PDF and Find stopped it). Viewing, scrolling and full screen are the page's own.
                    if (com.local.haley.agent.HaleyOfficeEditions.viewOnly(name) && client != null &&
                        call.method !in VIEW_ONLY_ALLOWED) status("VIEW_ONLY")
                    else when (call.method) {
                        "setSurfaceDialogBlocked" -> {
                            OfficeView.setDialogBlocked(call.argument<Boolean>("blocked") ?: true)
                            ok()
                        }
                        "setSurfaceEngaged" -> {
                            // Modal gate (seq684): hide/disengage the remote
                            // surface while a Flutter modal covers the page.
                            OfficeView.setEngaged(call.argument<Boolean>("engaged") ?: true)
                            ok()
                        }
                        "available" -> Build.VERSION.SDK_INT >= Build.VERSION_CODES.S
                        "open" -> ops.withLock { open(activity, call.argument<String>("name"), call.argument<String>("openKey")) }
                        "session" -> snapshot()
                        "uno" -> stale(call) ?: locked(activity) ?: uno(call.argument<String>("command"), call.argument<String>("args"))
                        "pauseAssistant" -> ops.withLock {
                            stale(call) ?: locked(activity) ?: (if (com.local.haley.agent.HaleyOfficeEditions.viewOnly(name)) status("VIEW_ONLY") else null) ?: client?.let {
                                it.pauseAssistant(); ownerHold = true
                                // Every engine (card, screen, voice) hears the hold, not only the one that asked.
                                emit(mapOf("event" to "ownerInput", "sessionId" to sessionId)); ok()
                            } ?: status("NOT_OPEN")
                        }
                        "resumeAssistant" -> ops.withLock {
                            stale(call) ?: locked(activity) ?: client?.let {
                                it.resumeAssistant(); ownerHold = false
                                emit(mapOf("event" to "assistantResumed", "sessionId" to sessionId)); ok()
                            } ?: status("NOT_OPEN")
                        }
                        "freeName" -> freeName(activity, call.argument<String>("base"), call.argument<String>("format"))
                        "find" -> stale(call) ?: locked(activity) ?: client?.let { it.find(call.argument<String>("query").orEmpty(), all = true); ok() } ?: status("NOT_OPEN")
                        "selectedText" -> stale(call) ?: locked(activity) ?: client?.let { c ->
                            val session = sessionId
                            val text = c.selectedText()
                            if (session != sessionId || client !== c) status("STALE_SESSION")
                            else locked(activity) ?: mapOf("status" to "OK", "text" to text)
                        } ?: status("NOT_OPEN")
                        "saveCopy" -> ops.withLock {
                            stale(call) ?: saveCopy(activity, call.argument<String>("name"), call.argument<String>("format"),
                                call.argument<String>("expectTree"),
                                (call.argument<Any>("expectGeneration") as? Number)?.toLong())
                        }
                        "close" -> ops.withLock {
                            // Unsaved edits are dropped only when the owner chose to discard them.
                            stale(call) ?: if (client?.modified?.value == true && call.argument<Boolean>("discard") != true)
                                status("UNSAVED") else run { close(); ok() }
                        }
                        else -> return@launch result.notImplemented()
                    }
                } catch (e: Exception) {
                    mapOf("status" to "FAILED", "message" to (e.message ?: e.javaClass.simpleName))
                } catch (e: LinkageError) {
                    // The engine could not load on this phone (a missing or unsuitable native library).
                    mapOf("status" to "ENGINE_UNAVAILABLE", "message" to (e.message ?: e.javaClass.simpleName))
                } catch (e: OutOfMemoryError) {
                    mapOf("status" to "LOW_MEMORY", "message" to "Not enough memory to start the Office engine.")
                }
                result.success(reply)
            }
        }
    }

    /**
     * Surfaces that can show the open document, newest last: Haley's screen (the platform view)
     * and her card window. Exactly one, the newest with a live surface, is attached; the others
     * wait. Handing over is a detach and an attach of the same session, never a reopen, so
     * unsaved edits stay. Main thread only.
     */
    private val hosts = ArrayList<SurfaceView>()
    /** The session each waiting surface belongs to; a card of an earlier document never shows a later one. */
    private val hostSessions = HashMap<SurfaceView, Long>()
    /** The surface the page is really installed in now (after hostReady); null while attaching or hidden. */
    private var readySurface: SurfaceView? = null
        set(v) {
            // The keyboard belongs to the surface showing the page: any other one is put away and
            // its typing ended, so nothing typed there reaches the page in its new place.
            if (v !== field) { for ((s, t) in typingViews) if (s !== v) t.hide(); touches++ }
            field = v
            // A tap that asked for the keyboard while the surfaces were swapping (Edit) is answered
            // once the page's surface is ready again, if it came only just before.
            val asked = tapWhileSwapping
            if (v != null && asked != 0L) {
                tapWhileSwapping = 0L
                // Pinned to the touches so far: any newer touch (a dismissal too), a lock or a closed
                // document before the replay runs cancels it.
                val pinned = touches
                if (android.os.SystemClock.uptimeMillis() - asked <= SWAP_TAP_MS) android.os.Handler(android.os.Looper.getMainLooper()).post {
                    if (readySurface === v && touches == pinned && !suspended) pageTouched(1)
                }
            }
            val shows = v != null && hostSessions[v] == ANY_SESSION
            if (shows != screenShown) { screenShown = shows; screenListener?.accept(shows) }
        }
    private var screenShown = false
    /** When a tap asked for the keyboard with no surface ready (0: none since). */
    private var tapWhileSwapping = 0L
    /** Goes up with every page touch, a lock and a closed document: a stale replay never runs. */
    private var touches = 0L
    private const val SWAP_TAP_MS = 3000L
    private var screenListener: java.util.function.Consumer<Boolean>? = null

    /** The card that went full screen listens here (main thread). */
    @JvmStatic
    fun onScreen(listener: java.util.function.Consumer<Boolean>?) { screenListener = listener }

    /** True while Haley's full screen really shows the open page. */
    @JvmStatic
    fun screenShows(): Boolean = screenShown

    /** Haley's document screen is up, its page hidden only by a dialog or a page over it. */
    @JvmStatic
    fun screenHeld(): Boolean = OfficeView.held()

    /** Haley's document screen (its Office view) is in a window, page shown or not. */
    @JvmStatic
    fun screenUp(): Boolean = OfficeView.up()

    /**
     * The keyboard for each surface that shows the page (the host route, see OfficeTypingView):
     * Haley's window keeps key focus and the keyboard, and what is typed goes to the open session.
     */
    private val typingViews = java.util.WeakHashMap<SurfaceView, dev.offlineoffice.office.OfficeTypingView>()

    /** The keyboard view for [surface]; the host adds it (1x1) to the same window. Main thread. */
    @JvmStatic
    fun typingFor(surface: SurfaceView): View = typingViews.getOrPut(surface) {
        dev.offlineoffice.office.OfficeTypingView(surface.context) { kind, text, a, b ->
            // Only into the page this surface really shows now, unlocked; never logged.
            val s = hostSessions[surface]
            if (readySurface === surface && !suspended && access?.locked() == false &&
                (s == ANY_SESSION || s == sessionId)) client?.type(kind, text, a, b)
        }
    }

    /**
     * A tap on the page. Android 14 moves key focus into a tapped embedded page, where Back and the
     * keyboard are lost to Haley's window; a focused SurfaceView that loses focus gives it back
     * (android-14.0.0_r1 SurfaceView.java:1953-1966, WindowManagerService.java:8602-8634). So the
     * surface takes view focus and hands it on to its keyboard view, or clears it.
     */
    /** The page itself is in its edit mode (the card says Editing only then). */
    @Volatile private var pageEditing = false

    private fun pageTouched(want: Int) {
        if (want == 3 || want == 4) { pageEditing = want == 3; return }
        val v = readySurface
        touches++
        if (v == null) { tapWhileSwapping = if (want == 1) android.os.SystemClock.uptimeMillis() else 0L; return }
        val typing = typingViews[v]
        if (want == 2) { typing?.hide(); return }
        if (v.isFocusable) v.requestFocus()
        if (typing != null && want == 1) { typing.restart(); typing.show() }
        else if (typing != null && typing.hasFocus()) typing.restart()
        else { typing?.hide(); v.clearFocus() }
    }

    /** True only while a card (not Haley's screen) really shows the page of [session]. */
    @JvmStatic
    fun cardShows(session: Long): Boolean {
        val v = readySurface ?: return false
        return hostSessions[v] == session && isHostReady(v, session)
    }

    /**
     * True only while [view] shows the page of [session]: installed, current, unlocked and
     * approved. False while attaching, hidden, locked or revoked.
     */
    @JvmStatic
    fun isHostReady(view: SurfaceView, session: Long): Boolean =
        readySurface === view && activeOfficeSurface === view && session == sessionId && client != null &&
            !suspended && access?.locked() == false && stillApproved() && view.holder.surface.isValid

    /** A card wants to show the document of [session] (from openDocument()). */
    @JvmStatic
    fun hostSurface(view: SurfaceView, session: Long) {
        hosts.remove(view)
        hosts.add(view)
        hostSessions[view] = session
        reattach()
    }

    /** Haley's screen: it always shows whatever document is open now. */
    private fun hostScreen(view: SurfaceView) = hostSurface(view, ANY_SESSION)
    private const val ANY_SESSION = -1L

    private fun suspendHosts() {
        suspended = true
        tapWhileSwapping = 0L // a tap before locking never brings the keyboard up after unlocking
        touches++
        activeOfficeSurface?.let { client?.detach(it) }
        activeOfficeSurface = null; readySurface = null
    }

    private fun resumeHosts() {
        if (access?.locked() != false) return
        suspended = false
        reattach()
    }

    /** That surface is going away or hiding; the next waiting one, if any, takes over. */
    @JvmStatic
    fun releaseSurface(view: SurfaceView) {
        hosts.remove(view)
        hostSessions.remove(view)
        if (activeOfficeSurface === view) {
            client?.detach(view)
            activeOfficeSurface = null; readySurface = null
        }
        reattach()
    }

    /** The surface changed size (a card moved, expanded or docked). */
    @JvmStatic
    fun resizeSurface(view: SurfaceView, width: Int, height: Int) {
        if (activeOfficeSurface === view) client?.resize(view, width, height)
    }

    /** The open document for a card: name, kind and unsaved edits; null when none is open. */
    @JvmStatic
    fun openDocument(): Map<String, Any?>? = snapshot().takeIf { it["status"] == "OK" }

    private fun reattach() {
        val c = client
        val top = if (suspended || c == null || access?.locked() != false || !stillApproved()) null else hosts.lastOrNull {
            it.holder.surface.isValid && (hostSessions[it] == ANY_SESSION || hostSessions[it] == sessionId)
        }
        dev.offlineoffice.office.OfficeTrace.log("bridge-reattach", "top" to dev.offlineoffice.office.OfficeTrace.id(top),
            "active" to dev.offlineoffice.office.OfficeTrace.id(activeOfficeSurface), "hosts" to hosts.size, "suspended" to suspended)
        if (activeOfficeSurface === top) return
        activeOfficeSurface?.let { c?.detach(it) }
        activeOfficeSurface = top; readySurface = null
        if (c != null && top != null) c.attach(top)
    }

    /** A command naming a session other than the open one (a card of an earlier document). */
    private fun stale(call: io.flutter.plugin.common.MethodCall): Map<String, Any?>? {
        // Every command names its session (all Dart callers send it): one without is refused.
        val wanted = (call.argument<Any>("sessionId") as? Number)?.toLong() ?: return status("STALE_SESSION")
        return if (wanted <= 0 || wanted != sessionId || client == null) status("STALE_SESSION") else null
    }

    private fun locked(a: Access): Map<String, Any?>? = when {
        a.locked() -> status("LOCKED")
        client != null && !stillApproved() -> status("REVOKED")
        else -> null
    }

    /** The open copy's approval still holds: same approved folder, and the chosen file still readable. */
    private fun sourceStillApproved() = stillApproved()

    private fun stillApproved(): Boolean {
        val a = access ?: return false
        val tree = sourceTree ?: return false
        if (a.approvedReadableTree() != tree) return false
        return sourceSelection?.let(a::approvedSelectionStillReadable) ?: true
    }

    /** The card's Edit: Haley pauses after her command in flight; [done] gets true on the main thread once she has. */
    @JvmStatic
    fun pauseForCard(session: Long, done: java.util.function.Consumer<Boolean>): Boolean {
        if (com.local.haley.agent.HaleyOfficeEditions.viewOnly(name)) { done.accept(false); return true }
        assistantForCard(session, pause = true, done); return true
    }

    /** The card's resume (voice or menu): Haley may edit again; [done] gets true on the main thread. */
    @JvmStatic
    fun resumeForCard(session: Long, done: java.util.function.Consumer<Boolean>): Boolean { assistantForCard(session, pause = false, done); return true }

    /**
     * The card's "Discard the edits", only after the owner confirmed it a second time: the document of
     * [session] closes and its unsaved edits are dropped, as the full-screen page's Discard does.
     * [done] gets true on the main thread once it closed; false if it is not current, locked or revoked.
     */
    @JvmStatic
    fun discardForCard(session: Long, done: java.util.function.Consumer<Boolean>): Boolean {
        scope.launch {
            val ok = try {
                ops.withLock {
                    val a = access
                    if (client == null || session != sessionId || a == null || a.locked() || !stillApproved()) false
                    else { close(); true }
                }
            } catch (_: Exception) { false }
            done.accept(ok)
        }
        return true
    }

    private fun assistantForCard(session: Long, pause: Boolean, done: java.util.function.Consumer<Boolean>) {
        scope.launch {
            val ok = try {
                ops.withLock {
                    val c = client
                    val a = access
                    fun current() = client === c && c != null && session == sessionId && a != null &&
                        !a.locked() && stillApproved()
                    if (!current()) false
                    else {
                        // A failed or interrupted resume leaves Haley paused; the native pause already
                        // reports ownerInput.
                        if (pause) c!!.pauseAssistant() else c!!.resumeAssistant()
                        if (!current()) { if (!pause) runCatching { c.pauseAssistant() }; ownerHold = true; false }
                        else {
                            ownerHold = pause
                            emit(mapOf("event" to if (pause) "ownerInput" else "assistantResumed", "sessionId" to session))
                            true
                        }
                    }
                }
            } catch (e: Exception) { false }
            done.accept(ok)
        }
    }

    /**
     * The session of the open document if it is exactly [uri] (an approved card's file), else 0;
     * the card learns only whether it matches, never another file's address.
     */
    @JvmStatic
    fun sessionFor(uri: String): Long =
        if (client != null && identity == uri && access?.locked() == false && stillApproved()) sessionId else 0L

    /** What every engine and card needs to show the open document; sessionId 0 when none. */
    private fun snapshot(): Map<String, Any?> {
        val c = client
        val n = name
        if (c == null || n == null) return mapOf("status" to "NOT_OPEN", "sessionId" to 0L)
        // Nothing about the document while the phone is locked or the approval has changed.
        if (access?.locked() != false) return mapOf("status" to "LOCKED", "sessionId" to sessionId)
        if (!stillApproved()) return mapOf("status" to "REVOKED", "sessionId" to sessionId)
        return mapOf("status" to "OK", "sessionId" to sessionId, "name" to n,
            "kind" to n.substringAfterLast('.', "").lowercase(), "modified" to c.modified.value,
            "ready" to (c.state.value is OfficeClient.State.Ready),
            "page" to c.page.value?.first, "pages" to c.page.value?.second, "ownerHold" to ownerHold,
            "pageEditing" to pageEditing, "viewOnly" to com.local.haley.agent.HaleyOfficeEditions.viewOnly(n),
            // The engine ended on its own: the card says the document closed, not "loading".
            "ended" to ((c.state.value as? OfficeClient.State.Failed)?.code == "ENGINE_STOPPED"))
    }

    private fun ok() = mapOf("status" to "OK")
    private fun status(s: String) = mapOf("status" to s)

    private fun emit(event: Map<String, Any?>) = scope.launch { sinks.values.toList().forEach { it.success(event) } }

    private suspend fun open(activity: Access, spoken: String?, openKey: String?): Map<String, Any?> {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.S) return status("NOT_SUPPORTED")
        val path = spoken.orEmpty()
        val wanted = if (openKey == null) path.trim() else path.substringAfterLast('/')
        if (wanted.isEmpty() || wanted.length > 160 || '/' in wanted || '\\' in wanted) return status("BAD_NAME")
        val ext = wanted.substringAfterLast('.', "").lowercase()
        if (ext !in OFFICE_TYPES) return status("NOT_OFFICE")
        val tree = activity.approvedReadableTree() ?: return status("FOLDER_REQUIRED")
        var selection: HaleyFolderAccess.ReadSelection? = null
        val source = withContext(Dispatchers.IO) {
            if (openKey != null) {
                val chosen = activity.approvedReadSelection(path, openKey)
                    ?: return@withContext null to "REVOKED"
                if (chosen.tree != tree || !activity.approvedSelectionStillReadable(chosen))
                    return@withContext null to "REVOKED"
                selection = chosen
                chosen.uri to null
            } else resolveSource(activity.ctx, tree, wanted)
        }
        if (source.second != null) return status(source.second!!)
        val sourceUri = source.first!!
        // The same document again (the card and Haley's screen showing it): the open session,
        // unsaved edits and all, never a reload.
        val open = client
        if (open != null && identity == sourceUri.toString() && open.state.value !is OfficeClient.State.Failed) {
            return snapshot()
        }
        if (open?.modified?.value == true) return status("UNSAVED")
        val copied = withContext(Dispatchers.IO) { copyIn(activity.ctx, tree, wanted, sourceUri) }
        if (copied.second != null) return status(copied.second!!)
        val (dir, local) = copied.first!!
        fun stillGranted() = activity.approvedReadableTree() == tree &&
            (selection?.let(activity::approvedSelectionStillReadable) ?: true)
        val readable = stillGranted()
        if (!readable || client?.modified?.value == true) {
            local.delete()
            dir.delete()
            return status(if (!readable) "REVOKED" else "UNSAVED")
        }
        close()
        workDir = dir
        val fresh = OfficeClient(activity.ctx)
        client = fresh
        name = wanted
        identity = sourceUri.toString()
        sourceTree = tree
        sourceSelection = selection
        ownerHold = false
        pageEditing = false
        sessionId = ++nextSessionId
        // A new approved document on an unlocked phone shows at once, whatever hid the last one.
        if (!activity.locked() && stillApproved()) suspended = false
        watch(fresh)
        val dark = (activity.ctx.resources.configuration.uiMode and Configuration.UI_MODE_NIGHT_MASK) ==
            Configuration.UI_MODE_NIGHT_YES
        // Starting, showing and waiting for the first state fail together: the new client and its
        // folder are cleaned up, and the reason (a typed engine failure when known) is answered.
        val state = try {
            // Slides on 32-bit open read-only (HaleyOfficeEditions): the engine never edits them.
            fresh.open(local, darkTheme = dark, readOnly = com.local.haley.agent.HaleyOfficeEditions.viewOnly(wanted))
            // A surface attached while the engine was starting already has its page on the way:
            // attaching it again would hand the same view a second package (on Android 12 that
            // second package is never shown). Only an attach that never reached the service is redone.
            if (!fresh.attachedTo(activeOfficeSurface)) {
                activeOfficeSurface = null; readySurface = null
                reattach()
            }
            withTimeout(OPEN_TIMEOUT_MS) {
                fresh.state.first { it !is OfficeClient.State.Loading }
            }
        } catch (e: Exception) {
            val failed = fresh.state.value as? OfficeClient.State.Failed
            if (client === fresh) close()
            return mapOf("status" to (failed?.code ?: if (e is TimeoutCancellationException) "ENGINE_TIMEOUT" else "ENGINE_UNAVAILABLE"),
                "message" to (failed?.message ?: e.message ?: e.javaClass.simpleName))
        } catch (e: LinkageError) {
            if (client === fresh) close()
            return mapOf("status" to "ENGINE_UNAVAILABLE", "message" to (e.message ?: e.javaClass.simpleName))
        } catch (e: OutOfMemoryError) {
            if (client === fresh) close()
            return mapOf("status" to "LOW_MEMORY", "message" to "Not enough memory to start the Office engine.")
        }
        if (client !== fresh) return status("CLOSED")
        if (!stillGranted() || activity.locked()) { close(); return status(if (activity.locked()) "LOCKED" else "CLOSED") }
        return if (state is OfficeClient.State.Failed) {
            // The earlier document was already closed above; a failed engine start is cleaned up here.
            close(); mapOf("status" to (state.code ?: "FAILED"), "message" to state.message)
        } else mapOf("status" to "OK", "name" to wanted, "kind" to ext, "sessionId" to sessionId,
            "viewOnly" to com.local.haley.agent.HaleyOfficeEditions.viewOnly(wanted))
    }

    private fun watch(c: OfficeClient) {
        watchers?.cancel()
        val session = sessionId
        fun emit(event: Map<String, Any?>) = this.emit(event + ("sessionId" to session))
        watchers = scope.launch {
            launch { c.ownerInput.collect { ownerHold = true; emit(mapOf("event" to "ownerInput")) } }
            launch { c.hostReady.collect { v ->
                // Only for the surface showing this session now, unlocked and still approved.
                if (v !== activeOfficeSurface || session != sessionId || suspended ||
                    access?.locked() != false || !stillApproved() || !v.holder.surface.isValid) return@collect
                readySurface = v
                emit(mapOf("event" to "hostReady", "host" to if (hostSessions[v] == ANY_SESSION) "screen" else "card"))
            } }
            launch { c.pageTouches.collect { pageTouched(it) } }
            launch { c.modified.collect { emit(mapOf("event" to "modified", "value" to it)) } }
            launch { c.page.collect { p -> if (p != null) emit(mapOf("event" to "page", "page" to p.first, "pages" to p.second)) } }
            launch { c.state.collect { s ->
                if (s is OfficeClient.State.Failed) emit(mapOf("event" to "failed", "message" to s.message))
                if (s is OfficeClient.State.Ready) emit(mapOf("event" to "ready"))
            } }
        }
    }

    private suspend fun uno(command: String?, args: String?): Map<String, Any?> {
        val c = client ?: return status("NOT_OPEN")
        if (command == null) return status("BAD_COMMAND")
        if (com.local.haley.agent.HaleyOfficeEditions.viewOnly(name)) return status("VIEW_ONLY")
        if (!args.isNullOrBlank()) JSONObject(args)
        try {
            c.uno(command, args)
        } catch (e: java.io.IOException) {
            if (e.message == "TAKEN_OVER") return status("TAKEN_OVER")
            // The engine took the command but nothing in the document changed.
            if (e.message == "NO_CHANGE") return status("NO_CHANGE")
            // Something changed, but not provably this edit: said as unconfirmed, never as done.
            if (e.message == "UNCONFIRMED") return mapOf("status" to "OK", "confirmed" to false)
            throw e
        }
        return mapOf("status" to "OK", "confirmed" to true)
    }

    /** Writes a copy into the approved folder under [target]; refuses a taken name. */
    private suspend fun saveCopy(activity: Access, target: String?, format: String?,
        expectedTree: String?, expectedGeneration: Long?): Map<String, Any?> {
        val c = client ?: return status("NOT_OPEN")
        val fmt = format?.lowercase().orEmpty()
        val mime = MIME[fmt] ?: return status("BAD_FORMAT")
        // 32-bit slides: only a PDF is copied; any other copy stops the slide engine (Dec 29).
        if (com.local.haley.agent.HaleyOfficeEditions.viewOnly(name) && fmt != "pdf") return status("VIEW_ONLY")
        val clean = target?.trim().orEmpty()
        if (clean.isEmpty() || clean.length > 120 || clean.any { it < ' ' || it in "/\\:*?\"<>|" } || clean.startsWith(".")) {
            return status("BAD_NAME")
        }
        val reviewedTree = expectedTree?.takeIf { it.length in 1..4096 } ?: return status("FOLDER_CHANGED")
        val reviewedGeneration = expectedGeneration?.takeIf { it >= 0 } ?: return status("FOLDER_CHANGED")
        val keyguard = activity.ctx.getSystemService(KeyguardManager::class.java)
        if (keyguard == null || keyguard.isDeviceLocked || keyguard.isKeyguardLocked) return status("LOCKED")
        val tree = activity.approvedWritableTree() ?: return status("FOLDER_REQUIRED")
        val session = sessionId
        // Both ends: the open copy's own approval (unlocked, same session) and the reviewed destination.
        fun stillApproved(): Boolean = session == sessionId && client === c && !activity.locked() &&
            sourceStillApproved() &&
            HaleyFolderAccess.matchesWriteGeneration(reviewedGeneration) &&
            activity.approvedWritableTree()?.toString() == reviewedTree &&
            HaleyFolderAccess.matchesWriteGeneration(reviewedGeneration)
        if (tree.toString() != reviewedTree || !stillApproved()) return status("FOLDER_CHANGED")
        val outDir = File(activity.ctx.cacheDir, "office-out").apply { mkdirs() }
        val temp = File.createTempFile("copy-", ".$fmt", outDir)
        try {
            c.saveAs(temp, fmt)
        } catch (e: Exception) {
            temp.delete()
            // The cell being typed in was not entered (an invalid formula, say): nothing is saved,
            // and the document stays open with the text.
            if (e.message == "CELL_NOT_ENTERED") return status("CELL_NOT_ENTERED")
            throw e
        }
        if (client !== c) { temp.delete(); return status("CLOSED") }
        if (!stillApproved()) { temp.delete(); return status(if (activity.locked()) "LOCKED" else "REVOKED") }
        return withContext(Dispatchers.IO) {
            try {
                if (!stillApproved()) return@withContext status("FOLDER_CHANGED")
                val existing = children(activity.ctx, tree) ?: return@withContext status("NOT_CREATED")
                if (existing.any { it.second == clean }) return@withContext status("NAME_TAKEN")
                val rootId = DocumentsContract.getTreeDocumentId(tree)
                val parent = DocumentsContract.buildDocumentUriUsingTree(tree, rootId)
                if (!stillApproved()) return@withContext status("FOLDER_CHANGED")
                val out = DocumentsContract.createDocument(activity.ctx.contentResolver, parent, mime, clean)
                    ?: return@withContext status("NOT_CREATED")
                val createdId = runCatching { DocumentsContract.getDocumentId(out) }.getOrNull()
                if (out.authority != tree.authority || createdId.isNullOrBlank() ||
                    createdId == rootId || existing.any { it.first == createdId }) {
                    // Do not modify or delete a provider result that may be pre-existing.
                    return@withContext status("UNVERIFIED_COPY")
                }
                // From here on, the only document Haley may remove is `out`, which she just created.
                val outcome = ReviewedOfficeCopy.write(
                    requested = clean,
                    createdName = { displayName(activity.ctx, out) },
                    stillApproved = ::stillApproved,
                    copyBytes = {
                        activity.ctx.contentResolver.openOutputStream(out, "wt")?.use { o ->
                            temp.inputStream().use { it.copyTo(o) }
                        } != null
                    },
                    discardCreated = {
                        try { DocumentsContract.deleteDocument(activity.ctx.contentResolver, out) } catch (_: Exception) { false }
                    },
                )
                if (outcome == "OK") mapOf("status" to "OK", "name" to clean) else status(outcome)
            } catch (_: SecurityException) {
                status("REVOKED")
            } finally {
                temp.delete()
            }
        }
    }

    private fun displayName(context: Context, uri: Uri): String? =
        context.contentResolver.query(uri, arrayOf(DocumentsContract.Document.COLUMN_DISPLAY_NAME), null, null, null)
            ?.use { c -> if (c.moveToFirst()) c.getString(0) else null }

    /** Every top-level document with exactly this display name (SAF allows duplicates). */
    private fun childIds(context: Context, tree: Uri, exact: String): List<String> =
        children(context, tree).orEmpty().filter { it.second == exact }.map { it.first }

    private fun children(context: Context, tree: Uri): List<Pair<String, String?>>? {
        val uri = DocumentsContract.buildChildDocumentsUriUsingTree(tree, DocumentsContract.getTreeDocumentId(tree))
        return context.contentResolver.query(uri, arrayOf(
            DocumentsContract.Document.COLUMN_DOCUMENT_ID, DocumentsContract.Document.COLUMN_DISPLAY_NAME,
        ), null, null, null)?.use { c ->
            buildList {
                while (c.moveToNext()) {
                    val id = c.getString(0) ?: return null
                    add(id to c.getString(1))
                }
            }
        }
    }

    /**
     * Copies the named top-level file of the approved folder into a new private folder of its
     * own, so the open editor's copy is untouched until the new one is ready. The original in
     * the approved folder is only read. Returns (folder, file) or a status.
     */
    private fun resolveSource(context: Context, tree: Uri, exact: String): Pair<Uri?, String?> {
        val ids = childIds(context, tree, exact)
        if (ids.isEmpty()) return null to "NOT_DOCUMENT"
        if (ids.size > 1) return null to "AMBIGUOUS_DOCUMENT"
        return DocumentsContract.buildDocumentUriUsingTree(tree, ids[0]) to null
    }

    private fun copyIn(context: Context, tree: Uri, exact: String, source: Uri): Pair<Pair<File, File>?, String?> {
        val root = File(context.filesDir, "office-work").apply { mkdirs() }
        val dir = File(root, java.util.UUID.randomUUID().toString()).apply { mkdirs() }
        val local = File(dir, exact)
        // A bounded copy: a huge file, or too little room for it, is refused before the engine
        // sees it (both editions; the 32-bit phones have the least room).
        var tooLarge = false
        val ok = try {
            context.contentResolver.openInputStream(source)?.use { i ->
                local.outputStream().use { o ->
                    val buf = ByteArray(64 * 1024)
                    var total = 0L
                    while (true) {
                        val n = i.read(buf)
                        if (n < 0) break
                        total += n
                        if (total > MAX_COPY_BYTES || dir.usableSpace < MIN_FREE_BYTES) { tooLarge = true; break }
                        o.write(buf, 0, n)
                    }
                }
            } != null && !tooLarge
        } catch (_: SecurityException) { false } catch (_: java.io.IOException) { false }
        if (!ok) { dir.deleteRecursively(); return null to if (tooLarge) "TOO_LARGE" else "NOT_DOCUMENT" }
        return (dir to local) to null
    }

    private suspend fun close() {
        watchers?.cancel()
        watchers = null
        val closed = sessionId
        val c = client
        client = null
        name = null
        identity = null
        sourceTree = null
        sourceSelection = null
        ownerHold = false
        pageEditing = false
        sessionId = 0L
        tapWhileSwapping = 0L
        touches++
        activeOfficeSurface = null; readySurface = null
        c?.close()
        // Only this session's own scratch copy is removed, after the engine has let go of it.
        workDir?.let { d -> withContext(Dispatchers.IO) { d.deleteRecursively() } }
        workDir = null
        // Every engine hears that this session ended (closed, discarded or replaced), so none
        // keeps refusing or offering on a document that is gone.
        if (closed != 0L) emit(mapOf("event" to "closed", "sessionId" to closed))
    }

    /**
     * The first name not already in the approved folder: [base], then "<base> 2"... (or
     * "(edited 2)" for an "(edited)" name). Only an offer: saveCopy still refuses a taken name.
     */
    private suspend fun freeName(activity: Access, base: String?, format: String?): Map<String, Any?> {
        val fmt = format?.lowercase().orEmpty()
        if (MIME[fmt] == null) return status("BAD_FORMAT")
        val clean = base?.trim().orEmpty()
        if (clean.isEmpty() || clean.length > 100) return status("BAD_NAME")
        if (activity.locked()) return status("LOCKED")
        val tree = activity.approvedWritableTree() ?: return status("FOLDER_REQUIRED")
        val taken = withContext(Dispatchers.IO) {
            try { children(activity.ctx, tree) } catch (_: SecurityException) { null }
        }?.mapNotNull { it.second?.lowercase() }?.toSet() ?: return status("NOT_CREATED")
        val edited = Regex("""^(.*) \(edited\)$""").find(clean)?.groupValues?.get(1)
        for (n in 1..99) {
            val name = when {
                n == 1 -> clean
                edited != null -> "$edited (edited $n)"
                else -> "$clean $n"
            }
            if ("$name.$fmt".lowercase() !in taken) return mapOf("status" to "OK", "name" to name)
        }
        return status("NAME_TAKEN")
    }

    private class ViewFactory : PlatformViewFactory(StandardMessageCodec.INSTANCE) {
        override fun create(context: Context, viewId: Int, args: Any?): PlatformView = OfficeView(context)
    }

    /** The live editor surface. Everything shown here is the same document Haley drives. */
    private class OfficeView(context: Context) : PlatformView {
        companion object {
            @Volatile
            private var current: SurfaceView? = null

            @Volatile
            private var engaged = true

            private var dialogBlocked = false

            // Called on Dispatchers.Main.immediate. Update before returning
            // the channel receipt so Flutter does not open its modal early.
            fun setEngaged(value: Boolean) {
                engaged = value
                applyVisibility()
            }

            fun up(): Boolean = current?.isAttachedToWindow == true

            fun held(): Boolean = current?.isAttachedToWindow == true && (dialogBlocked || !engaged)

            fun setDialogBlocked(value: Boolean) {
                dialogBlocked = value
                applyVisibility()
            }

            private fun applyVisibility() {
                current?.visibility =
                    if (engaged && !dialogBlocked) View.VISIBLE else View.INVISIBLE
            }
        }

        private val surface = SurfaceView(context).apply {
            // Input (seq679, proven on device): setChildSurfacePackage only
            // delivers touches when this surface is ABOVE its host window.
            // With false, the full-screen Flutter parent window stayed ahead
            // of the embedded Office input window and every tap was eaten
            // by the parent — the post-resume takeover failure. Must be set
            // before the surface is created/attached, hence here at build.
            setZOrderOnTop(true)
            // Focusable only so that losing focus hands key focus back from the page to Haley's
            // window (see pageTouched); it is never left focused. The keyboard is OfficeTypingView.
            isFocusable = true
            isFocusableInTouchMode = true
            // Visibility owns the holder lifecycle. Hiding must remove the
            // embedded input window too; OfficeService retains the document
            // and restores the same editor when the surface is shown again.
            current = this
            visibility = if (engaged && !dialogBlocked) View.VISIBLE else View.INVISIBLE
            // Trial trace: a touch arriving HERE went to Haley's window, not to the embedded page.
            if (dev.offlineoffice.office.OfficeTrace.ON) setOnTouchListener { v, e ->
                if (e.actionMasked == android.view.MotionEvent.ACTION_DOWN)
                    dev.offlineoffice.office.OfficeTrace.log("screen-host-touch", "x" to e.x.toInt(), "y" to e.y.toInt(),
                        "w" to v.width, "h" to v.height, "view" to dev.offlineoffice.office.OfficeTrace.id(v))
                false
            }
            holder.addCallback(object : SurfaceHolder.Callback {
                override fun surfaceCreated(h: SurfaceHolder) {
                    hostScreen(this@apply)
                }
                override fun surfaceChanged(h: SurfaceHolder, format: Int, width: Int, height: Int) =
                    resizeSurface(this@apply, width, height)
                override fun surfaceDestroyed(h: SurfaceHolder) = releaseSurface(this@apply)
            })
        }
        /** The surface and its keyboard view, in Haley's window. */
        private val frame = android.widget.FrameLayout(context).apply {
            addView(surface, android.widget.FrameLayout.LayoutParams(
                android.widget.FrameLayout.LayoutParams.MATCH_PARENT, android.widget.FrameLayout.LayoutParams.MATCH_PARENT))
            addView(typingFor(surface), android.widget.FrameLayout.LayoutParams(1, 1))
        }
        override fun getView(): View = frame
        override fun dispose() {
            typingViews.remove(surface)?.hide()
            if (current === surface) current = null
            releaseSurface(surface)
        }
    }
}
