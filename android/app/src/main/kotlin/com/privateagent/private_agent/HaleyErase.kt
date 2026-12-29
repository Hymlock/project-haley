package com.privateagent.private_agent

import android.app.Activity
import android.app.ActivityManager
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.security.KeyStore

/**
 * "Erase everything" (security sweep, Dec 9): Haley's own Keystore keys are deleted first, so
 * anything sealed with them (provider keys, personal text) can never be opened again, even from
 * a copy; then Android clears all of Haley's app data and ends the app. Registered on the
 * screen's engine only: the wake card and the tools can never call it. The screen asks the
 * owner to type ERASE before it calls this.
 */
internal object HaleyErase {
    fun register(activity: Activity, messenger: BinaryMessenger) {
        MethodChannel(messenger, "haley/erase").setMethodCallHandler { call, result ->
            if (call.method != "eraseEverything" || call.argument<String>("confirm") != "ERASE") {
                result.notImplemented()
                return@setMethodCallHandler
            }
            val keysGone = runCatching {
                val ks = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
                for (alias in ks.aliases().toList()) ks.deleteEntry(alias)
                !ks.aliases().hasMoreElements()
            }.getOrDefault(false)
            val am = activity.getSystemService(ActivityManager::class.java)
            // On success Android ends the process, so this answer is only seen on failure.
            val cleared = am?.clearApplicationUserData() == true
            result.success(mapOf("keys" to keysGone, "cleared" to cleared))
        }
    }
}
