package com.privateagent.private_agent

import android.app.Activity
import android.app.KeyguardManager
import android.content.ClipData
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.os.Environment
import android.os.Handler
import android.os.Looper
import android.provider.Settings
import android.webkit.MimeTypeMap
import androidx.core.content.FileProvider
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import me.zhanghai.android.files.compat.getMimeTypeFromExtensionCompat
import java.io.File
import java.nio.file.Files
import java.util.UUID
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.Executors
import java.util.concurrent.CancellationException
import java.util.concurrent.atomic.AtomicLong

internal object HaleyFiles {
    /** "open" or "share" found no app on the phone that takes this file (HaleyFiles.noApp in Dart). */
    const val NO_APP = "No app can open this"
    /** "open" started the one app (or the default app) that takes the file (HaleyFiles.openedInApp in Dart). */
    const val OPENED_IN_APP = "Opened in its app"
    // Both engines serialize mutations against a common workspace.
    private val worker = Executors.newSingleThreadExecutor()
    private val main = Handler(Looper.getMainLooper())
    private class Monitor { val bytes = AtomicLong(); @Volatile var cancelled = false }
    private val jobs = ConcurrentHashMap<String, Monitor>()
    private fun mime(f: File) = MimeTypeMap.getSingleton().getMimeTypeFromExtensionCompat(f.extension.lowercase()) ?: "application/octet-stream"
    /** The engines running now: told when Haley has made something, so one of them files it. */
    private val engines = java.util.Collections.newSetFromMap(java.util.WeakHashMap<BinaryMessenger, Boolean>())

    // Private, transient chosen-file preview fence shared across both Flutter engines.
    // No filenames or bytes are sent in the invalidation event.
    @Volatile var selectedPreviewEpoch = 0L
        private set
    private var previewScreenWatch = false
    fun invalidateSelectedPreview() {
        selectedPreviewEpoch++
        main.post {
            synchronized(engines) { engines.toList() }.forEach {
                MethodChannel(it, "haley/filePreview").invokeMethod("invalidate", null)
            }
        }
    }

    private fun watchPreviewScreen(context: Context) {
        if (previewScreenWatch) return
        previewScreenWatch = true
        val app = context.applicationContext
        val receiver = object : android.content.BroadcastReceiver() {
            override fun onReceive(context: Context, intent: Intent) {
                if (intent.action == Intent.ACTION_SCREEN_OFF) invalidateSelectedPreview()
            }
        }
        val filter = android.content.IntentFilter(Intent.ACTION_SCREEN_OFF)
        if (Build.VERSION.SDK_INT >= 33) app.registerReceiver(receiver, filter, Context.RECEIVER_NOT_EXPORTED)
        else @Suppress("UnspecifiedRegisterReceiverFlag") app.registerReceiver(receiver, filter)
    }

    /** The owner's folder from the top of the phone's storage; null when none is chosen or it is on a card. */
    private fun chosen(context: Context): String? {
        val tree = context.getSharedPreferences("haley-folder-access", Context.MODE_PRIVATE).getString("approvedTree", null) ?: return null
        val id = runCatching { android.provider.DocumentsContract.getTreeDocumentId(Uri.parse(tree)) }.getOrNull() ?: return null
        return id.removePrefix("primary:").trim('/').takeIf { id.startsWith("primary:") && it.isNotEmpty() }
    }

