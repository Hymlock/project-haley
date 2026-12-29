package com.privateagent.private_agent

import android.app.Activity
import android.app.KeyguardManager
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Handler
import android.os.Looper
import android.provider.DocumentsContract
import com.local.haley.agent.HaleyGeneratedImages
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.util.concurrent.Executors

/**
 * Opens a user-controlled Android folder picker; never accepts a model-supplied URI.
 * The screen passes its Activity; the headless engine passes only the application Context
 * (no picker there: choosing a folder answers false and stays a screen step).
 */
internal class HaleyFolderAccess(private val context: Context, private val activity: Activity?) {
    constructor(activity: Activity) : this(activity, activity)

    companion object {
        const val REQUEST = 0x4821
        private const val READ = Intent.FLAG_GRANT_READ_URI_PERMISSION
        private const val WRITE = Intent.FLAG_GRANT_WRITE_URI_PERMISSION

        /** One lock per approved tree for the whole process: Haley's screen and the headless
         *  engine each have their own HaleyFolderAccess, and their writes to one folder take
         *  turns (a name check and the create that follows it are never interleaved). */
        private val treeLocks = java.util.concurrent.ConcurrentHashMap<String, Any>()
        fun lockFor(tree: Uri): Any = treeLocks.getOrPut(tree.toString()) { Any() }

        /** The grant generation, shared by every engine in the process: choosing or revoking
         *  the folder in either one changes it, so a write read back under an older grant is
         *  refused even if the folder's uri is the same again. */
        @Volatile private var folderEpoch = 0L
        internal fun matchesWriteGeneration(expected: Long): Boolean = folderEpoch == expected
    }

    private val prefs = context.getSharedPreferences("haley-folder-access", Context.MODE_PRIVATE)
    private val resolver = context.contentResolver
    private val main = Handler(Looper.getMainLooper())
    private var pending: MethodChannel.Result? = null
    private var listing: MethodChannel.Result? = null
    @Volatile private var previewRequest: String? = null

    private val thread = Executors.newSingleThreadExecutor()

    fun register(messenger: BinaryMessenger) {
        val handler = MethodChannel.MethodCallHandler { call, result ->
            when (call.method) {
                // The approved folder a read-back names, so the commit can insist on that same one.
                "currentTree" -> result.success(when {
                    !unlocked() -> mapOf("status" to "LOCKED")
                    else -> writableTree()?.let { mapOf("status" to "OK", "tree" to it.toString(), "generation" to folderEpoch) }
                        ?: mapOf("status" to "FOLDER_REQUIRED")
                })
                "hasReadAccess" -> result.success(current()?.let { uri ->
                    resolver.persistedUriPermissions.any { it.uri == uri && it.isReadPermission }
                } ?: false)
                "chooseFolder" -> choose(result)
                "hasImageExportFolder" -> result.success(currentImageExportFolder() != null)
                "listSelectedFolder" -> listFolder(result)
                "selectedPreview" -> selectedPreview(call.argument<String>("path"), call.argument<String>("openKey"), call.argument<String>("request"), result)
                "selectedPreviewCancel" -> {
                    if (previewRequest == call.argument<String>("request")) previewRequest = null
                    result.success(null)
                }
                "selectedPreviewValid" -> result.success(runCatching { previewUnlocked() && previewRequest != null &&
                    call.argument<String>("request") == previewRequest &&
                    (call.argument<Any>("generation") as? Number)?.toLong() == folderEpoch &&
                    (call.argument<Any>("epoch") as? Number)?.toLong() == HaleyFiles.selectedPreviewEpoch && currentReadableTree() != null }.getOrDefault(false))
                "revokeSelectedFolder" -> revokeFolder(result)
                // Approved-folder operations (paths are exact names joined by "/"). The Dart side
                // read the operation back to the owner and holds it until their own yes.
                "listTree" -> listTree(call.argument<String>("folder"), result)
                "applyBatchStep" -> applyBatchStep(call, result)
                "renamePath" -> write(result) { renamePath(it, call.argument<String>("path"), call.argument<String>("to")) }
                "copyPath" -> write(result) { transfer(it, call.argument<String>("path"), call.argument<String>("toFolder"), move = false) }
                "movePath" -> write(result) { transfer(it, call.argument<String>("path"), call.argument<String>("toFolder"), move = true) }
                "createFolder" -> write(result) { createFolder(it, call.argument<String>("folder"), call.argument<String>("name")) }
                "createFile" -> writeWith(result, call.argument<String>("expectTree"),
                    (call.argument<Any>("expectGeneration") as? Number)?.toLong()) { tree, extra, admitted ->
                    createFile(tree, call.argument<String>("folder"), call.argument<String>("name"),
                        call.argument<String>("mime"),
                        // A PDF arrives as the text that was read back, and is laid out here.
                        call.argument<ByteArray>("bytes")?.let { if (call.argument<Boolean>("pdfFromText") == true) HaleyTextPdf.make(it) else it },
                        extra, admitted)
                }
                else -> result.notImplemented()
            }
        }
        MethodChannel(messenger, "com.local.haley/folder_access").setMethodCallHandler(handler)
        HaleyFiles.register(context,messenger,handler,HaleyCodeGit.handler,HaleyShareFiles.handler(context.applicationContext))
    }

