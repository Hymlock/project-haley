package com.privateagent.private_agent

import android.app.Activity
import android.app.KeyguardManager
import android.content.ActivityNotFoundException
import android.content.ComponentName
import android.content.Intent
import android.provider.Settings
import android.service.voice.VoiceInteractionService
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel

/** Read the Android assistant selection; only the user changes it in Settings. */
internal object HaleyAssistantRole {
    private const val channel = "com.local.haley/assistant_role"
    private const val assistant = "com.local.haley.agent.HaleyAssistantService"

    fun register(activity: Activity, messenger: BinaryMessenger) {
        MethodChannel(messenger, channel).setMethodCallHandler { call, result ->
            when (call.method) {
                "status" -> result.success(readStatus(activity))
                "openSettings" -> result.success(openSettings(activity))
                else -> result.notImplemented()
            }
        }
    }

    private fun readStatus(activity: Activity): String = try {
        if (VoiceInteractionService.isActiveService(
                activity, ComponentName(activity.packageName, assistant)
            )) "active" else "inactive"
    } catch (_: RuntimeException) {
        "unknown"
    }

    private fun openSettings(activity: Activity): Boolean {
        val keyguard = activity.getSystemService(KeyguardManager::class.java)
        if (keyguard == null || keyguard.isDeviceLocked || activity.isFinishing) return false
        for (action in listOf(Settings.ACTION_VOICE_INPUT_SETTINGS,
                Settings.ACTION_MANAGE_DEFAULT_APPS_SETTINGS)) {
            try {
                activity.startActivity(Intent(action))
                return true
            } catch (_: ActivityNotFoundException) {
                // Some vendors omit the dedicated screen; try general Default apps.
            } catch (_: SecurityException) {
                return false
            }
        }
        return false
    }
}
