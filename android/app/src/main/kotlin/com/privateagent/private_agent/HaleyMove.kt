package com.privateagent.private_agent

import android.app.Activity
import android.content.Context
import android.content.Intent
import android.content.SharedPreferences
import android.net.Uri
import android.os.StatFs
import android.provider.DocumentsContract
import android.provider.OpenableColumns
import com.local.haley.agent.HaleySensorRecord
import com.local.haley.agent.memory.AndroidKeystoreAead
import com.local.haley.agent.memory.SealedMemoryStore
import com.local.haley.agent.move.MoveArchive
import com.local.haley.agent.move.MoveMemoryPayload
import com.local.haley.agent.move.MovePolicy
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import java.io.FileInputStream
import java.io.FileOutputStream
import java.io.InputStream
import java.util.concurrent.Executors

/**
 * "Bring my Haley over" (haley/move): everything Haley knows goes into one file sealed with six
 * words, and another copy of Haley takes it in. MoveArchive is the file, MovePolicy says what goes.
 *
 * Going out, what this copy keeps sealed is opened in memory and sealed again for the file; it is
 * never written in the clear. The finished file is read back in full before it counts.
 *
 * Coming in, nothing changes while the file is read: every part is put ready beside the real ones,
 * already sealed with this copy's own key. Only when the last byte has been checked is the "ready"
 * mark written, and Haley starts again. [apply] then puts the parts in place before anything else
 * has read them. Each part is moved once, so a start that is cut short carries on at the next one.
 */
internal object HaleyMove {
    const val REQUEST = 7341
    private const val MAX_VERSION = MoveMemoryPayload.LONG_FACT_ARCHIVE_VERSION
    private const val SEALED = "hs1:"
    private const val DART = "flutter."
    /** What came over, for the screen that says what is left to do. */
    private const val DONE = "flutter.haley_move_result_v1"
    private val worker = Executors.newSingleThreadExecutor()
    private var pending: MethodChannel.Result? = null
    @Volatile private var part = ""
    @Volatile private var done = 0L
    @Volatile private var total = 0L

    private fun stage(c: Context) = File(c.noBackupFilesDir, "haley-move")

    private fun root(c: Context, r: MovePolicy.Root): File = when (r) {
        MovePolicy.Root.FILES -> c.filesDir
        MovePolicy.Root.NO_BACKUP -> c.noBackupFilesDir
        MovePolicy.Root.FLUTTER -> c.getDir("flutter", Context.MODE_PRIVATE)
    }

    private fun prefs(c: Context, name: String): SharedPreferences = c.getSharedPreferences(name, Context.MODE_PRIVATE)
    private fun memory(dir: File) = SealedMemoryStore(dir, "owner_memory", AndroidKeystoreAead.getOrCreate(false))