    /** Exact current owner-selected tree; only when Android still grants both. */
    fun currentImageExportFolder(): HaleyGeneratedImages.FolderSnapshot? {
        val epoch = folderEpoch
        val uri = current() ?: return null
        if (!unlocked() || !resolver.persistedUriPermissions.any {
                it.uri == uri && it.isReadPermission && it.isWritePermission
            } || epoch != folderEpoch || current() != uri) return null
        return HaleyGeneratedImages.FolderSnapshot(uri.toString(), epoch)
    }

    /** The owner-approved tree for reading, only while unlocked and still granted. */
    fun currentReadableTree(): Uri? = current()?.takeIf { unlocked() && canRead(it) }

    private fun current(): Uri? = prefs.getString("approvedTree", null)?.let(Uri::parse)

    private fun unlocked(): Boolean =
        context.getSystemService(KeyguardManager::class.java)?.isDeviceLocked == false

    private fun choose(result: MethodChannel.Result) {
        val activity = activity
        if (activity == null || !unlocked() || pending != null) {
            result.success(false)
            return
        }
        pending = result
        try {
            val picker = Intent(Intent.ACTION_OPEN_DOCUMENT_TREE).addFlags(
                READ or WRITE or Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION or
                    Intent.FLAG_GRANT_PREFIX_URI_PERMISSION
            )
            activity.startActivityForResult(picker, REQUEST)
        } catch (_: RuntimeException) {
            pending = null
            result.success(false)
        }
    }

    fun finish(resultCode: Int, data: Intent?) {
        val result = pending ?: return
        pending = null
        val uri = data?.data
        if (resultCode != Activity.RESULT_OK || !unlocked() || uri == null ||
            uri.scheme != "content" || !DocumentsContract.isTreeUri(uri)) {
            result.success(false)
            return
        }
        val granted = data.flags and (READ or WRITE)
        if (granted and READ == 0) {
            result.success(false)
            return
        }
        val prior = current()
        val hadGrant = resolver.persistedUriPermissions.any { it.uri == uri }
        try {
            resolver.takePersistableUriPermission(uri, granted)
            if (!prefs.edit().putString("approvedTree", uri.toString()).commit()) {
                if (!hadGrant) release(uri)
                result.success(false)
                return
            }
        } catch (_: SecurityException) {
            result.success(false)
            return
        }
        folderEpoch++
        HaleyFiles.invalidateSelectedPreview()
        if (prior != null && prior != uri) release(prior)
        result.success(true)
    }

    private fun revokeFolder(result: MethodChannel.Result) {
        if (!unlocked() || pending != null) {
            result.success(false)
            return
        }
        val uri = current()
        if (uri == null) {
            result.success(true)
            return
        }
        folderEpoch++
        HaleyFiles.invalidateSelectedPreview()
        listing?.error("REVOKED", "Folder access was removed.", null)
        listing = null
        release(uri)
        if (resolver.persistedUriPermissions.any { it.uri == uri }) {
            result.success(false)
            return
        }
        result.success(prefs.edit().remove("approvedTree").commit())
    }

    /** Rows one folder listing returns before it says there are more. */
    private val LIST_MAX = 5000

