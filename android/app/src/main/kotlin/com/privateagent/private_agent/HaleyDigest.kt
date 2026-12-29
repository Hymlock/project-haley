package com.privateagent.private_agent

import android.app.KeyguardManager
import android.app.Notification
import android.content.Context
import android.service.notification.StatusBarNotification
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import java.util.UUID
import java.util.concurrent.ArrayBlockingQueue
import java.util.concurrent.RejectedExecutionException
import java.util.concurrent.ThreadPoolExecutor
import java.util.concurrent.TimeUnit
import com.local.haley.agent.HaleyDigestOrder
import com.local.haley.agent.HaleyDigestStorage
import com.local.haley.agent.memory.AndroidKeystoreAead
import com.local.haley.agent.memory.SealedMemoryStore

/**
 * Notification digest log (haley/digest). Off unless the owner turns on
 * "Notification digest" in Permissions. While on, the Haley message reader adds
 * each new notification from other apps (not ongoing, not Haley's own, no progress
 * or service notices) to a rolling log in Haley's private storage: at most 400
 * entries and 48 hours. Nothing leaves the phone. Clearing the switch deletes it.
 */
internal object HaleyDigest {
    private const val KEY_ON = "flutter.haley_digest_on"
    private const val KEY_EPOCH = "flutter.haley_digest_epoch"
    private const val KEY_CURSOR = "flutter.haley_digest_cursor"
    private const val KEY_SEQUENCE = "flutter.haley_digest_sequence"
    private const val KEY_LEGACY_CURSOR = "flutter.haley_digest_read_at"
    private const val MAX = 400
    private const val KEEP_MS = 48L * 3600 * 1000
    private val lock = Any()
    private var cache: MutableList<JSONObject>? = null
    private var key: SealedMemoryStore.Aead? = null
    @Volatile private var logUnavailable = false
    private val incoming = ThreadPoolExecutor(0, 1, 30, TimeUnit.SECONDS, ArrayBlockingQueue(32))

    @Volatile private var storageFailed = false

    private data class Switch(val enabled: Boolean, val epoch: String)

    private fun settings(context: Context) =
        context.getSharedPreferences("FlutterSharedPreferences", Context.MODE_PRIVATE)

    private fun state(context: Context): Switch = runCatching {
        val values = settings(context).all
        Switch(!storageFailed && values[KEY_ON] == true, values[KEY_EPOCH] as? String ?: "")
    }.getOrDefault(Switch(false, ""))

    private fun savedOrder(context: Context, epoch: String): Long? {
        val prefix = "$epoch:"
        val value = (settings(context).all[KEY_SEQUENCE] as? String).orEmpty()
        return if (value.startsWith(prefix)) value.substring(prefix.length).toLongOrNull()?.takeIf { it >= 0L }
            else null
    }

    private fun access(context: Context) =
        com.local.haley.agent.HaleyNotificationGrant.granted(context)

    private fun locked(context: Context): Boolean {
        val guard = context.getSystemService(KeyguardManager::class.java) ?: return true
        return guard.isDeviceLocked || guard.isKeyguardLocked
    }

    private fun storage(context: Context, needKey: Boolean = true): HaleyDigestStorage {
        val cipher = if (!needKey) null else key ?: AndroidKeystoreAead
            .getOrCreate("haley.digest.log.v1", false).also { key = it }
        return HaleyDigestStorage(File(context.noBackupFilesDir, "haley-digest.v1").toPath(),
            File(context.filesDir, "haley-digest.json").toPath(), cipher)
    }

    private fun load(context: Context, active: Switch): MutableList<JSONObject> = synchronized(lock) {
        cache ?: run {
            val store = storage(context)
            val migrate = store.needsMigration()
            val bytes = store.read()
            val arr = try {
                if (bytes == null) JSONArray() else JSONArray(String(bytes, Charsets.UTF_8))
            } finally {
                bytes?.fill(0)
            }
            val cutoff = System.currentTimeMillis() - KEEP_MS
            val rows = MutableList(arr.length()) { arr.getJSONObject(it) }.apply {
                removeAll { it.optString("epoch") != active.epoch || it.optLong("at") < cutoff }
                while (size > MAX) removeAt(0)
            }
            if (migrate) save(store, rows) else store.removeLegacy()
            rows.also { cache = it }
        }
    }

    private fun save(store: HaleyDigestStorage, list: List<JSONObject>) {
        val clear = JSONArray(list).toString().toByteArray(Charsets.UTF_8)
        try { store.write(clear) } finally { clear.fill(0) }
    }

