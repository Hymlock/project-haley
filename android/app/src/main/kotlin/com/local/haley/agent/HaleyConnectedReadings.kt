package com.local.haley.agent

import android.app.Activity
import android.app.KeyguardManager
import android.content.Context
import android.os.Build
import android.os.Bundle
import androidx.health.connect.client.HealthConnectClient
import androidx.health.connect.client.PermissionController
import androidx.health.connect.client.permission.HealthPermission
import androidx.health.connect.client.records.StepsRecord
import androidx.health.connect.client.request.AggregateRequest
import androidx.health.connect.client.time.TimeRangeFilter
import io.flutter.plugin.common.MethodChannel
import java.time.Instant
import java.time.LocalDate
import java.time.ZoneId
import java.util.concurrent.atomic.AtomicLong
import kotlinx.coroutines.*

class HaleyHealthNotice : Activity() {
    override fun onCreate(state: Bundle?) {
        super.onCreate(state)
        android.app.AlertDialog.Builder(this)
            .setTitle("Health Connect steps")
            .setMessage("When you tap Import, Haley reads today's total steps and saves a snapshot in your private sensor record. You can delete readings in Sensors and revoke access in Health Connect. Haley does not write to Health Connect.")
            .setPositiveButton("Close", null).setOnDismissListener { finish() }.show()
    }
}

internal object HaleyConnectedReadings {
    private val newestStepImport = AtomicLong()

    /** Whether UWB is switched on, from Android's own ranging API (Android 16 and newer). Older Android
     *  has no public way to ask without Google's closed Play services, so the answer there is unknown (null). */
    @JvmStatic fun ready(c: Context): Boolean? {
        if (Build.VERSION.SDK_INT < 36 || !c.packageManager.hasSystemFeature("android.hardware.uwb") ||
            c.checkSelfPermission("android.permission.RANGING") != 0 ||
            android.os.Looper.myLooper() == android.os.Looper.getMainLooper()) return null
        return try {
            val manager = c.getSystemService(android.ranging.RangingManager::class.java) ?: return null
            val answer = java.util.concurrent.ArrayBlockingQueue<Int>(1)
            val callback = android.ranging.RangingManager.RangingCapabilitiesCallback { caps ->
                answer.offer(caps.technologyAvailability[android.ranging.RangingManager.UWB]
                    ?: android.ranging.RangingCapabilities.NOT_SUPPORTED)
            }
            val executor = java.util.concurrent.Executors.newSingleThreadExecutor()
            var registered = false
            try {
                manager.registerCapabilitiesCallback(executor, callback)
                registered = true
                when (answer.poll(2500, java.util.concurrent.TimeUnit.MILLISECONDS)) {
                    null -> null
                    android.ranging.RangingCapabilities.ENABLED -> true
                    android.ranging.RangingCapabilities.NOT_SUPPORTED -> null
                    else -> false
                }
            } finally {
                if (registered) try { manager.unregisterCapabilitiesCallback(callback) } catch (_: Exception) {}
                executor.shutdown()
            }
        } catch (_: Exception) { null }
    }

    @JvmStatic fun steps(context: Context, result: MethodChannel.Result) {
        // A new user import is a new snapshot, even of the same external total.
        val requestedAt = HaleySensorLive.observationTime()
        val capture = HaleySensorRecord.beginReading()
        val a = context as? Activity
        val keyguard = a?.getSystemService(KeyguardManager::class.java)
        fun active() = a != null && !a.isFinishing && !a.isDestroyed && a.hasWindowFocus() &&
            keyguard != null && !keyguard.isDeviceLocked && !keyguard.isKeyguardLocked &&
            HaleySensorRecord.live(a).contains("health_steps")
        if (a == null || !active()) {
            result.success("Open Sensors and turn on Health Connect steps first.")
            return
        }
        if (Build.VERSION.SDK_INT < 28) {
            result.success("Health Connect needs Android 9 or newer.")
            return
        }
        val ticket = newestStepImport.incrementAndGet()
        fun current() = active() && newestStepImport.get() == ticket
        CoroutineScope(Dispatchers.Main).launch {
            try {
                if (HealthConnectClient.getSdkStatus(a) != HealthConnectClient.SDK_AVAILABLE) {
                    result.success("Install or update Health Connect to import steps.")
                    return@launch
                }
                val client = HealthConnectClient.getOrCreate(a)
                val read = HealthPermission.getReadPermission(StepsRecord::class)
                suspend fun hasReadGrant() = withTimeout(2500) {
                    read in client.permissionController.getGrantedPermissions()
                }
                val granted = hasReadGrant()
                if (!current()) { result.success("Import stopped."); return@launch }
                if (!granted) {
                    a.startActivityForResult(
                        PermissionController.createRequestPermissionResultContract().createIntent(a, setOf(read)), 46219)
                    result.success("Allow steps in Health Connect, then tap Import again.")
                    return@launch
                }
                val zone = ZoneId.systemDefault()
                val date = LocalDate.now(zone)
                fun currentDate() = current() && ZoneId.systemDefault() == zone && LocalDate.now(zone) == date
                val start = date.atStartOfDay(zone).toInstant()
                val total = withTimeout(10000) {
                    client.aggregate(AggregateRequest(metrics = setOf(StepsRecord.COUNT_TOTAL),
                        timeRangeFilter = TimeRangeFilter.between(start, Instant.now())))[StepsRecord.COUNT_TOTAL]
                }
                // Retain the original capture token: an erase while the provider was
                // working still invalidates the eventual append to the sensor store.
                val reply = settleHealthSteps(total, ::currentDate, ::hasReadGrant) { steps ->
                    HaleySensorRecord.saveReading(a, "health_steps", steps, capture, requestedAt, result)
                }
                if (reply != null) result.success(reply)
            } catch (_: Exception) { result.success("Could not import steps. Check Health Connect access.") }
        }
    }
}