    /** One finished thing in Haley's own storage, by the name of its place there. Nothing else can be named. */
    private fun made(context: Context, from: String): File {
        val place = from.substringBefore(':')
        val name = from.substringAfter(':')
        if (place == "code") {
            val root = File(context.applicationInfo.dataDir, "app_flutter/Code")
            require(!Files.isSymbolicLink(root.toPath()))
            var item = root
            for (part in name.split('/')) {
                require(part.isNotBlank() && part !in setOf(".", "..", ".haley-meta") && '\\' !in part)
                item = File(item, part)
                require(!Files.isSymbolicLink(item.toPath()))
            }
            require(item.isFile && item.canonicalFile.toPath().startsWith(root.canonicalFile.toPath()))
            return item
        }
        require(name.isNotEmpty() && '/' !in name && !name.startsWith(".")) { "Unknown item" }
        return when (place) {
            "pictures" -> File(context.noBackupFilesDir, "haley/generated").resolve("$name.png")
            "audio" -> File(context.noBackupFilesDir, "haley/generated-audio").resolve("$name.wav")
            "studio" -> File(context.filesDir, "haley/studio").resolve(name)
            "incoming" -> File(context.filesDir, "haley").resolve("incoming").resolve(name)
            else -> error("Unknown item")
        }.also { require(it.isFile && !Files.isSymbolicLink(it.toPath())) { "Missing item" } }
    }

    /** The app file the owner named or picked in shared storage. */
    private fun apk(context: Context, call: MethodCall): File {
        check(!context.getSystemService(KeyguardManager::class.java).isDeviceLocked) { "Unlock the phone to use Files." }
        val shared = Environment.getExternalStorageDirectory()
        // "apkInfo" answers with the full path, and "install" is asked with it.
        return FileWorkspace(shared).path(call.argument<String>("path").orEmpty().removePrefix(shared.path + "/"))
            .also { require(it.isFile && it.extension.equals("apk", true)) { "Choose an .apk file." } }
    }

    /** The gallery and other apps see a file at once, and forget one that moved. */
    private fun tell(context: Context, vararg files: File) =
        android.media.MediaScannerConnection.scanFile(context.applicationContext, files.map { it.path }.toTypedArray(), null, null)

    private fun manager() = Build.VERSION.SDK_INT < 30 || Environment.isExternalStorageManager()

