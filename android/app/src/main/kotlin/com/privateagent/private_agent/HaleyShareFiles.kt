package com.privateagent.private_agent

import android.app.Activity
import android.app.KeyguardManager
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.provider.OpenableColumns
import android.widget.Toast
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import org.json.JSONObject
import java.io.File
import java.util.UUID
import java.util.concurrent.Executors

/**
 * Share to Haley from any app: pictures, PDFs, documents, audio and several files at once.
 * Android's share sheet hands the files to [HaleyShareFilesActivity], which copies them into
 * Haley's private storage (files/share-inbox) and brings Haley forward. Nothing is read, sent
 * or acted on here: the owner chooses what to do with each file in Haley. Shared text keeps its
 * own route (HaleyShareInbox in MainActivity). Files stay until the owner removes them or they
 * are older than a week.
 */
internal object HaleyShareFiles {
    const val MAX_FILES = 20
    const val MAX_FILE = 64L * 1024 * 1024
    const val MAX_INBOX = 256L * 1024 * 1024
    private const val MAX_BYTES_TO_DART = 16 * 1024 * 1024
    private const val KEEP_MS = 7L * 24 * 3600 * 1000
    private val ID = Regex("[a-f0-9]{12}")

    @Volatile private var channel: MethodChannel? = null
    private val main = Handler(Looper.getMainLooper())

    fun inbox(context: Context) = File(context.filesDir, "share-inbox").apply { mkdirs() }

    /** The stored file for an id, or null; ids are generated here and never a path. */
    fun file(context: Context, id: String): File? {
        if (!ID.matches(id)) return null
        return File(inbox(context), id).listFiles()?.firstOrNull { it.isFile && it.name != "meta.json" }
    }

    fun register(activity: Activity, messenger: BinaryMessenger) {
        val ch = MethodChannel(messenger, "haley/share_files")
        channel = ch
        ch.setMethodCallHandler(handler(activity.applicationContext))
    }

    fun handler(ctx: Context) = MethodChannel.MethodCallHandler { call, result ->
            when (call.method) {
                "list" -> result.success(list(ctx))
                "sizeOf" -> {
                    val id = call.argument<String>("id")
                    val name = call.argument<String>("name")
                    val at = call.argument<Number>("at")?.toLong()
                    val size = call.argument<Number>("size")?.toLong()
                    result.success(if (id == null || name == null || at == null || size == null) null
                        else sizeOf(ctx, id, name, at, size))
                }
                "mediaPath" -> result.success(mediaPath(ctx, call.argument<String>("id") ?: ""))
                "readAloud" -> result.success(readAloud(ctx, call.argument<String>("id") ?: ""))
                "bytes" -> {
                    val f = file(ctx, call.argument<String>("id") ?: "")
                    result.success(if (f == null || f.length() > MAX_BYTES_TO_DART) null else f.readBytes())
                }
                "remove" -> {
                    val id = call.argument<String>("id") ?: ""
                    result.success(ID.matches(id) && File(inbox(ctx), id).deleteRecursively())
                }
                "clear" -> result.success(inbox(ctx).listFiles()?.all { it.deleteRecursively() } ?: true)
                else -> result.notImplemented()
            }
        }

    /** The existing reader receives an exact app-private copy, never sender content as an instruction. */
    private fun readAloud(context: Context, id: String): String? {
        val (file, mime) = liveCopy(context, id) ?: return null
        val ext = com.local.haley.agent.reader.HaleyBookText.ext(file.name)
        val supported = ext in com.local.haley.agent.reader.HaleyBookText.READABLE ||
            ext in setOf("csv", "tsv")
        if (!supported || mime.startsWith("image/") || mime.startsWith("video/") ||
            mime.startsWith("audio/") || (ext == "pdf" && Build.VERSION.SDK_INT < 35)) return null
        val uri = runCatching {
            androidx.core.content.FileProvider.getUriForFile(context, context.packageName + ".fileprovider", file)
        }.getOrNull() ?: return null
        val revision = file.lastModified()
        val length = file.length()
        return com.local.haley.agent.reader.HaleyReader.get(context).openFile(uri, file.name, {
            liveCopy(context, id)?.first == file && file.lastModified() == revision && file.length() == length
        }, false)
    }

    /** The exact local audio/video copy for the visibly selected inbox item. No source URI. */
    private fun mediaPath(context: Context, id: String): String? {
        val (file, mime) = liveCopy(context, id) ?: return null
        return file.path.takeIf { mime.startsWith("audio/") || mime.startsWith("video/") }
    }