    fun register(activity: Activity, messenger: BinaryMessenger) {
        val app = activity.applicationContext
        MethodChannel(messenger, "haley/move").setMethodCallHandler { call, result ->
            fun reply(work: () -> Map<String, Any>) = worker.execute {
                val out = try {
                    work()
                } catch (e: MoveArchive.Refused) {
                    mapOf("status" to e.why.name)
                } catch (e: Exception) {
                    mapOf("status" to "FAILED", "why" to e.javaClass.simpleName)
                }
                activity.runOnUiThread { result.success(out) }
            }
            when (call.method) {
                "about" -> reply { about(app) }
                "pick" -> {
                    if (pending != null) { result.success(null); return@setMethodCallHandler }
                    pending = result
                    val out = call.argument<Boolean>("create") == true
                    try {
                        activity.startActivityForResult(
                            Intent(if (out) Intent.ACTION_CREATE_DOCUMENT else Intent.ACTION_OPEN_DOCUMENT)
                                .addCategory(Intent.CATEGORY_OPENABLE).setType("application/octet-stream".takeIf { out } ?: "*/*")
                                .apply { if (out) putExtra(Intent.EXTRA_TITLE, "My Haley.haleymove") }, REQUEST)
                    } catch (_: RuntimeException) {
                        pending = null
                        result.success(null)
                    }
                }
                "pack" -> {
                    val uri = call.argument<String>("uri")?.let(Uri::parse)
                    val words = call.argument<String>("words") ?: ""
                    if (uri == null || words.isBlank()) { result.success(mapOf("status" to "FAILED")); return@setMethodCallHandler }
                    val had = call.argument<List<String>>("had") ?: emptyList()
                    reply { pack(app, uri, words, call.argument<Boolean>("keys") == true, call.argument<Boolean>("telegram") == true, had) }
                }
                "unpack" -> {
                    val uri = call.argument<String>("uri")?.let(Uri::parse)
                    val words = call.argument<String>("words") ?: ""
                    if (uri == null || words.isBlank()) { result.success(mapOf("status" to "FAILED")); return@setMethodCallHandler }
                    reply { unpack(app, uri, words) }
                }
                "progress" -> result.success(mapOf("part" to part, "done" to done, "total" to total))
                "restart" -> {
                    // Only with a checked move waiting; the new start puts it in place.
                    val open = activity.packageManager.getLaunchIntentForPackage(activity.packageName)?.component
                    if (open == null || !File(stage(app), "ready").isFile) { result.success(false); return@setMethodCallHandler }
                    activity.startActivity(Intent.makeRestartActivityTask(open))
                    Runtime.getRuntime().exit(0)
                }
                "installed" -> result.success((call.arguments as? String)?.let { old ->
                    old != app.packageName && runCatching { app.packageManager.getPackageInfo(old, 0) }.isSuccess } ?: false)
                "appPage" -> {
                    val old = call.arguments as? String
                    runCatching { activity.startActivity(Intent(android.provider.Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.parse("package:$old"))) }
                    result.success(mapOf("status" to "OK"))
                }
                "discard" -> reply { stage(app).deleteRecursively(); mapOf("status" to "OK") }
                else -> result.notImplemented()
            }
        }
    }

    fun finish(resultCode: Int, data: Intent?) {
        val r = pending ?: return
        pending = null
        r.success(data?.data?.takeIf { resultCode == Activity.RESULT_OK }?.toString())
    }

    // ---- going out ----

    private fun files(c: Context): List<Triple<String, File, MovePolicy.Place>> = MovePolicy.PLACES.flatMap { p ->
        val top = File(root(c, p.root()), p.path())
        top.walkTopDown().filter { it.isFile && !it.name.endsWith(".tmp") && !it.name.endsWith(".part") && !it.name.endsWith(".lock") }
            .map { f -> Triple("file/" + p.key() + if (f == top) "" else "/" + f.relativeTo(top).invariantSeparatorsPath, f, p) }.toList()
    }

    private fun secretNames(c: Context, keys: Boolean, telegram: Boolean) = prefs(c, "haley_secrets").all.keys
        .filter { (keys && MovePolicy.isProviderKey(it)) || (telegram && it == "telegram_token") }

    /** What there is, before the owner decides. */
    private fun about(c: Context): Map<String, Any> {
        val f = files(c)
        return mapOf("status" to "OK", "files" to f.size, "bytes" to f.sumOf { it.second.length() },
            "keys" to secretNames(c, keys = true, telegram = false).size,
            "telegram" to secretNames(c, keys = false, telegram = true).isNotEmpty(),
            "ready" to File(stage(c), "ready").isFile)
    }

