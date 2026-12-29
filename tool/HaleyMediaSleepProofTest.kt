package com.privateagent.private_agent

private data class Player(val token: Int, val packageName: String, val playing: Boolean)

fun main() {
    val original = Player(1, "example.music", true)
    val replacement = Player(2, original.packageName, true)
    val different = Player(3, "example.video", true)
    fun target(vararg players: Player) =
        HaleyMediaSleepProof.exact(players.toList(), 1, Player::token, Player::playing)
    check(!HaleyMediaSleepProof.ready("new", "old", 200, 300))
    check(!HaleyMediaSleepProof.ready(null, "old", 200, 300))
    check(!HaleyMediaSleepProof.ready("new", "new", 200, 199))
    check(!HaleyMediaSleepProof.ready("new", "new", 0, 200))
    check(HaleyMediaSleepProof.ready("new", "new", 200, 200))
    check(target(replacement, different) == null)
    check(target(original.copy(playing = false), different) == null)
    check(target(replacement, original, different) == original)
    check(target(original, original) == null)
    println("Media sleep proof passed")
}
