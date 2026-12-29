package com.privateagent.private_agent

import android.app.KeyguardManager
import android.content.ContentValues
import android.content.Context
import android.database.sqlite.SQLiteDatabase
import android.database.sqlite.SQLiteException
import android.database.sqlite.SQLiteOpenHelper
import android.net.Uri
import android.os.Handler
import android.os.Looper
import android.provider.DocumentsContract
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.util.concurrent.Executors

/**
 * Knowledge folder search (haley/knowledge): an offline full-text index in Haley's own database.
 * SQLite FTS5 where the phone's SQLite has it, FTS4 otherwise. Two kinds of source:
 *  - text Dart hands over (photo captions), via "put"; conversations, notes and saved scans stay
 *    sealed and are searched on the Dart side, never copied here (older copies are retired);
 *  - the folder the owner approved for Haley, read here through Android's document tree
 *    (the same persisted grant HaleyFolderAccess keeps), via "indexFolder". Plain text, Word,
 *    OpenDocument, spreadsheet and slide text, and PDF text on Android 15+. Other files are
 *    indexed by name. Nothing is changed in the folder and nothing leaves the phone.
 * Every hit carries its source folder so Haley can say where it came from.
 */
internal object HaleyKnowledgeChannel {
    private const val CHUNK = 1200
    private const val MAX_CHUNKS = 200
    /** Words that stay sealed on the Dart side and are never put in this database. */
    private val SEALED_KINDS = setOf("conversation", "note", "scan")
    private val SEALED_KEYS = listOf("talk:", "note:", "scan:")
    private const val MAX_TEXT_BYTES = 4 * 1024 * 1024
    private const val MAX_FILE = 40L * 1024 * 1024
    private const val MAX_FILES = 3000
    private const val MAX_DEPTH = 8
    private val TEXT = setOf("txt", "md", "markdown", "csv", "tsv", "json", "log", "xml", "html", "htm", "rtf")
    private val worker = Executors.newSingleThreadExecutor()
    private val main = Handler(Looper.getMainLooper())
    private var helper: Db? = null
    private const val PHOTO_SWITCH = "flutter.haley_photo_search"
    private const val PHOTO_FENCE = "flutter.haley_photo_search_epoch"
    private val photoKey = Regex("^photo:[0-9]+$")

    private fun photoPrefs(app: Context) =
        app.getSharedPreferences("FlutterSharedPreferences", Context.MODE_PRIVATE)

    private fun photoOpen(app: Context): Boolean {
        val guard = app.getSystemService(android.app.KeyguardManager::class.java)
        return guard != null && !guard.isDeviceLocked && !guard.isKeyguardLocked
    }

    private fun photoFence(app: Context): String? {
        val prefs = photoPrefs(app)
        return if (prefs.getBoolean(PHOTO_SWITCH, false)) prefs.getString(PHOTO_FENCE, "legacy") else null
    }

    /** Review only the exact image revisions now about to be used. A previous
     * photo read is not a transferable permission to open an older capture. */
    private fun verifyPhotoVersions(app: Context, epoch: String?, expected: Map<String, Number>): Map<String, Any> {
        if (epoch == null || epoch != photoFence(app)) return mapOf("status" to "STALE")
        val status = HaleyMediaLibrary.currentPhotoVersions(app, expected, 4)
        if (photoFence(app) != epoch) return mapOf("status" to "STALE")
        if (status != "OK") return mapOf("status" to status)
        return mapOf("status" to "OK", "epoch" to epoch, "verified" to true)
    }

    private fun newPhotoFence() = java.util.UUID.randomUUID().toString()

    private fun isCharging(app: Context): Boolean {
        val battery = app.registerReceiver(null, android.content.IntentFilter(android.content.Intent.ACTION_BATTERY_CHANGED))
        return (battery?.getIntExtra(android.os.BatteryManager.EXTRA_PLUGGED, 0) ?: 0) > 0
    }

