package com.privateagent.private_agent

import java.io.File
import java.io.InputStream
import java.io.OutputStream
import java.nio.file.Files
import java.nio.file.StandardOpenOption
import java.util.UUID
import java.util.zip.ZipEntry
import java.util.zip.ZipOutputStream

/** Every public name is relative to the shared volume. Links are never followed. */
internal class FileWorkspace(root: File, val tick: (Long) -> Unit = {}) {
    val root = root.canonicalFile
    fun path(name: String): File {
        require(!File(name).isAbsolute && name.split('/').none { it == ".." } && '\u0000' !in name)
        val lexical = root.toPath().resolve(name).normalize().toFile()
        require(lexical.toPath().startsWith(root.toPath()) && lexical == lexical.canonicalFile) { "Outside shared storage or symbolic link" }
        return lexical
    }

    fun relative(f: File) = root.toPath().relativize(f.toPath()).toString()
    fun walk(f: File, visit: (File) -> Unit) = walk(f, false, visit)

    /** [skipLocked]: a search goes past folders Android keeps from every app (Android/data,
     *  Android/obb) and links instead of failing on them; copies and zips never do. */
    fun walk(f: File, skipLocked: Boolean, visit: (File) -> Unit, top: Boolean = true) {
        if (skipLocked && !top && Files.isSymbolicLink(f.toPath())) return
        require(!Files.isSymbolicLink(f.toPath())) { "Cannot follow a symbolic link" }
        require(f.exists()) { "Missing: " + f.name }
        tick(0)
        visit(f)
        if (!f.isDirectory) return
        val children = try {
            Files.newDirectoryStream(f.toPath()).use { dir -> dir.toList() }
        } catch (locked: Exception) {
            if (!skipLocked || top || !unreadable(locked)) throw locked
            skipped++
            return
        }
        for (child in children) {
            if (!skipLocked) { walk(child.toFile(), false, visit, false); continue }
            // One unreadable file or folder never hides its readable siblings.
            try {
                walk(child.toFile(), true, visit, false)
            } catch (locked: Exception) {
                if (!unreadable(locked)) throw locked
                skipped++
            }
        }
    }

    /** Only a read refused or vanished is skipped; a cancel or the phone locking still stops it. */
    private fun unreadable(e: Exception) = e is java.io.IOException || e is SecurityException ||
        e is java.io.UncheckedIOException || e is IllegalArgumentException

    /** Items a search went past because Android would not let Haley read them. */
    var skipped = 0

    fun transfer(input: InputStream, output: OutputStream) {
        val bytes = ByteArray(64 * 1024)
        while (true) {
            val n = input.read(bytes)
            if (n < 0) break
            tick(n.toLong())
            output.write(bytes, 0, n)
        }
    }

    /** Publish a finished sibling only. Fail on collisions, including races. */
    fun stage(target: File, directory: Boolean, fill: (File) -> Unit) {
        require(!target.exists()) { "Destination already exists" }
        val parent = target.parentFile ?: error("Missing destination folder")
        val temp = if (directory) Files.createTempDirectory(parent.toPath(), ".haley-")
            else Files.createTempFile(parent.toPath(), ".haley-", ".part")
        try {
            fill(temp.toFile())
            tick(0)
            Files.move(temp, target.toPath())
        } finally {
            if (Files.exists(temp)) check(temp.toFile().deleteRecursively()) { "Could not remove incomplete output" }
        }
    }

    fun copy(source: File, dest: File, zip: Boolean) {
        require(!dest.toPath().startsWith(source.toPath())) { "Choose a destination outside the source" }
        stage(dest, !zip && source.isDirectory) { temp ->
            if (zip) ZipOutputStream(temp.outputStream().buffered()).use { output ->
                walk(source) { item ->
                    val name = source.parentFile!!.toPath().relativize(item.toPath()).toString().replace(File.separatorChar, '/')
                    output.putNextEntry(ZipEntry(name + if (item.isDirectory) "/" else "").apply { time = item.lastModified() })
                    if (item.isFile) item.inputStream().use { transfer(it, output) }
                    output.closeEntry()
                }
            } else walk(source) { item ->
                val out = temp.toPath().resolve(source.toPath().relativize(item.toPath())).toFile()
                if (item.isDirectory) {
                    if (out != temp) Files.createDirectory(out.toPath())
                } else item.inputStream().use { input -> out.outputStream().use { transfer(input, it) } }
            }
        }
    }

    val trashName = "Documents/Haley/.trash"
    fun trash(source: File): String {
        require(!path(trashName).toPath().startsWith(source.toPath()) && !source.toPath().startsWith(path(trashName).toPath()))
        val home = path(trashName + "/" + UUID.randomUUID())
        Files.createDirectories(home.toPath())
        try {
            Files.write(File(home, ".origin").toPath(), relative(source).toByteArray(), StandardOpenOption.CREATE_NEW)
            val meta = path(listOf(relative(source.parentFile!!),".haley-meta").filter { it.isNotEmpty() }.joinToString("/") + "/" + source.name + ".json")
            if (meta.isFile) Files.move(meta.toPath(), File(home,"metadata").toPath())
            try {
                Files.move(source.toPath(), File(home, "item").toPath())
            } catch(e:Exception) {
                if(File(home,"metadata").exists()) Files.move(File(home,"metadata").toPath(),meta.toPath())
                throw e
            }
        } catch (e: Exception) {
            if(!File(home,"metadata").exists() && !File(home,"item").exists()) home.deleteRecursively()
            throw e
        }
        return relative(home)
    }

    fun restore(ticket: File): String {
        require(ticket.parentFile == path(trashName))
        val dest = path(File(ticket, ".origin").readText())
        require(dest != root && !dest.toPath().startsWith(path(trashName).toPath()))
        val meta=File(ticket,"metadata")
        val hadMeta=meta.isFile
        require(!dest.exists()) { "Original path is occupied" }
        val restoredMeta=path(listOf(relative(dest.parentFile!!),".haley-meta").filter { it.isNotEmpty() }.joinToString("/") + "/" + dest.name + ".json")
        if(meta.isFile) {
            Files.createDirectories(restoredMeta.parentFile!!.toPath())
            Files.move(meta.toPath(),restoredMeta.toPath())
        }
        try { Files.move(path(relative(ticket) + "/item").toPath(), dest.toPath()) }
        catch(e:Exception) {
            if(hadMeta && !meta.exists() && restoredMeta.exists()) Files.move(restoredMeta.toPath(),meta.toPath())
            throw e
        }
        File(ticket, ".origin").delete()
        ticket.delete()
        return relative(dest)
    }
}