    fun register(context: Context, messenger: BinaryMessenger, approvedFolder: MethodChannel.MethodCallHandler, git: MethodChannel.MethodCallHandler, inbox: MethodChannel.MethodCallHandler) {
        synchronized(engines) { engines += messenger }
        watchPreviewScreen(context)
        com.local.haley.agent.export.GeneratedImageCatalog.onMade = Runnable {
            main.post { synchronized(engines) { engines.toList() }.forEach { MethodChannel(it, "haley/made").invokeMethod("made", null) } }
        }
        MethodChannel(messenger, "haley/files").setMethodCallHandler { call, result ->
            if(call.method.startsWith("git/") || call.method.startsWith("inbox/")) {
                if(context.getSystemService(KeyguardManager::class.java).isDeviceLocked) {
                    result.error("LOCKED","Unlock to use Files.",null)
                } else {
                    val handler = if(call.method.startsWith("git/")) git else inbox
                    handler.onMethodCall(MethodCall(call.method.substringAfter('/'),call.arguments),result)
                }
                return@setMethodCallHandler
            }
            if (call.method in setOf("currentTree","hasReadAccess","chooseFolder","listSelectedFolder","listTree","selectedPreview","selectedPreviewValid","selectedPreviewCancel","applyBatchStep","renamePath","copyPath","movePath","createFolder","createFile")) {
                approvedFolder.onMethodCall(call,result)
                return@setMethodCallHandler
            }
            val id = call.argument<String>("job") ?: UUID.randomUUID().toString()
            when (call.method) {
                "chosenFolder" -> result.success(chosen(context))
                "progress" -> result.success(jobs[id]?.bytes?.get())
                "cancel" -> { jobs[id]?.cancelled = true; result.success(null) }
                "access" -> result.success(mapOf("locked" to context.getSystemService(KeyguardManager::class.java).isDeviceLocked, "allFiles" to manager(), "trees" to context.contentResolver.persistedUriPermissions.filter { it.isReadPermission }.map { it.uri.toString() }))
                "openShizuku" -> try {
                    val intent = context.packageManager.getLaunchIntentForPackage("moe.shizuku.privileged.api")
                        ?: error("Install or start the Shizuku manager, then return here.")
                    context.startActivity(intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
                    result.success(null)
                } catch(e: Exception) { result.error("shizuku",e.message,null) }
                "settings" -> try {
                    check(!context.getSystemService(KeyguardManager::class.java).isDeviceLocked) { "Unlock to change file access." }
                    val intent = if (Build.VERSION.SDK_INT >= 30) Intent(Settings.ACTION_MANAGE_APP_ALL_FILES_ACCESS_PERMISSION) else Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS)
                    if (context !is Activity) intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                    context.startActivity(intent.setData(Uri.parse("package:" + context.packageName)))
                    result.success(null)
                } catch (e: Exception) { result.error("settings", e.message, null) }
                // An app file: what is in it, and Android's own installer for it. Nothing while locked.
                "apkInfo" -> try {
                    val f = apk(context, call)
                    val pm = context.packageManager
                    result.success(pm.getPackageArchiveInfo(f.path, 0)?.let { found ->
                        val label = found.applicationInfo?.let { it.sourceDir = f.path; it.publicSourceDir = f.path; it.loadLabel(pm).toString() }
                        mapOf("package" to found.packageName, "version" to (found.versionName ?: ""), "label" to (label ?: found.packageName), "path" to f.path)
                    })
                } catch (e: Exception) { result.success(null) }
                "canInstall" -> result.success(context.packageManager.canRequestPackageInstalls())
                "installSettings" -> try {
                    context.startActivity(Intent(Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES, Uri.parse("package:" + context.packageName)).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
                    result.success(true)
                } catch (e: Exception) { result.success(false) }
                "install" -> worker.execute {
                    val opened = runCatching {
                        val staged = HaleyShareStage.copy(context.cacheDir, apk(context, call)) { from, to -> from.copyTo(to) }
                        val uri = FileProvider.getUriForFile(context, context.packageName + ".fileprovider", staged)
                        context.startActivity(Intent(Intent.ACTION_VIEW).setDataAndType(uri, "application/vnd.android.package-archive")
                            .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_ACTIVITY_NEW_TASK))
                    }.isSuccess
                    main.post { result.success(opened) }
                }
                // Room left for a file on its way in (HaleyFileDrop).
                "free" -> result.success(context.filesDir.usableSpace)
                else -> {
                    val monitor = Monitor()
                    jobs[id] = monitor
                    worker.execute {
                        try {
                            val grants = GrantedFileTree(context)
                            val requested = call.argument<String>("path").orEmpty()
                            val saf = !manager() && call.method !in setOf("writeNew","copyIn") && grants.allows(requested)
                            fun checkAccess() {
                                check(!context.getSystemService(KeyguardManager::class.java).isDeviceLocked) { "Unlock the phone to use Files." }
                                // Android lets any app add new files of its own to the shared folders.
                                check(manager() || call.method in setOf("writeNew","copyIn") || saf && grants.allows(requested)) { "Allow all-files access in Haley's Files settings." }
                            }
                            checkAccess()
                            val ws = FileWorkspace(Environment.getExternalStorageDirectory()) { n ->
                                if (monitor.cancelled) throw CancellationException("File job cancelled")
                                monitor.bytes.addAndGet(n)
                                checkAccess()
                            }
                            val needsRestricted = ShizukuFiles.needed(call)
                            val value = if(saf) grants.run(ws,call) else if (!needsRestricted) {
                                try { run(context,ws,call) } catch(e:java.nio.file.AccessDeniedException) {
                                    if(call.method in setOf("stat","list","search","storage") && grants.allows(requested)) grants.run(ws,call) else throw e
                                }
                            } else {
                                val path = ws.path(requireNotNull(call.argument<String>("path")))
                                val dest = call.argument<String>("to")?.let(ws::path)
                                val writable = call.method in setOf("trash","move","rename","mkdir","restore")
                                val canRead = if (path.exists()) path.canRead() else path.parentFile?.canRead() == true
                                val canWrite = !writable || path.parentFile?.canWrite() == true
                                // Decide before starting a write. A partially finished mutation is never retried.
                                if (!canRead || !canWrite || dest?.parentFile?.canWrite() == false) {
                                    if (!ShizukuFiles.ready(context) && grants.allows(requested)) grants.run(ws,call)
                                    else ShizukuFiles.run(context,call,ws)
                                }
                                else try { run(context,ws,call) } catch (e: java.nio.file.AccessDeniedException) {
                                    if (call.method in setOf("stat","list","search","storage","archive")) ShizukuFiles.run(context,call,ws) else throw e
                                }
                            }
                            if (call.method in setOf("writeNew","copyIn","move","rename","copy","trash","unzip") || call.method == "restore")
                                runCatching { tell(context, *listOfNotNull(requested, call.argument<String>("to"), (value as? String)).map(ws::path).toTypedArray()) }
                            main.post { result.success(value) }
                        } catch (e: Exception) {
                            // Typed only where it is certain: the direct listing found no folder there, or a
                            // folder Haley makes is there already. Every other failure stays "files".
                            val code = when {
                                e is CancellationException -> "cancelled"
                                e is java.nio.file.NoSuchFileException -> "missing"
                                e is IllegalArgumentException && e.message?.startsWith("Missing") == true -> "missing"
                                e is java.nio.file.FileAlreadyExistsException && call.method == "mkdir" -> "exists"
                                else -> "files"
                            }
                            // The owner reads this sentence; the system's own text (paths, ENOSPC) goes to
                            // the diagnostics log only (review Dec 30, #21).
                            runCatching { com.local.haley.agent.HaleyDiagnosticsBridge.line(context, "files ${call.method} failed: ${e.javaClass.simpleName} ${e.message}") }
                            main.post { result.error(code, plainFailure(e), null) }
                        } finally { jobs.remove(id, monitor) }
                    }
                }
            }
        }
    }