    private fun listFolder(result: MethodChannel.Result) {
        if (!unlocked()) {
            result.error("LOCKED", "Unlock the phone to list folder contents.", null)
            return
        }
        val uri = current()
        if (uri == null || !canRead(uri)) {
            result.error("FOLDER_REQUIRED", "Choose a folder in Haley Permissions.", null)
            return
        }
        if (listing != null) {
            result.error("BUSY", "Haley is still checking the folder.", null)
            return
        }
        val epoch = folderEpoch
        listing = result
        thread.execute {
            val rows = mutableListOf<Map<String, Any>>()
            var more = false
            var failure: String? = null
            try {
                val children = DocumentsContract.buildChildDocumentsUriUsingTree(
                    uri, DocumentsContract.getTreeDocumentId(uri)
                )
                val columns = arrayOf(DocumentsContract.Document.COLUMN_DISPLAY_NAME,
                    DocumentsContract.Document.COLUMN_MIME_TYPE,
                    DocumentsContract.Document.COLUMN_DOCUMENT_ID,
                    DocumentsContract.Document.COLUMN_SIZE,
                    DocumentsContract.Document.COLUMN_LAST_MODIFIED)
                resolver.query(children, columns, null, null, null)?.use { cursor ->
                    while (cursor.moveToNext()) {
                        // The whole folder, so a name said is looked up in all of it (it stopped at 20,
                        // and a saved file past the 20th "was not there", Dec 29). Past the safety cap, "more".
                        if (rows.size == LIST_MAX) { more = true; break }
                        val name = cursor.getString(0)
                        if (name.isNullOrEmpty()) continue
                        val directory = cursor.getString(1) == DocumentsContract.Document.MIME_TYPE_DIR
                        val id = cursor.getString(2)
                        val row = mutableMapOf<String, Any>("name" to name, "directory" to directory)
                        if (!directory && name.length <= 160 && segments(name)?.singleOrNull() == name &&
                            !id.isNullOrEmpty()) {
                            row["openKey"] = readKey(uri, epoch, name, id)
                            val doc = Doc(id, name, false, if (cursor.isNull(3)) 0L else cursor.getLong(3),
                                if (cursor.isNull(4)) 0L else cursor.getLong(4))
                            row["writeKey"] = batchKey(uri, epoch, name, doc)
                        }
                        rows.add(row)
                    }
                } ?: run { failure = "NOT_AVAILABLE" }
            } catch (_: SecurityException) {
                failure = "REVOKED"
            } catch (_: RuntimeException) {
                failure = "NOT_AVAILABLE"
            }
            main.post {
                if (listing !== result) return@post
                listing = null
                when {
                    !unlocked() -> result.error("LOCKED", "Phone was locked before the folder returned.", null)
                    folderEpoch != epoch || current() != uri || !canRead(uri) ->
                        result.error("REVOKED", "That folder access changed before the list returned.", null)
                    failure != null -> result.error(failure!!, "Could not read the chosen folder.", null)
                    else -> result.success(mapOf("items" to rows, "more" to more,
                        "receiptTree" to uri.toString(), "receiptGeneration" to epoch,
                        "receiptWritable" to (writableTree() == uri)))
                }
            }
        }
    }

    // ------------------------------------------------------------ folder operations

    private data class Doc(val id: String, val name: String, val dir: Boolean, val size: Long, val modified: Long)

    private val badName = Regex("[\u0000-\u001f/\\\\:*?\"<>|\u202a-\u202e\u2066-\u2069]")

    private fun goodName(name: String?): String? =
        name?.trim()?.takeIf { it.length in 1..120 && !badName.containsMatchIn(it) && !it.startsWith(".") }

    private fun writableTree(): Uri? = current()?.takeIf { t ->
        unlocked() && resolver.persistedUriPermissions.any { it.uri == t && it.isReadPermission && it.isWritePermission }
    }

    /** [strict]: a folder the provider cannot list is an error, not an empty folder (the tree walk's count stays true). */
    private fun children(tree: Uri, parentId: String, strict: Boolean = false): List<Doc> {
        val uri = DocumentsContract.buildChildDocumentsUriUsingTree(tree, parentId)
        val columns = arrayOf(DocumentsContract.Document.COLUMN_DOCUMENT_ID,
            DocumentsContract.Document.COLUMN_DISPLAY_NAME, DocumentsContract.Document.COLUMN_MIME_TYPE,
            DocumentsContract.Document.COLUMN_SIZE, DocumentsContract.Document.COLUMN_LAST_MODIFIED)
        val out = mutableListOf<Doc>()
        resolver.query(uri, columns, null, null, null)?.use { c ->
            while (c.moveToNext()) {
                val name = c.getString(1) ?: continue
                out.add(Doc(c.getString(0), name, c.getString(2) == DocumentsContract.Document.MIME_TYPE_DIR,
                    if (c.isNull(3)) 0L else c.getLong(3), if (c.isNull(4)) 0L else c.getLong(4)))
            }
        } ?: if (strict) throw IllegalStateException("Could not list folder") else Unit
        return out
    }

