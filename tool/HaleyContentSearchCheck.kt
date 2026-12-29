package com.privateagent.private_agent

import java.io.ByteArrayInputStream
import java.util.concurrent.CancellationException

fun main() {
    val term = "blue heron"
    fun input(words: String) = ByteArrayInputStream(words.toByteArray())
    val search = HaleyContentSearch(term, {})
    check(!search.matches("txt", "text/plain", 10, { input("wrong text") }, null))
    check(search.matches("txt", "text/plain", 17, { input("a Blue Heron flew") }, null))
    check(search.matches("docx", "application/xml", 42, { error("not a plain read") }, { "A blue heron." }))
    check(!search.matches("pdf", "application/pdf", 42, { error("not a plain read") }, { null }))
    check(search.incomplete)
    val budget = HaleyContentSearch(term, {})
    check(!budget.matches("docx", "application/xml", 8_000_001, { error("too big") }, { error("too big") }))
    check(budget.incomplete)
    var n = 0L
    val expired = HaleyContentSearch(term, {}, { n })
    n = 5_000_000_000
    check(!expired.matches("txt", "text/plain", 12, { error("too late") }, null))
    check(expired.incomplete)
    var checks = 0
    val stopping = HaleyContentSearch(term, { if (++checks == 2) throw CancellationException() })
    val ended = runCatching { stopping.matches("txt", "text/plain", 12, { input(term) }, null) }
    check(ended.exceptionOrNull() is CancellationException)
    check(search.result(emptyList(), 0)["incomplete"] == true)
    println("PASS: 11 content-search checks")
}
