package com.privateagent.private_agent

import android.app.Activity
import android.app.Application
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.nfc.NfcAdapter
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel

/**
 * Events that can start a saved Pipeline Studio workflow: phone unlocked, a notification posted,
 * an NFC tag touched, and what HaleyContextWatch sees (charging, pocket, dark, walking, places,
 * Bluetooth). Nothing is listened to unless the owner turned that trigger kind on in
 * the Studio (Dart sends the enabled set), and nothing is kept: each event goes straight to
 * Dart, which matches it against saved workflows. Registered by HaleyChannels for her screen only:
 * the card's engine does not run automatic starts, and two engines would start a workflow twice.
 */
object StudioTriggerEvents {
    private val main = Handler(Looper.getMainLooper())
    @Volatile private var sink: EventChannel.EventSink? = null
    @Volatile private var enabled: Set<String> = emptySet()
    private var unlockReceiver: BroadcastReceiver? = null
    private var appContext: Context? = null
    private var resumed: Activity? = null
    private var places: List<Map<String, Any>> = emptyList()
    private var owner: Activity? = null
    private var watcher: Application.ActivityLifecycleCallbacks? = null

    fun register(activity: Activity, messenger: BinaryMessenger) {
        owner?.let { close(it) } // her screen came up again before the old one was gone
        owner = activity
        appContext = activity.applicationContext
        EventChannel(messenger, "com.local.haley/studio_trigger_events").setStreamHandler(object : EventChannel.StreamHandler {
            override fun onListen(arguments: Any?, events: EventChannel.EventSink?) { sink = events }
            override fun onCancel(arguments: Any?) { sink = null }
        })
        MethodChannel(messenger, "com.local.haley/studio_triggers").setMethodCallHandler { call, result ->
            when (call.method) {
                "unlocked" -> {
                    val guard = activity.getSystemService(android.app.KeyguardManager::class.java)
                    result.success(guard != null && !guard.isDeviceLocked && !guard.isKeyguardLocked)
                }
                // The owner's named places that have a location; watched only with the place switch on.
                "setPlaces" -> {
                    places = ((call.arguments as? List<*>) ?: emptyList<Any>()).mapNotNull { p ->
                        val m = p as? Map<*, *> ?: return@mapNotNull null
                        val name = m["name"] as? String ?: return@mapNotNull null
                        val lat = m["lat"] as? Number ?: return@mapNotNull null
                        val lon = m["lon"] as? Number ?: return@mapNotNull null
                        mapOf("name" to name, "lat" to lat, "lon" to lon)
                    }
                    result.success(null)
                }
                // What the saved sensor alerts watch for; looked at only with the sensor switch on.
                "setSensors" -> {
                    @Suppress("UNCHECKED_CAST")
                    com.local.haley.agent.HaleyContextWatch.rules(
                        ((call.arguments as? List<*>) ?: emptyList<Any>()).filterIsInstance<Map<String, Any>>())
                    result.success(null)
                }
                "setEnabled" -> {
                    @Suppress("UNCHECKED_CAST")
                    enabled = ((call.arguments as? List<Any?>) ?: emptyList()).filterIsInstance<String>().toSet()
                    apply()
                    val context = com.local.haley.agent.HaleyContextWatch.set(activity.applicationContext, enabled, places) { post(it) }
                    result.success(context + mapOf(
                        "nfc" to (NfcAdapter.getDefaultAdapter(activity) != null),
                        "nfcOn" to (NfcAdapter.getDefaultAdapter(activity)?.isEnabled == true),
                        "notifications" to InboxNotificationListenerService.isConnected,
                    ))
                }
                else -> result.notImplemented()
            }
        }
        val seen = object : Application.ActivityLifecycleCallbacks {
            override fun onActivityResumed(a: Activity) { if (a === activity) { resumed = a; nfcReader(true) } }
            override fun onActivityPaused(a: Activity) { if (a === activity) { nfcReader(false); resumed = null } }
            override fun onActivityCreated(a: Activity, b: Bundle?) {}
            override fun onActivityStarted(a: Activity) {}
            override fun onActivityStopped(a: Activity) {}
            override fun onActivitySaveInstanceState(a: Activity, b: Bundle) {}
            override fun onActivityDestroyed(a: Activity) { if (a === activity) { nfcReader(false); resumed = null } }
        }
        activity.application.registerActivityLifecycleCallbacks(seen)
        watcher = seen
    }

    /** Her screen is gone, and with it what matches the events: nothing is listened to until it is back. */
    fun close(activity: Activity) {
        if (owner !== activity) return
        nfcReader(false)
        resumed = null
        sink = null
        enabled = emptySet()
        apply()
        com.local.haley.agent.HaleyContextWatch.set(activity.applicationContext, enabled, emptyList()) { }
        watcher?.let { activity.application.unregisterActivityLifecycleCallbacks(it) }
        watcher = null
        owner = null
    }

    private fun apply() {
        val context = appContext ?: return
        if ("unlock" in enabled && unlockReceiver == null) {
            val r = object : BroadcastReceiver() {
                override fun onReceive(c: Context?, i: Intent?) {
                    if (i?.action == Intent.ACTION_USER_PRESENT) post(mapOf("kind" to "unlock"))
                }
            }
            context.registerReceiver(r, IntentFilter(Intent.ACTION_USER_PRESENT))
            unlockReceiver = r
        } else if ("unlock" !in enabled && unlockReceiver != null) {
            try { context.unregisterReceiver(unlockReceiver) } catch (_: IllegalArgumentException) {}
            unlockReceiver = null
        }
        nfcReader(resumed != null)
    }

    /** NFC reader mode only while Haley is on screen and the NFC trigger is on. */
    private fun nfcReader(on: Boolean) {
        val activity = resumed ?: return
        val adapter = NfcAdapter.getDefaultAdapter(activity) ?: return
        try {
            if (on && "nfc" in enabled) {
                val flags = NfcAdapter.FLAG_READER_NFC_A or NfcAdapter.FLAG_READER_NFC_B or
                    NfcAdapter.FLAG_READER_NFC_F or NfcAdapter.FLAG_READER_NFC_V
                adapter.enableReaderMode(activity, { tag ->
                    val id = tag.id?.joinToString("") { "%02x".format(it) } ?: ""
                    post(mapOf("kind" to "nfc", "tag" to id))
                }, flags, null)
            } else {
                adapter.disableReaderMode(activity)
            }
        } catch (_: RuntimeException) {
            // Activity not resumed or NFC service gone; the trigger simply does not fire.
        }
    }

    /** Called by InboxNotificationListenerService for every posted notification. */
    fun notification(pkg: String, title: String, text: String) {
        if ("notification" !in enabled || pkg == appContext?.packageName) return
        post(mapOf("kind" to "notification", "app" to pkg, "title" to title.take(200), "text" to text.take(500)))
    }

    private fun post(event: Map<String, Any>) {
        main.post { sink?.success(event) }
    }

    /**
     * A wake turn recognised on the card over another app: its words go once to her screen's
     * engine, which alone runs automatic starts (so a workflow never starts twice) and decides
     * whether a "When woken" step takes them. False when that engine is not alive or the wake
     * switch is off there (it only listens with the switch on): then nothing can start, and
     * nothing is kept for later.
     */
    @JvmStatic fun wake(words: String): Boolean {
        if (sink == null) return false
        post(mapOf("kind" to "wake", "words" to words))
        return true
    }
}
