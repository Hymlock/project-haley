package com.privateagent.private_agent

import android.app.Activity
import android.os.Environment
import com.local.haley.agent.move.MoveMemoryPayload
import org.json.JSONObject
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.io.ByteArrayInputStream
import java.io.ByteArrayOutputStream
import java.io.File
import java.nio.ByteBuffer
import java.security.SecureRandom
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import java.util.concurrent.Executors
import java.util.zip.ZipEntry
import java.util.zip.ZipInputStream
import java.util.zip.ZipOutputStream
import javax.crypto.AEADBadTagException
import javax.crypto.Cipher
import javax.crypto.SecretKeyFactory
import javax.crypto.spec.GCMParameterSpec
import javax.crypto.spec.PBEKeySpec
import javax.crypto.spec.SecretKeySpec

/**
 * One-tap backup (haley/backup): Dart hands over the text parts (workflows, settings, memory);
 * they are zipped and sealed with the owner's passphrase (PBKDF2-HMAC-SHA256, 210,000 rounds,
 * AES-256-GCM) into Android/data/<app>/files/backups/ as .haleybackup files. Without the passphrase
 * the file is unreadable; a wrong passphrase or a changed byte fails the GCM check, and
 * nothing is restored. The passphrase is never stored. Opening returns the parts to Dart,
 * which shows them to the owner before anything is replaced.
 */
internal object HaleyBackupChannel {
    private val LEGACY_MAGIC = "HALEYBK1".toByteArray(Charsets.US_ASCII)
    private val LONG_FACT_MAGIC = "HALEYBK2".toByteArray(Charsets.US_ASCII)
    private const val ROUNDS = 210_000
    private const val MAX_PART = 16 * 1024 * 1024
    private const val MAX_FILE = 64L * 1024 * 1024
    private val worker = Executors.newSingleThreadExecutor()

    fun register(activity: Activity, messenger: BinaryMessenger) {
        val dir = File(activity.getExternalFilesDir(null) ?: activity.filesDir, "backups")
        MethodChannel(messenger, "haley/backup").setMethodCallHandler { call, result ->
            fun reply(work: () -> Any?) = worker.execute {
                val out = try { work() } catch (_: Exception) { mapOf("status" to "FAILED") }
                activity.runOnUiThread { result.success(out) }
            }
            when (call.method) {
                "export" -> {
                    val pass = call.argument<String>("passphrase")
                    @Suppress("UNCHECKED_CAST")
                    val parts = call.argument<Map<String, String>>("parts")
                    if (pass == null || pass.length < 8 || parts.isNullOrEmpty()) {
                        result.success(mapOf("status" to "BAD_REQUEST")); return@setMethodCallHandler
                    }
                    reply { export(dir, pass, parts) }
                }
                "list" -> reply { list(dir) }
                "open" -> {
                    val pass = call.argument<String>("passphrase")
                    val path = call.argument<String>("path")
                    if (pass == null || path == null) {
                        result.success(mapOf("status" to "BAD_REQUEST")); return@setMethodCallHandler
                    }
                    reply { open(File(path), pass) }
                }
                "delete" -> {
                    val f = call.argument<String>("path")?.let(::File)
                    result.success(f != null && f.parentFile?.canonicalPath == dir.canonicalPath &&
                        f.name.endsWith(".haleybackup") && f.delete())
                }
                else -> result.notImplemented()
            }
        }
    }

    private fun key(pass: String, salt: ByteArray, rounds: Int): SecretKeySpec {
        val spec = PBEKeySpec(pass.toCharArray(), salt, rounds, 256)
        try {
            val bytes = SecretKeyFactory.getInstance("PBKDF2WithHmacSHA256").generateSecret(spec).encoded
            return SecretKeySpec(bytes, "AES")
        } finally {
            spec.clearPassword()
        }
    }

    private fun memoryVersion(parts: Map<String, String>): Int = MoveMemoryPayload.archiveVersion(
        parts["memory.json"]?.let { JSONObject(it).getString("payload") }
    )