    fun register(context: Context, messenger: BinaryMessenger) {
        val app = context.applicationContext
        val db = helper ?: Db(app).also {
            helper = it
            // Remove only old derived copies. Run off the UI, and never read
            // the original private sources to try to reconstruct this index.
            if (app.getDatabasePath(Db.NAME).isFile) {
                worker.execute { runCatching { it.retireConversationCopies() } }
            }
        }
        MethodChannel(messenger, "haley/knowledge").setMethodCallHandler { call, result ->
            fun reply(work: () -> Any?) = worker.execute {
                val out = try { work() } catch (_: Exception) { mapOf("status" to "FAILED") }
                main.post { result.success(out) }
            }
            when (call.method) {
                "photoIndexState" -> reply {
                    val expected = call.argument<Map<String, Number>>("verifyVersions")
                    if (expected != null) verifyPhotoVersions(app, call.argument<String>("photoFence"), expected)
                    else if (!photoOpen(app)) mapOf("status" to "LOCKED")
                    else {
                        val epoch = photoFence(app)
                        val info = mutableMapOf<String, Any>("status" to "OK", "enabled" to (epoch != null))
                        if (epoch != null) info["epoch"] = epoch
                        val ids = call.argument<List<String>>("ids")?.take(50) ?: emptyList()
                        if (ids.isNotEmpty() && epoch != null && HaleyMediaLibrary.photoAccessBlock(app) == null) {
                            info["versions"] = db.photoVersions(ids.filter { it.toLongOrNull()?.let { id -> id >= 0 } == true })
                        }
                        if (call.argument<Boolean>("includeCount") == true) info["count"] = db.photoCount()
                        info
                    }
                }
                "setPhotoIndex" -> {
                    val enabled = call.argument<Boolean>("enabled")
                    reply {
                        when {
                            enabled == null -> mapOf("status" to "BAD_REQUEST")
                            enabled && !photoOpen(app) -> mapOf("status" to "LOCKED")
                            photoPrefs(app).edit().putBoolean(PHOTO_SWITCH, enabled)
                                .putString(PHOTO_FENCE, newPhotoFence()).commit() -> mapOf("status" to "OK")
                            else -> mapOf("status" to "FAILED")
                        }
                    }
                }
                "forgetPhotoIndex" -> reply {
                    if (!photoOpen(app)) mapOf("status" to "LOCKED")
                    else if (!photoPrefs(app).edit().putString(PHOTO_FENCE, newPhotoFence()).commit()) {
                        mapOf("status" to "FAILED")
                    } else {
                        db.prune("photo:", emptySet())
                        mapOf("status" to "OK")
                    }
                }
                "put" -> {
                    val key = call.argument<String>("key")
                    val chunks = call.argument<List<String>>("chunks")
                    if (key == null || key.length !in 1..200 || key.startsWith("folder:") || chunks == null) {
                        result.success(mapOf("status" to "BAD_REQUEST")); return@setMethodCallHandler
                    }
                    val modified = (call.argument<Number>("modified") ?: 0).toLong()
                    val kind = call.argument<String>("kind") ?: "note"
                    if (kind.trim().lowercase() in SEALED_KINDS || SEALED_KEYS.any { key.startsWith(it, ignoreCase = true) }) {
                        result.success(mapOf("status" to "BAD_REQUEST")); return@setMethodCallHandler
                    }
                    val photo = kind == "photo" || key.startsWith("photo:")
                    val epoch = call.argument<String>("photoFence")
                    val sourceVersion = call.argument<Number>("photoVersion")?.toLong()
                    val chargingOnly = call.argument<Boolean>("chargingOnly") == true
                    reply {
                        val blocked = if (!photo) null else when {
                            kind != "photo" || !photoKey.matches(key) -> "BAD_REQUEST"
                            !photoOpen(app) -> "LOCKED"
                            epoch == null || epoch != photoFence(app) -> "STALE"
                            chargingOnly && !isCharging(app) -> "STALE"
                            sourceVersion == null || sourceVersion <= 0L -> "BAD_REQUEST"
                            else -> HaleyMediaLibrary.photoAccessBlock(app) ?: run {
                                val current = HaleyMediaLibrary.photoIndexVersion(app, key.substring(6).toLong())
                                when {
                                    current == null -> "GONE"
                                    current != sourceVersion -> "PHOTO_CHANGED"
                                    else -> null
                                }
                            }
                        }
                        if (blocked != null) mapOf("status" to blocked) else {
                            db.put(key, call.argument<String>("folder") ?: "Haley", call.argument<String>("name") ?: key,
                                kind, modified, if (photo) sourceVersion!! else 0L, chunks.take(MAX_CHUNKS))
                            mapOf("status" to "OK")
                        }
                    }
                }
                "prune" -> {
                    val prefix = call.argument<String>("prefix")
                    val keep = call.argument<List<String>>("keep") ?: emptyList()
                    if (prefix == null || prefix.length !in 2..40 || prefix == "folder:" ||
                        "photo:".startsWith(prefix) || prefix.startsWith("photo:")) {
                        result.success(mapOf("status" to "BAD_REQUEST")); return@setMethodCallHandler
                    }
                    reply { mapOf("status" to "OK", "removed" to db.prune(prefix, keep.toSet())) }
                }
                "retireConversationCopies" -> reply { db.retireConversationCopies(); mapOf("status" to "OK") }
                "indexFolder" -> reply { indexFolder(app, db) }
                "photoCandidates" -> {
                    val epoch = call.argument<String>("photoFence")
                    val beforeKey = call.argument<String>("beforeKey")
                    val beforeModified = call.argument<Number>("beforeModified")?.toLong()
                    if ((beforeKey == null) != (beforeModified == null) ||
                        beforeKey != null && !photoKey.matches(beforeKey)) {
                        result.success(mapOf("status" to "BAD_REQUEST")); return@setMethodCallHandler
                    }
                    reply {
                        fun blocked(): String? = when {
                            !photoOpen(app) -> "LOCKED"
                            epoch == null || epoch != photoFence(app) -> "STALE"
                            else -> HaleyMediaLibrary.photoAccessBlock(app)
                        }
                        val refusal = blocked()
                        if (refusal != null) mapOf("status" to refusal) else {
                            val page = db.photoCaptionPage(beforeKey, beforeModified)
                            val hits = page.rows.filter { hit ->
                                val unavailable = blocked()
                                if (unavailable != null) return@reply mapOf("status" to unavailable)
                                val key = hit["key"] as? String
                                val version = hit["photoVersion"] as? Long
                                key != null && photoKey.matches(key) && version != null && version > 0L &&
                                    HaleyMediaLibrary.photoIndexVersion(app, key.substring(6).toLong()) == version
                            }
                            val late = blocked()
                            if (late != null) mapOf("status" to late)
                            else buildMap {
                                put("status", "OK")
                                put("epoch", epoch!!)
                                put("hits", hits)
                                page.next?.let { put("next", it) }
                            }
                        }
                    }
                }
                "search" -> {
                    val q = call.argument<String>("query") ?: ""
                    val limit = (call.argument<Number>("limit") ?: 8).toInt().coerceIn(1, 30)
                    val photos = call.argument<Boolean>("photosOnly") == true
                    val epoch = call.argument<String>("photoFence")
                    reply {
                        val blocked = if (!photos) null else when {
                            !photoOpen(app) -> "LOCKED"
                            epoch == null || epoch != photoFence(app) -> "STALE"
                            else -> HaleyMediaLibrary.photoAccessBlock(app)
                        }
                        if (blocked != null) mapOf("status" to blocked) else {
                            val all = db.search(q, limit, photos)
                            val hits = if (!photos) all else all.filter { hit ->
                                val key = hit["key"] as? String
                                val version = hit["photoVersion"] as? Long
                                key != null && photoKey.matches(key) && version != null && version > 0L &&
                                    HaleyMediaLibrary.photoIndexVersion(app, key.substring(6).toLong()) == version
                            }.map { it - "snippet" }
                            mapOf("status" to "OK", "hits" to hits)
                        }
                    }
                }
                "status" -> reply { db.status() }
                "clear" -> reply {
                    if (!photoPrefs(app).edit().putString(PHOTO_FENCE, newPhotoFence()).commit()) {
                        mapOf("status" to "FAILED")
                    } else {
                        db.clear()
                        mapOf("status" to "OK")
                    }
                }
                else -> result.notImplemented()
            }
        }
    }

