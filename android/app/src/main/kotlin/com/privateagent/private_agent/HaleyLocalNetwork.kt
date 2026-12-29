package com.privateagent.private_agent

import android.app.Activity
import android.content.Context
import android.content.pm.PackageManager
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel

/**
 * Android's local-network permission (haley/local_network), needed on newer Android
 * to reach devices on the home network such as Home Assistant. On versions without
 * that permission it reports granted. Haley asks through Android's own dialog only.
 */
internal object HaleyLocalNetwork {
    private const val PERMISSION = "android.permission.ACCESS_LOCAL_NETWORK"

    private fun exists(context: Context) = runCatching {
        context.packageManager.getPermissionInfo(PERMISSION, 0); true
    }.getOrDefault(false)

    fun granted(context: Context): Boolean =
        !exists(context) || context.checkSelfPermission(PERMISSION) == PackageManager.PERMISSION_GRANTED

    fun register(context: Context, messenger: BinaryMessenger) {
        MethodChannel(messenger, "haley/local_network").setMethodCallHandler { call, result ->
            when (call.method) {
                "granted" -> result.success(granted(context))
                "request" -> {
                    if (!granted(context) && context is Activity) context.requestPermissions(arrayOf(PERMISSION), 0x4C4E)
                    result.success(granted(context))
                }
                else -> result.notImplemented()
            }
        }
    }
}
