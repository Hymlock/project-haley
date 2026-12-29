package com.privateagent.private_agent

import android.content.Context
import java.io.File

/**
 * Temporary files are wiped after use (security sweep, Dec 9): spoken-reply audio, preview
 * sounds, half-written copies, card captures and camera stills Haley made for one look.
 * Anything of these older than a day is deleted when the app starts. Generated pictures,
 * sounds and songs are not touched: the owner's history may still point at them.
 */
internal object HaleyTempSweep {
    const val MAX_AGE_MS = 24L * 60 * 60 * 1000
    private val NAMES = Regex("""^(?:haley-card-.*\.wav|haley-audio-preview-.*\.wav|\.haley-.*\.part|\.studio-import-.*\.part)$""")
    private val DIRS = listOf("panel-capture", "camera_snapshots", "jarvis_audio")

    fun run(context: Context, now: Long = System.currentTimeMillis()): Int {
        var gone = 0
        fun old(f: File) = f.isFile && now - f.lastModified() > MAX_AGE_MS
        val cache = context.cacheDir ?: return 0
        cache.listFiles()?.forEach { f -> if (NAMES.matches(f.name) && old(f) && f.delete()) gone++ }
        for (d in DIRS) File(cache, d).listFiles()?.forEach { f -> if (old(f) && f.delete()) gone++ }
        return gone
    }
}
