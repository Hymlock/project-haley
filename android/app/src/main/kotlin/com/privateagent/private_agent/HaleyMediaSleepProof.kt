package com.privateagent.private_agent

/** Identity and one-shot guards, kept independent of Android for host verification. */
internal object HaleyMediaSleepProof {
    fun ready(activeId: String?, incomingId: String, due: Long, now: Long): Boolean =
        activeId == incomingId && due > 0L && now >= due

    fun <T, K> exact(players: List<T>, token: K, key: (T) -> K, canPause: (T) -> Boolean): T? =
        players.singleOrNull { key(it) == token }?.takeIf(canPause)
}