    private val skipCategories = setOf(
        Notification.CATEGORY_PROGRESS, Notification.CATEGORY_SERVICE, Notification.CATEGORY_TRANSPORT,
        Notification.CATEGORY_SYSTEM, Notification.CATEGORY_STATUS, Notification.CATEGORY_NAVIGATION,
    )

    /** Called by the message reader for each newly posted notification. */
    fun add(context: Context, sbn: StatusBarNotification) {
        val startedIn = state(context)
        if (!startedIn.enabled || !access(context)) return
        val n = sbn.notification ?: return
        if (sbn.packageName == context.packageName || sbn.isOngoing) return
        if (n.flags and Notification.FLAG_GROUP_SUMMARY != 0) return
        if (n.category in skipCategories) return
        val extras = n.extras ?: return
        val title = extras.getCharSequence(Notification.EXTRA_TITLE)?.toString()?.trim().orEmpty()
        val text = (extras.getCharSequence(Notification.EXTRA_BIG_TEXT) ?: extras.getCharSequence(Notification.EXTRA_TEXT))
            ?.toString()?.trim().orEmpty()
        if (title.isEmpty() && text.isEmpty()) return
        val conversation = extras.getCharSequence(Notification.EXTRA_CONVERSATION_TITLE)?.toString().orEmpty()
        val entry = JSONObject()
            .put("key", sbn.key)
            .put("pkg", sbn.packageName)
            .put("app", label(context, sbn.packageName))
            .put("title", title.take(80))
            .put("text", text.take(400))
            .put("group", conversation.take(80))
            .put("category", n.category ?: "")
            .put("at", sbn.postTime)
            .put("epoch", startedIn.epoch)
        try {
            incoming.execute {
                synchronized(lock) {
                    if (state(context) != startedIn || !access(context)) return@execute
                    runCatching {
                        val list = ArrayList(load(context, startedIn))
                        val consumed = savedOrder(context, startedIn.epoch) ?: 0L
                        val high = list.maxOfOrNull { it.optLong("order") } ?: 0L
                        val cutoff = System.currentTimeMillis() - KEEP_MS
                        // Unchanged reposts are not newly unread. Preserve the same version's receipt.
                        val same = list.lastOrNull { it.optString("epoch") == startedIn.epoch && it.optLong("at") >= cutoff &&
                            it.optString("key") == entry.optString("key") &&
                            it.optString("title") == entry.optString("title") &&
                            it.optString("text") == entry.optString("text") }
                        entry.put("order", same?.optLong("order") ?: HaleyDigestOrder.next(consumed, high))
                        list.removeAll { it.optString("epoch") != startedIn.epoch || it === same }
                        list.add(entry)
                        list.removeAll { it.optLong("at") < cutoff }
                        while (list.size > MAX) list.removeAt(0)
                        save(storage(context), list)
                        cache = list
                    }.onFailure { logUnavailable = true }
                }
            }
        } catch (_: RejectedExecutionException) {
            // Do not retain another unbounded copy of notification text.
            logUnavailable = true
        }
    }

    private val labels = HashMap<String, String>()
    private fun label(context: Context, pkg: String): String = labels.getOrPut(pkg) {
        runCatching {
            val pm = context.packageManager
            pm.getApplicationLabel(pm.getApplicationInfo(pkg, 0)).toString()
        }.getOrDefault(pkg)
    }