    // ---- the approved folder -------------------------------------------------

    private fun indexFolder(context: Context, db: Db): Map<String, Any> {
        val tree = context.getSharedPreferences("haley-folder-access", Context.MODE_PRIVATE)
            .getString("approvedTree", null)?.let(Uri::parse) ?: return mapOf("status" to "NO_FOLDER")
        val resolver = context.contentResolver
        if (!resolver.persistedUriPermissions.any { it.uri == tree && it.isReadPermission }) {
            return mapOf("status" to "NO_FOLDER")
        }
        if (context.getSystemService(KeyguardManager::class.java)?.isDeviceLocked != false) {
            return mapOf("status" to "LOCKED")
        }
        val rootId = DocumentsContract.getTreeDocumentId(tree)
        val rootName = rootId.substringAfter(':').ifEmpty { "Haley folder" }.trimEnd('/')
        val seen = HashSet<String>()
        var indexed = 0; var unchanged = 0; var complete = true
        val queue = ArrayDeque(listOf(Triple(rootId, rootName, 0)))
        while (queue.isNotEmpty()) {
            val (dirId, label, depth) = queue.removeFirst()
            val children = DocumentsContract.buildChildDocumentsUriUsingTree(tree, dirId)
            val cols = arrayOf(DocumentsContract.Document.COLUMN_DOCUMENT_ID, DocumentsContract.Document.COLUMN_DISPLAY_NAME,
                DocumentsContract.Document.COLUMN_MIME_TYPE, DocumentsContract.Document.COLUMN_LAST_MODIFIED,
                DocumentsContract.Document.COLUMN_SIZE)
            val rows = try { resolver.query(children, cols, null, null, null) } catch (_: Exception) { null }
            if (rows == null) { complete = false; continue }
            rows.use { c ->
                while (c.moveToNext()) {
                    val id = c.getString(0) ?: continue
                    val name = c.getString(1) ?: continue
                    if (name.startsWith(".")) continue
                    if (c.getString(2) == DocumentsContract.Document.MIME_TYPE_DIR) {
                        if (depth < MAX_DEPTH) queue.addLast(Triple(id, "$label/$name", depth + 1)) else complete = false
                        continue
                    }
                    if (seen.size >= MAX_FILES) { complete = false; continue }
                    val key = "folder:$id"
                    seen.add(key)
                    val modified = if (c.isNull(3)) 0L else c.getLong(3)
                    val size = if (c.isNull(4)) 0L else c.getLong(4)
                    if (db.same(key, modified, size)) { unchanged++; continue }
                    val uri = DocumentsContract.buildDocumentUriUsingTree(tree, id)
                    val ext = name.substringAfterLast('.', "").lowercase()
                    val text = if (size in 1..MAX_FILE) try { extract(context, uri, ext) } catch (_: Exception) { null } else null
                    val chunks = listOf(name) + split(text ?: "")
                    db.put(key, label, name, kindOf(ext), modified, size, chunks.take(MAX_CHUNKS))
                    indexed++
                }
            }
        }
        val removed = if (complete) db.prune("folder:", seen) else 0
        db.meta("folderIndexed", System.currentTimeMillis().toString())
        return mapOf("status" to "OK", "folder" to rootName, "files" to seen.size, "indexed" to indexed,
            "unchanged" to unchanged, "removed" to removed, "complete" to complete)
    }

