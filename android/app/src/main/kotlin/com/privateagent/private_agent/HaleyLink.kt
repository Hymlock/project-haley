package com.privateagent.private_agent

import android.app.KeyguardManager
import android.content.Context
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import android.net.wifi.WifiManager
import android.os.BatteryManager
import android.os.Build
import android.util.Base64
import computer.iroh.*
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import kotlinx.coroutines.*

/** One exchange per authenticated Iroh connection. Application payloads are sealed in Dart. */
object HaleyLink {
    private val alpn = "haley/sync/1".toByteArray()
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private fun network(app: Context): Map<String,Any?> {
        val manager = app.getSystemService(ConnectivityManager::class.java)
        val caps = manager.getNetworkCapabilities(manager.activeNetwork)
        val wifi = caps?.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) == true
        val mobile = caps?.hasTransport(NetworkCapabilities.TRANSPORT_CELLULAR) == true
        val ssid = if (wifi) runCatching {
            app.getSystemService(WifiManager::class.java).connectionInfo.ssid.trim('"')
        }.getOrNull()?.takeUnless { it == WifiManager.UNKNOWN_SSID } else null
        val roaming = if (Build.VERSION.SDK_INT >= 28) {
            caps?.hasCapability(NetworkCapabilities.NET_CAPABILITY_NOT_ROAMING) != true
        } else manager.activeNetworkInfo?.isRoaming != false
        return mapOf("name" to ssid, "wifi" to wifi, "mobile" to mobile,
            "roaming" to roaming, "charging" to app.getSystemService(BatteryManager::class.java).isCharging,
            "connected" to (caps != null), "locked" to app.getSystemService(KeyguardManager::class.java).isDeviceLocked,
            "network" to manager.activeNetwork?.networkHandle?.toString())
    }

    fun register(context: Context, messenger: BinaryMessenger) {
        val app = context.applicationContext
        MethodChannel(messenger, "haley/link").setMethodCallHandler { call, result ->
            if (call.method == "schedule") {
                val scheduler = app.getSystemService(android.app.job.JobScheduler::class.java)
                val id = 48016
                if (call.argument<Boolean>("enabled") != true) {
                    scheduler.cancel(id)
                    result.success(true)
                } else {
                    val target = android.content.ComponentName(app, com.local.haley.agent.HaleyLinkJob::class.java)
                    val job = android.app.job.JobInfo.Builder(id, target)
                        .setRequiredNetworkType(android.app.job.JobInfo.NETWORK_TYPE_ANY)
                        .setPeriodic(900000L).setPersisted(true).build()
                    result.success(scheduler.schedule(job) == android.app.job.JobScheduler.RESULT_SUCCESS)
                }
                return@setMethodCallHandler
            }
            if (call.method == "network") {
                result.success(network(app))
                return@setMethodCallHandler
            }
            if (call.method == "deviceKey") {
                try {
                    check(!app.getSystemService(KeyguardManager::class.java).isDeviceLocked)
                    val key = synchronized(HaleySecrets) {
                        HaleySecrets.get(app, "pc_link_secret") ?: run {
                            val raw = ByteArray(32).also { java.security.SecureRandom().nextBytes(it) }
                            val encoded = Base64.encodeToString(raw, Base64.URL_SAFE or Base64.NO_WRAP)
                            HaleySecrets.put(app, "pc_link_secret", encoded)
                            encoded
                        }
                    }
                    result.success(key)
                } catch (_: Exception) { result.error("locked", "Unlock to use sync.", null) }
                return@setMethodCallHandler
            }
            if (call.method != "exchange") {
                result.notImplemented()
                return@setMethodCallHandler
            }
            scope.launch {
                try {
                    val initial = network(app)
                    check(initial["locked"] == false && initial["network"] == call.argument<String>("network"))
                    val data = requireNotNull(call.argument<ByteArray>("frame"))
                    require(data.size <= 8388608)
                    val key = requireNotNull(call.argument<ByteArray>("seed"))
                    val remote = EndpointId.fromBytes(requireNotNull(call.argument<ByteArray>("remote")))
                    val urls = call.argument<List<String>>("relays").orEmpty()
                    val mode = if (urls.isEmpty()) RelayMode.defaultMode() else RelayMode.custom(RelayMap.fromUrls(urls))
                    val reply = withTimeout(90000L) {
                        val endpoint = Endpoint.bind(EndpointOptions(secretKey = key, alpns = listOf(alpn), relayMode = mode))
                        try {
                            val conn = endpoint.connect(EndpointAddr(remote, null, emptyList()), alpn)
                            try {
                                check(conn.remoteId().toBytes().contentEquals(remote.toBytes()))
                                check(network(app) == initial)
                                val stream = conn.openBi()
                                stream.send().apply { writeAll(data); finish() }
                                stream.recv().readToEnd(8388608u)
                            } finally { conn.close(0L, byteArrayOf()) }
                        } finally { withContext(NonCancellable) { endpoint.shutdown() } }
                    }
                    check(network(app) == initial)
                    withContext(Dispatchers.Main) { result.success(reply) }
                } catch (_: Exception) {
                    withContext(Dispatchers.Main) { result.error("link", "The PC could not be reached securely.", null) }
                }
            }
        }
    }
}
