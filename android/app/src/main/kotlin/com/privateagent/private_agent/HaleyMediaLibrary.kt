package com.privateagent.private_agent

import android.app.KeyguardManager
import android.content.ContentUris
import android.content.Context
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.os.Environment
import android.provider.MediaStore
import android.os.SystemClock
import java.nio.file.Files
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.util.concurrent.Executors

/**
 * The phone's own music and video library for Haley's studio (channel haley/media_library):
 * finds songs and videos by title, artist, album or file name through MediaStore, fully offline,
 * and copies a chosen one into the studio folder so edits never touch the original.
 * Needs READ_MEDIA_AUDIO / READ_MEDIA_VIDEO (Android 13+), READ_EXTERNAL_STORAGE (12 and older)
 * or all-files access; without it the answer is NEEDS_PERMISSION and nothing is read.
 * Ranking is done in Dart (HaleyMediaFinder), so this only gathers candidates.
 *
 * Photo search (owner switch, HaleyPhotoSearch in Dart) reads the phone's own photos here too:
 * "photos" lists them newest first after a cursor, "photo" returns one as a small JPEG for the
 * offline vision model or the picture work table. Uses the dedicated full or selected Photos grant,
 * unlocked only. MediaStore enforces the selected set; All Files is not a fallback for photos.
 */
internal object HaleyMediaLibrary {
    private val io = Executors.newSingleThreadExecutor()

    /** Haley's screen and the wake card's engine: both take a deleted photo's card down. Main thread. */
    private val tables = HashMap<String, MethodChannel>()

    @JvmStatic fun trashed(out: Map<String, Any?>) {
        val gone = out["gone"] as? List<*> ?: return
        if (gone.isNotEmpty()) tables.values.forEach { it.invokeMethod("trashed", gone) }
    }