    private fun kindOf(ext: String) = when (ext) {
        "pdf" -> "pdf"
        in TEXT, "docx", "odt", "epub" -> "document"
        "xlsx", "ods" -> "spreadsheet"
        "pptx", "odp" -> "slides"
        "jpg", "jpeg", "png", "webp", "heic" -> "picture"
        else -> "file"
    }

    /** The same reader as "read me a book" (HaleyBookText): text, Word, OpenDocument, EPUB, PDF. */
    private fun extract(context: Context, uri: Uri, ext: String): String? =
        com.local.haley.agent.reader.HaleyBookText.extract(context, uri, ext, MAX_TEXT_BYTES)

    private fun split(text: String): List<String> {
        val clean = text.replace(Regex("\\s*\n\\s*"), "\n").trim()
        if (clean.isEmpty()) return emptyList()
        val out = ArrayList<String>()
        var i = 0
        while (i < clean.length && out.size < MAX_CHUNKS) {
            var end = minOf(clean.length, i + CHUNK)
            if (end < clean.length) {
                val brk = clean.lastIndexOf(' ', end)
                if (brk > i + CHUNK / 2) end = brk
            }
            out.add(clean.substring(i, end))
            i = end
        }
        return out
    }

    // ---- the database --------------------------------------------------------

    private class Db(context: Context) : SQLiteOpenHelper(context, NAME, null, 1) {
        @Volatile var fts5 = false