    private fun segments(path: String?): List<String>? {
        val p = path?.trim()?.trim('/') ?: return emptyList()
        if (p.isEmpty()) return emptyList()
        val parts = p.split('/')
        return parts.takeIf { list -> list.none { it.isEmpty() || it == "." || it == ".." || it.length > 160 } }
    }

    /** The item at [path] ("" is the approved folder itself). Exact names only, never a guess. */
    private fun resolve(tree: Uri, path: String?): Doc? {
        val parts = segments(path) ?: return null
        var cur = Doc(DocumentsContract.getTreeDocumentId(tree), "", true, 0L, 0L)
        for (part in parts) {
            if (!cur.dir) return null
            cur = children(tree, cur.id).singleOrNull { it.name == part } ?: return null
        }
        return cur
    }

    /** Opaque UI selection from listTree, bound to the current tree, exact path and document ID.
     *  This is not a permission: every resolution still checks Android's persisted grant. */
    internal data class ReadSelection(val uri: Uri, val tree: Uri, val generation: Long)

    private fun readKey(tree: Uri, epoch: Long, path: String, id: String): String {
        val fields = listOf(tree.toString(), epoch.toString(), path, id)
        val bytes = fields.joinToString("") { "${it.length}:$it" }.toByteArray(Charsets.UTF_8)
        return com.local.haley.agent.export.SafExportWriter.sha256(bytes)
    }

    internal fun stillReadable(selection: ReadSelection): Boolean =
        folderEpoch == selection.generation && currentReadableTree() == selection.tree &&
            folderEpoch == selection.generation

    /** Exact component-by-component lookup. Never interpret a caller-supplied URI. */
    internal fun resolveReadableSelection(path: String, key: String): ReadSelection? {
        if (path.length !in 1..400 || segments(path)?.joinToString("/") != path ||
            !key.matches(Regex("[a-f0-9]{64}"))) return null
        val epoch = folderEpoch
        val tree = currentReadableTree() ?: return null
        val doc = resolve(tree, path)?.takeUnless { it.dir } ?: return null
        if (readKey(tree, epoch, path, doc.id) != key) return null
        return ReadSelection(docUri(tree, doc), tree, epoch).takeIf(::stillReadable)
    }

    // Only the one item the owner picked from a live approved-folder listing. Keep the
    // listing key/URI and both generations fenced through read, render and channel delivery.
    // This is a read-only local preview, never a staged copy or an online operation.
    private fun previewUnlocked(): Boolean {
        val guard = context.getSystemService(KeyguardManager::class.java) ?: return false
        val power = context.getSystemService(android.os.PowerManager::class.java) ?: return false
        return !guard.isDeviceLocked && !guard.isKeyguardLocked && power.isInteractive
    }

    private fun selectedPreview(path: String?, key: String?, request: String?, result: MethodChannel.Result) {
        if (!previewUnlocked() || path == null || key == null || request.isNullOrEmpty() || request.length > 80) { result.success(null); return }
        previewRequest = request
        val epoch = HaleyFiles.selectedPreviewEpoch
        thread.execute {
            var selected: ReadSelection? = null
            var reply: Map<String, Any>? = null
            try {
                if (previewRequest == request && HaleyFiles.selectedPreviewEpoch == epoch)
                    selected = resolveReadableSelection(path, key)
                val exact = selected
                if (exact != null) {
                    val allowed = java.util.function.BooleanSupplier {
                        previewUnlocked() && previewRequest == request && HaleyFiles.selectedPreviewEpoch == epoch && stillReadable(exact)
                    }
                    if (allowed.asBoolean) {
                        val preview = com.local.haley.agent.reader.HaleyCardDocumentPreview.from(
                            context.applicationContext, exact.uri, path.substringAfterLast('/'), 384, allowed)
                        val bitmap = preview.image()
                        val image = try {
                            bitmap?.let {
                                val out = java.io.ByteArrayOutputStream()
                                if (allowed.asBoolean && it.compress(android.graphics.Bitmap.CompressFormat.PNG, 100, out) &&
                                    out.size() <= 1024 * 1024) out.toByteArray() else null
                            }
                        } finally { bitmap?.recycle() }
                        val text = (if (preview.grid().isNotEmpty())
                            preview.grid().take(4).joinToString("\n") { row -> row.take(5).joinToString("  |  ") }
                        else preview.text()).lineSequence().take(6).joinToString("\n").take(600)
                        if (allowed.asBoolean && resolveReadableSelection(path, key) == exact) {
                            reply = buildMap {
                                put("generation", exact.generation); put("epoch", epoch)
                                if (image != null) put("image", image)
                                if (text.isNotBlank()) put("text", text)
                                if (image == null && text.isBlank()) put("notice", "Preview unavailable. Open the selected file to view it.")
                            }
                        }
                    }
                }
            } catch (_: Exception) { /* Do not echo a URI, file text or provider exception. */ }
            val exact = selected
            main.post {
                result.success(runCatching { reply?.takeIf { exact != null && previewUnlocked() && previewRequest == request &&
                    HaleyFiles.selectedPreviewEpoch == epoch && stillReadable(exact) } }.getOrNull())
            }
        }
    }