    fun register(activity: Context, messenger: BinaryMessenger) {
        val main = android.os.Handler(android.os.Looper.getMainLooper())
        val context = activity.applicationContext
        // Entries live only on the engine that listed them; all access is on io.
        val offered = mutableMapOf<String, Offered>()
        val channel = MethodChannel(messenger, "haley/media_library")
        tables[if (activity is android.app.Activity) "screen" else "card"] = channel
        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "trash" -> com.local.haley.agent.HaleyMediaTrash.ask(activity, call.argument<List<String>>("uris"), call.argument<List<String>>("names")) { out ->
                    result.success(out)
                }
                "untrash" -> com.local.haley.agent.HaleyMediaTrash.back(activity, call.argument<List<String>>("uris")) { out ->
                    result.success(out)
                }
                "search" -> {
                    val words = call.argument<List<String>>("words") ?: emptyList()
                    val kind = call.argument<String>("kind") ?: "any"
                    io.execute {
                        offered.clear()
                        val out = try { search(context, words, kind, offered) }
                        catch (_: SecurityException) { mapOf("status" to "NEEDS_PERMISSION") }
                        catch (_: RuntimeException) { mapOf("status" to "FAILED") }
                        if (out["status"] != "OK") offered.clear()
                        main.post { result.success(out) }
                    }
                }
                "import" -> {
                    val uri = call.argument<String>("uri")
                    val dest = call.argument<String>("dest")
                    io.execute {
                        val choice = offered[uri]
                        offered.clear() // a selection cannot be replayed or swapped
                        val out = try { copy(context, uri, dest, choice) }
                        catch (_: Exception) { mapOf("status" to "FAILED") }
                        main.post { result.success(out) }
                    }
                }
                "photos" -> {
                    val before = (call.argument<Number>("before") ?: Long.MAX_VALUE).toLong()
                    val beforeTaken = call.argument<Number>("beforeTaken")?.toLong()
                    val limit = (call.argument<Number>("limit") ?: 50).toInt().coerceIn(1, 200)
                    val album = call.argument<String>("album")?.trim()?.take(60)
                    io.execute {
                        val from = call.argument<Number>("from")?.toLong()
                        val to = call.argument<Number>("to")?.toLong()
                        val out = try { photos(context, before, limit, album, from, to, beforeTaken) }
                        catch (_: SecurityException) { mapOf("status" to "NEEDS_PERMISSION") }
                        catch (_: RuntimeException) { mapOf("status" to "FAILED") }
                        main.post { result.success(photoReceipt(context, out)) }
                    }
                }
                "reviewPhotos" -> {
                    val expected = call.argument<Map<*, *>>("versions") ?: emptyMap<Any, Any>()
                    io.execute {
                        val status = try { currentPhotoVersions(context, expected, 9) }
                        catch (_: SecurityException) { "NEEDS_PERMISSION" }
                        catch (_: RuntimeException) { "FAILED" }
                        main.post {
                            result.success(photoReceipt(context, mapOf("status" to status, "verified" to (status == "OK"))))
                        }
                    }
                }
                "photo" -> {
                    val id = (call.argument<Number>("id") ?: -1).toLong()
                    val side = (call.argument<Number>("side") ?: 768).toInt().coerceIn(128, 2048)
                    val versioned = call.argument<Boolean>("versioned") == true
                    io.execute {
                        val out = try { photo(context, id, side, versioned) }
                        catch (_: SecurityException) { mapOf("status" to "NEEDS_PERMISSION") }
                        catch (_: Exception) { mapOf("status" to "FAILED") }
                        main.post { result.success(photoReceipt(context, out)) }
                    }
                }
                else -> result.notImplemented()
            }
        }
    }

    /**
     * {status: OK, items: [{id, name, album, taken}]}: the phone's photos, newest taken first (a copied
     * or restored photo keeps its own date, so the row id is not the order). The cursor is the last
     * item's (taken, id): [beforeTaken] with [before]; [before] alone is the older row-id cursor.
     */
    private fun photos(context: Context, before: Long, limit: Int, album: String? = null, from: Long? = null, to: Long? = null,
                       beforeTaken: Long? = null): Map<String, Any?> {
        if (!unlocked(context)) return mapOf("status" to "LOCKED")
        photoAccessBlock(context)?.let { return mapOf("status" to it) }
        val base = MediaStore.Images.Media.EXTERNAL_CONTENT_URI
        val cols = photoColumns()
        val items = ArrayList<Map<String, Any?>>()
        // An album by its name as said ("screenshots", "camera"): the folder name, any case, spaces or not.
        val named = album?.takeIf { it.isNotEmpty() }?.replace(Regex("[%_\\\\]"), "")
        // When the photo was taken (the file's own date when the camera wrote none).
        val taken = "(CASE WHEN ${MediaStore.Images.Media.DATE_TAKEN} != 0 THEN ${MediaStore.Images.Media.DATE_TAKEN} ELSE COALESCE(${MediaStore.Images.Media.DATE_MODIFIED}, 0) * 1000 END)"
        val id = MediaStore.Images.Media._ID
        val cursor = if (beforeTaken != null) "($taken < ? OR ($taken = ? AND $id < ?))" else "$id < ?"
        val where = cursor + if (named == null) "" else
            " AND (${MediaStore.Images.Media.BUCKET_DISPLAY_NAME} LIKE ? OR REPLACE(${MediaStore.Images.Media.BUCKET_DISPLAY_NAME}, ' ', '') LIKE ?)"
        val cursorArgs = if (beforeTaken != null) arrayOf(beforeTaken.toString(), beforeTaken.toString(), before.toString())
            else arrayOf(before.toString())
        var args = if (named == null) cursorArgs
            else cursorArgs + arrayOf("%$named%", "%${named.replace(" ", "")}%")
        // A day or a week by when the photo was taken.
        val dated = if (from == null || to == null) "" else " AND $taken >= ? AND $taken < ?"
        if (dated.isNotEmpty()) args = args + arrayOf(from.toString(), to.toString())
        val ordered = context.contentResolver.query(base, cols, where + dated, args,
            "$taken DESC, $id DESC") ?: return mapOf("status" to "FAILED")
        ordered.use { c ->
            while (c.moveToNext() && items.size < limit) {
                val modified = if (c.isNull(4)) 0L else c.getLong(4) * 1000
                items += mapOf(
                    "id" to c.getLong(0), "name" to (c.getString(1) ?: ""), "album" to (c.getString(2) ?: ""),
                    "taken" to (if (c.isNull(3) || c.getLong(3) == 0L) modified else c.getLong(3)),
                    "photoVersion" to versionOfPhoto(c),
                )
            }
        }
        return mapOf("status" to "OK", "items" to items)
    }

    /** One photo as a JPEG no longer than [side] on its long edge. */
    private fun photo(context: Context, id: Long, side: Int, versioned: Boolean): Map<String, Any?> {
        if (!unlocked(context)) return mapOf("status" to "LOCKED")
        photoAccessBlock(context)?.let { return mapOf("status" to it) }
        if (id < 0) return mapOf("status" to "FAILED")
        val uri = ContentUris.withAppendedId(MediaStore.Images.Media.EXTERNAL_CONTENT_URI, id)
        val version = if (versioned) photoIndexVersion(context, id) else null
        if (versioned && version == null) return mapOf("status" to "GONE")
        val stampBefore = if (versioned) com.local.haley.agent.HaleyMediaTrash.stamp(context, uri.toString()) else null
        val bounds = android.graphics.BitmapFactory.Options().apply { inJustDecodeBounds = true }
        context.contentResolver.openInputStream(uri)?.use { android.graphics.BitmapFactory.decodeStream(it, null, bounds) }
        if (bounds.outWidth <= 0 || bounds.outHeight <= 0) return mapOf("status" to "GONE")
        var sample = 1
        while (maxOf(bounds.outWidth, bounds.outHeight) / (sample * 2) >= side) sample *= 2
        val opts = android.graphics.BitmapFactory.Options().apply { inSampleSize = sample }
        val bm = context.contentResolver.openInputStream(uri)?.use { android.graphics.BitmapFactory.decodeStream(it, null, opts) }
            ?: return mapOf("status" to "GONE")
        val out = java.io.ByteArrayOutputStream()
        try {
            // BitmapFactory returns stored pixels, not the orientation shown in Android Photos.
            // Correct them before JPEG encoding discards the original orientation metadata.
            val orientation = context.contentResolver.openInputStream(uri)?.use {
                com.local.haley.agent.HaleyPhotoOrientation.read(it)
            } ?: return mapOf("status" to "GONE")
            val upright = com.local.haley.agent.HaleyPhotoOrientation.upright(bm, orientation)
            try {
                val scale = side.toFloat() / maxOf(upright.width, upright.height)
                val fit = if (scale < 1f) android.graphics.Bitmap.createScaledBitmap(
                    upright, (upright.width * scale).toInt().coerceAtLeast(1),
                    (upright.height * scale).toInt().coerceAtLeast(1), true) else upright
                try {
                    if (!fit.compress(android.graphics.Bitmap.CompressFormat.JPEG, 88, out)) {
                        return mapOf("status" to "FAILED")
                    }
                } finally {
                    if (fit !== upright) fit.recycle()
                }
            } finally {
                if (upright !== bm) upright.recycle()
            }
        } finally {
            bm.recycle()
        }
        val stampAfter = if (stampBefore != null) com.local.haley.agent.HaleyMediaTrash.stamp(context, uri.toString()) else null
        val stamp = stampAfter?.takeIf { it == stampBefore }
        if (!unlocked(context)) return mapOf("status" to "LOCKED")
        photoAccessBlock(context)?.let { return mapOf("status" to it) }
        if (versioned && photoIndexVersion(context, id) != version) return mapOf("status" to "PHOTO_CHANGED")
        return mapOf("status" to "OK", "jpeg" to out.toByteArray(),
            "stamp" to stamp, "photoVersion" to version)
    }

    private fun photoReceipt(context: Context, out: Map<String, Any?>): Map<String, Any?> {
        if (!unlocked(context)) return mapOf("status" to "LOCKED")
        photoAccessBlock(context)?.let { return mapOf("status" to it) }
        return out
    }

    private fun photoColumns(): Array<String> {
        val cols = arrayOf(MediaStore.Images.Media._ID, MediaStore.Images.Media.DISPLAY_NAME,
            MediaStore.Images.Media.BUCKET_DISPLAY_NAME, MediaStore.Images.Media.DATE_TAKEN,
            MediaStore.Images.Media.DATE_MODIFIED, MediaStore.Images.Media.DATE_ADDED, MediaStore.Images.Media.SIZE)
        return if (Build.VERSION.SDK_INT >= 30) cols + MediaStore.Images.Media.GENERATION_MODIFIED else cols
    }

    /** Stable source revision, not the trash identity (which must survive a trash transition).
     * Modern Android contributes its MediaStore generation; older phones use time/size metadata. */
    private fun versionOfPhoto(c: android.database.Cursor): Long {
        val metadata = listOf(c.getLong(0), c.getString(1) ?: "", c.getString(2) ?: "",
            c.getLong(3), c.getLong(4), c.getLong(5), c.getLong(6),
            if (c.columnCount > 7) c.getLong(7) else 0L)
        val bytes = java.security.MessageDigest.getInstance("SHA-256")
            .digest(metadata.joinToString("\u0000").toByteArray(Charsets.UTF_8))
        // Zero remains reserved for an older unversioned description.
        return (java.nio.ByteBuffer.wrap(bytes).long and Long.MAX_VALUE).coerceAtLeast(1L)
    }

    internal fun photoIndexVersion(context: Context, id: Long): Long? {
        if (id < 0 || !unlocked(context) || photoAccessBlock(context) != null) return null
        val uri = ContentUris.withAppendedId(MediaStore.Images.Media.EXTERNAL_CONTENT_URI, id)
        return try {
            context.contentResolver.query(uri, photoColumns(), null, null, null)
                ?.use { if (it.moveToFirst()) versionOfPhoto(it) else null }
        } catch (_: Exception) { null }
    }

    internal fun currentPhotoVersions(context: Context, expected: Map<*, *>, max: Int): String {
        if (!unlocked(context)) return "LOCKED"
        photoAccessBlock(context)?.let { return it }
        if (expected.size !in 1..max) return "BAD_REQUEST"
        for ((key, value) in expected) {
            val id = (key as? String)?.toLongOrNull()
            val version = if (value is Long || value is Int) (value as Number).toLong() else null
            if (id == null || id < 0 || version == null || version <= 0) return "BAD_REQUEST"
            val current = photoIndexVersion(context, id)
            if (!unlocked(context)) return "LOCKED"
            photoAccessBlock(context)?.let { return it }
            if (current == null) return "GONE"
            if (current != version) return "PHOTO_CHANGED"
        }
        return "OK"
    }

    internal fun photoAccessBlock(context: Context): String? {
        fun has(p: String) = context.checkSelfPermission(p) == PackageManager.PERMISSION_GRANTED
        if (Build.VERSION.SDK_INT < 33) {
            return if (has(android.Manifest.permission.READ_EXTERNAL_STORAGE)) null else "NEEDS_PERMISSION"
        }
        if (has("android.permission.READ_MEDIA_IMAGES")) return null
        if (Build.VERSION.SDK_INT < 34 || !has("android.permission.READ_MEDIA_VISUAL_USER_SELECTED")) {
            return "NEEDS_PERMISSION"
        }
        // Independent all-files manager access can bypass MediaStore's selected filter.
        // Never scan a potentially wider library while the owner chose selected photos.
        return if (Environment.isExternalStorageManager()) "PHOTO_SCOPE_CONFLICT" else null
    }

    private fun granted(context: Context, kind: String): Boolean {
        if (Build.VERSION.SDK_INT >= 30 && Environment.isExternalStorageManager()) return true
        fun has(p: String) = context.checkSelfPermission(p) == PackageManager.PERMISSION_GRANTED
        if (Build.VERSION.SDK_INT >= 33) {
            return when (kind) {
                "audio" -> has("android.permission.READ_MEDIA_AUDIO")
                "video" -> has("android.permission.READ_MEDIA_VIDEO")
                else -> has("android.permission.READ_MEDIA_AUDIO") || has("android.permission.READ_MEDIA_VIDEO")
            }
        }
        return has(android.Manifest.permission.READ_EXTERNAL_STORAGE)
    }

    private data class Offered(val kind: String, val size: Long, val changed: Long, val until: Long)
    private fun unlocked(context: Context): Boolean {
        val keyguard = context.getSystemService(KeyguardManager::class.java) ?: return false
        return !keyguard.isDeviceLocked && !keyguard.isKeyguardLocked
    }

    /** {status: OK, items: [...]} with up to 300 visible matching candidates. */
    private fun search(context: Context, rawWords: List<String>, kind: String,
                       offered: MutableMap<String, Offered>): Map<String, Any?> {
        if (!unlocked(context)) return mapOf("status" to "LOCKED")
        if (kind !in setOf("any", "audio", "video")) return mapOf("status" to "FAILED")
        val audio = kind != "video" && granted(context, "audio")
        val video = kind != "audio" && granted(context, "video")
        if (!audio && !video) return mapOf("status" to "NEEDS_PERMISSION")
        val until = SystemClock.elapsedRealtime() + 120_000L
        val words = rawWords.map { it.trim() }.filter { it.length >= 2 }.take(8)
        val items = ArrayList<Map<String, Any?>>()
        fun query(base: Uri, isVideo: Boolean) {
            val cols = mutableListOf(
                MediaStore.MediaColumns._ID, MediaStore.MediaColumns.TITLE, MediaStore.MediaColumns.DISPLAY_NAME,
                MediaStore.MediaColumns.MIME_TYPE, MediaStore.MediaColumns.DURATION,
                MediaStore.MediaColumns.SIZE, MediaStore.MediaColumns.DATE_MODIFIED,
            )
            val searchCols = mutableListOf(MediaStore.MediaColumns.TITLE, MediaStore.MediaColumns.DISPLAY_NAME)
            if (!isVideo) {
                cols += listOf(MediaStore.Audio.AudioColumns.ARTIST, MediaStore.Audio.AudioColumns.ALBUM)
                searchCols += listOf(MediaStore.Audio.AudioColumns.ARTIST, MediaStore.Audio.AudioColumns.ALBUM)
            }
            if (Build.VERSION.SDK_INT >= 29) cols += MediaStore.MediaColumns.RELATIVE_PATH
            val clauses = ArrayList<String>()
            val args = ArrayList<String>()
            for (w in words) for (c in searchCols) { clauses += "$c LIKE ?"; args += "%$w%" }
            val selection = if (clauses.isEmpty()) null else clauses.joinToString(" OR ")
            context.contentResolver.query(base, cols.toTypedArray(), selection, args.toTypedArray(),
                "${MediaStore.MediaColumns.DATE_MODIFIED} DESC")?.use { c ->
                while (c.moveToNext() && items.size < 300) {
                    fun s(col: String): String? = c.getColumnIndex(col).let { if (it < 0) null else c.getString(it) }
                    val id = c.getLong(c.getColumnIndexOrThrow(MediaStore.MediaColumns._ID))
                    val uri = ContentUris.withAppendedId(base, id).toString()
                    offered[uri] = Offered(if (isVideo) "video" else "audio",
                        s(MediaStore.MediaColumns.SIZE)?.toLongOrNull() ?: -1L,
                        s(MediaStore.MediaColumns.DATE_MODIFIED)?.toLongOrNull() ?: -1L, until)
                    items += mapOf(
                        "uri" to uri,
                        "title" to s(MediaStore.MediaColumns.TITLE),
                        "file" to s(MediaStore.MediaColumns.DISPLAY_NAME),
                        "artist" to if (isVideo) null else s(MediaStore.Audio.AudioColumns.ARTIST)?.takeUnless { it == "<unknown>" },
                        "album" to if (isVideo) null else s(MediaStore.Audio.AudioColumns.ALBUM),
                        "mime" to s(MediaStore.MediaColumns.MIME_TYPE),
                        "durationMs" to (s(MediaStore.MediaColumns.DURATION)?.toLongOrNull() ?: -1L),
                        "folder" to s(MediaStore.MediaColumns.RELATIVE_PATH),
                        "kind" to if (isVideo) "video" else "audio",
                        "stamp" to com.local.haley.agent.HaleyMediaTrash.stamp(context, uri),
                    )
                }
            }
        }
        if (audio) query(MediaStore.Audio.Media.EXTERNAL_CONTENT_URI, false)
        if (video) query(MediaStore.Video.Media.EXTERNAL_CONTENT_URI, true)
        if (!unlocked(context)) {
            offered.clear()
            return mapOf("status" to "LOCKED")
        }
        return mapOf("status" to "OK", "items" to items)
    }

    /** Copies a library item into the studio folder; {status: OK, path} or FAILED. */
    private fun copy(context: Context, uri: String?, dest: String?, choice: Offered?): Map<String, Any?> {
        val failed = mapOf("status" to "FAILED")
        if (uri == null || dest == null || choice == null || choice.size <= 0 ||
            SystemClock.elapsedRealtime() >= choice.until) return failed
        if (!unlocked(context)) return mapOf("status" to "LOCKED")
        if (!granted(context, choice.kind)) return mapOf("status" to "NEEDS_PERMISSION")
        fun stillGranted() = unlocked(context) && granted(context, choice.kind)
        val root = File(context.filesDir, "haley/studio")
        val out = StudioImportBoundary.target(root, dest) ?: return failed
        val source = Uri.parse(uri)
        val resolver = context.contentResolver
        fun stillSame(): Boolean {
            val cols = arrayOf(MediaStore.MediaColumns.SIZE, MediaStore.MediaColumns.DATE_MODIFIED)
            return resolver.query(source, cols, null, null, null)?.use {
                it.moveToFirst() && !it.isNull(0) && !it.isNull(1) &&
                    it.getLong(0) == choice.size && it.getLong(1) == choice.changed
            } == true
        }
        if (!root.isDirectory || root.usableSpace < choice.size || !stillSame()) return failed
        val stage = File.createTempFile(".studio-import-", ".part", root)
        try {
            var size = 0L
            resolver.openInputStream(source)?.use { input ->
                stage.outputStream().use { output ->
                    val buf = ByteArray(64 * 1024)
                    while (true) {
                        val count = input.read(buf)
                        if (count < 0) break
                        size += count
                        if (size > choice.size) return failed
                        output.write(buf, 0, count)
                    }
                }
            } ?: return failed
            if (size != choice.size || !stillGranted() || !stillSame()) return failed
            Files.move(stage.toPath(), out.toPath()) // no replacement, even if an item appeared meanwhile
            return mapOf("status" to "OK", "path" to out.absolutePath, "bytes" to size)
        } finally {
            stage.delete()
        }
    }
}