    internal fun presentation(path: String, input: java.io.InputStream, ws: FileWorkspace): ByteArray =
        boundedDocument(input, ws, 12 * 1024 * 1024) { path.endsWith(".pptx", ignoreCase = true) }

    internal fun report(path: String, input: java.io.InputStream, ws: FileWorkspace): ByteArray =
        boundedDocument(input, ws, if (path.endsWith(".docx", true)) 12 * 1024 * 1024 else 512 * 1024) {
            path.substringAfterLast('.').lowercase() in setOf("docx", "txt", "md")
        }

    private fun boundedDocument(input: java.io.InputStream, ws: FileWorkspace, limit: Int, typeAllowed: () -> Boolean): ByteArray =
        input.use {
            require(typeAllowed()) { "This document type is not supported." }
            val output = java.io.ByteArrayOutputStream()
            val buffer = ByteArray(32768)
            while (true) {
                val n = it.read(buffer)
                if (n < 0) break
                ws.tick(n.toLong())
                require(output.size() + n <= limit) { "Document too large." }
                output.write(buffer, 0, n)
            }
            output.toByteArray()
        }

    internal fun run(context: Context?, ws: FileWorkspace, call: MethodCall): Any? {
        fun arg(key: String) = requireNotNull(call.argument<String>(key)) { "Missing " + key }
        val file = ws.path(arg("path"))
        fun entry(f: File) = mapOf("path" to ws.relative(f), "name" to f.name, "directory" to f.isDirectory, "size" to f.length(), "modified" to f.lastModified(), "mime" to mime(f))
        fun existing() = require(file.exists()) { "Missing: " + ws.relative(file) }
        fun destination(): File = ws.path(arg("to")).also { require(it != ws.root) }
        val trash = ws.path(ws.trashName)
        if (call.method !in setOf("list","stat","search","storage")) require(file != ws.root) { "Choose a file or subfolder." }
        return when (call.method) {
            "list" -> Files.newDirectoryStream(file.toPath()).use { dir ->
                dir.filterNot { Files.isSymbolicLink(it) }.map { entry(it.toFile()) }.sortedBy { it["name"].toString().lowercase() }
            }
            "readPresentation" -> { existing(); presentation(file.name, file.inputStream(), ws) }
            "readReport" -> { existing(); report(file.name, file.inputStream(), ws) }
            "stat" -> { existing(); entry(file) }
            "search" -> {
                val query = arg("query").trim()
                require(query.isNotEmpty())
                val ext = call.argument<String>("extension").orEmpty()
                val hits = mutableListOf<Map<String, Any>>()
                val content = if (call.argument<Boolean>("contents") == true) HaleyContentSearch(query, ws.tick) else null
                val includeNames = call.argument<Boolean>("includeNames") == true
                ws.walk(file, true, { f ->
                    if (hits.size >= 250 || ext.isNotEmpty() && !f.extension.equals(ext, true)) return@walk
                    val nameMatch = (content == null || includeNames) && f.name.contains(query, true)
                    val matched = nameMatch || content != null && f.isFile &&
                        !ws.relative(f).split('/').any { it.startsWith('.') } &&
                        content.matches(f.extension, mime(f), f.length(), { f.inputStream() },
                            context?.let { c ->
                                { com.local.haley.agent.reader.HaleyBookText.extract(c, Uri.fromFile(f), f.extension.lowercase(), HaleyContentSearch.characters) }
                            })
                    if (matched) hits += entry(f)
                })
                ws.tick(0)
                content?.result(hits, ws.skipped) ?: hits
            }
            // Known bytes, and what could not be counted, kept apart.
            "storage" -> { var bytes = 0L; ws.walk(file, true, { if (it.isFile) bytes += it.length() }); mapOf("bytes" to bytes, "unknown" to 0, "skipped" to ws.skipped) }
            "writeNew" -> {
                val bytes=requireNotNull(call.argument<ByteArray>("bytes"))
                ws.stage(file,false){ dest-> bytes.inputStream().use { input -> dest.outputStream().use { ws.transfer(input,it) } } }
                null
            }
            // A copy of something Haley made, from her own storage into the owner's folder.
            "copyIn" -> {
                val source = made(requireNotNull(context), arg("from"))
                val sha = java.security.MessageDigest.getInstance("SHA-256")
                ws.stage(file, false) { dest ->
                    source.inputStream().use { input -> java.security.DigestOutputStream(dest.outputStream(), sha).use { ws.transfer(input, it) } }
                    call.argument<Number>("at")?.let { dest.setLastModified(it.toLong()) }
                }
                mapOf("size" to file.length(), "sha" to sha.digest().joinToString("") { "%02x".format(it) })
            }
            "mkdir" -> ws.relative(Files.createDirectory(file.toPath()).toFile())
            "rename", "move" -> ws.relative(Files.move(file.toPath(), destination().toPath()).toFile())
            "copy", "zip" -> destination().let { ws.copy(file, it, call.method == "zip"); ws.relative(it) }
            "archive" -> FileArchives.read(file, null, ws.tick)
            "unzip" -> destination().let { target ->
                ws.stage(target, true) { FileArchives.read(file, it, ws.tick) }; ws.relative(target)
            }
            "trash" -> ws.trash(file)
            "restore" -> ws.restore(file)
            "deleteForever" -> {
                require(file.toPath().startsWith(trash.toPath()) && call.argument<Boolean>("ownerConfirmed") == true) { "Confirm permanent deletion from Haley's trash." }
                existing()
                fun remove(f: File) {
                    ws.tick(0)
                    if (!Files.isSymbolicLink(f.toPath()) && f.isDirectory) Files.newDirectoryStream(f.toPath()).use { dir -> for (child in dir) remove(child.toFile()) }
                    Files.delete(f.toPath())
                }
                remove(file)
                "Deleted"
            }
            // A copy for a chat app, handed over only after the owner's yes (HaleyChatReply "compose").
            "stage" -> {
                requireNotNull(context) { "Choose a file in shared storage." }
                existing(); require(file.isFile) { "Choose a file, not a folder." }
                val staged = HaleyShareStage.copy(context.cacheDir, file, ws::transfer)
                staged.parentFile!!.name + "/" + staged.name
            }
            "open", "share" -> {
                requireNotNull(context) { "Open the file from an approved shared folder." }
                existing(); require(file.isFile)
                val staged = HaleyShareStage.copy(context.cacheDir, file, ws::transfer)
                try {
                    ws.tick(0)
                    val uri = FileProvider.getUriForFile(context, context.packageName + ".fileprovider", staged)
                    val action = if (call.method == "open") Intent(Intent.ACTION_VIEW).setDataAndType(uri, mime(file))
                        else Intent(Intent.ACTION_SEND).setType(mime(file)).putExtra(Intent.EXTRA_STREAM, uri)
                    action.clipData = ClipData.newRawUri(file.name, uri)
                    action.addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                    // No app on the phone takes this kind of file: Android's chooser would only say so
                    // behind her panel while she said "Opened" (emulator, Dec 28: hello.py).
                    val pm = context.packageManager
                    val takers = pm.queryIntentActivities(action, android.content.pm.PackageManager.MATCH_DEFAULT_ONLY)
                    // One app, or an app the owner made the default, opens the file itself; with several
                    // Android shows its list and nothing is open yet (emulator, Dec 29: two apps took
                    // .txt and she said "Opened" over the list). "With another app" always asks.
                    val default = pm.resolveActivity(action, android.content.pm.PackageManager.MATCH_DEFAULT_ONLY)?.activityInfo
                    val direct = call.method == "open" && call.argument<Boolean>("choose") != true &&
                        (takers.size == 1 || (default != null && takers.any { it.activityInfo.packageName == default.packageName && it.activityInfo.name == default.name }))
                    when {
                        takers.isEmpty() -> { HaleyShareStage.discard(staged); NO_APP }
                        direct -> {
                            context.startActivity(action.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
                            com.local.haley.agent.HaleyAssistantSessionService.stepAsideForApp()
                            OPENED_IN_APP
                        }
                        else -> {
                            context.startActivity(Intent.createChooser(action, file.name).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
                            // Her panel stood over Android's list, half hiding it (emulator, Dec 29).
                            com.local.haley.agent.HaleyAssistantSessionService.stepAsideForApp()
                            // Only that the list was asked for: not which app, if any, opened it.
                            "Requested Android chooser"
                        }
                    }
                } catch (e: Exception) {
                    HaleyShareStage.discard(staged)
                    throw e
                }
            }
            else -> error("Unknown Files action")
        }
    }
}

/** What a file action's failure means, in words for the owner; never a path or a system code. */
internal fun plainFailure(e: Throwable): String {
    val raw = "${e.javaClass.simpleName} ${e.message ?: ""}"
    return when {
        e is java.util.concurrent.CancellationException -> "That file action was stopped."
        e is java.nio.file.FileAlreadyExistsException -> "Something with that name is already there, so I changed nothing."
        e is java.nio.file.NoSuchFileException || e is java.io.FileNotFoundException && raw.contains("ENOENT") ||
            e is IllegalArgumentException && e.message?.startsWith("Missing") == true -> "That file or folder is not there."
        raw.contains("ENOSPC") || raw.contains("No space left", ignoreCase = true) -> "The phone is out of storage space."
        e is java.nio.file.AccessDeniedException || e is SecurityException || raw.contains("EACCES") || raw.contains("EPERM") ->
            "Android did not let me change that file."
        e is java.nio.file.DirectoryNotEmptyException -> "That folder is not empty."
        // Haley's own checks ("Unlock the phone to use Files.") are already written for the owner.
        (e is IllegalStateException || e is IllegalArgumentException) && e.message?.let {
            it.endsWith(".") && !it.contains('/') && !it.startsWith("Required value") } == true -> e.message!!
        else -> "That file action did not work."
    }
}
