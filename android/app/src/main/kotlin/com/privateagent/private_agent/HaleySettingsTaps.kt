package com.privateagent.private_agent

import android.content.Context
import android.content.pm.ApplicationInfo
import android.graphics.Rect
import android.view.accessibility.AccessibilityEvent
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel

/**
 * haley/settings_taps: the owner opened a page of Android's own Settings ("page"), or tapped
 * something on it ("tap" with its middle). Only the place of the tap is told, never words, and
 * nothing at all from any other app. Haley's tools look at the rest, if they are up and the owner
 * lets her learn faster ways (HaleySwitchWatch); no engine is started for it.
 */
internal object HaleySettingsTaps {
    private val told = linkedMapOf<String, MethodChannel>()
    private val settings = HashMap<String, Boolean>()
    private var lastPage = 0L

    fun register(messenger: BinaryMessenger, who: String) {
        told[who] = MethodChannel(messenger, "haley/settings_taps")
    }

    fun close(who: String) { told.remove(who) }

    fun look(context: Context, event: AccessibilityEvent) {
        val to = told["screen"] ?: told["card"] ?: return
        val type = event.eventType
        if (type != AccessibilityEvent.TYPE_VIEW_CLICKED && type != AccessibilityEvent.TYPE_WINDOW_STATE_CHANGED) return
        val pkg = event.packageName?.toString() ?: return
        if (!settings.getOrPut(pkg) { pkg.contains("settings", true) && androids(context, pkg) }) return
        if (type == AccessibilityEvent.TYPE_WINDOW_STATE_CHANGED) {
            // A page and the boxes on it arrive as several of these.
            if (event.eventTime - lastPage < 700) return
            lastPage = event.eventTime
            to.invokeMethod("page", null)
            return
        }
        val at = Rect()
        (event.source ?: return).getBoundsInScreen(at)
        if (!at.isEmpty) to.invokeMethod("tap", mapOf("x" to at.centerX(), "y" to at.centerY()))
    }

    private fun androids(context: Context, pkg: String) = try {
        context.packageManager.getApplicationInfo(pkg, 0).flags and ApplicationInfo.FLAG_SYSTEM != 0
    } catch (_: android.content.pm.PackageManager.NameNotFoundException) { false }
}
