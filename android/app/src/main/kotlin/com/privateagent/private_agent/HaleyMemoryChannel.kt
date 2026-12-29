package com.privateagent.private_agent

import android.app.ActivityManager
import android.content.Context
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel

/** haley/memory: free RAM for the model co-existence controller (read only). */
internal object HaleyMemoryChannel {
    fun register(context: Context, messenger: BinaryMessenger) {
        val am = context.applicationContext.getSystemService(ActivityManager::class.java)
        MethodChannel(messenger, "haley/memory").setMethodCallHandler { call, result ->
            when (call.method) {
                "info" -> {
                    val info = ActivityManager.MemoryInfo()
                    am?.getMemoryInfo(info)
                    result.success(mapOf("available" to info.availMem, "total" to info.totalMem, "low" to info.lowMemory))
                }
                else -> result.notImplemented()
            }
        }
    }
}
