package com.privateagent.private_agent

/** Commit gate for one new, uniquely identified Office copy. Never removes an original. */
internal object ReviewedOfficeCopy {
    fun write(
        requested: String,
        createdName: () -> String?,
        stillApproved: () -> Boolean,
        copyBytes: () -> Boolean,
        discardCreated: () -> Boolean,
    ): String {
        val failure = when {
            !stillApproved() -> "FOLDER_CHANGED"
            (try { createdName() } catch (_: Exception) { null }) != requested -> "NAME_CHANGED"
            !stillApproved() -> "FOLDER_CHANGED"
            else -> {
                val wrote = try { copyBytes() } catch (_: Exception) { false }
                when {
                    !stillApproved() -> "FOLDER_CHANGED"
                    !wrote -> "WRITE_FAILED"
                    else -> return "OK"
                }
            }
        }
        return if (try { discardCreated() } catch (_: Exception) { false }) failure else "CLEANUP_FAILED"
    }
}
