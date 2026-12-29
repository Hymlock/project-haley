package com.privateagent.private_agent

import java.io.InputStream
import java.util.concurrent.CancellationException

/** One bounded, read-only content search. A name by itself never proves what is inside. */
internal class HaleyContentSearch(
    private val phrase: String,
    private val tick: (Long) -> Unit,
    private val now: () -> Long = System::nanoTime,
) {
    private var bytes = 0L
    private var candidates = 0
    private val started = now()
    var incomplete = false
        private set

    fun matches(
        extension: String,
        mime: String,
        size: Long,
        open: () -> InputStream?,
        extract: (() -> String?)?,
    ): Boolean {
        val ext = extension.lowercase()
        val text = ext !in documents && (mime.startsWith("text/") || ext in plain)
        if (!text && ext !in documents) return false
        val limit = if (text) 2_000_000L else 8_000_000L
        if (size !in 0L..limit || candidates >= 240 || bytes + size > 32_000_000L ||
            now() - started >= 5_000_000_000L || !text && extract == null) {
            incomplete = true
            return false
        }
        candidates++
        bytes += size
        tick(0)
        val answer = try {
            if (text) {
                open()?.bufferedReader()?.useLines { lines -> lines.any { it.contains(phrase, true) } }
            } else {
                extract?.invoke()?.takeIf { it.isNotBlank() }?.let {
                    if (it.length >= characters) incomplete = true
                    it.contains(phrase, true)
                }
            }
        } catch (cancelled: CancellationException) {
            throw cancelled
        } catch (_: java.io.IOException) { null }
          catch (_: SecurityException) { null }
          catch (_: IllegalArgumentException) { null }
        tick(0)
        if (answer == null) incomplete = true
        return answer == true
    }

    fun result(rows: List<Map<String, Any>>, skipped: Int) =
        mapOf("matches" to rows, "incomplete" to (incomplete || skipped > 0 || rows.size >= 250))

    companion object {
        const val characters = 2_000_001
        private val plain = setOf("md", "json", "csv", "txt")
        private val documents = setOf("pdf","docx","odt","ods","odp","xlsx","pptx","epub","rtf")
    }
}
