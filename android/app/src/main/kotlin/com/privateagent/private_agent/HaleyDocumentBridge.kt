package com.privateagent.private_agent

import android.app.Activity
import android.app.KeyguardManager
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.provider.DocumentsContract
import com.local.haley.agent.HaleyGeneratedImages
import com.local.haley.agent.HaleyNearby
import com.local.haley.agent.export.AndroidSafStore
import com.local.haley.agent.export.SafExportWriter
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.util.concurrent.Executor
import java.util.concurrent.Executors
import java.util.function.BooleanSupplier
import java.util.function.Consumer

/** Optional bridge. Fixed methods only; no file paths, network, or sending API. Files enter only through
 * the system picker (one-time grant) or the folder the owner already approved for Haley, and are
 * copied into app-private storage. Chart pictures leave only through the existing SafExportWriter.
 * Without a screen ([screen] null, the wake card) everything but the camera, the picker and the mail
 * review works the same. */
internal class HaleyDocumentBridge(
    private val context: Context,
    private val screen: Activity?,
    private val approvedTree: () -> Uri? = { null },
    private val exportFolder: () -> HaleyGeneratedImages.FolderSnapshot? = { null },
    private val folderAccess: HaleyFolderAccess? = null,
) {
    companion object {
        const val REQUEST = 5730
        private const val TYPE = "com.local.haley.agent.capture.DocumentSession"
        private val DOCUMENT_TYPES = setOf("image/jpeg", "image/png", "image/webp", "application/pdf",
            "text/csv", "text/comma-separated-values", "text/plain")
        private val EXPORT_TYPES = mapOf(
            "png" to "image/png", "csv" to "text/csv", "txt" to "text/plain", "pdf" to "application/pdf")
        private const val MAX_CHART_PNG = 8 * 1024 * 1024
        private const val CHART_FOLDER = "approved-folder"
    }

    private val main = android.os.Handler(android.os.Looper.getMainLooper())
    private val worker = Executors.newSingleThreadExecutor()
    private val feature = runCatching { Class.forName(TYPE) }.getOrNull()
    private val pictureReader = runCatching {
        Class.forName("com.local.haley.agent.capture.PictureTextReader")
    }.getOrNull()
    private var native: Any? = null
    private var pending: MethodChannel.Result? = null
    @Volatile private var epoch = 0L
    private var busy = false
    private var resumed = false
    @Volatile private var closed = false
    private var channel: MethodChannel? = null

    private fun allowed(requireFocus: Boolean = true): Boolean {
        val activity = screen ?: return false
        val km = context.getSystemService(KeyguardManager::class.java) ?: return false
        return !closed && resumed && !activity.isFinishing && !activity.isDestroyed &&
            (!requireFocus || activity.hasWindowFocus()) && !km.isDeviceLocked && !km.isKeyguardLocked
    }

    /** Work that needs no screen (folder reads, OCR, page turns, saves): Haley must exist and the
     * phone must be unlocked, but she need not be in front. Pickers and the camera stay foreground. */
    private fun allowedHeadless(): Boolean {
        val km = context.getSystemService(KeyguardManager::class.java) ?: return false
        return !closed && screen?.isFinishing != true && screen?.isDestroyed != true &&
            !km.isDeviceLocked && !km.isKeyguardLocked
    }

    private fun status(code: String) = mapOf("status" to code)

    fun register(messenger: BinaryMessenger) {
        channel = MethodChannel(messenger, "haley/document")
        channel?.setMethodCallHandler { call, result ->
            when (call.method) {
                "available" -> result.success(feature != null && !closed)
                "reset" -> {
                    invalidate()
                    result.success(null)
                }
                "camera" -> start(result, "newCamera")
                "pick" -> start(result, "newPicker")
                "openFromFolder" -> {
                    val name = call.argument<String>("name")
                    val openKey = call.argument<String>("openKey")
                    if (name == null || name.length !in 1..(if (openKey == null) 160 else 400)) result.success(status("NOT_DOCUMENT"))
                    else openFromFolder(name, openKey, result)
                }
                "openShared" -> openShared(call.argument<String>("id") ?: "", result)
                "exportFile" -> {
                    val bytes = call.argument<ByteArray>("bytes")
                    val name = call.argument<String>("name")
                    val format = call.argument<String>("format")
                    if (bytes == null || bytes.size !in 1..MAX_CHART_PNG || name == null ||
                        name.length !in 1..120 || format !in EXPORT_TYPES) {
                        result.success(status("INVALID_EXPORT"))
                    } else if (format == "png" || call.hasArgument("expectTree") ||
                        call.hasArgument("expectGeneration")) {
                        val tree = call.argument<String>("expectTree")
                        val epoch = (call.argument<Any>("expectGeneration") as? Number)?.toLong()
                        if (tree == null || tree.length !in 1..4096 || epoch == null || epoch < 0) {
                            result.success(status("FOLDER_CHANGED"))
                        } else exportFile(bytes, name, format!!, result,
                            HaleyGeneratedImages.FolderSnapshot(tree, epoch))
                    } else exportFile(bytes, name, format!!, result)
                }
                "page" -> {
                    val index = call.argument<Int>("page")
                    val id = call.argument<String>("captureId")
                    val hash = call.argument<String>("sha256")
                    if (index == null || index < 0) result.success(status("BAD_PAGE"))
                    else if (id == null || id.length !in 1..80 || hash == null ||
                        !hash.matches(Regex("[a-f0-9]{64}"))) result.success(status("STALE_CAPTURE"))
                    else page(index, id, hash, result)
                }
                "read", "current", "originalPdfSize" -> {
                    val id = call.argument<String>("captureId")
                    val hash = call.argument<String>("sha256")
                    if (id == null || id.length !in 1..80 || hash == null ||
                        !hash.matches(Regex("[a-f0-9]{64}"))) {
                        result.success(status("INVALID_CAPTURE"))
                    } else {
                        inspect(call.method, id, hash, result)
                    }
                }
                "findText" -> {
                    val id = call.argument<String>("captureId")
                    val hash = call.argument<String>("sha256")
                    val query = call.argument<String>("query")
                    val first = call.argument<Int>("first")
                    val last = call.argument<Int>("last")
                    if (id == null || id.length !in 1..80 || hash == null ||
                        !hash.matches(Regex("[a-f0-9]{64}")) || query == null ||
                        query.length !in 1..96 || first == null || last == null ||
                        first < 1 || last < first || last > 500) {
                        result.success(status("BAD_RANGE"))
                    } else {
                        findText(id, hash, query, first, last, result)
                    }
                }
                "readPictureText" -> {
                    val bytes = call.argument<ByteArray>("bytes")
                    if (bytes == null || bytes.size !in 1..MAX_CHART_PNG) {
                        result.success(status("TOO_LARGE"))
                    } else readPictureText(bytes, result)
                }
                "readForNarration" -> {
                    val id = call.argument<String>("captureId")
                    val hash = call.argument<String>("sha256")
                    val ticket = call.argument<Number>("request")?.toLong()
                    val first = call.argument<Int>("first")
                    val last = call.argument<Int>("last")
                    if (id == null || id.length !in 1..80 || hash == null ||
                        !hash.matches(Regex("[a-f0-9]{64}")) || ticket == null || ticket <= 0 ||
                        first == null || last == null || first < 1 || last < first || last > 500) {
                        result.success(status("BAD_RANGE"))
                    } else {
                        readForNarration(id, hash, ticket, first, last, result)
                    }
                }
                "printOriginal" -> {
                    val id = call.argument<String>("captureId")
                    val hash = call.argument<String>("sha256")
                    if (id == null || id.length !in 1..80 || hash == null ||
                        !hash.matches(Regex("[a-f0-9]{64}"))) {
                        result.success(status("STALE_CAPTURE"))
                    } else {
                        printOriginal(id, hash, result)
                    }
                }
                "reviewChart" -> {
                    val id = call.argument<String>("captureId")
                    val sourceSha = call.argument<String>("sha256")
                    val recipient = call.argument<String>("recipient")
                    val png = call.argument<ByteArray>("png")
                    val pngSha = call.argument<String>("pngSha256")
                    if (id == null || id.length !in 1..80 ||
                        sourceSha == null || !sourceSha.matches(Regex("[a-f0-9]{64}")) ||
                        recipient == null || recipient.length !in 1..254 ||
                        png == null || png.size !in 45..MAX_CHART_PNG ||
                        pngSha == null || !pngSha.matches(Regex("[a-f0-9]{64}"))) {
                        result.success(status("INVALID_DRAFT"))
                    } else {
                        reviewDraft(id, sourceSha, recipient, result, png, pngSha)
                    }
                }
                "reviewOriginal" -> {
                    val id = call.argument<String>("captureId")
                    val hash = call.argument<String>("sha256")
                    val recipient = call.argument<String>("recipient")
                    if (id == null || id.length !in 1..80 || hash == null ||
                        !hash.matches(Regex("[a-f0-9]{64}")) || recipient == null ||
                        recipient.length !in 1..254) {
                        result.success(status("INVALID_DRAFT"))
                    } else {
                        reviewDraft(id, hash, recipient, result)
                    }
                }
                else -> result.notImplemented()
            }
        }
    }

    private fun locked(): Boolean {
        val km = context.getSystemService(KeyguardManager::class.java) ?: return true
        return km.isDeviceLocked || km.isKeyguardLocked
    }

    private fun readPictureText(bytes: ByteArray, result: MethodChannel.Result) {
        if (locked()) { result.success(status("LOCKED")); return }
        val cls = pictureReader
        if (cls == null) { result.success(status("UNAVAILABLE")); return }
        if (!allowedHeadless() || busy || pending != null) {
            result.success(status("NOT_READY")); return
        }
        val expected = epoch
        busy = true
        worker.execute {
            val cancel = BooleanSupplier { closed || expected != epoch || locked() }
            val value = runCatching {
                cls.getMethod("readPictureText", Context::class.java, ByteArray::class.java, BooleanSupplier::class.java)
                    .invoke(null, context, bytes, cancel)
            }.getOrNull() ?: status("READ_FAILED")
            main.post {
                busy = false
                result.success(when {
                    locked() -> status("LOCKED")
                    expected == epoch && allowedHeadless() -> value
                    else -> status("CANCELLED")
                })
            }
        }
    }

    private fun page(index: Int, id: String, hash: String, result: MethodChannel.Result) {
        if (locked()) {
            result.success(status("LOCKED")); return
        }
        val instance = native
        if (!allowedHeadless() || busy || pending != null || instance == null) {
            result.success(status("NOT_READY")); return
        }
        val expected = epoch
        busy = true
        worker.execute {
            val value = runCatching {
                feature!!.getMethod("page", Int::class.javaPrimitiveType, String::class.java,
                    String::class.java, BooleanSupplier::class.java)
                    .invoke(instance, index, id, hash, BooleanSupplier { closed || expected != epoch || locked() })
            }.getOrNull() ?: status("READ_FAILED")
            main.post {
                busy = false
                result.success(when {
                    locked() -> status("LOCKED")
                    expected == epoch && allowedHeadless() -> value
                    else -> status("CANCELLED")
                })
            }
        }
    }

    /** Opens one document by its exact name in the approved folder; never a caller-supplied URI. */
    private fun openFromFolder(name: String, openKey: String?, result: MethodChannel.Result) {
        val cls = feature
        if (cls == null) { result.success(status("UNAVAILABLE")); return }
        if (!allowedHeadless() || pending != null || busy) { result.success(status("NOT_READY")); return }
        val instance = try {
            invalidate()
            cls.getConstructor(Context::class.java).newInstance(context)
        } catch (_: ReflectiveOperationException) {
            result.success(status("UNAVAILABLE")); return
        }
        native = instance
        val expected = epoch
        busy = true
        worker.execute {
            var selectedTree: Uri? = null
            var selection: HaleyFolderAccess.ReadSelection? = null
            val outcome = runCatching {
                val tree = approvedTree() ?: return@runCatching status("FOLDER_REQUIRED")
                selectedTree = tree
                val exact = if (openKey == null) null else {
                    folderAccess?.resolveReadableSelection(name, openKey)
                        ?: return@runCatching status("REVOKED")
                }
                selection = exact
                val doc = if (exact != null) {
                    if (context.contentResolver.getType(exact.uri) !in DOCUMENT_TYPES) return@runCatching status("NOT_DOCUMENT")
                    exact.uri
                } else {
                    val docs = matchingChildren(tree, name)
                    if (docs.size > 1) return@runCatching status("AMBIGUOUS_DOCUMENT")
                    docs.singleOrNull() ?: return@runCatching status("NOT_DOCUMENT")
                }
                val noLongerAllowed = BooleanSupplier {
                    closed || expected != epoch || locked() || approvedTree() != tree ||
                        (exact != null && folderAccess?.stillReadable(exact) != true)
                }
                if (noLongerAllowed.getAsBoolean()) return@runCatching status("CANCELLED")
                cls.getMethod("openApproved", Uri::class.java, BooleanSupplier::class.java)
                    .invoke(instance, doc, noLongerAllowed)
            }.getOrNull() ?: status("READ_FAILED")
            main.post {
                busy = false
                val stillGranted = (selectedTree?.let { approvedTree() == it } ?: true) &&
                    (selection?.let { folderAccess?.stillReadable(it) == true } ?: true)
                result.success(if (expected == epoch && allowedHeadless() && stillGranted) outcome else status("CANCELLED"))
            }
        }
    }

    /** Opens a file the owner shared to Haley (share inbox id, never a path), through Haley's own
     * FileProvider so the reader sees a normal content address with its name and type. */
    private fun openShared(id: String, result: MethodChannel.Result) {
        val cls = feature
        if (cls == null) { result.success(status("UNAVAILABLE")); return }
        if (!allowedHeadless() || pending != null || busy) { result.success(status("NOT_READY")); return }
        val file = HaleyShareFiles.file(context, id)
        if (file == null) { result.success(status("NOT_DOCUMENT")); return }
        val uri = runCatching {
            androidx.core.content.FileProvider.getUriForFile(context, context.packageName + ".fileprovider", file)
        }.getOrNull()
        if (uri == null) { result.success(status("READ_FAILED")); return }
        val instance = try {
            invalidate()
            cls.getConstructor(Context::class.java).newInstance(context)
        } catch (_: ReflectiveOperationException) {
            result.success(status("UNAVAILABLE")); return
        }
        native = instance
        val expected = epoch
        busy = true
        worker.execute {
            val outcome = runCatching {
                val stop = BooleanSupplier { closed || expected != epoch || locked() }
                if (stop.getAsBoolean()) return@runCatching status("CANCELLED")
                cls.getMethod("openApproved", Uri::class.java, BooleanSupplier::class.java).invoke(instance, uri, stop)
            }.getOrNull() ?: status("READ_FAILED")
            main.post {
                busy = false
                result.success(if (expected == epoch && allowedHeadless()) outcome else status("CANCELLED"))
            }
        }
    }

    private fun matchingChildren(tree: Uri, name: String): Set<Uri> {
        val children = DocumentsContract.buildChildDocumentsUriUsingTree(
            tree, DocumentsContract.getTreeDocumentId(tree))
        val cols = arrayOf(DocumentsContract.Document.COLUMN_DOCUMENT_ID,
            DocumentsContract.Document.COLUMN_DISPLAY_NAME, DocumentsContract.Document.COLUMN_MIME_TYPE)
        val matches = linkedSetOf<Uri>()
        context.contentResolver.query(children, cols, null, null, null)?.use { c ->
            while (matches.size < 2 && c.moveToNext()) {
                if (c.getString(1) == name && c.getString(2) in DOCUMENT_TYPES) {
                    matches.add(DocumentsContract.buildDocumentUriUsingTree(tree, c.getString(0)))
                }
            }
        }
        return matches
    }

    /** Writes a reviewed output (chart picture, edited table or text) to the approved folder
     * through the existing export writer: unique name, never overwrites, read back and verified. */
    private fun exportFile(bytes: ByteArray, name: String, format: String, result: MethodChannel.Result,
                           reviewedFolder: HaleyGeneratedImages.FolderSnapshot? = null) {
        if (!allowedHeadless() || busy) { result.success(status("NOT_READY")); return }
        val expected = epoch
        busy = true
        worker.execute {
            val outcome = runCatching {
                val folder = exportFolder() ?: return@runCatching status("FOLDER_REQUIRED")
                if (reviewedFolder != null && folder != reviewedFolder) {
                    return@runCatching status("FOLDER_CHANGED")
                }
                // A PDF arrives as reviewed UTF-8 text and is laid out here.
                val payload = if (format == "pdf") HaleyTextPdf.make(bytes) ?: return@runCatching status("NOT_TEXT") else bytes
                val sha = SafExportWriter.sha256(payload)
                val writer = SafExportWriter(
                    { handle ->
                        if (handle == CHART_FOLDER && exportFolder() == folder)
                            SafExportWriter.TreeGrant(folder.tree(), true, true) else null
                    },
                    { id -> if (id == "output") SafExportWriter.Artifact("output", sha, EXPORT_TYPES[format], payload) else null },
                    AndroidSafStore(context),
                    AndroidSafStore.device(context) { closed || expected != epoch },
                )
                val receipt = writer.export(SafExportWriter.Request(
                    CHART_FOLDER, "output", sha, sha, format, SafExportWriter.cleanName(name)))
                // The name it really got: another number when the one asked for was taken.
                status(receipt.status.name) + (receipt.receipt["displayName"]?.let { mapOf("name" to it.toString()) } ?: emptyMap())
            }.getOrNull() ?: status("WRITE_FAILED")
            main.post {
                busy = false
                result.success(outcome)
            }
        }
    }

    private fun start(result: MethodChannel.Result, opener: String) {
        val cls = feature
        if (cls == null) { result.success(status("UNAVAILABLE")); return }
        if (!allowed() || pending != null || busy) { result.success(status("NOT_READY")); return }
        try {
            invalidate()
            val instance = cls.getConstructor(Context::class.java).newInstance(context)
            native = instance
            val intent = cls.getMethod(opener).invoke(instance) as Intent
            pending = result
            screen!!.startActivityForResult(intent, REQUEST)
        } catch (_: ReflectiveOperationException) {
            invalidate(false)
            result.success(status("UNAVAILABLE"))
        } catch (_: RuntimeException) {
            invalidate(false)
            result.success(status("UNAVAILABLE"))
        }
    }

    fun finish(code: Int, data: Intent?) {
        val result = pending ?: return
        pending = null
        val instance = native
        val km = context.getSystemService(KeyguardManager::class.java)
        if (closed || instance == null || km == null || km.isDeviceLocked || km.isKeyguardLocked) {
            invalidate()
            result.success(status("CANCELLED"))
            return
        }
        val picking = runCatching { feature!!.getMethod("picking").invoke(instance) as Boolean }.getOrDefault(false)
        if (!picking) {
            val outcome = runCatching {
                feature!!.getMethod("accept", Int::class.javaPrimitiveType, Intent::class.java)
                    .invoke(instance, code, data)
            }.getOrNull() ?: status("CANCELLED").also { invalidate() }
            result.success(outcome)
            return
        }
        // Picked file: decode or render on the worker, never on the UI thread.
        val expected = epoch
        busy = true
        worker.execute {
            val outcome = runCatching {
                feature!!.getMethod(
                    "accept", Int::class.javaPrimitiveType, Intent::class.java, BooleanSupplier::class.java
                ).invoke(instance, code, data, BooleanSupplier { locked() })
            }.getOrNull() ?: status("READ_FAILED")
            main.post {
                busy = false
                result.success(if (expected == epoch && !closed) outcome else status("CANCELLED"))
            }
        }
    }

    private fun inspect(method: String, id: String, hash: String, result: MethodChannel.Result) {
        val instance = native
        if (!allowedHeadless() || busy || pending != null || instance == null) {
            result.success(status("NOT_READY")); return
        }
        val expected = epoch
        busy = true
        worker.execute {
            val value = runCatching {
                feature!!.getMethod(method, String::class.java, String::class.java)
                    .invoke(instance, id, hash)
            }.getOrNull() ?: status("LOCAL_READ_FAILED")
            main.post {
                busy = false
                result.success(if (expected == epoch && allowedHeadless()) value else status("CANCELLED"))
            }
        }
    }

    private fun findText(id: String, hash: String, query: String, first: Int, last: Int, result: MethodChannel.Result) {
        val instance = native
        if (locked()) {
            result.success(status("LOCKED")); return
        }
        if (!allowedHeadless() || busy || pending != null || instance == null) {
            result.success(status("NOT_READY")); return
        }
        val expected = epoch
        busy = true
        worker.execute {
            val active = BooleanSupplier { expected == epoch && allowedHeadless() }
            val value = runCatching {
                feature!!.getMethod("findText", String::class.java, String::class.java, String::class.java,
                    Int::class.javaPrimitiveType, Int::class.javaPrimitiveType, BooleanSupplier::class.java)
                    .invoke(instance, id, hash, query, first, last, active)
            }.getOrNull() ?: status("READ_FAILED")
            main.post {
                busy = false
                result.success(when {
                    locked() -> status("LOCKED")
                    active.asBoolean -> value
                    else -> status("CANCELLED")
                })
            }
        }
    }

    private fun readForNarration(id: String, hash: String, ticket: Long, first: Int, last: Int,
                                 result: MethodChannel.Result) {
        val instance = native
        if (locked()) { result.success(status("LOCKED")); return }
        if (!allowedHeadless() || busy || pending != null || instance == null) {
            result.success(status("NOT_READY")); return
        }
        val expected = epoch
        val active = BooleanSupplier {
            expected == epoch && !closed && allowedHeadless() && !locked() &&
                com.local.haley.agent.reader.HaleyReaderChannel.isSelectedRead(ticket)
        }
        if (!active.asBoolean) { result.success(status("CANCELLED")); return }
        busy = true
        worker.execute {
            val value = runCatching {
                feature!!.getMethod("readForNarration", String::class.java, String::class.java,
                    Int::class.javaPrimitiveType, Int::class.javaPrimitiveType, BooleanSupplier::class.java)
                    .invoke(instance, id, hash, first, last, active)
            }.getOrNull() ?: status("READ_FAILED")
            val current = BooleanSupplier {
                active.asBoolean && runCatching {
                    feature!!.getMethod("ownsNarration", String::class.java, String::class.java)
                        .invoke(instance, id, hash) == true
                }.getOrDefault(false)
            }
            main.post {
                busy = false
                result.success(when {
                    locked() -> status("LOCKED")
                    !current.asBoolean -> status("CANCELLED")
                    (value as? Map<*, *>)?.get("status") != "OK" -> value
                    com.local.haley.agent.reader.HaleyReaderChannel.bindSelectedRead(ticket, current) -> value
                    else -> status("CANCELLED")
                })
            }
        }
    }

    private fun printOriginal(id: String, hash: String, result: MethodChannel.Result) {
        val instance = native
        if (locked()) {
            result.success(status("LOCKED")); return
        }
        if (!allowedHeadless() || busy || pending != null || instance == null) {
            result.success(status("NOT_READY")); return
        }
        val expected = epoch
        busy = true
        val active = BooleanSupplier { expected == epoch && allowedHeadless() }
        val callback = Consumer<Map<String, Any>> { prepared ->
            val file = prepared["file"] as? File
            val title = prepared["title"] as? String
            val current = prepared["current"] as? BooleanSupplier
            if (file == null || title == null || current == null) {
                busy = false
                file?.delete()
                result.success(status(if (locked()) "LOCKED" else "STALE_CAPTURE"))
            } else {
                HaleyNearby.printCapture(context, file, title, current) { response ->
                    busy = false
                    result.success(status(response))
                }
            }
        }
        try {
            feature!!.getMethod("stageOriginalForPrint", String::class.java, String::class.java,
                Executor::class.java, BooleanSupplier::class.java, Consumer::class.java
            ).invoke(instance, id, hash, worker, active, callback)
        } catch (_: ReflectiveOperationException) {
            busy = false
            result.success(status("UNAVAILABLE"))
        }
    }

    private fun reviewDraft(id: String, hash: String, address: String, result: MethodChannel.Result,
                            png: ByteArray? = null, pngSha: String? = null) {
        val instance = native
        if (!allowed() || busy || pending != null || instance == null) {
            result.success(status("NOT_READY")); return
        }
        val expected = epoch
        busy = true
        val active = BooleanSupplier { expected == epoch && allowed() }
        val callback = Consumer<Map<String, Any>> { response ->
            busy = false
            result.success(response)
        }
        try {
            if (png == null) {
                feature!!.getMethod(
                    "reviewOriginal", Activity::class.java, String::class.java, String::class.java,
                    String::class.java, Executor::class.java, BooleanSupplier::class.java, Consumer::class.java
                ).invoke(instance, screen, id, hash, address, worker, active, callback)
            } else {
                feature!!.getMethod(
                    "reviewChart", Activity::class.java, String::class.java, String::class.java,
                    String::class.java, ByteArray::class.java, String::class.java,
                    Executor::class.java, BooleanSupplier::class.java, Consumer::class.java
                ).invoke(instance, screen, id, hash, address, png, pngSha, worker, active, callback)
            }
        } catch (_: ReflectiveOperationException) {
            busy = false
            result.success(status("UNAVAILABLE"))
        }
    }


    fun setResumed(active: Boolean) {
        resumed = active
        // The deliberate camera handoff is the only moment the parent may pause
        // while retaining its document ticket. The camera separately enforces lock.
        if (!active && pending == null) invalidate()
    }

    private fun invalidate(reply: Boolean = true) {
        epoch++
        val old = pending
        pending = null
        if (reply) old?.success(status("CANCELLED"))
        val instance = native
        native = null
        if (instance != null) runCatching { feature?.getMethod("clear")?.invoke(instance) }
    }

    fun close() {
        if (closed) return
        closed = true
        invalidate()
        channel?.setMethodCallHandler(null)
        channel = null
        worker.shutdown()
    }
}
