package com.local.haley.agent

internal suspend fun settleHealthSteps(
    total: Long?,
    current: () -> Boolean,
    hasReadGrant: suspend () -> Boolean,
    persist: (Long) -> Unit,
): String? {
    if (!current()) return "Import stopped."
    val granted = hasReadGrant()
    if (!current()) return "Import stopped."
    if (!granted) return "Health Connect access changed. Tap Import again."
    if (total == null) return "No steps are available for today."
    persist(total)
    return null
}