    private fun parentPath(path: String?): String = segments(path)?.dropLast(1)?.joinToString("/") ?: ""

    private fun docUri(tree: Uri, doc: Doc): Uri = DocumentsContract.buildDocumentUriUsingTree(tree, doc.id)

    private fun nameOf(uri: Uri): String? = try {
        resolver.query(uri, arrayOf(DocumentsContract.Document.COLUMN_DISPLAY_NAME), null, null, null)
            ?.use { c -> if (c.moveToFirst()) c.getString(0) else null }
    } catch (_: RuntimeException) { null }

    /** Runs one owner-confirmed write off the main thread; replies {"status": CODE}. */
    private fun write(result: MethodChannel.Result, work: (Uri) -> String) =
        writeWith(result) { tree, _, _ -> work(tree) }

    /** As [write]; [work] may add fields to the reply (createFile adds the new file's "uri"). */
    private fun writeWith(
        result: MethodChannel.Result,
        expectTree: String? = null,
        expectGeneration: Long? = null,
        work: (Uri, MutableMap<String, Any>, Long) -> String,
    ) {
        if (!unlocked()) { result.success(mapOf("status" to "LOCKED")); return }
        val tree = writableTree()
        if (tree == null) { result.success(mapOf("status" to "FOLDER_REQUIRED")); return }
        if ((expectTree != null && expectTree != tree.toString()) ||
            (expectGeneration != null && expectGeneration != folderEpoch)) {
            result.success(mapOf("status" to "FOLDER_CHANGED")); return
        }
        val epoch = folderEpoch
        thread.execute {
            val extra = mutableMapOf<String, Any>()
            val outcome = try {
                // Writes to one tree take turns across both engines; lock and grant are
                // checked again at the commit, inside that turn, not only when it was asked.
                synchronized(lockFor(tree)) {
                    when {
                        !unlocked() -> "LOCKED"
                        expectGeneration != null && expectGeneration != folderEpoch -> "FOLDER_CHANGED"
                        epoch != folderEpoch || current() != tree || writableTree() != tree -> "REVOKED"
                        else -> work(tree, extra, epoch)
                    }
                }
            } catch (_: SecurityException) {
                "REVOKED"
            } catch (_: UnsupportedOperationException) {
                "NOT_SUPPORTED"
            } catch (_: java.io.FileNotFoundException) {
                "NOT_FOUND"
            } catch (_: Exception) {
                "FAILED"
            }
            val reply: Map<String, Any> = if (outcome == "OK") extra + ("status" to outcome) else mapOf("status" to outcome)
            main.post { result.success(reply) }
        }
    }

    /** Every file and folder under [folder], sorted by path, with a real count (rows capped at LIST_MAX;
     *  "more" when rows were capped or a folder was too deep to walk, so nothing is called missing unseen). */
    private fun listTree(folder: String?, result: MethodChannel.Result) {
        if (!unlocked()) { result.error("LOCKED", "Unlock the phone to list folder contents.", null); return }
        val tree = current()
        if (tree == null || !canRead(tree)) {
            result.error("FOLDER_REQUIRED", "Choose a folder in Haley Permissions.", null); return
        }
        val epoch = folderEpoch
        thread.execute {
            val rows = mutableListOf<Map<String, Any>>()
            var total = 0
            var tooDeep = false
            var failure: String? = null
            try {
                val start = resolve(tree, folder)
                if (start == null || !start.dir) {
                    failure = "NOT_FOUND"
                } else {
                    val base = segments(folder)?.joinToString("/") ?: ""
                    fun walk(parent: Doc, prefix: String, depth: Int) {
                        for (d in children(tree, parent.id, strict = true).sortedBy { it.name.lowercase() }) {
                            if (d.name.startsWith(".")) continue
                            total++
                            val path = if (prefix.isEmpty()) d.name else "$prefix/${d.name}"
                            if (rows.size < LIST_MAX) {
                                val row = mutableMapOf<String, Any>("path" to path.take(400), "name" to d.name.take(160),
                                    "directory" to d.dir, "size" to d.size, "modified" to d.modified)
                                if (path.length <= 400 && segments(path)?.joinToString("/") == path) {
                                    if (!d.dir) row["openKey"] = readKey(tree, epoch, path, d.id)
                                    row["writeKey"] = batchKey(tree, epoch, path, d)
                                }
                                rows.add(row)
                            }
                            if (d.dir) { if (depth < 4) walk(d, path, depth + 1) else tooDeep = true }
                        }
                    }
                    walk(start, base, 1)
                }
            } catch (_: SecurityException) {
                failure = "REVOKED"
            } catch (_: RuntimeException) {
                failure = "NOT_AVAILABLE"
            }
            main.post {
                when {
                    !unlocked() -> result.error("LOCKED", "Phone was locked before the folder returned.", null)
                    folderEpoch != epoch || currentReadableTree() != tree -> result.error("REVOKED", "Folder access changed.", null)
                    failure != null -> result.error(failure, "Could not read that folder.", null)
                    else -> result.success(mapOf("items" to rows, "total" to total, "more" to (total > rows.size || tooDeep),
                        "receiptTree" to tree.toString(), "receiptGeneration" to epoch,
                        "receiptWritable" to (writableTree() == tree)))
                }
            }
        }
    }

