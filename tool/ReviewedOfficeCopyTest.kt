package com.privateagent.private_agent

fun main() {
    var writes = 0
    var removed = 0
    var grant = true
    fun run(name: () -> String? = { "Copy.pdf" }, write: () -> Boolean = { writes++; true },
            discard: () -> Boolean = { removed++; true }) =
        ReviewedOfficeCopy.write("Copy.pdf", name, { grant }, write, discard)

    check(run() == "OK")
    check(writes == 1 && removed == 0)
    grant = false
    check(run() == "FOLDER_CHANGED")
    check(writes == 1 && removed == 1)
    grant = true
    check(run(name = { grant = false; "Copy.pdf" }) == "FOLDER_CHANGED")
    check(writes == 1 && removed == 2)
    grant = true
    check(run(write = { writes++; grant = false; true }) == "FOLDER_CHANGED")
    check(writes == 2 && removed == 3)
    grant = true
    check(run(name = { "Copy (2).pdf" }) == "NAME_CHANGED")
    check(writes == 2 && removed == 4)
    check(run(write = { writes++; false }) == "WRITE_FAILED")
    check(writes == 3 && removed == 5)
    grant = false
    check(run(discard = { removed++; false }) == "CLEANUP_FAILED")
    check(writes == 3 && removed == 6)
    println("Reviewed Office copy: 14 checks passed.")
}