    fun register(activity: Context, messenger: BinaryMessenger) {
        MethodChannel(messenger, "haley/digest").setMethodCallHandler { call, result ->
            val ctx = activity.applicationContext
            when (call.method) {
                "list" -> {
                    val since = (call.argument<Number>("since") ?: 0).toLong()
                    val until = (call.argument<Number>("until") ?: Long.MAX_VALUE).toLong()
                    val startInclusive = call.argument<Boolean>("includeStart") == true
                    val catchUp = call.argument<Boolean>("catchUp") == true && !startInclusive
                    val afterOrder = if (catchUp) call.argument<Number>("afterOrder")?.toLong()?.takeIf { it >= 0L } else null
                    val lockedAtStart = locked(ctx)
                    // Fail closed: saved previews are read only while notification
                    // access is still granted and the digest is still on, checked now.
                    val granted = access(ctx)
                    val before = state(ctx)
                    val cutoff = System.currentTimeMillis() - KEEP_MS
                    val out = if (lockedAtStart || !granted || !before.enabled) null else runCatching { synchronized(lock) {
                        val rows = load(ctx, before).filter { it.optString("epoch") == before.epoch && it.optLong("at") >= cutoff }
                        val order = maxOf(afterOrder ?: 0L, rows.maxOfOrNull { it.optLong("order") } ?: 0L)
                        val items = rows.filter {
                            HaleyDigestOrder.includes(it.optLong("at"), it.optLong("order"), cutoff, since,
                                until, startInclusive, catchUp, afterOrder)
                        }.map { o ->
                            mapOf("pkg" to o.optString("pkg"), "app" to o.optString("app"), "title" to o.optString("title"),
                                "text" to o.optString("text"), "group" to o.optString("group"),
                                "category" to o.optString("category"), "at" to o.optLong("at"), "order" to o.optLong("order"))
                        }
                        Pair(items, order)
                    } }.getOrNull()
                    if (out == null && !lockedAtStart && granted && before.enabled) logUnavailable = true
                    val stillGranted = granted && access(ctx)
                    val after = state(ctx)
                    val locked = lockedAtStart || locked(ctx)
                    val current = out?.takeIf { stillGranted && before == after && after.enabled && !locked }
                    result.success(mapOf("reader" to stillGranted, "on" to after.enabled, "locked" to locked,
                        "epoch" to before.epoch, "readable" to (out != null), "incomplete" to logUnavailable,
                        "through" to if (catchUp) current?.second else null,
                        "items" to (current?.first ?: emptyList<Map<String, Any>>())))
                }
                "state" -> result.success(state(ctx).enabled)
                "consume" -> {
                    val expected = call.argument<String>("epoch")
                    val through = call.argument<Number>("through")?.toLong()
                    val previously = call.argument<Number>("afterOrder")?.toLong()
                    val at = call.argument<Number>("at")?.toLong()
                    val saved = synchronized(lock) {
                        val current = state(ctx)
                        if (!current.enabled || expected != current.epoch || locked(ctx) || !access(ctx) ||
                            through == null || at == null || at < 0L) return@synchronized false
                        val old = savedOrder(ctx, current.epoch)
                        runCatching {
                            val high = maxOf(old ?: 0L, load(ctx, current).maxOfOrNull { it.optLong("order") } ?: 0L)
                            if (!HaleyDigestOrder.mayConsume(previously, old, through, high) ||
                                locked(ctx) || !access(ctx)) return@runCatching false
                            val prefs = settings(ctx)
                            val prefix = "${current.epoch}:"
                            val last = if (current.epoch.isEmpty()) (prefs.all[KEY_LEGACY_CURSOR] as? Long) ?: 0L
                                else (prefs.all[KEY_CURSOR] as? String)?.takeIf { it.startsWith(prefix) }
                                    ?.substring(prefix.length)?.toLongOrNull() ?: 0L
                            val edit = prefs.edit().putString(KEY_SEQUENCE, "$prefix$through")
                            if (current.epoch.isEmpty()) edit.putLong(KEY_LEGACY_CURSOR, maxOf(at, last))
                            else edit.putString(KEY_CURSOR, "$prefix${maxOf(at, last)}")
                            edit.commit()
                        }.getOrDefault(false)
                    }
                    val after = state(ctx)
                    result.success(mapOf("reader" to access(ctx), "on" to after.enabled, "locked" to locked(ctx),
                        "epoch" to after.epoch, "saved" to saved))
                }
                "validate" -> {
                    val current = state(ctx)
                    result.success(mapOf("reader" to access(ctx), "on" to current.enabled,
                        "locked" to locked(ctx), "epoch" to current.epoch))
                }
                "setEnabled" -> {
                    val requested = call.argument<Boolean>("enabled")
                    if (requested == null || locked(ctx) || activity !is android.app.Activity) {
                        result.success(mapOf("enabled" to state(ctx).enabled, "saved" to false))
                        return@setMethodCallHandler
                    }
                    val change = synchronized(lock) {
                        if (requested && state(ctx).enabled) {
                            return@synchronized mapOf("enabled" to true, "saved" to true, "cleared" to true)
                        }
                        // Atomically retire every old preview and cursor before clearing files.
                        // Even a failed delete cannot revive a previous generation.
                        val saved = runCatching {
                            settings(ctx).edit().putBoolean(KEY_ON, requested)
                                .putString(KEY_EPOCH, UUID.randomUUID().toString())
                                .remove(KEY_CURSOR).remove(KEY_LEGACY_CURSOR).remove(KEY_SEQUENCE).commit()
                        }.getOrDefault(false)
                        storageFailed = !saved
                        cache = mutableListOf()
                        val removed = runCatching { storage(ctx, needKey = false).erase() }.getOrDefault(false)
                        logUnavailable = !removed
                        mapOf("enabled" to state(ctx).enabled, "saved" to saved, "cleared" to removed)
                    }
                    result.success(change)
                }
                else -> result.notImplemented()
            }
        }
    }
}