    /** Confirm only the selected inbox receipt, without reading the owner's file. */
    private fun sizeOf(context: Context, id: String, name: String, at: Long, size: Long): Long? {
        val lock = context.getSystemService(KeyguardManager::class.java) ?: return null
        if (lock.isDeviceLocked || lock.isKeyguardLocked || !ID.matches(id) || size !in 0..MAX_FILE) return null
        return runCatching {
            val root = inbox(context).canonicalFile
            val dir = File(root, id).canonicalFile
            if (dir.parentFile != root || dir.name != id) return null
            val file = File(dir, name)
            if (file.name != name || file.name == "meta.json" || file.canonicalFile.parentFile != dir) return null
            val meta = JSONObject(File(dir, "meta.json").readText())
            val age = System.currentTimeMillis() - at
            if (age !in 0..KEEP_MS || meta.optLong("at") != at) return null
            val attributes = java.nio.file.Files.readAttributes(file.toPath(),
                java.nio.file.attribute.BasicFileAttributes::class.java, java.nio.file.LinkOption.NOFOLLOW_LINKS)
            attributes.size().takeIf {
                !lock.isDeviceLocked && !lock.isKeyguardLocked && attributes.isRegularFile && it == size
            }
        }.getOrNull()
    }

    private fun liveCopy(context: Context, id: String): Pair<File, String>? {
        val lock = context.getSystemService(KeyguardManager::class.java) ?: return null
        if (lock.isDeviceLocked || lock.isKeyguardLocked) return null
        val file = file(context, id) ?: return null
        return runCatching {
            val dir = file.parentFile ?: return null
            val meta = JSONObject(File(dir, "meta.json").readText())
            val mime = meta.optString("mime").lowercase()
            val age = System.currentTimeMillis() - meta.optLong("at")
            file.canonicalFile.takeIf {
                age in 0..KEEP_MS && file.length() in 1..MAX_FILE &&
                    it.parentFile == dir.absoluteFile && dir.parentFile == inbox(context).absoluteFile
            }?.let { it to mime }
        }.getOrNull()
    }

    fun list(context: Context): List<Map<String, Any>> {
        val now = System.currentTimeMillis()
        val out = mutableListOf<Map<String, Any>>()
        for (dir in inbox(context).listFiles().orEmpty()) {
            val meta = runCatching { JSONObject(File(dir, "meta.json").readText()) }.getOrNull()
            val f = file(context, dir.name)
            if (meta == null || f == null) { dir.deleteRecursively(); continue }
            val at = meta.optLong("at")
            if (now - at > KEEP_MS) { dir.deleteRecursively(); continue }
            out += mapOf("id" to dir.name, "name" to f.name, "mime" to meta.optString("mime"),
                "size" to f.length(), "at" to at, "from" to meta.optString("from"))
        }
        return out.sortedByDescending { it["at"] as Long }
    }

    private fun used(context: Context) = inbox(context).walkTopDown().filter { it.isFile }.sumOf { it.length() }

    private fun safeName(raw: String?, mime: String?): String {
        val base = (raw ?: "").substringAfterLast('/').replace(Regex("[^A-Za-z0-9 ._()\\-]"), "_").trim().take(120)
        if (base.isNotEmpty() && base != "." && base != "..") return base
        val ext = when {
            mime == null -> "bin"
            mime == "application/pdf" -> "pdf"
            mime.startsWith("image/") -> mime.substringAfter('/').substringBefore('+').let { if (it == "jpeg") "jpg" else it }
            mime.startsWith("text/") -> "txt"
            else -> mime.substringAfter('/').take(8)
        }
        return "shared.$ext"
    }

    private fun isOwnProvider(context: Context, uri: Uri): Boolean {
        val authority = (uri.authority ?: return true).substringAfterLast('@')
        if (authority.startsWith(context.packageName)) return true
        val owner = runCatching { context.packageManager.resolveContentProvider(authority, 0)?.packageName }.getOrNull()
        return owner == context.packageName
    }

