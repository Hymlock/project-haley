/* Adapted from Material Files ReadArchive, Copyright (c) 2023 Hai Zhang. GPL-3.0. */
package com.privateagent.private_agent

import android.system.OsConstants
import me.zhanghai.android.libarchive.Archive
import me.zhanghai.android.libarchive.ArchiveEntry
import java.io.File
import java.nio.ByteBuffer
import java.nio.file.Files
import java.nio.file.StandardOpenOption

internal object FileArchives {
    fun read(source: File, output: File?, tick: (Long) -> Unit): List<String> {
        val archive = Archive.readNew()
        val names = mutableListOf<String>()
        var size = 0L
        try {
            Archive.readSupportFilterAll(archive)
            Archive.readSupportFormatAll(archive)
            Archive.readOpenFileName(archive, source.absolutePath.toByteArray(), 65536)
            val buffer = ByteBuffer.allocate(65536)
            while (true) {
                tick(0)
                val entry = Archive.readNextHeader(archive)
                if (entry == 0L) break
                val name = ArchiveEntry.pathnameUtf8(entry) ?: error("Unreadable archive name")
                require(names.size < 50000) { "Too many archive entries" }
                names += name
                if (output == null) continue
                require(!File(name).isAbsolute && name.split('/').none { it == ".." })
                val dest = output.toPath().resolve(name).normalize()
                require(dest.startsWith(output.toPath()))
                val mode = ArchiveEntry.stat(entry).stMode
                when {
                    OsConstants.S_ISDIR(mode) -> Files.createDirectories(dest)
                    OsConstants.S_ISREG(mode) -> {
                        Files.createDirectories(dest.parent)
                        Files.newOutputStream(dest, StandardOpenOption.CREATE_NEW).use { stream ->
                            while (true) {
                                buffer.clear()
                                Archive.readData(archive, buffer)
                                val n = buffer.position()
                                if (n == 0) break
                                size += n
                                require(size <= 8L * 1024 * 1024 * 1024) { "Archive exceeds extraction limit" }
                                tick(n.toLong())
                                stream.write(buffer.array(), 0, n)
                            }
                        }
                    }
                    else -> error("Archive contains a link or special file")
                }
            }
        } finally {
            Archive.readFree(archive)
        }
        return names
    }
}
