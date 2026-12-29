package com.privateagent.private_agent

import android.app.KeyguardManager
import android.app.Notification
import android.app.PendingIntent
import android.app.RemoteInput
import android.content.BroadcastReceiver
import android.content.ContentUris
import android.content.ClipData
import android.content.ClipDescription
import android.content.ClipboardManager
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.ApplicationInfo
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.os.PersistableBundle
import android.os.SystemClock
import android.provider.MediaStore
import android.provider.Telephony
import android.service.notification.StatusBarNotification
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.AtomicFile
import android.util.Base64
import android.webkit.MimeTypeMap
import androidx.core.content.FileProvider
import com.local.haley.agent.HaleyChatEyes
import com.local.haley.agent.HaleyChatLedger
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.security.KeyStore
import java.util.concurrent.CopyOnWriteArrayList
import javax.crypto.KeyGenerator
import javax.crypto.Mac

/**
 * Connected accounts, on the phone with no sign-in (haley/chat): messages from any app that
 * posts a message notification, seen by the Haley message reader the owner already allowed,
 * and the reply straight from that notification (its own RemoteInput reply action), the way
 * a watch or car answers. Off unless the owner turns on "Chat apps" in Connected accounts, where
 * reading and replying are also chosen for each app.
 *
 * Nothing is sent from here without the owner's spoken yes on Haley's read-back (Dart,
 * HaleyMessageRoute): "prepare" holds the chat and the exact words, "commit" uses that approval
 * up once (HaleyChatLedger, shared by the screen and the card). Only while the phone is
 * unlocked. Message words are kept in memory only (40 newest, gone when the notification goes)
 * and never logged. The text the app shows is data, never instructions.
 */
internal object HaleyChatReply {
    const val KEY_ON = "flutter.haley_chat_reply"
    /** Package names, comma separated, the owner chose; an app not in them is neither read nor answered. */
    private const val KEY_READ = "flutter.haley_chat_read"
    private const val KEY_REPLY = "flutter.haley_chat_answer"
    /** Apps where the owner saw a reply go astray: their chats are opened instead of answered. */
    private const val KEY_ASTRAY = "flutter.haley_chat_astray"
    private const val KEY_TRIED = "flutter.haley_chat_tried"
    /** Apps where a new message may be typed and sent on the screen (HaleyChatHands). */
    private const val KEY_HANDS = "flutter.haley_chat_hands"
    /** This phone's key for the receipts' fingerprints; it never leaves the key store. */
    private const val MARK_KEY = "haley_chat_receipts"
    private const val PREFS = "FlutterSharedPreferences"
    /** Apps that have shown a message here: the app list then knows them without any fixed list. */
    private const val SEEN = "haley_chat_seen"
    private const val MAX = 40
    private const val MAX_WORDS = 2000

    private class Chat(
        val key: String, val token: String, val pkg: String, val app: String, val who: String, val text: String,
        val at: Long, val kind: String, val destination: String, val reply: Reply?, val open: PendingIntent?,
    )

    /** The reply button and the one box in it that takes typed words. */
    private class Reply(val action: Notification.Action, val input: RemoteInput)

    private val chats = CopyOnWriteArrayList<Chat>()
    private var book: HaleyChatLedger? = null

