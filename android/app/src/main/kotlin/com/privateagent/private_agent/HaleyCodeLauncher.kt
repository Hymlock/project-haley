package com.privateagent.private_agent

import android.app.Activity
import android.app.KeyguardManager
import android.content.ComponentName
import android.content.Intent
import android.content.pm.PackageManager
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel

/** Only opens the visible scratchpad. No method accepts scripts or files. */
internal object HaleyCodeLauncher {
    private const val TYPE = "com.local.haley.agent.HaleyCodeScratchpadActivity"

    fun register(activity: Activity, messenger: BinaryMessenger) {
        val channel = MethodChannel(messenger, "haley/code_scratchpad")
        channel.setMethodCallHandler { call, result ->
            val component = ComponentName(activity.packageName, TYPE)
            val available = try {
                !activity.packageManager.getActivityInfo(component, 0).exported
            } catch (_: PackageManager.NameNotFoundException) {
                false
            }
            when (call.method) {
                "available" -> result.success(available)
                "open" -> {
                    val lock = activity.getSystemService(KeyguardManager::class.java)
                    if (!available || lock == null || lock.isDeviceLocked || lock.isKeyguardLocked ||
                        !activity.hasWindowFocus() || activity.isFinishing || activity.isDestroyed) {
                        result.success(false)
                    } else {
                        result.success(runCatching {
                            activity.startActivity(Intent().setComponent(component))
                            true
                        }.getOrDefault(false))
                    }
                }
                else -> result.notImplemented()
            }
        }
    }
}
