package com.privateagent.private_agent

import android.Manifest
import android.app.Activity
import android.app.KeyguardManager
import android.app.NotificationManager
import android.content.Context
import android.content.pm.PackageManager
import android.media.AudioManager
import android.os.Build
import android.telecom.TelecomManager
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel

/**
 * Standard phone commands that need Android calls Dart cannot make (haley/phone_commands):
 * sound modes (ring, vibrate, silent, Do Not Disturb) and answering or ending a ringing call.
 * Each needs the owner's own Android grant first: Do Not Disturb access for silent and DND,
 * the answer-calls permission for calls. Without it the answer says so, and Haley opens the
 * Android page or asks Android's own dialog; she never grants anything herself.
 */
internal object HaleyPhoneCommands {
    /** From her screen, and from the wake card, which has no window to show Android's dialog in. */
    fun register(context: Context, messenger: BinaryMessenger) {
        MethodChannel(messenger, "haley/phone_commands").setMethodCallHandler { call, result ->
            when (call.method) {
                "ringer" -> result.success(HaleyQuietEnd.ringer(context, call.argument<String>("mode") ?: "", call.argument<Number>("until")?.toLong()))
                "call" -> result.success(callAction(context, call.argument<String>("action") ?: ""))
                else -> result.notImplemented()
            }
        }
    }

    /** OK, NEEDS_ACCESS (Do Not Disturb access not granted), LOCKED, REVOKED or BAD_REQUEST. */
    internal fun ringer(context: Context, mode: String): String {
        val audio = context.getSystemService(AudioManager::class.java) ?: return "UNAVAILABLE"
        val nm = context.getSystemService(NotificationManager::class.java) ?: return "UNAVAILABLE"
        val access = nm.isNotificationPolicyAccessGranted
        return try {
            when (mode) {
                // As it is now, for "undo": the mode that sets it again.
                "read" -> "is_" + when {
                    nm.currentInterruptionFilter != NotificationManager.INTERRUPTION_FILTER_ALL -> "dnd_on"
                    audio.ringerMode == AudioManager.RINGER_MODE_VIBRATE -> "vibrate"
                    audio.ringerMode == AudioManager.RINGER_MODE_SILENT -> "silent"
                    else -> "normal"
                }
                "normal" -> {
                    if (nm.currentInterruptionFilter != NotificationManager.INTERRUPTION_FILTER_ALL) {
                        if (!access) return "NEEDS_ACCESS"
                        nm.setInterruptionFilter(NotificationManager.INTERRUPTION_FILTER_ALL)
                    }
                    audio.ringerMode = AudioManager.RINGER_MODE_NORMAL; "OK"
                }
                "vibrate" -> {
                    if (nm.currentInterruptionFilter != NotificationManager.INTERRUPTION_FILTER_ALL && !access) return "NEEDS_ACCESS"
                    audio.ringerMode = AudioManager.RINGER_MODE_VIBRATE; "OK"
                }
                "silent" -> {
                    if (!access) return "NEEDS_ACCESS"
                    audio.ringerMode = AudioManager.RINGER_MODE_SILENT; "OK"
                }
                "dnd_on" -> {
                    if (!access) return "NEEDS_ACCESS"
                    nm.setInterruptionFilter(NotificationManager.INTERRUPTION_FILTER_PRIORITY); "OK"
                }
                "dnd_off" -> {
                    if (!access) return "NEEDS_ACCESS"
                    nm.setInterruptionFilter(NotificationManager.INTERRUPTION_FILTER_ALL); "OK"
                }
                else -> "BAD_REQUEST"
            }
        } catch (_: SecurityException) {
            "NEEDS_ACCESS"
        }
    }

    /** OK, NO_CALL, NEEDS_PERMISSION (Android's dialog was asked for), UNSUPPORTED LOCKED, REVOKED or BAD_REQUEST. */
    @Suppress("DEPRECATION") // acceptRingingCall/endCall are the documented calls for this permission
    private fun callAction(context: Context, action: String): String {
        if (action != "answer" && action != "end") return "BAD_REQUEST"
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.P) return "UNSUPPORTED"
        val guard = context.getSystemService(KeyguardManager::class.java) ?: return "LOCKED"
        if (guard.isDeviceLocked || guard.isKeyguardLocked) return "LOCKED"
        if (context.checkSelfPermission(Manifest.permission.ANSWER_PHONE_CALLS) != PackageManager.PERMISSION_GRANTED) {
            if (context !is Activity) return "REVOKED"
            context.requestPermissions(arrayOf(Manifest.permission.ANSWER_PHONE_CALLS), 0x4A11)
            return "NEEDS_PERMISSION"
        }
        val telecom = context.getSystemService(TelecomManager::class.java) ?: return "UNSUPPORTED"
        if (guard.isDeviceLocked || guard.isKeyguardLocked) return "LOCKED"
        return try {
            if (action == "answer") { telecom.acceptRingingCall(); "OK" }
            else if (telecom.endCall()) "OK" else "NO_CALL"
        } catch (_: SecurityException) {
            "REVOKED"
        }
    }
}