    private fun pack(c: Context, uri: Uri, words: String, keys: Boolean, telegram: Boolean, had: List<String>): Map<String, Any> {
        val missed = mutableListOf<String>()
        var whole = false
        try {
            part = "Getting everything together"; done = 0; total = 0
            val mem = memory(File(c.noBackupFilesDir, "haley-memory")).load()
            if (mem.status != SealedMemoryStore.Status.OK && mem.status != SealedMemoryStore.Status.EMPTY) {
                return mapOf("status" to "MEMORY")
            }
            val archiveVersion = MoveMemoryPayload.archiveVersion(mem.payload)
            val list = files(c)
            total = list.sumOf { it.second.length() }
            val out = c.contentResolver.openOutputStream(uri, "wt") ?: return mapOf("status" to "FAILED")
            var entries = 0
            MoveArchive.Writer(out.buffered(1 shl 20), words).use { w ->
                fun put(name: String, bytes: ByteArray) { w.entry(name, bytes); entries++ }
                put("manifest", JSONObject().put("version", archiveVersion).put("from", c.packageName)
                    .put("had", JSONArray(had)).toString().toByteArray())
                val mine = linkedMapOf<String, Any?>()
                for ((k, v) in prefs(c, MovePolicy.FLUTTER).all) {
                    val key = k.removePrefix(DART)
                    if (!MovePolicy.moves(key, telegram)) continue
                    if (v is String && v.startsWith(SEALED)) {
                        val plain = runCatching { HaleySecrets.open("pref:$key", v.removePrefix(SEALED)) }.getOrNull()
                        if (plain == null) missed += key else put("sealed/$key", plain.toByteArray())
                    } else if (v != null) mine[k] = v
                }
                put("prefs/" + MovePolicy.FLUTTER, MoveArchive.prefs(mine))
                for (name in MovePolicy.PREFS) {
                    val all = prefs(c, name).all.filterValues { it != null }
                    if (all.isNotEmpty()) put("prefs/$name", MoveArchive.prefs(all))
                }
                mem.payload?.let { put("memory", MoveMemoryPayload.forExport(it).toByteArray()) }
                for (n in secretNames(c, keys, telegram)) {
                    val v = runCatching { HaleySecrets.get(c, n) }.getOrNull()
                    if (v == null) missed += n else put("secret/$n", v.toByteArray())
                }
                // The record as the owner can still see it, delete markers included; held deleted rows never leave.
                for ((n, b) in HaleySensorRecord.moving(c)) put("sensorstore/$n", b)
                // A day of the earlier record that could not be brought into the store yet.
                for (day in HaleySensorRecord.days(c)) put("sensor/${day.name}", HaleySensorRecord.opened(day))
                part = "Writing your Haley"
                for ((name, f, _) in list) {
                    // Gone or grown since it was counted: a job finished meanwhile. The length is read now.
                    if (!f.isFile) continue
                    FileInputStream(f).use { w.entry(name, f.length(), Counted(it)) }
                    entries++
                }
                w.finish()
            }
            part = "Checking every part"; done = 0
            val back = c.contentResolver.openInputStream(uri) ?: return mapOf("status" to "FAILED")
            val read = back.use { MoveArchive.read(it.buffered(1 shl 20), words) { _, _, data ->
                val b = ByteArray(1 shl 16)
                val counted = Counted(data)
                while (counted.read(b, 0, b.size) >= 0) { /* every byte is checked as it is read */ }
            } }
            if (read != entries.toLong()) return mapOf("status" to "FAILED", "why" to "count")
            whole = true
            return mapOf("status" to "OK", "missed" to missed, "bytes" to total, "name" to nameOf(c, uri))
        } finally {
            part = ""
            // Half a Haley is worth nothing and only looks like one.
            if (!whole) runCatching { DocumentsContract.deleteDocument(c.contentResolver, uri) }
        }
    }

