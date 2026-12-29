package com.privateagent.private_agent

import java.io.File
import java.nio.file.Files
import java.util.zip.ZipFile

fun main(args: Array<String>) {
    val home = Files.createTempDirectory(File(args.single()).toPath(), "files-check-").toFile()
    try {
        val ws = FileWorkspace(home)
        val src = ws.path("a").apply { mkdir(); resolve("note").writeText("one") }
        ws.copy(src, ws.path("b"), false)
        check(ws.path("b/note").readText() == "one")
        check(runCatching { ws.copy(src, ws.path("b"), false) }.isFailure)
        check(runCatching { ws.path("../escape") }.isFailure)
        check(runCatching { ws.copy(src, ws.path("a/inside"), false) }.isFailure)
        ws.copy(src, ws.path("a.zip"), true)
        ZipFile(ws.path("a.zip")).use { check(it.getEntry("a/note") != null) }
        val ticket = ws.trash(src)
        check(!src.exists())
        check(ws.restore(ws.path(ticket)) == "a" && src.resolve("note").readText() == "one")
        val cancelled = FileWorkspace(home) { if (it > 0) error("Cancelled") }
        check(runCatching { cancelled.copy(src, ws.path("partial"), false) }.isFailure)
        check(!ws.path("partial").exists())
        println("PASS copy, collision, traversal, self-copy, zip, trash/restore, cancelled-copy cleanup")
    } finally { home.deleteRecursively() }
}
