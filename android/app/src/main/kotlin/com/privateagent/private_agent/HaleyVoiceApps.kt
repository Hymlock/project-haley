package com.privateagent.private_agent

import android.content.Context
import android.content.Intent
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel

/** The installed apps by name and package, for finding the one the owner means, and opening it. Both engines. */
object HaleyVoiceApps {
    fun register(context: Context, messenger: BinaryMessenger) {
        val app = context.applicationContext
        MethodChannel(messenger, "haley/voice_apps").setMethodCallHandler { call, result ->
            val name = call.arguments as? String
            when {
                call.method == "apps" -> {
                    val pm = app.packageManager
                    val probe = Intent(Intent.ACTION_MAIN).addCategory(Intent.CATEGORY_LAUNCHER)
                    result.success(pm.queryIntentActivities(probe, 0)
                        .filter { it.activityInfo != null && it.activityInfo.packageName != app.packageName }
                        .map { mapOf("label" to it.loadLabel(pm).toString(), "package" to it.activityInfo.packageName) }.distinct())
                }
                // Who made this phone, and that maker's game panel: the name of what opened, or null.
                call.method == "maker" -> result.success("${android.os.Build.MANUFACTURER} ${android.os.Build.BRAND} ${android.os.Build.MODEL}")
                call.method == "gamePanel" -> {
                    val pm = app.packageManager
                    val panel = listOf("cn.nubia.gamelauncher", "cn.nubia.gameassist", "com.zte.gamecenter", "cn.nubia.gamecenter")
                        .firstNotNullOfOrNull { pm.getLaunchIntentForPackage(it) }
                    result.success(panel?.let {
                        runCatching {
                            app.startActivity(it.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
                            pm.getApplicationLabel(pm.getApplicationInfo(it.`package` ?: it.component!!.packageName, 0)).toString()
                        }.getOrNull()
                    })
                }
                // The phone's own app for a job ("clock"): its default, else the one its maker put on it.
                call.method == "phoneDefault" && !name.isNullOrBlank() ->
                    result.success(runCatching { com.local.haley.agent.HaleyVoiceApps.phoneDefault(app, name) }.getOrNull())
                call.method != "open" || name.isNullOrBlank() -> result.notImplemented()
                else -> result.success(com.local.haley.agent.HaleyAssistantSessionService.openVoiceApp(app, name))
            }
        }
    }
}