    /** Copies what was shared. Returns how many files were kept and why any were not. */
    fun accept(context: Context, uris: List<Uri>, intentType: String?, from: String?, ownFiles: Boolean = false): Pair<Int, String?> {
        var kept = 0
        var problem: String? = null
        for (uri in uris.take(MAX_FILES)) {
            if (uri.scheme != "content") { problem = "Only shared files can be kept."; continue }
            // Another app could name one of Haley's own provider paths and have Haley copy her private
            // files (her ADB key, memory) into the inbox. Only Haley's own panel shares her files (security sweep S-7, Dec 9).
            // A "userId@" prefix (content://0@authority/...) still reaches the same provider, so compare the
            // authority without it, and ask Android who owns that provider rather than trusting its name.
            if (!ownFiles && isOwnProvider(context, uri)) { problem = "Only shared files can be kept."; continue }
            val cr = context.contentResolver
            val mime = runCatching { cr.getType(uri) }.getOrNull() ?: intentType
            val (name, size) = runCatching {
                cr.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME, OpenableColumns.SIZE), null, null, null)?.use {
                    if (it.moveToFirst()) Pair(it.getString(0), if (it.isNull(1)) -1L else it.getLong(1)) else null
                }
            }.getOrNull() ?: Pair(null, -1L)
            if (size > MAX_FILE) { problem = "A file was over 64 MB."; continue }
            if (used(context) + maxOf(size, 0) > MAX_INBOX) { problem = "Haley's share inbox is full. Remove some files first."; break }
            val id = UUID.randomUUID().toString().replace("-", "").take(12)
            val dir = File(inbox(context), id).apply { mkdirs() }
            val out = File(dir, safeName(name, mime))
            val ok = runCatching {
                cr.openInputStream(uri)?.use { input ->
                    out.outputStream().use { w ->
                        val buf = ByteArray(256 * 1024)
                        var total = 0L
                        while (true) {
                            val n = input.read(buf)
                            if (n < 0) break
                            total += n
                            if (total > MAX_FILE) return@runCatching false
                            w.write(buf, 0, n)
                        }
                    }
                    true
                } ?: false
            }.getOrDefault(false)
            if (!ok || out.length() == 0L) { dir.deleteRecursively(); problem = problem ?: "A file could not be read."; continue }
            File(dir, "meta.json").writeText(JSONObject().put("mime", mime ?: "").put("at", System.currentTimeMillis())
                .put("from", from ?: "").toString())
            kept++
        }
        if (uris.size > MAX_FILES) problem = "Only the first $MAX_FILES files were kept."
        if (kept > 0) main.post { channel?.invokeMethod("arrived", kept) }
        return Pair(kept, problem)
    }
}

/** The share-sheet entry for files. Translucent, no screen of its own; it copies and hands over. */
class HaleyShareFilesActivity : Activity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        val intent = intent
        val uris = streams(intent)
        if (uris.isEmpty()) { finish(); return }
        val from = referrer?.host
        val app = applicationContext
        val type = intent.type
        Executors.newSingleThreadExecutor().execute {
            val (kept, problem) = HaleyShareFiles.accept(app, uris, type, from)
            runOnUiThread {
                val words = when {
                    kept == 0 -> problem ?: "Nothing could be shared with Haley."
                    problem != null -> "Shared $kept with Haley. $problem"
                    else -> if (kept == 1) "Shared with Haley." else "Shared $kept files with Haley."
                }
                Toast.makeText(app, words, Toast.LENGTH_LONG).show()
                if (kept > 0) {
                    com.local.haley.agent.HaleyScreen.intent(this@HaleyShareFilesActivity)?.let {
                        it.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_REORDER_TO_FRONT)
                        it.putExtra("haley_shared_files", kept)
                        startActivity(it)
                    }
                }
                finish()
            }
        }
    }

    @Suppress("DEPRECATION")
    private fun streams(intent: Intent?): List<Uri> = runCatching {
        when (intent?.action) {
            Intent.ACTION_SEND -> listOfNotNull(
                if (Build.VERSION.SDK_INT >= 33) intent.getParcelableExtra(Intent.EXTRA_STREAM, Uri::class.java)
                else intent.getParcelableExtra(Intent.EXTRA_STREAM) as? Uri)
            Intent.ACTION_SEND_MULTIPLE ->
                (if (Build.VERSION.SDK_INT >= 33) intent.getParcelableArrayListExtra(Intent.EXTRA_STREAM, Uri::class.java)
                else intent.getParcelableArrayListExtra<Uri>(Intent.EXTRA_STREAM)).orEmpty()
            else -> emptyList()
        }
    }.getOrDefault(emptyList())
}