        override fun onCreate(db: SQLiteDatabase) {
            db.execSQL("CREATE TABLE docs(key TEXT PRIMARY KEY, folder TEXT NOT NULL, name TEXT NOT NULL, kind TEXT NOT NULL, modified INTEGER NOT NULL, size INTEGER NOT NULL)")
            db.execSQL("CREATE TABLE meta(k TEXT PRIMARY KEY, v TEXT)")
            val engine = listOf(
                "fts5" to "CREATE VIRTUAL TABLE chunks USING fts5(body, doc UNINDEXED, tokenize='unicode61 remove_diacritics 2')",
                "fts4" to "CREATE VIRTUAL TABLE chunks USING fts4(body, doc, notindexed=doc, tokenize=unicode61)",
                "fts4" to "CREATE VIRTUAL TABLE chunks USING fts4(body, doc)",
            ).first { (_, sql) -> try { db.execSQL(sql); true } catch (_: SQLiteException) { false } }.first
            db.execSQL("INSERT INTO meta VALUES('engine', ?)", arrayOf(engine))
            db.execSQL("INSERT INTO meta VALUES('conversationCopyRetired', '1')")
            db.execSQL("INSERT INTO meta VALUES('ownTextRetired', '1')")
        }

        override fun onUpgrade(db: SQLiteDatabase, old: Int, new: Int) {}

        override fun onOpen(db: SQLiteDatabase) {
            fts5 = db.rawQuery("SELECT v FROM meta WHERE k='engine'", null).use { it.moveToFirst() && it.getString(0) == "fts5" }
        }