    private fun batchKey(tree: Uri, epoch: Long, path: String, d: Doc): String {
        val id = if (d.dir) "dir:" + d.id else "file:" + d.size + ":" + d.modified + ":" + d.id
        return readKey(tree, epoch, path, id)
    }

    private fun applyBatchStep(call: io.flutter.plugin.common.MethodCall, result: MethodChannel.Result) {
        val treeName = call.argument<String>("expectTree")
        val epoch = (call.argument<Any>("expectGeneration") as? Number)?.toLong()
        if (treeName.isNullOrBlank() || epoch == null) {
            result.success(mapOf("status" to "STALE_SELECTION")); return
        }
        writeWith(result, treeName, epoch) { tree, extra, generation ->
            val action = call.argument<String>("op")
            val path = call.argument<String>("path")
            val destPath = call.argument<String>(if (action == "createFolder") "folder" else "toFolder")
            fun exact(candidate: String?, key: String?, directory: Boolean): Doc? {
                val p = candidate ?: return null
                if (p.isEmpty()) return null
                if (segments(p)?.joinToString("/") != p || key == null) return null
                val doc = resolve(tree, p)?.takeIf { it.dir == directory } ?: return null
                return doc.takeIf { batchKey(tree, generation, p, doc) == key }
            }
            val sourceDirectory = (action == "renamePath" || action == "deletePath") &&
                call.argument<Boolean>("sourceDirectory") == true
            val src = if (action == "createFolder") null
                else exact(path, call.argument("sourceKey"), sourceDirectory)
            val dest = if (action in setOf("createFolder", "movePath", "copyPath")) {
                if (destPath == "") resolve(tree, destPath)
                else exact(destPath, call.argument("destKey"), true)
            } else null
            fun grantLost(): String? = when {
                !unlocked() -> "LOCKED"
                generation != folderEpoch -> "FOLDER_CHANGED"
                writableTree() != tree -> "REVOKED"
                generation != folderEpoch -> "FOLDER_CHANGED"
                else -> null
            }
            when {
                action == "createFolder" && dest != null ->
                    createFolder(tree, destPath, call.argument("name"), dest) { made, folder ->
                        val newPath = if (destPath.isNullOrEmpty()) folder else "$destPath/$folder"
                        val id = DocumentsContract.getDocumentId(made)
                        extra["folderKey"] = readKey(tree, generation, newPath, "dir:" + id)
                    }
                src == null -> "STALE_SELECTION"
                action == "renamePath" -> renamePath(tree, path, call.argument("to"), src, ::grantLost)
                action == "deletePath" -> deleteReviewed(tree, src, ::grantLost)
                action in setOf("movePath", "copyPath") && dest != null ->
                    transfer(tree, path, destPath, action == "movePath", src, dest, ::grantLost)
                else -> "STALE_SELECTION"
            }
        }
    }

    private fun renamePath(tree: Uri, path: String?, to: String?, bound: Doc? = null, grantLost: () -> String? = { null }): String {
        val name = goodName(to) ?: return "BAD_NAME"
        val item = bound ?: resolve(tree, path) ?: return "NOT_FOUND"
        if (item.name == name) return "OK"
        val parent = resolve(tree, parentPath(path)) ?: return "NOT_FOUND"
        if (children(tree, parent.id).any { it.name == name }) return "NAME_TAKEN"
        grantLost()?.let { return it }
        return if (DocumentsContract.renameDocument(resolver, docUri(tree, item), name) == null) "FAILED" else "OK"
    }

