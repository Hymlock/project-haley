package com.privateagent.private_agent

import android.content.ComponentName
import android.content.Context
import android.content.pm.PackageManager
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel

/**
 * The owner's "Writing tools" switch: shows or hides "Haley: rewrite" in other apps' text menu
 * by enabling HaleyWritingToolsActivity. Off by default (disabled in the manifest). On both
 * engines: the switch needs no window.
 */
internal object HaleyWritingToolsSwitch {
    private const val ACTIVITY = "com.local.haley.agent.HaleyWritingToolsActivity"

    fun register(context: Context, messenger: BinaryMessenger) {
        val component = ComponentName(context.packageName, ACTIVITY)
        val pm = context.packageManager
        fun on() = pm.getComponentEnabledSetting(component) == PackageManager.COMPONENT_ENABLED_STATE_ENABLED
        MethodChannel(messenger, "haley/writing_tools").setMethodCallHandler { call, result ->
            when (call.method) {
                "get" -> result.success(on())
                "set" -> {
                    val want = call.argument<Boolean>("on") == true
                    pm.setComponentEnabledSetting(component,
                        if (want) PackageManager.COMPONENT_ENABLED_STATE_ENABLED
                        else PackageManager.COMPONENT_ENABLED_STATE_DEFAULT,
                        PackageManager.DONT_KILL_APP)
                    result.success(on())
                }
                else -> result.notImplemented()
            }
        }
    }
}