        fun retireConversationCopies() {
            val db = writableDatabase
            // Conversations (Dec 15) and, since the Dec 26 security sweep, notes and saved scans:
            // their words live only in sealed stores, so any plain copy here is removed.
            val legacy = "LOWER(key) LIKE 'talk:%' OR LOWER(key) LIKE 'note:%' OR LOWER(key) LIKE 'scan:%' " +
                "OR LOWER(TRIM(kind)) IN ('conversation', 'note', 'scan')"
            val legacyDoc = "LOWER(doc) LIKE 'talk:%' OR LOWER(doc) LIKE 'note:%' OR LOWER(doc) LIKE 'scan:%'"
            val pending = db.rawQuery("SELECT 1 FROM meta WHERE k='ownTextRetired' AND v='1'", null)
                .use { !it.moveToFirst() }
            val rows = db.rawQuery("SELECT 1 FROM docs WHERE $legacy LIMIT 1", null).use { it.moveToFirst() }
            if (!pending && !rows) return

            // No memory entry lives here. Preserve every other derived row,
            // including downloaded photo captions that are costly to regenerate.
            if (db.isWriteAheadLoggingEnabled) db.disableWriteAheadLogging()
            db.rawQuery("PRAGMA secure_delete=ON", null).use { it.moveToFirst() }
            db.beginTransaction()
            try {
                db.delete("chunks", "$legacyDoc OR doc IN (SELECT key FROM docs WHERE $legacy)", null)
                db.delete("docs", legacy, null)
                db.execSQL("DELETE FROM meta WHERE k IN ('conversationCopyRetired', 'ownTextRetired')")
                // Merge the FTS generations so superseded terms aren't in the
                // retained search segments before SQLite rewrites the live DB.
                db.execSQL("INSERT INTO chunks(chunks) VALUES('optimize')")
                db.setTransactionSuccessful()
            } finally { db.endTransaction() }
            db.execSQL("VACUUM")
            val wal = db.rawQuery("PRAGMA journal_mode", null).use {
                it.moveToFirst() && it.getString(0).equals("wal", ignoreCase = true)
            }
            if (wal) {
                // Some Android profiles keep WAL despite the helper request.
                // Do not mark retirement complete while older pages may remain
                // in a protected reader's journal.
                val retired = db.rawQuery("PRAGMA wal_checkpoint(TRUNCATE)", null).use {
                    it.moveToFirst() && it.getInt(0) == 0 && it.getInt(1) == 0 && it.getInt(2) == 0
                }
                check(retired) { "Conversation journal could not be truncated" }
            }
            val left = db.rawQuery("SELECT 1 FROM docs WHERE $legacy LIMIT 1", null).use { it.moveToFirst() } ||
                db.rawQuery("SELECT 1 FROM chunks WHERE $legacyDoc LIMIT 1", null).use { it.moveToFirst() }
            check(!left) { "Sealed text index retirement incomplete" }
            db.execSQL("INSERT OR REPLACE INTO meta VALUES('conversationCopyRetired', '1')")
            db.execSQL("INSERT OR REPLACE INTO meta VALUES('ownTextRetired', '1')")
        }

        fun meta(k: String, v: String) {
            writableDatabase.execSQL("INSERT OR REPLACE INTO meta VALUES(?, ?)", arrayOf(k, v))
        }

        fun same(key: String, modified: Long, size: Long): Boolean =
            readableDatabase.rawQuery("SELECT modified, size FROM docs WHERE key=?", arrayOf(key)).use {
                it.moveToFirst() && it.getLong(0) == modified && it.getLong(1) == size && modified != 0L
            }

        fun put(key: String, folder: String, name: String, kind: String, modified: Long, size: Long, chunks: List<String>) {
            val db = writableDatabase
            db.beginTransaction()
            try {
                db.delete("chunks", "doc=?", arrayOf(key))
                val inserted = db.insertWithOnConflict("docs", null, ContentValues().apply {
                    put("key", key); put("folder", folder.take(300)); put("name", name.take(300))
                    put("kind", kind.take(20)); put("modified", modified); put("size", size)
                }, SQLiteDatabase.CONFLICT_REPLACE)
                check(inserted != -1L) { "Index failed to save document" }
                for (c in chunks) {
                    if (c.isBlank()) continue
                    db.insertOrThrow("chunks", null, ContentValues().apply { put("body", c.take(CHUNK * 2)); put("doc", key) })
                }
                db.setTransactionSuccessful()
            } finally {
                db.endTransaction()
            }
        }