    /** Copies or moves one file into another folder of the approved tree; never overwrites. */
    private fun transfer(tree: Uri, path: String?, toFolder: String?, move: Boolean, boundSource: Doc? = null, boundDest: Doc? = null, grantLost: () -> String? = { null }): String {
        val src = boundSource ?: resolve(tree, path) ?: return "NOT_FOUND"
        if (src.dir) return "IS_FOLDER"
        val dest = boundDest ?: resolve(tree, toFolder)
        if (dest == null || !dest.dir) return "FOLDER_NOT_FOUND"
        val parent = resolve(tree, parentPath(path)) ?: return "NOT_FOUND"
        if (parent.id == dest.id) return "SAME_FOLDER"
        if (children(tree, dest.id).any { it.name == src.name }) return "NAME_TAKEN"
        val srcUri = docUri(tree, src)
        val destUri = docUri(tree, dest)
        try {
            grantLost()?.let { return it }
            val done = if (move) DocumentsContract.moveDocument(resolver, srcUri, docUri(tree, parent), destUri)
                else DocumentsContract.copyDocument(resolver, srcUri, destUri)
            if (done != null) return "OK"
        } catch (e: SecurityException) {
            throw e
        } catch (_: RuntimeException) {
            // The provider has no native copy or move; fall back to a checked stream copy.
        }
        val mime = resolver.getType(srcUri) ?: "application/octet-stream"
        grantLost()?.let { return it }
        val made = DocumentsContract.createDocument(resolver, destUri, mime, src.name) ?: return "NOT_CREATED"
        if (nameOf(made) != src.name) {
            DocumentsContract.deleteDocument(resolver, made)
            return "NAME_CHANGED"
        }
        val copied = try {
            resolver.openInputStream(srcUri)!!.use { i -> resolver.openOutputStream(made, "w")!!.use { o -> i.copyTo(o) } }
        } catch (_: Exception) { -1L }
        if (copied < 0 || (src.size > 0 && copied != src.size)) {
            DocumentsContract.deleteDocument(resolver, made)
            return "WRITE_FAILED"
        }
        if (move && (grantLost() != null || !DocumentsContract.deleteDocument(resolver, srcUri))) return "COPIED_NOT_REMOVED"
        return "OK"
    }

    /** Deletes one file, or one empty folder. The owner heard that it cannot be undone. */
    private fun deleteReviewed(tree: Uri, item: Doc, grantLost: () -> String?): String {
        if (item.dir) {
            val children = DocumentsContract.buildChildDocumentsUriUsingTree(tree, item.id)
            val empty = resolver.query(children, arrayOf(DocumentsContract.Document.COLUMN_DOCUMENT_ID),
                null, null, null)?.use { !it.moveToFirst() } ?: return "NOT_SUPPORTED"
            if (!empty) return "NOT_EMPTY"
        }
        grantLost()?.let { return it }
        return if (DocumentsContract.deleteDocument(resolver, docUri(tree, item))) "OK" else "FAILED"
    }

    private fun createFolder(tree: Uri, folder: String?, name: String?, bound: Doc? = null,
                             created: ((Uri, String) -> Unit)? = null): String {
        val clean = goodName(name) ?: return "BAD_NAME"
        val parent = bound ?: resolve(tree, folder)
        if (parent == null || !parent.dir) return "FOLDER_NOT_FOUND"
        if (children(tree, parent.id).any { it.name == clean }) return "NAME_TAKEN"
        val made = DocumentsContract.createDocument(resolver, docUri(tree, parent),
            DocumentsContract.Document.MIME_TYPE_DIR, clean) ?: return "NOT_CREATED"
        if (nameOf(made) != clean) {
            DocumentsContract.deleteDocument(resolver, made)
            return "NAME_CHANGED"
        }
        created?.invoke(made, clean)
        return "OK"
    }

