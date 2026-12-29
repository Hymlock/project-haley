package com.local.haley.agent

import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.async
import kotlinx.coroutines.runBlocking

fun main() = runBlocking {
    val aggregate = CompletableDeferred<Long?>()
    val read = CompletableDeferred<Unit>()
    var granted = true
    var current = true
    val writes = mutableListOf<Long>()
    val pending = async {
        read.complete(Unit)
        settleHealthSteps(aggregate.await(), { current }, { granted }) { writes.add(it) }
    }
    read.await()
    granted = false
    aggregate.complete(251)
    check(pending.await() == "Health Connect access changed. Tap Import again.") {
        "A completed aggregate must not be saved after its read grant is revoked"
    }
    check(writes.isEmpty())
    check(settleHealthSteps(null, { current }, { granted }) { writes.add(it) } ==
        "Health Connect access changed. Tap Import again.")
    granted = true
    val checked = CompletableDeferred<Unit>()
    val after = CompletableDeferred<Boolean>()
    val late = async {
        settleHealthSteps(32, { current }, { checked.complete(Unit); after.await() }) { writes.add(it) }
    }
    checked.await()
    current = false
    after.complete(true)
    check(late.await() == "Import stopped.")
    check(writes.isEmpty())
    current = true
    check(settleHealthSteps(null, { current }, { granted }) { writes.add(it) } ==
        "No steps are available for today.")
    check(settleHealthSteps(32, { current }, { granted }) { writes.add(it) } == null)
    check(writes == listOf(32L))
    println("8 synthetic Health Connect settlement assertions passed")
}