        fun prune(prefix: String, keep: Set<String>): Int {
            val db = writableDatabase
            val gone = db.rawQuery("SELECT key FROM docs WHERE substr(key, 1, ?) = ?", arrayOf(prefix.length.toString(), prefix)).use { c ->
                buildList { while (c.moveToNext()) c.getString(0).takeIf { it !in keep }?.let(::add) }
            }
            db.beginTransaction()
            try {
                for (k in gone) {
                    db.delete("chunks", "doc=?", arrayOf(k))
                    db.delete("docs", "key=?", arrayOf(k))
                }
                db.setTransactionSuccessful()
            } finally {
                db.endTransaction()
            }
            return gone.size
        }

        // The size slot holds an exact MediaStore revision for photo rows only.
        // Folder docs still use it for byte count. Older photo rows read as 0 and are rebuilt, not trusted.
        fun photoVersions(ids: List<String>): Map<String, Long> {
            if (ids.isEmpty()) return emptyMap()
            val slots = ids.joinToString(",") { "?" }
            return readableDatabase.rawQuery("SELECT key, size FROM docs WHERE kind = 'photo' AND key IN ($slots)",
                ids.map { "photo:$it" }.toTypedArray()).use { c ->
                buildMap { while (c.moveToNext()) put(c.getString(0).substring(6), c.getLong(1)) }
            }
        }

        /** Bounded keyset pages. The cursor advances past raw docs even when
         * photo scope or revision checks filter every caption on a page. */
        data class CaptionPage(val rows: List<Map<String, Any>>, val next: Map<String, Any>?)

        private var captionIndexChecked = false

        fun photoCaptionPage(beforeKey: String?, beforeModified: Long?): CaptionPage {
            val db = readableDatabase
            // This optional index must not turn general knowledge reads into writes
            // or prevent a private lookup when the database is read-only or full.
            if (!captionIndexChecked && !db.isReadOnly) {
                captionIndexChecked = true
                try {
                    db.execSQL("CREATE INDEX IF NOT EXISTS photo_caption_order " +
                        "ON docs(modified DESC, key DESC) WHERE kind='photo' AND size > 0")
                } catch (_: SQLiteException) { /* the same query can scan without this index */ }
            }
            val seek = if (beforeKey == null) "" else "AND (modified < ? OR (modified = ? AND key < ?)) "
            val args = if (beforeKey == null) null else arrayOf(beforeModified.toString(), beforeModified.toString(), beforeKey)
            val sql = "SELECT p.key, p.name, p.folder, p.size, p.modified, substr(chunks.body, 1, 480) FROM " +
                "(SELECT key, name, folder, size, modified FROM docs WHERE kind='photo' AND key LIKE 'photo:%' " +
                "AND size > 0 $seek ORDER BY modified DESC, key DESC LIMIT 13) p " +
                "LEFT JOIN chunks ON chunks.doc=p.key ORDER BY p.modified DESC, p.key DESC, chunks.rowid"
            val visited = LinkedHashMap<String, Long>()
            val rows = LinkedHashMap<String, Map<String, Any>>()
            var hasMore = false
            db.rawQuery(sql, args).use { c ->
                while (c.moveToNext()) {
                    val key = c.getString(0)
                    if (key !in visited) {
                        if (visited.size == 12) {
                            hasMore = true
                            break
                        }
                        visited[key] = c.getLong(4)
                    }
                    val caption = c.getString(5)?.trim().orEmpty()
                    if (key in rows || caption.isEmpty()) continue
                    rows[key] = mapOf("key" to key, "name" to c.getString(1), "folder" to c.getString(2),
                        "kind" to "photo", "photoVersion" to c.getLong(3), "caption" to caption)
                }
            }
            val cursor = if (!hasMore) null else visited.entries.last().let {
                mapOf("key" to it.key, "modified" to it.value)
            }
            return CaptionPage(rows.values.toList(), cursor)
        }

        fun photoCount(): Int =
            readableDatabase.rawQuery("SELECT count(*) FROM docs WHERE kind = 'photo' AND key LIKE 'photo:%'", null)
                .use { c -> if (c.moveToFirst()) c.getInt(0) else 0 }