    /** Writes a new file (such as a blank workbook Haley built); refuses an existing name.
     *  The returned document is written only once it is proven to be a fresh direct child of
     *  [folder] (not in the snapshot taken before creating, and listed there now under the
     *  asked name); anything not proven ours is never written to or deleted. The written
     *  bytes are read back and compared; a removal is reported only when it is proven. */
    private fun createFile(
        tree: Uri, folder: String?, name: String?, mime: String?, bytes: ByteArray?,
        extra: MutableMap<String, Any>,
        admitted: Long,
    ): String {
        val clean = goodName(name) ?: return "BAD_NAME"
        // A new text file may start empty ("create a file called ideas"); any other kind with no bytes is broken.
        if (bytes == null || mime.isNullOrBlank() || (bytes.isEmpty() && !mime.startsWith("text/")) || bytes.size > 8 * 1024 * 1024) return "BAD_FILE"
        val parent = resolve(tree, folder)
        if (parent == null || !parent.dir) return "FOLDER_NOT_FOUND"
        val before = children(tree, parent.id)
        if (before.any { it.name == clean }) return "NAME_TAKEN"
        if (!unlocked()) return "LOCKED"
        // The grant generation this commit was admitted under (writeWith checked it inside the
        // tree's turn just before). Picking the folder again, even the same one, or losing it
        // bumps folderEpoch outside this lock, so it is checked again before the write and
        // before success is reported.
        // The epoch is the one writeWith admitted, never re-read here: a re-pick of the same
        // folder during the listing above must fail this save, not become its new baseline.
        val epoch = admitted
        if (epoch != folderEpoch) return "FOLDER_CHANGED"
        val created = DocumentsContract.createDocument(resolver, docUri(tree, parent), mime, clean) ?: return "NOT_CREATED"
        val madeId = try { DocumentsContract.getDocumentId(created) } catch (_: IllegalArgumentException) { null }
        val listed = children(tree, parent.id)
        val child = listed.singleOrNull { it.id == madeId }
        if (madeId == null || created.authority != tree.authority || before.any { it.id == madeId } || child == null) {
            return "UNVERIFIED_CREATE"
        }
        // From here only the canonical URI of the proven child is used: written, read back,
        // removed and returned.
        val made = DocumentsContract.buildDocumentUriUsingTree(tree, madeId)
        fun removed(): Boolean = try {
            DocumentsContract.deleteDocument(resolver, made) && children(tree, parent.id).none { it.id == madeId }
        } catch (_: Exception) { false }
        fun lost(): String? = when {
            !unlocked() -> "LOCKED"
            epoch != folderEpoch -> "FOLDER_CHANGED"
            writableTree() != tree -> "REVOKED"
            else -> null
        }
        if (child.name != clean || listed.count { it.name == clean } != 1) {
            return if (removed()) "NAME_CHANGED" else "CLEANUP_FAILED"
        }
        // The phone locked or the grant went or changed while the file was being made: remove it.
        lost()?.let { why -> return if (removed()) why else "CLEANUP_FAILED" }
        val ok = try {
            resolver.openOutputStream(made, "w")!!.use { it.write(bytes) }
            true
        } catch (_: Exception) { false }
        if (!ok) return if (removed()) "WRITE_FAILED" else "CLEANUP_FAILED"
        // Read back at most one byte more than was written: enough to see a longer file.
        val back = try { resolver.openInputStream(made)?.use { readAtMost(it, bytes.size + 1) } } catch (_: Exception) { null }
        if (back == null || !back.contentEquals(bytes)) return if (removed()) "UNVERIFIED" else "CLEANUP_FAILED"
        // Success only under the same grant generation it was admitted with.
        lost()?.let { why -> return if (removed()) why else "CLEANUP_FAILED" }
        extra["uri"] = made.toString()
        return "OK"
    }

    private fun readAtMost(input: java.io.InputStream, limit: Int): ByteArray {
        val out = java.io.ByteArrayOutputStream(minOf(limit, 1 shl 16))
        val buffer = ByteArray(8192)
        var total = 0
        while (total < limit) {
            val n = input.read(buffer, 0, minOf(buffer.size, limit - total))
            if (n < 0) break
            out.write(buffer, 0, n)
            total += n
        }
        return out.toByteArray()
    }

    private fun canRead(uri: Uri): Boolean =
        resolver.persistedUriPermissions.any { it.uri == uri && it.isReadPermission }


    private fun release(uri: Uri) {
        val grant = resolver.persistedUriPermissions.firstOrNull { it.uri == uri } ?: return
        val flags = (if (grant.isReadPermission) READ else 0) or
            (if (grant.isWritePermission) WRITE else 0)
        if (flags == 0) return
        try {
            resolver.releasePersistableUriPermission(uri, flags)
        } catch (_: SecurityException) {
            // A provider or the owner may already have revoked it.
        }
    }

    fun close() {
        listing?.error("CLOSED", "Folder access session ended.", null)
        listing = null
        previewRequest = null
        thread.shutdownNow()
        pending?.success(false)
        pending = null
    }
}