    private fun nameOf(c: Context, uri: Uri): String = runCatching {
        c.contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)?.use { if (it.moveToFirst()) it.getString(0) else null }
    }.getOrNull() ?: "My Haley.haleymove"

    private class Counted(private val from: InputStream) : InputStream() {
        override fun read(): Int = from.read().also { if (it >= 0) done++ }
        override fun read(b: ByteArray, off: Int, len: Int): Int = from.read(b, off, len).also { if (it > 0) done += it }
    }

    // ---- coming in ----

    private fun unpack(c: Context, uri: Uri, words: String): Map<String, Any> {
        val stage = stage(c)
        var good = false
        try {
            part = "Reading your Haley"; done = 0
            total = runCatching { c.contentResolver.openAssetFileDescriptor(uri, "r")?.use { it.length } }.getOrNull()?.coerceAtLeast(0) ?: 0
            stage.deleteRecursively()
            if (total > 0 && StatFs(c.noBackupFilesDir.path).availableBytes < total + (256L shl 20)) return mapOf("status" to "NO_ROOM")
            if (!stage.mkdirs()) return mapOf("status" to "FAILED", "why" to "stage")
            var manifest: JSONObject? = null
            var from = c.packageName
            val mine = linkedMapOf<String, Any>()
            val secrets = linkedMapOf<String, Any>()
            val skipped = mutableListOf<String>()
            val sensors = HashMap<String, ByteArray>()
            var pieces = 0
            var remembered = false
            val input = c.contentResolver.openInputStream(uri) ?: return mapOf("status" to "FAILED")
            input.use { raw -> MoveArchive.read(Counted(raw).buffered(1 shl 20), words) { name, size, data ->
                fun bytes(): ByteArray {
                    if (size > 64L shl 20) throw java.io.IOException("too large")
                    return data.readBytes()
                }
                val kind = name.substringBefore('/')
                val rest = name.substringAfter('/', "")
                if (manifest == null && kind != "manifest") throw java.io.IOException("no manifest")
                when (kind) {
                    "manifest" -> {
                        val m = JSONObject(String(bytes()))
                        if (m.getInt("version") > MAX_VERSION) throw Newer()
                        from = m.getString("from")
                        manifest = m
                    }
                    "prefs" -> when (rest) {
                        MovePolicy.FLUTTER -> for ((k, v) in MoveArchive.prefs(bytes())) {
                            if (MovePolicy.moves(k.removePrefix(DART), true)) mine[k] = v
                        }
                        in MovePolicy.PREFS -> write(File(stage, "prefs/$rest"), MoveArchive.prefs(MovePolicy.arriving(MoveArchive.prefs(bytes()), from, c.packageName)))
                        else -> skipped += name
                    }
                    "sealed" -> if (!MovePolicy.moves(rest, true)) skipped += name else mine[DART + rest] = SEALED + HaleySecrets.seal("pref:$rest", MovePolicy.rewrite(String(bytes()), from, c.packageName))
                    "memory" -> {
                        val snapshot = MoveMemoryPayload.forDestination(bytes())
                        if (MoveMemoryPayload.archiveVersion(snapshot) > manifest!!.getInt("version")) throw Newer()
                        if (memory(stage).commit(0, snapshot).status != SealedMemoryStore.Status.OK) throw java.io.IOException("memory")
                        remembered = true
                    }
                    "secret" -> if (MovePolicy.isProviderKey(rest) || rest == "telegram_token") secrets[rest] = HaleySecrets.seal(rest, String(bytes())) else skipped += name
                    "sensorstore" -> if (Regex("[A-Za-z0-9_.-]{1,64}(/[A-Za-z0-9_.-]{1,64})?").matches(rest)) sensors[rest] = bytes() else skipped += name
                    "sensor" -> if (Regex("\\d{4}-\\d{2}-\\d{2}\\.rec").matches(rest)) write(File(stage, "sensor/$rest"), HaleySensorRecord.sealed(bytes())) else skipped += name
                    "file" -> {
                        val place = MovePolicy.placeOf(rest)
                        if (place == null || !MovePolicy.safe(rest)) skipped += name
                        else {
                            val f = File(stage, "files/$rest")
                            f.parentFile?.mkdirs()
                            // Haley's own notes beside the pictures may name a place inside the old copy.
                            if (place.rewrite() && size < 8L shl 20 && f.extension in setOf("json", "meta")) {
                                f.writeBytes(MovePolicy.rewrite(String(bytes()), from, c.packageName).toByteArray())
                            } else {
                                FileOutputStream(f).use { data.copyTo(it, 1 shl 16) }
                            }
                            pieces++
                        }
                    }
                    else -> skipped += name
                }
            } }
            // Everything above is checked now, to the last byte.
            part = "Putting it ready"
            val arriving = MovePolicy.arriving(mine, from, c.packageName)
            arriving[DONE] = JSONObject().put("at", System.currentTimeMillis()).put("from", from)
                .put("had", manifest?.optJSONArray("had") ?: JSONArray()).put("memory", remembered)
                .put("settings", mine.size).put("files", pieces).put("keys", secrets.size).put("skipped", JSONArray(skipped)).toString()
            if (sensors.isNotEmpty()) HaleySensorRecord.arriving(c, File(stage, "sensor-store"), sensors)
            write(File(stage, "prefs/" + MovePolicy.FLUTTER), MoveArchive.prefs(arriving))
            if (secrets.isNotEmpty()) write(File(stage, "prefs/haley_secrets"), MoveArchive.prefs(secrets))
            write(File(stage, "ready"), from.toByteArray())
            good = true
            return mapOf("status" to "OK", "memory" to remembered, "files" to pieces, "keys" to secrets.size, "skipped" to skipped)
        } catch (_: Newer) {
            return mapOf("status" to "NEWER")
        } finally {
            part = ""
            if (!good) stage.deleteRecursively()
        }
    }

    private class Newer : RuntimeException()

    private fun write(f: File, bytes: ByteArray) {
        f.parentFile?.mkdirs()
        FileOutputStream(f).use { it.write(bytes); it.fd.sync() }
    }

    /**
     * At the start of the main process, before anything has read a setting. Every step may be done
     * twice: settings are put again, and a folder that is already in place is no longer waiting.
     */
    fun apply(c: Context) {
        val stage = stage(c)
        if (!stage.exists()) return
        if (!File(stage, "ready").isFile) {
            Thread { stage.deleteRecursively() }.start() // an import that was cut off; nothing was changed
            return
        }
        val tries = File(stage, "tries")
        val n = if (tries.isFile) tries.length() else 0
        if (n >= 3) return // the screen offers to try again or to drop it
        tries.appendText("x")
        try {
            for (p in MovePolicy.PLACES) swap(stage, File(stage, "files/" + p.key()), File(root(c, p.root()), p.path()))
            swap(stage, File(stage, "owner_memory.sealed"), File(c.noBackupFilesDir, "haley-memory/owner_memory.sealed"))
            swap(stage, File(stage, "sensor"), File(c.filesDir, "sensor-record"))
            swap(stage, File(stage, "sensor-store"), File(c.filesDir, "sensor-store"))
            HaleySensorRecord.dropped()
            for (f in File(stage, "prefs").listFiles().orEmpty()) {
                val e = prefs(c, f.name).edit()
                for ((k, v) in MoveArchive.prefs(f.readBytes())) when (v) {
                    is Boolean -> e.putBoolean(k, v)
                    is Int -> e.putInt(k, v)
                    is Long -> e.putLong(k, v)
                    is Float -> e.putFloat(k, v)
                    is String -> e.putString(k, v)
                    is Set<*> -> e.putStringSet(k, v.mapTo(linkedSetOf()) { "$it" })
                }
                if (!e.commit()) throw java.io.IOException("settings")
            }
            if (!File(stage, "ready").delete()) throw java.io.IOException("mark")
            Thread { stage.deleteRecursively() }.start()
        } catch (_: Exception) {
            // The mark and the rest are still there: the next start carries on.
        }
    }

    private fun swap(stage: File, from: File, to: File) {
        if (!from.exists()) return
        val old = File(stage, "old/${System.nanoTime()}")
        old.parentFile?.mkdirs()
        to.parentFile?.mkdirs()
        if (to.exists() && !to.renameTo(old)) throw java.io.IOException(to.name)
        if (!from.renameTo(to)) throw java.io.IOException(from.name)
    }
}