        fun search(query: String, limit: Int, photosOnly: Boolean): List<Map<String, Any>> {
            val words = query.lowercase().split(Regex("[^\\p{L}\\p{N}]+"))
                .filter { it.length > 1 && it !in STOP }.distinct().take(8)
            if (words.isEmpty()) return emptyList()
            val all = run(words.joinToString(" ") { "$it*" }, limit, photosOnly)
            if (all.isNotEmpty() || words.size == 1) return all
            val partial = run(words.joinToString(" OR ") { "$it*" }, limit, photosOnly)
            return if (photosOnly) partial.map { it + ("partialMatch" to true) } else partial
        }

        private fun run(match: String, limit: Int, photosOnly: Boolean): List<Map<String, Any>> {
            val snippet = if (fts5) "snippet(chunks, 0, '[', ']', '…', 14)" else "snippet(chunks, '[', ']', '…', 0, 14)"
            val order = if (fts5) "rank" else "d.modified DESC"
            // Photo evidence is only read by the scoped photo search above,
            // never by a generic knowledge query or its model prompt.
            val scope = if (photosOnly) "d.kind = 'photo' AND d.key LIKE 'photo:%'"
                else "d.kind != 'photo' AND d.key NOT LIKE 'photo:%' " +
                    "AND LOWER(TRIM(d.kind)) != 'conversation' AND LOWER(d.key) NOT LIKE 'talk:%'"
            val sql = "SELECT d.key, d.name, d.folder, d.kind, d.modified, $snippet, d.size FROM chunks " +
                "JOIN docs d ON d.key = chunks.doc WHERE chunks MATCH ? AND $scope ORDER BY $order LIMIT ?"
            val out = LinkedHashMap<String, Map<String, Any>>()
            return try {
                readableDatabase.rawQuery(sql, arrayOf(match, (limit * 4).toString())).use { c ->
                    while (c.moveToNext() && out.size < limit) {
                        val key = c.getString(0)
                        if (key in out) continue
                        out[key] = mapOf("key" to key, "name" to c.getString(1), "folder" to c.getString(2),
                            "kind" to c.getString(3), "modified" to c.getLong(4), "snippet" to (c.getString(5) ?: ""),
                            "photoVersion" to if (photosOnly) c.getLong(6) else 0L)
                    }
                }
                out.values.toList()
            } catch (failure: SQLiteException) {
                // Photo search reports an unavailable local index. A
                // failed query is not evidence that no photos matched.
                if (photosOnly) throw failure
                emptyList()
            }
        }

        fun status(): Map<String, Any> {
            val db = readableDatabase
            val kinds = db.rawQuery("SELECT kind, count(*) FROM docs WHERE LOWER(TRIM(kind)) != 'conversation' " +
                "AND LOWER(key) NOT LIKE 'talk:%' GROUP BY kind", null).use { c ->
                buildMap { while (c.moveToNext()) put(c.getString(0), c.getInt(1)) }
            }
            val last = db.rawQuery("SELECT v FROM meta WHERE k='folderIndexed'", null).use { if (it.moveToFirst()) it.getString(0).toLongOrNull() ?: 0L else 0L }
            return mapOf("status" to "OK", "kinds" to kinds, "engine" to if (fts5) "FTS5" else "FTS4", "folderIndexed" to last)
        }

        fun clear() {
            val db = writableDatabase
            db.execSQL("DELETE FROM chunks")
            db.execSQL("DELETE FROM docs")
            db.execSQL("DELETE FROM meta WHERE k='folderIndexed'")
        }

        companion object {
            const val NAME = "haley_knowledge.db"
            val STOP = setOf("the", "and", "for", "my", "me", "of", "to", "in", "on", "a", "an", "is", "it", "about",
                "where", "what", "did", "find", "search", "anything", "something", "that", "this", "with", "from", "i")
        }
    }
}
