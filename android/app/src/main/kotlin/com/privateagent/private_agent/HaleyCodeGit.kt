package com.privateagent.private_agent

import android.os.Handler
import android.os.Looper
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import org.eclipse.jgit.api.Git
import org.eclipse.jgit.lib.PersonIdent
import java.io.File
import java.util.concurrent.Executors

/**
 * haley/code_git: offline git (JGit, EDL-1.0) for coding-workspace projects. Every version
 * the workspace saves is also a real git commit in the project folder, so the project can be
 * cloned or pushed from a PC later. Only folders under the workspace root are accepted;
 * nothing touches the network. Haley's own snapshots stay the undo source.
 */
internal object HaleyCodeGit {
    private val worker = Executors.newSingleThreadExecutor()
    private val main = Handler(Looper.getMainLooper())

    fun register(messenger: BinaryMessenger) {
        MethodChannel(messenger, "haley/code_git").setMethodCallHandler(handler)
    }

    val handler = MethodChannel.MethodCallHandler { call, result ->
            val root = call.argument<String>("root")
            val dir = call.argument<String>("dir")
            if (root == null || dir == null) return@MethodCallHandler result.error("args", "root and dir are required", null)
            val project = File(dir).canonicalFile
            if (project.parentFile != File(root).canonicalFile || !project.isDirectory) {
                return@MethodCallHandler result.error("outside", "Not a coding project folder.", null)
            }
            worker.execute {
                val reply = runCatching {
                    when (call.method) {
                        "commit" -> commit(project, call.argument<String>("message") ?: "Haley version")
                        "log" -> log(project)
                        else -> null
                    }
                }
                main.post {
                    reply.fold(
                        { if (it == null && call.method !in setOf("commit", "log")) result.notImplemented() else result.success(it) },
                        { result.error("git", it.message ?: it.javaClass.simpleName, null) },
                    )
                }
            }
        }

    private fun open(project: File): Git {
        if (!File(project, ".git").isDirectory) {
            File(project, ".gitignore").takeIf { !it.exists() }?.writeText(".haley-history/\n.haley-history/*.json\n")
            return Git.init().setDirectory(project).call()
        }
        return Git.open(project)
    }

    private fun commit(project: File, message: String): String? = open(project).use { git ->
        git.add().addFilepattern(".").call()
        git.add().addFilepattern(".").setUpdate(true).call()
        if (git.status().call().isClean) return null
        val me = PersonIdent("Haley", "haley@localhost")
        git.commit().setMessage(message.take(200)).setAuthor(me).setCommitter(me).call().name
    }

    private fun log(project: File): List<Map<String, Any>> = if (!File(project,".git").isDirectory) emptyList() else Git.open(project).use { git ->
        if (git.repository.resolve("HEAD") == null) return emptyList()
        git.log().setMaxCount(200).call().map {
            mapOf("id" to it.name, "message" to it.fullMessage, "at" to it.commitTime.toLong() * 1000)
        }
    }
}