    private fun export(dir: File, pass: String, parts: Map<String, String>): Map<String, Any> {
        val magic = if (memoryVersion(parts) == MoveMemoryPayload.LONG_FACT_ARCHIVE_VERSION)
            LONG_FACT_MAGIC else LEGACY_MAGIC
        val zip = ByteArrayOutputStream()
        ZipOutputStream(zip).use { z ->
            for ((name, text) in parts) {
                if (!Regex("^[a-z0-9_]{1,40}\\.json$").matches(name)) continue
                z.putNextEntry(ZipEntry(name))
                z.write(text.toByteArray(Charsets.UTF_8))
                z.closeEntry()
            }
        }
        val random = SecureRandom()
        val salt = ByteArray(16).also(random::nextBytes)
        val iv = ByteArray(12).also(random::nextBytes)
        val header = ByteBuffer.allocate(magic.size + 4 + salt.size + iv.size)
            .put(magic).putInt(ROUNDS).put(salt).put(iv).array()
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.ENCRYPT_MODE, key(pass, salt, ROUNDS), GCMParameterSpec(128, iv))
        cipher.updateAAD(header) // the header cannot be swapped without failing the check
        val sealed = cipher.doFinal(zip.toByteArray())
        dir.mkdirs()
        val stamp = SimpleDateFormat("yyyy-MM-dd HHmm", Locale.ROOT).format(Date())
        var file = File(dir, "Haley backup $stamp.haleybackup")
        var n = 2
        while (file.exists()) file = File(dir, "Haley backup $stamp (${n++}).haleybackup")
        val tmp = File(dir, file.name + ".part")
        tmp.writeBytes(header + sealed)
        if (!tmp.renameTo(file)) { tmp.delete(); return mapOf("status" to "WRITE_FAILED") }
        return mapOf("status" to "OK", "path" to file.absolutePath, "name" to file.name, "size" to file.length())
    }

    /** Haley's own backups, plus any .haleybackup in Download the app may read. */
    private fun list(dir: File): Map<String, Any> {
        val download = Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_DOWNLOADS)
        val files = listOf(dir, download).flatMap { d ->
            d.listFiles { f -> f.isFile && f.name.endsWith(".haleybackup") }?.toList() ?: emptyList()
        }.distinctBy { it.canonicalPath }.sortedByDescending { it.lastModified() }
        return mapOf("status" to "OK", "items" to files.take(50).map {
            mapOf("path" to it.absolutePath, "name" to it.name, "size" to it.length(),
                "modified" to it.lastModified(), "own" to (it.parentFile?.canonicalPath == dir.canonicalPath))
        })
    }

    private fun open(file: File, pass: String): Map<String, Any> {
        if (!file.isFile || file.length() > MAX_FILE) return mapOf("status" to "NOT_FOUND")
        val all = file.readBytes()
        val magicSize = LEGACY_MAGIC.size
        val headerSize = magicSize + 4 + 16 + 12
        if (all.size < headerSize + 16) return mapOf("status" to "NOT_BACKUP")
        val magic = all.copyOfRange(0, magicSize)
        val version = when {
            magic.contentEquals(LEGACY_MAGIC) -> MoveMemoryPayload.LEGACY_ARCHIVE_VERSION
            magic.contentEquals(LONG_FACT_MAGIC) -> MoveMemoryPayload.LONG_FACT_ARCHIVE_VERSION
            else -> return mapOf("status" to "NOT_BACKUP")
        }
        val buf = ByteBuffer.wrap(all, magicSize, 4 + 16 + 12)
        val rounds = buf.int
        if (rounds !in 100_000..2_000_000) return mapOf("status" to "NOT_BACKUP")
        val salt = ByteArray(16).also { buf.get(it) }
        val iv = ByteArray(12).also { buf.get(it) }
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.DECRYPT_MODE, key(pass, salt, rounds), GCMParameterSpec(128, iv))
        cipher.updateAAD(all.copyOfRange(0, headerSize))
        val zip = try {
            cipher.doFinal(all, headerSize, all.size - headerSize)
        } catch (_: AEADBadTagException) {
            return mapOf("status" to "WRONG_PASSPHRASE")
        }
        val parts = mutableMapOf<String, String>()
        ZipInputStream(ByteArrayInputStream(zip)).use { z ->
            while (true) {
                val e = z.nextEntry ?: break
                if (e.isDirectory || !Regex("^[a-z0-9_]{1,40}\\.json$").matches(e.name)) continue
                val bytes = z.readBytes()
                if (bytes.size > MAX_PART) return mapOf("status" to "TOO_LARGE")
                parts[e.name] = String(bytes, Charsets.UTF_8)
            }
        }
        if (memoryVersion(parts) > version) return mapOf("status" to "NOT_BACKUP")
        return mapOf("status" to "OK", "parts" to parts)
    }
}