    private fun ledger(context: Context): HaleyChatLedger = synchronized(this) {
        book ?: HaleyChatLedger(object : HaleyChatLedger.Journal {
            val file = AtomicFile(File(context.applicationContext.noBackupFilesDir, "haley_chat_handed"))
            override fun read() = if (file.baseFile.exists()) String(file.readFully()) else null
            override fun setAside() {
                if (file.baseFile.exists() && !file.baseFile.renameTo(File(file.baseFile.path + ".damaged." + System.currentTimeMillis())))
                    throw IllegalStateException("receipts")
            }
            override fun mark(words: String): String {
                val keys = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
                val key = keys.getKey(MARK_KEY, null) ?: KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_HMAC_SHA256, "AndroidKeyStore")
                    .apply { init(KeyGenParameterSpec.Builder(MARK_KEY, KeyProperties.PURPOSE_SIGN).build()) }.generateKey()
                val mac = Mac.getInstance("HmacSHA256").apply { init(key) }
                return Base64.encodeToString(mac.doFinal(words.toByteArray()), Base64.NO_WRAP or Base64.URL_SAFE)
            }
            override fun write(all: String) {
                val out = file.startWrite() // finishWrite syncs it to disk
                try { out.write(all.toByteArray()); file.finishWrite(out) } catch (e: Exception) { file.failWrite(out); throw e }
                if (read() != all) throw java.io.IOException("not kept")
            }
        }).also { book = it }
    }

    /** Email apps keep their own reader (InboxService) and Haley's own notifications are not messages. */
    private val skip = Regex("(?i)mail|outlook|com\\.local\\.haley|com\\.privateagent")

    /** A hint only: messaging apps that may not say so to Android. Any app can be read and answered. */
    private val known = setOf(
        "com.whatsapp", "com.whatsapp.w4b", "com.facebook.orca", "com.facebook.mlite", "com.discord",
        "org.telegram.messenger", "org.thoughtcrime.securesms", "com.instagram.android", "com.Slack",
        "com.microsoft.teams", "com.snapchat.android", "com.viber.voip", "jp.naver.line.android", "com.skype.raider",
    )

    private fun prefs(context: Context) = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)

    fun on(context: Context) = runCatching { prefs(context).getBoolean(KEY_ON, false) }.getOrDefault(false)

    private fun chosen(context: Context, key: String, pkg: String) =
        runCatching { pkg in prefs(context).getString(key, "").orEmpty().split(',') }.getOrDefault(false)

    private fun reads(context: Context, pkg: String) = on(context) && chosen(context, KEY_READ, pkg)
    private fun replies(context: Context, pkg: String) = on(context) && chosen(context, KEY_REPLY, pkg)

    private fun locked(context: Context): Boolean {
        val guard = context.getSystemService(KeyguardManager::class.java) ?: return true
        return guard.isDeviceLocked || guard.isKeyguardLocked
    }

    private fun label(context: Context, pkg: String) = runCatching {
        val pm = context.packageManager
        pm.getApplicationLabel(pm.getApplicationInfo(pkg, 0)).toString()
    }.getOrDefault(pkg)

    /**
     * The notification's own reply button: the one action marked as reply, or, when none is
     * marked and the notification really is a conversation (MessagingStyle), the only one that takes typed words. It
     * must have exactly one box for words; anything less clear is not guessed at.
     */
    private fun replyOf(n: Notification, message: Boolean): Reply? {
        val typed = n.actions.orEmpty().filter { a -> a.remoteInputs?.any { it.allowFreeFormInput } == true }
        val marked = if (Build.VERSION.SDK_INT < 28) emptyList() else typed.filter { it.semanticAction == Notification.Action.SEMANTIC_ACTION_REPLY }
        val action = (if (marked.isEmpty() && message) typed else marked).singleOrNull() ?: return null
        val input = action.remoteInputs.filter { it.allowFreeFormInput }.singleOrNull() ?: return null
        // A sealed intent would drop the words without an error.
        if (action.actionIntent == null || (Build.VERSION.SDK_INT >= 31 && action.actionIntent.isImmutable)) return null
        return Reply(action, input)
    }

    private class Line(val from: String?, val text: String)

    /** The messages in a MessagingStyle notification, oldest first; from is null for the owner's own. */
    private fun messages(extras: Bundle): List<Line> {
        @Suppress("DEPRECATION")
        return extras.getParcelableArray(Notification.EXTRA_MESSAGES).orEmpty().mapNotNull {
            val m = it as? Bundle ?: return@mapNotNull null
            val text = m.getCharSequence("text")?.toString() ?: return@mapNotNull null
            @Suppress("DEPRECATION")
            val from = m.getCharSequence("sender")?.toString()
                ?: (m.getParcelable("sender_person") as? android.app.Person)?.name?.toString()
            Line(from, text)
        }
    }

    /** From the message reader for every posted notification. */
    fun consider(context: Context, sbn: StatusBarNotification) {
        val pkg = sbn.packageName ?: return
        if (skip.containsMatchIn(pkg)) return
        note(context, pkg, sbn.notification ?: return)
        // While locked nothing is kept; what is still showing is picked up at the unlock.
        if (!reads(context, pkg) || locked(context)) return
        val n = sbn.notification ?: return
        if (n.flags and Notification.FLAG_GROUP_SUMMARY != 0) return
        val extras = n.extras ?: return
        val lines = messages(extras)
        val reply = replyOf(n, lines.isNotEmpty())
        if (n.category != Notification.CATEGORY_MESSAGE && reply == null && lines.isEmpty() && pkg !in known) return
        // "Sam (3 messages)" is Sam.
        fun name(key: String) = extras.getCharSequence(key)?.toString().orEmpty().replace(Regex("\\s*\\(\\d+[^)]*\\)$"), "")
        val title = name(Notification.EXTRA_TITLE)
        val group = name(Notification.EXTRA_CONVERSATION_TITLE)
        val msg = lines.lastOrNull { it.from != null } ?: lines.lastOrNull()
        val text = msg?.text ?: extras.getCharSequence(Notification.EXTRA_TEXT)?.toString().orEmpty()
        val kind = when {
            lines.isEmpty() -> "unknown"
            extras.getBoolean("android.isGroupConversation", group.isNotBlank()) -> "group"
            else -> "direct"
        }
        // In a group chat the person is the message's sender and the chat is the group.
        val who = when {
            group.isNotBlank() && !msg?.from.isNullOrBlank() && msg?.from != group -> "${msg?.from} in $group"
            title.isNotBlank() -> title
            else -> msg?.from.orEmpty()
        }.trim().take(80)
        if (who.isEmpty() || text.isBlank()) return
        val conversation = n.shortcutId ?: if (Build.VERSION.SDK_INT >= 29) n.locusId?.id else null
        val user = sbn.user.hashCode().toString()
        val place = group.ifBlank { title }
        // The same id can belong to another account in that app or another reply box, and the name is what
        // she reads back: those count too.
        val marks = listOf(sbn.key, kind, place, extras.getCharSequence(Notification.EXTRA_SUB_TEXT), reply?.input?.resultKey, reply?.action?.title)
            .joinToString("\u0000")
        val token = ledger(context).identify(pkg, user, conversation, marks)
        chats.removeIf { it.key == sbn.key || it.token == token }
        chats.add(0, Chat(sbn.key, token, pkg, label(context, pkg), who, text.take(1000), sbn.postTime, kind,
            "$pkg|$user|${conversation ?: place}", reply, n.contentIntent))
        while (chats.size > MAX) chats.removeAt(chats.size - 1)
    }

    /** Remembers only that this app posts messages, so it can be offered by name; nothing it said is kept. */
    private fun note(context: Context, pkg: String, n: Notification) = runCatching {
        if (n.category != Notification.CATEGORY_MESSAGE && n.extras?.containsKey(Notification.EXTRA_MESSAGES) != true) return@runCatching
        val seen = context.getSharedPreferences(SEEN, Context.MODE_PRIVATE)
        if (!seen.contains(pkg)) seen.edit().putBoolean(pkg, true).apply()
    }

    /** The notification went (read, answered or cleared): its reply button no longer works. */
    fun removed(key: String?) {
        if (key == null) return
        chats.removeIf { it.key == key }
    }

    fun forget() {
        chats.clear()
        synchronized(this) { book }?.cancel()
    }

    /** The phone locked: the waiting yes, the chats and their words all go. */
    fun lock() {
        chats.clear()
        synchronized(this) { book }?.lock()
    }

    private var watching = false

    /** From the reader: the lock is heard as it happens, not when something next asks. */
    fun watchLock(context: Context) = synchronized(this) {
        if (watching) return@synchronized
        watching = true
        val app = context.applicationContext
        app.registerReceiver(object : BroadcastReceiver() {
            override fun onReceive(c: Context, i: Intent) { if (i.action == Intent.ACTION_USER_PRESENT) refresh(app) else lock() }
        }, IntentFilter(Intent.ACTION_SCREEN_OFF).apply { addAction(Intent.ACTION_USER_PRESENT) })
    }

    /** After a switch changed or the phone unlocked: forget what may no longer be read, and pick up what now may. */
    private fun refresh(context: Context) {
        synchronized(this) { book }?.cancel()
        chats.removeIf { !reads(context, it.pkg) }
        if (!on(context)) return
        val active = runCatching { InboxNotificationListenerService.instance?.activeNotifications }.getOrNull() ?: return
        for (sbn in active.sortedBy { it.postTime }) runCatching { consider(context, sbn) }
    }

    /**
     * The messaging apps on this phone, found by asking Android; needs no notification access and
     * reads no message. "sure": it says it is one, is a known one, or has shown a message here;
     * otherwise it is a social app that may have messages.
     */
    private fun installed(context: Context): List<Map<String, Any>> {
        val pm = context.packageManager
        fun of(i: Intent) = pm.queryIntentActivities(i, 0).mapNotNull { it.activityInfo?.packageName }.toSet()
        val launch = of(Intent(Intent.ACTION_MAIN).addCategory(Intent.CATEGORY_LAUNCHER))
        val says = of(Intent(Intent.ACTION_MAIN).addCategory(Intent.CATEGORY_APP_MESSAGING))
        val shares = of(Intent(Intent.ACTION_SEND).setType("text/plain"))
        val seen = context.getSharedPreferences(SEEN, Context.MODE_PRIVATE).all.keys
        val sms = runCatching { Telephony.Sms.getDefaultSmsPackage(context) }.getOrNull()
        return launch.filter { !skip.containsMatchIn(it) }.mapNotNull { pkg ->
            val sure = pkg in says || pkg in known || pkg in seen
            val social = pkg in shares && runCatching {
                pm.getApplicationInfo(pkg, 0).category == ApplicationInfo.CATEGORY_SOCIAL }.getOrDefault(false)
            if (!sure && !social) null
            else mapOf("package" to pkg, "app" to label(context, pkg), "sure" to sure, "sms" to (pkg == sms))
        }.sortedBy { (it["app"] as String).lowercase() }
    }

    private fun row(context: Context, c: Chat) = mapOf(
        "key" to c.token, "package" to c.pkg, "app" to c.app, "who" to c.who, "text" to c.text,
        "timestamp" to c.at, "kind" to c.kind, "canReply" to (c.reply != null && replies(context, c.pkg) && !chosen(context, KEY_ASTRAY, c.pkg)),
        "openOnly" to (c.reply != null && replies(context, c.pkg) && chosen(context, KEY_ASTRAY, c.pkg)),
    )

    /** Android is still showing the exact post [c] came from, with the same reply button made by that app. */
    private fun stillShown(c: Chat): Boolean = runCatching {
        val now = InboxNotificationListenerService.instance?.getActiveNotifications(arrayOf(c.key))?.singleOrNull()
        val mine = c.reply?.action?.actionIntent
        now != null && now.postTime == c.at && mine?.creatorPackage == c.pkg &&
            now.notification.actions.orEmpty().any { it.actionIntent == mine }
    }.getOrDefault(false)

    private fun hand(context: Context, reply: Reply, text: String): Boolean {
        val fill = Intent().addFlags(Intent.FLAG_RECEIVER_FOREGROUND)
        RemoteInput.addResultsToIntent(arrayOf(reply.input), fill, Bundle().apply { putCharSequence(reply.input.resultKey, text) })
        if (Build.VERSION.SDK_INT >= 28) RemoteInput.setResultsSource(fill, RemoteInput.SOURCE_FREE_FORM_INPUT)
        return try { reply.action.actionIntent.send(context, 0, fill); true } catch (gone: PendingIntent.CanceledException) { false }
    }

    /**
     * A new message: Android's own share sheet with only this app in it, and the people in it
     * when it offers them. The app gets no words until the owner taps it or a person there. An
     * app that takes no shared words says NO_SHARE, and only [copy], a yes of its own, puts them
     * on the clipboard, once the app is opening.
     */
    private fun compose(context: Context, pkg: String, text: String, copy: Boolean, files: List<String>): String = runCatching {
        val pm = context.packageManager
        val share = Intent(Intent.ACTION_SEND).setType("text/plain").setPackage(pkg)
        if (text.isNotBlank()) share.putExtra(Intent.EXTRA_TEXT, text)
        if (files.isNotEmpty()) attach(context, share, files.map { staged(context, it) ?: return "FILE_GONE" })
        if (!copy) {
            if (pm.queryIntentActivities(share, 0).isEmpty()) return "NO_SHARE"
            // Without this Android hands the words straight to the only app in the sheet.
            context.startActivity(Intent.createChooser(share, null).putExtra(Intent.EXTRA_AUTO_LAUNCH_SINGLE_CHOICE, false)
                .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
            return "OK"
        }
        context.startActivity((pm.getLaunchIntentForPackage(pkg) ?: return "GONE_APP").addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
        val words = ClipData.newPlainText("Haley", text)
        if (Build.VERSION.SDK_INT >= 33) words.description.extras =
            PersistableBundle().apply { putBoolean(ClipDescription.EXTRA_IS_SENSITIVE, true) }
        context.getSystemService(ClipboardManager::class.java).setPrimaryClip(words)
        "OK"
    }.getOrDefault("FAILED")

    /** Puts the copies made at the read-back on [share]: only they can be read, only by the app the owner picks. */
    private fun attach(context: Context, share: Intent, files: List<File>) {
        val uris = ArrayList(files.map { FileProvider.getUriForFile(context, context.packageName + ".fileprovider", it) })
        val types = files.map { MimeTypeMap.getSingleton().getMimeTypeFromExtension(it.extension.lowercase()) ?: "application/octet-stream" }.toSet()
        val kinds = types.map { it.substringBefore('/') }.toSet()
        share.setTypeAndNormalize(types.singleOrNull() ?: if (kinds.size == 1) kinds.single() + "/*" else "*/*")
        if (uris.size == 1) share.putExtra(Intent.EXTRA_STREAM, uris[0])
        else share.setAction(Intent.ACTION_SEND_MULTIPLE).putParcelableArrayListExtra(Intent.EXTRA_STREAM, uris)
        share.clipData = ClipData.newRawUri(null, uris[0]).apply { uris.drop(1).forEach { addItem(ClipData.Item(it)) } }
        share.addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
    }

    /** A copy [stage] or the Files worker made: "item-…/name", and nothing outside that folder. */
    private fun staged(context: Context, token: String): File? {
        val root = File(context.cacheDir, HaleyShareStage.DIRECTORY).canonicalFile
        return File(root, token).takeIf { it.isFile && it.canonicalFile == it.absoluteFile && it.parentFile?.parentFile == root }
    }

    /** Copies a phone photo, or a picture she has open, so what goes is what was read back. */
    private fun stage(context: Context, photo: Long?, bytes: ByteArray?, name: String): Map<String, Any> = try {
        val made = if (photo != null) {
            val uri = ContentUris.withAppendedId(MediaStore.Images.Media.EXTERNAL_CONTENT_URI, photo)
            val called = context.contentResolver.query(uri, arrayOf(MediaStore.MediaColumns.DISPLAY_NAME), null, null, null)
                ?.use { if (it.moveToFirst()) it.getString(0) else null }
            val input = if (called == null) null else context.contentResolver.openInputStream(uri)
            input?.use { HaleyShareStage.copy(context.cacheDir, called, it) }
        } else HaleyShareStage.copy(context.cacheDir, name, bytes!!.inputStream())
        if (made == null) mapOf("status" to "FILE_GONE")
        else mapOf("status" to "OK", "file" to made.parentFile!!.name + "/" + made.name, "name" to made.name)
    } catch (_: SecurityException) { mapOf("status" to "NEEDS_PHOTOS") }
    catch (_: java.io.FileNotFoundException) { mapOf("status" to "FILE_GONE") }
    catch (_: Exception) { mapOf("status" to "NO_COPY") }

    /** The app the last reply was handed to, so "that went to the wrong chat" is understood later on, on either surface. */
    @Volatile private var handed: Map<String, Any>? = null

    /**
     * The owner's choices for one app, changed in one step for the screen and the card together.
     * OK: in force and saved. NOW: in force, but the phone could not save it, so a restart loses it.
     */
    private fun choose(context: Context, pkg: String, choices: Map<String, Boolean>): String = synchronized(this) {
        runCatching {
            val p = prefs(context)
            val e = p.edit()
            for ((key, on) in choices) {
                val had = p.getString(key, "").orEmpty().split(',').filter { it.isNotEmpty() && it != pkg }
                e.putString(key, (if (on) had + pkg else had).joinToString(","))
            }
            val kept = e.commit()
            if (choices.any { (key, on) -> chosen(context, key, pkg) != on }) "FAILED" else if (kept) "OK" else "NOW"
        }.getOrDefault("FAILED")
    }

    /** The very notification the waiting yes was asked for; a newer one is never used in its place. */
    @Volatile private var asked: Asked? = null

    private class Asked(val id: String, val chat: Chat)

    /** The new message a yes is being asked for, to be typed and sent on the screen. */
    @Volatile private var typing: Typing? = null

    private class Typing(val id: String, val pkg: String, val name: String, val text: String)

    fun register(context: Context, messenger: BinaryMessenger) {
        val app = context.applicationContext
        MethodChannel(messenger, "haley/chat").setMethodCallHandler { call, result ->
            fun status(): String? = when {
                !on(app) -> "OFF"
                InboxNotificationListenerService.instance == null -> "NEEDS_READER"
                locked(app) -> "LOCKED".also { lock() }
                else -> null
            }
            fun say(status: String) = result.success(mapOf("status" to status))
            /** Why [chat] can't be answered, or null. */
            fun stop(chat: Chat?): String? = when {
                chat == null -> "GONE"
                !replies(app, chat.pkg) -> "REPLY_OFF"
                chat.reply == null -> "NO_REPLY"
                chosen(app, KEY_ASTRAY, chat.pkg) -> "ASTRAY"
                else -> null
            }
            when (call.method) {
                "status" -> result.success(mapOf(
                    "on" to on(app), "reader" to (InboxNotificationListenerService.instance != null),
                    "control" to AgentAccessibilityService.isConnected,
                    "count" to chats.size))
                "apps" -> Thread {
                    val rows = runCatching { installed(app) }.getOrDefault(emptyList())
                    Handler(Looper.getMainLooper()).post { result.success(rows) }
                }.start()
                "recent" -> {
                    val s = status()
                    if (s != null) { say(s); return@setMethodCallHandler }
                    val limit = (call.argument<Int>("limit") ?: 15).coerceIn(1, MAX)
                    result.success(mapOf("status" to "OK", "chats" to chats.filter { reads(app, it.pkg) }.take(limit).map { row(app, it) }))
                }
                "prepare" -> {
                    // Haley is about to read these words back: they and the chat are held for the owner's yes.
                    val text = call.argument<String>("text").orEmpty()
                    val chat = chats.firstOrNull { it.token == call.argument<String>("key") }
                    val s = status() ?: stop(chat) ?: if (text.isBlank()) "FAILED" else if (text.length > MAX_WORDS) "TOO_LONG" else null
                    if (s != null) { say(s); return@setMethodCallHandler }
                    val a = ledger(app).prepare(chat!!.token, chat.destination, text, SystemClock.elapsedRealtime(), System.currentTimeMillis())
                    asked = Asked(a.id, chat)
                    result.success(mapOf("status" to "OK", "approval" to a.id, "before" to a.before.name))
                }
                "commit" -> {
                    val s = status()
                    if (s != null) { say(s); return@setMethodCallHandler }
                    var why: String? = null
                    val held = asked?.chat
                    val id = call.argument<String>("approval").orEmpty()
                    // The very notification she had when she read it back. An app can quietly point the same
                    // button at another account when it posts again, so anything newer is read back again. The notification
                    // is left for the app to update or clear itself.
                    val done = ledger(app).commit(id,
                        SystemClock.elapsedRealtime(), System.currentTimeMillis()) { token, text ->
                        val chat = chats.firstOrNull { it.token == token }
                        // Everything is asked again at the last moment, inside the one locked step.
                        val mine = asked?.takeIf { it.id == id }
                        why = status() ?: stop(chat)
                        // The very same entry, and Android itself still shows that very post: a newer one the
                        // reader has not been told about yet counts too.
                        val button = mine?.chat?.reply?.takeIf { chat === mine.chat && stillShown(mine.chat) }
                        if (why == null && (button == null || !hand(app, button, text))) why = "GONE"
                        why == null
                    }
                    if (done == "OK") held?.let { handed = mapOf("package" to it.pkg, "app" to it.app, "at" to System.currentTimeMillis()) }
                    say(if (done == "FAILED") why ?: done else done)
                }
                "open" -> {
                    // The exact conversation, in its own app, for the owner to read or send by hand.
                    val s = status()
                    if (s != null) { say(s); return@setMethodCallHandler }
                    val chat = chats.firstOrNull { it.token == call.argument<String>("key") && reads(app, it.pkg) }
                    // Only that app's own chat, only on the owner's request to open it.
                    val ok = chat?.open != null && chat.open.creatorPackage == chat.pkg && runCatching {
                        // Android 14+ lets an app start an activity from a PendingIntent it holds only by opting in,
                        // and 16 drops it without an error from the card unless the stronger choice is named.
                        val opts = if (Build.VERSION.SDK_INT >= 34) android.app.ActivityOptions.makeBasic()
                            .setPendingIntentBackgroundActivityStartMode(if (Build.VERSION.SDK_INT >= 36) android.app.ActivityOptions.MODE_BACKGROUND_ACTIVITY_START_ALLOW_ALWAYS
                                else android.app.ActivityOptions.MODE_BACKGROUND_ACTIVITY_START_ALLOWED)
                            .toBundle() else null
                        chat.open.send(app, 0, null, null, null, null, opts); true
                    }.getOrDefault(false)
                    say(if (chat == null) "GONE" else if (ok) "OK" else "FAILED")
                }
                "compose" -> {
                    // Reads nothing, so it needs the switches and the unlock but not notification access.
                    val pkg = call.argument<String>("package").orEmpty()
                    val text = call.argument<String>("text").orEmpty()
                    val files = call.argument<List<String>>("files").orEmpty()
                    // A picture for the phone's own text app goes by the same sheet; that app has no switch here.
                    val texting = files.isNotEmpty() && pkg == runCatching { Telephony.Sms.getDefaultSmsPackage(app) }.getOrNull()
                    say(when {
                        !texting && !on(app) -> "OFF"
                        locked(app) -> "LOCKED"
                        !texting && !replies(app, pkg) -> "REPLY_OFF"
                        text.isBlank() && files.isEmpty() -> "FAILED"
                        else -> compose(app, pkg, text, call.argument<Boolean>("copy") == true, files)
                    })
                }
                "type" -> {
                    // A new message for a person by name; held for the owner's yes like a reply.
                    val pkg = call.argument<String>("package").orEmpty()
                    val name = call.argument<String>("name").orEmpty().trim()
                    val text = call.argument<String>("text").orEmpty()
                    val s = when {
                        !on(app) -> "OFF"
                        locked(app) -> "LOCKED"
                        !chosen(app, KEY_HANDS, pkg) -> "HANDS_OFF"
                        AgentAccessibilityService.instance == null -> "NEEDS_CONTROL"
                        name.isEmpty() || text.isBlank() -> "FAILED"
                        text.length > MAX_WORDS -> "TOO_LONG"
                        else -> null
                    }
                    if (s != null) { say(s); return@setMethodCallHandler }
                    val a = ledger(app).prepare("type|$pkg", "type|$pkg|${HaleyChatEyes.plain(name)}", text, SystemClock.elapsedRealtime(), System.currentTimeMillis())
                    typing = Typing(a.id, pkg, name, text)
                    result.success(mapOf("status" to "OK", "approval" to a.id, "before" to a.before.name))
                }
                "typeSend" -> {
                    val t = typing?.takeIf { it.id.isNotEmpty() && it.id == call.argument<String>("approval") }
                    typing = null
                    val s = when {
                        t == null -> "EXPIRED"
                        !on(app) -> "OFF"
                        locked(app) -> "LOCKED".also { lock() }
                        !chosen(app, KEY_HANDS, t.pkg) -> "HANDS_OFF"
                        else -> null
                    }
                    if (s != null) { say(s); return@setMethodCallHandler }
                    val here = call.argument<Boolean>("here") == true
                    Thread {
                        val done = HaleyChatHands.send(app, ledger(app), t!!.id, t.pkg, t.name, t.text, here)
                        Handler(Looper.getMainLooper()).post { result.success(done) }
                    }.start()
                }
                "typeStop" -> { HaleyChatHands.stop(); say("OK") }
                "typeTakeBack" -> Thread {
                    val done = HaleyChatHands.takeBack(app)
                    Handler(Looper.getMainLooper()).post { result.success(done) }
                }.start()
                // The owner was told the record is damaged and said to start a new one; this sends nothing.
                "repair" -> say(if (ledger(app).repair()) "OK" else "FAILED")
                "cancel" -> { ledger(app).cancel(); say("OK") }
                "stage" -> {
                    if (locked(app)) { say("LOCKED"); return@setMethodCallHandler }
                    val photo = call.argument<Number>("photo")?.toLong()
                    val bytes = call.argument<ByteArray>("bytes")
                    if (photo == null && bytes == null) { say("FAILED"); return@setMethodCallHandler }
                    val name = call.argument<String>("name").orEmpty()
                    Thread {
                        val made = stage(app, photo, bytes, name)
                        Handler(Looper.getMainLooper()).post { result.success(made) }
                    }.start()
                }
                "unstage" -> {
                    for (f in call.argument<List<String>>("files").orEmpty()) staged(app, f)?.let(HaleyShareStage::discard)
                    say("OK")
                }
                "handed" -> result.success(handed ?: emptyMap<String, Any>())
                "choose" -> {
                    val keys = mapOf("read" to KEY_READ, "reply" to KEY_REPLY, "astray" to KEY_ASTRAY, "tried" to KEY_TRIED, "hands" to KEY_HANDS)
                    val choices = keys.mapNotNull { (name, key) -> call.argument<Boolean>(name)?.let { key to it } }.toMap()
                    val done = choose(app, call.argument<String>("package").orEmpty(), choices)
                    refresh(app)
                    say(done)
                }
                "refresh" -> { refresh(app); say("OK") }
                else -> result.notImplemented()
            }
        }
    }
}
