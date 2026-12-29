package com.privateagent.private_agent

import android.app.ActivityManager
import android.app.AppOpsManager
import android.app.usage.UsageStatsManager
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.hardware.camera2.CameraCharacteristics
import android.hardware.camera2.CameraDevice
import android.hardware.camera2.CameraManager
import android.media.AudioManager
import android.net.Uri
import android.os.BatteryManager
import android.os.Build
import android.os.Bundle
import android.os.Environment
import android.os.Handler
import android.os.Looper
import android.os.Process
import android.os.StatFs
import android.provider.MediaStore
import android.provider.Settings
import android.speech.RecognitionListener
import android.speech.RecognizerIntent
import android.speech.SpeechRecognizer
import android.util.Base64
import androidx.core.content.FileProvider
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.util.Calendar
import kotlin.math.roundToInt
import kotlin.math.sqrt

/**
 * Bridges Flutter -> [AgentAccessibilityService] via `com.privateagent/accessibility`
 * and continuous hands-free voice via `com.privateagent/speech`.
 */
class MainActivity : FlutterActivity() {
    private val haleyShareInbox = HaleyShareInbox()
    private val haleyFolderAccess by lazy { HaleyFolderAccess(this) }

    /** Owner-approved folder for read-only search, while unlocked and still granted. */
    internal fun approvedReadableTree(): Uri? = haleyFolderAccess.currentReadableTree()
    internal fun approvedReadSelection(path: String, key: String) =
        haleyFolderAccess.resolveReadableSelection(path, key)
    internal fun approvedSelectionStillReadable(selection: HaleyFolderAccess.ReadSelection) =
        haleyFolderAccess.stillReadable(selection)

    /** Owner-approved folder while unlocked and granted for both read and write (Office copies). */
    internal fun approvedWritableTree(): Uri? =
        haleyFolderAccess.currentImageExportFolder()?.tree()?.let(Uri::parse)
    private val haleyVisibleVoice by lazy { com.local.haley.agent.HaleyVisibleVoice(this) }
    private val haleyGeneratedImages by lazy { com.local.haley.agent.HaleyGeneratedImages(this) { haleyFolderAccess.currentImageExportFolder() } }
    private val haleyGeneratedAudio by lazy { com.local.haley.agent.HaleyGeneratedAudio(this) { haleyFolderAccess.currentImageExportFolder() } }
    private val embeddedHaleyChat by lazy { com.local.haley.agent.EmbeddedHaleyChat(this) }

    private val channelName = "com.privateagent/accessibility"
    private val speechChannelName = "com.privateagent/speech"
    private var accessibilityChannel: MethodChannel? = null
    private var speechChannel: MethodChannel? = null
    private var speechRecognizer: SpeechRecognizer? = null
    private var recognitionIntent: Intent? = null
    private var isContinuousListening = false
    private var isRestartPending = false
    private val mainHandler = Handler(Looper.getMainLooper())

    // Background Media / Music protection (avoids audio-focus theft that pauses YouTube / music players)
    private var mediaSuppressionUntil: Long = 0L

    private fun isMediaPlaybackActive(): Boolean {
        return try {
            val audioManager = getSystemService(Context.AUDIO_SERVICE) as? AudioManager
            val musicActive = audioManager?.isMusicActive ?: false
            val suppressed = System.currentTimeMillis() < mediaSuppressionUntil
            musicActive || suppressed
        } catch (_: Exception) {
            false
        }
    }

    private var mediaPlayer: android.media.MediaPlayer? = null
    private var playResult: MethodChannel.Result? = null

    private val cameraRequestCode = 9102
    private var pendingCameraResult: MethodChannel.Result? = null
    private var currentPhotoPath: String? = null

    private val haleyPhotoPicker by lazy { HaleyPhotoPicker(this) }

    private val haleyDocuments by lazy {
        HaleyDocumentBridge(this, this, { haleyFolderAccess.currentReadableTree() },
            { haleyFolderAccess.currentImageExportFolder() }, haleyFolderAccess)
    }

    // Charging & Power Telemetry Receiver
    private var powerReceiver: android.content.BroadcastReceiver? = null

    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode == HaleyDocumentBridge.REQUEST) {
            haleyDocuments.finish(resultCode, data)
            return
        }
        if (com.local.haley.agent.HaleyModelVault.onActivityResult(this, requestCode, resultCode, data)) return
        if (requestCode == HaleyMove.REQUEST) {
            HaleyMove.finish(resultCode, data)
            return
        }
        if (requestCode == HaleyPhotoPicker.REQUEST) {
            haleyPhotoPicker.finish(resultCode, data)
            return
        }
        if (requestCode == HaleyFolderAccess.REQUEST) {
            haleyFolderAccess.finish(resultCode, data)
            return
        }
        if (requestCode == cameraRequestCode) {
            val result = pendingCameraResult
            pendingCameraResult = null
            if (resultCode == RESULT_OK && currentPhotoPath != null) {
                try {
                    val file = File(currentPhotoPath!!)
                    if (file.exists() && file.length() > 0) {
                        val bytes = file.readBytes()
                        val b64 = Base64.encodeToString(bytes, Base64.NO_WRAP)
                        result?.success(
                            mapOf(
                                "path" to file.absolutePath,
                                "base64" to b64,
                                "size" to bytes.size
                            )
                        )
                        return
                    }
                } catch (e: Exception) {
                    result?.error("CAMERA_ERROR", "Failed to process photo: ${e.message}", null)
                    return
                }
            }
            result?.error("CAMERA_CANCELLED", "User cancelled photo capture", null)
        }
    }

    override fun onWindowFocusChanged(hasFocus: Boolean) {
        super.onWindowFocusChanged(hasFocus)
        haleyVisibleVoice.setWindowFocused(hasFocus)
        haleyGeneratedImages.setWindowFocused(hasFocus)
        haleyGeneratedAudio.setWindowFocused(hasFocus)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        com.local.haley.agent.HaleyHeadless.tappedFrom(intent)
        // Already in front (behind the assistant panel, say), Haley never resumes, so the tapped
        // result is handed to her now (Dec 27: the card's second Full screen showed nothing).
        if (com.local.haley.agent.HaleyHeadless.hasTapped()) {
            flutterEngine?.dartExecutor?.binaryMessenger?.let {
                io.flutter.plugin.common.MethodChannel(it, "com.local.haley/tapped").invokeMethod("arrived", null)
            }
        }
        haleyVisibleVoice.receiveLaunch(intent)
        haleyShareInbox.accept(intent)
    }

    override fun onCreate(savedInstanceState: android.os.Bundle?) {
        super.onCreate(savedInstanceState)
        com.local.haley.agent.HaleyScreen.only(this)
    }

    override fun onResume() {
        super.onResume()
        haleyVisibleVoice.setResumed(true)
        haleyGeneratedImages.setResumed(true)
        haleyGeneratedAudio.setResumed(true)
        haleyDocuments.setResumed(true)
    }

    override fun onPause() {
        haleyVisibleVoice.setResumed(false)
        haleyGeneratedImages.setResumed(false)
        haleyGeneratedAudio.setResumed(false)
        haleyDocuments.setResumed(false)
        super.onPause()
    }

    override fun onDestroy() {
        com.local.haley.agent.HaleyUndoChannel.forget("screen")
        flutterEngine?.dartExecutor?.binaryMessenger?.let { HaleyStudioBridge.screenGone(it) }
        haleyShareInbox.close()
        HaleyReturn.close(HaleyReturn.SCREEN)
        StudioTriggerEvents.close(this)
        com.local.haley.agent.HaleyBubble.screenGone()
        HaleyLiveCameraBridge.close("screen")
        HaleyCircleBridge.close("screen")
        HaleySettingsTaps.close("screen")
        haleyVisibleVoice.close()
        haleyGeneratedImages.close()
        haleyGeneratedAudio.close()
        haleyDocuments.close()
        haleyFolderAccess.close()
        embeddedHaleyChat.close()
        stopNativeListening()
        try {
            speechRecognizer?.destroy()
            speechRecognizer = null
        } catch (_: Exception) {}
        try {
            mediaPlayer?.let {
                if (it.isPlaying) it.stop()
                it.release()
            }
        } catch (_: Exception) {}
        mediaPlayer = null
        playResult = null
        com.local.haley.agent.HaleySentry.screen(null) // Sentry itself goes on watching
        com.local.haley.agent.HaleyAway.screenGone()
        try {
            if (powerReceiver != null) {
                unregisterReceiver(powerReceiver)
                powerReceiver = null
            }
        } catch (_: Exception) {}
        super.onDestroy()
    }

    // -----------------------------------------------------------------
    // Arc Reactor Charging & Battery Telemetry Receiver
    // -----------------------------------------------------------------
    private fun setupPowerReceiver() {
        if (powerReceiver != null) return
        val filter = IntentFilter().apply {
            addAction(Intent.ACTION_POWER_CONNECTED)
            addAction(Intent.ACTION_POWER_DISCONNECTED)
        }
        powerReceiver = object : android.content.BroadcastReceiver() {
            override fun onReceive(context: Context?, intent: Intent?) {
                val action = intent?.action ?: return
                val isConnected = action == Intent.ACTION_POWER_CONNECTED
                val telemetry = getBatteryTelemetryDetails()
                mainHandler.post {
                    if (isConnected) {
                        accessibilityChannel?.invokeMethod("onPowerConnected", telemetry)
                    } else {
                        accessibilityChannel?.invokeMethod("onPowerDisconnected", telemetry)
                    }
                }
            }
        }
        try {
            registerReceiver(powerReceiver, filter)
        } catch (_: Exception) {}
    }

    private fun getBatteryTelemetryDetails(): Map<String, Any?> =
        com.local.haley.agent.HaleyChargingTelemetry.read(this)

    private fun obtainSpeechRecognizer(): SpeechRecognizer {
        // ALWAYS use standard SpeechRecognizer.createSpeechRecognizer(this),
        // which connects to Google's robust Speech Services (com.google.android.tts).
        // DO NOT use createOnDeviceSpeechRecognizer on Android 12+ / Motorola,
        // because Motorola delegates it to AiAiSpeechRecognitionService (com.google.android.as)
        // which crashes with java.io.InterruptedIOException in PipedOutputStream.
        return SpeechRecognizer.createSpeechRecognizer(this)
    }

    private fun containsWakeWord(text: String): Boolean {
        val lower = text.lowercase()
        return lower.contains("jarvis") ||
               lower.contains("javis") ||
               lower.contains("jervis") ||
               lower.contains("jarves") ||
               lower.contains("jarvice") ||
               lower.contains("charvis") ||
               lower.contains("travis") ||
               lower.contains("service") ||
               lower.contains("davis") ||
               lower.contains("davies") ||
               lower.contains("harvest") ||
               lower.contains("jarvi") ||
               lower.contains("google") ||
               lower.contains("j.a.r.v.i.s")
    }

    private fun safeCancelAndDestroy() {
        try {
            speechRecognizer?.destroy()
        } catch (_: Exception) {}
        speechRecognizer = null
    }

    private val restartRunnable = Runnable {
        isRestartPending = false
        if (!isContinuousListening) return@Runnable
        if (com.local.haley.agent.HaleyMicLease.busy() ||
            com.local.haley.agent.HaleyBackgroundWakeService.busy()) {
            stopNativeListening()
            return@Runnable
        }

        // If background music or media is actively playing on the phone,
        // DO NOT start SpeechRecognizer. Calling startListening() forces Google Speech Services
        // to request audio focus (AUDIOFOCUS_GAIN_TRANSIENT), which causes active media players
        // (YouTube, Spotify, etc.) to pause and resume in an endless loop.
        if (isMediaPlaybackActive()) {
            android.util.Log.d("JARVIS_VOICE", "Media/Music playback is active on device. Deferring SpeechRecognizer restart.")
            scheduleRestart(1500L)
            return@Runnable
        }

        try {
            safeCancelAndDestroy()
            val recognizer = obtainSpeechRecognizer().apply {
                setRecognitionListener(recognitionListener)
            }
            speechRecognizer = recognizer
            val intent = recognitionIntent ?: buildRecognitionIntent()
            recognizer.startListening(intent)
            android.util.Log.i("JARVIS_VOICE", "restartRunnable: recognizer restarted cleanly")
        } catch (e: Exception) {
            android.util.Log.e("JARVIS_VOICE", "restartRunnable failed: ${e.message}")
            safeCancelAndDestroy()
            scheduleRestart(150L)
        }
    }

    private fun scheduleRestart(delayMillis: Long) {
        if (!isContinuousListening) return
        isRestartPending = true
        mainHandler.removeCallbacks(restartRunnable)
        mainHandler.postDelayed(restartRunnable, delayMillis)
    }

    private val recognitionListener = object : RecognitionListener {
        override fun onReadyForSpeech(params: Bundle?) {
            isRestartPending = false
            mainHandler.post {
                speechChannel?.invokeMethod("onSpeechStatus", "listening")
            }
        }

        override fun onBeginningOfSpeech() {}

        override fun onRmsChanged(rmsdB: Float) {
            mainHandler.post {
                speechChannel?.invokeMethod("onSoundLevel", rmsdB.toDouble())
            }
        }

        override fun onBufferReceived(buffer: ByteArray?) {}

        override fun onEndOfSpeech() {
            mainHandler.post {
                speechChannel?.invokeMethod("onSpeechStatus", "endOfSpeech")
            }
        }

        override fun onError(error: Int) {
            android.util.Log.i("JARVIS_VOICE", "onError: code=$error, isContinuous=$isContinuousListening")
            mainHandler.post {
                speechChannel?.invokeMethod("onSpeechStatus", "error:$error")
            }

            if (!isContinuousListening) {
                mainHandler.post {
                    speechChannel?.invokeMethod("onSpeechStatus", "notListening")
                }
                return
            }

            // Only stop if user explicitly revoked permission
            if (error == SpeechRecognizer.ERROR_INSUFFICIENT_PERMISSIONS) {
                isContinuousListening = false
                safeCancelAndDestroy()
                mainHandler.post {
                    speechChannel?.invokeMethod("onSpeechStatus", "notListening")
                }
                return
            }

            // For all timeouts, silence, client hiccups, busy signals, audio glitches:
            // Destroy and re-arm cleanly so listening never stops!
            safeCancelAndDestroy()
            val delay = when (error) {
                SpeechRecognizer.ERROR_NO_MATCH,
                SpeechRecognizer.ERROR_SPEECH_TIMEOUT -> 50L
                SpeechRecognizer.ERROR_RECOGNIZER_BUSY,
                SpeechRecognizer.ERROR_CLIENT -> 120L
                else -> 250L
            }
            scheduleRestart(delay)
        }

        override fun onResults(results: Bundle?) {
            val matches = results?.getStringArrayList(SpeechRecognizer.RESULTS_RECOGNITION)
            val best = matches?.firstOrNull { containsWakeWord(it) } ?: matches?.firstOrNull() ?: ""
            android.util.Log.i("JARVIS_VOICE", "onResults: best='$best', matches=$matches")
            if (best.isNotEmpty()) {
                mainHandler.post {
                    speechChannel?.invokeMethod(
                        "onSpeechResult",
                        mapOf(
                            "text" to best,
                            "isFinal" to true,
                            "candidates" to (matches ?: emptyList<String>())
                        )
                    )
                }
            }

            if (isContinuousListening) {
                scheduleRestart(50L)
            } else {
                mainHandler.post {
                    speechChannel?.invokeMethod("onSpeechStatus", "notListening")
                }
            }
        }

        override fun onPartialResults(partialResults: Bundle?) {
            val matches = partialResults?.getStringArrayList(SpeechRecognizer.RESULTS_RECOGNITION)
            val best = matches?.firstOrNull { containsWakeWord(it) } ?: matches?.firstOrNull() ?: ""
            if (best.isNotEmpty()) {
                mainHandler.post {
                    speechChannel?.invokeMethod(
                        "onSpeechResult",
                        mapOf(
                            "text" to best,
                            "isFinal" to false,
                            "candidates" to (matches ?: emptyList<String>())
                        )
                    )
                }
            }
        }

        override fun onSegmentResults(segmentResults: Bundle) {
            val matches = segmentResults.getStringArrayList(SpeechRecognizer.RESULTS_RECOGNITION)
            val best = matches?.firstOrNull { containsWakeWord(it) } ?: matches?.firstOrNull() ?: ""
            if (best.isNotEmpty()) {
                mainHandler.post {
                    speechChannel?.invokeMethod(
                        "onSpeechResult",
                        mapOf(
                            "text" to best,
                            "isFinal" to false,
                            "candidates" to (matches ?: emptyList<String>())
                        )
                    )
                }
            }
        }

        override fun onEndOfSegmentedSession() {
            if (isContinuousListening) {
                scheduleRestart(50L)
            }
        }

        override fun onEvent(eventType: Int, params: Bundle?) {}
    }

    private fun startNativeListening(continuous: Boolean, manual: Boolean = false) {
        if (com.local.haley.agent.HaleyMicLease.busy() ||
            com.local.haley.agent.HaleyBackgroundWakeService.busy()) {
            stopNativeListening()
            return
        }
        if (manual) {
            // User explicitly initiated voice command (e.g. tap on HUD or mic);
            // clear media suppression so the command is processed immediately.
            mediaSuppressionUntil = 0L
        } else if (isMediaPlaybackActive()) {
            android.util.Log.i("JARVIS_VOICE", "startNativeListening: media is playing and manual=false, deferring speech recognition.")
            isContinuousListening = continuous
            scheduleRestart(1500L)
            return
        }

        if (isContinuousListening && continuous && speechRecognizer != null) {
            android.util.Log.i("JARVIS_VOICE", "startNativeListening: already listening continuously, skipping redundant restart")
            return
        }
        android.util.Log.i("JARVIS_VOICE", "startNativeListening: continuous=$continuous, manual=$manual")
        isContinuousListening = continuous
        mainHandler.removeCallbacks(restartRunnable)
        isRestartPending = false
        mainHandler.post {
            if (com.local.haley.agent.HaleyMicLease.busy() ||
                com.local.haley.agent.HaleyBackgroundWakeService.busy()) {
                stopNativeListening()
                return@post
            }
            try {
                safeCancelAndDestroy()
                val recognizer = obtainSpeechRecognizer().apply {
                    setRecognitionListener(recognitionListener)
                }
                speechRecognizer = recognizer
                val intent = buildRecognitionIntent()
                recognitionIntent = intent
                recognizer.startListening(intent)
                speechChannel?.invokeMethod("onSpeechStatus", "listening")
            } catch (e: Exception) {
                android.util.Log.e("JARVIS_VOICE", "startNativeListening failed: ${e.message}")
                safeCancelAndDestroy()
                speechChannel?.invokeMethod("onSpeechStatus", "error:${e.message}")
            }
        }
    }

    private fun stopNativeListening() {
        android.util.Log.i("JARVIS_VOICE", "stopNativeListening called")
        isContinuousListening = false
        mainHandler.removeCallbacks(restartRunnable)
        isRestartPending = false
        mainHandler.post {
            safeCancelAndDestroy()
            speechChannel?.invokeMethod("onSpeechStatus", "notListening")
        }
    }

    private fun buildRecognitionIntent(): Intent {
        return Intent(RecognizerIntent.ACTION_RECOGNIZE_SPEECH).apply {
            putExtra(RecognizerIntent.EXTRA_LANGUAGE_MODEL, RecognizerIntent.LANGUAGE_MODEL_FREE_FORM)
            putExtra(RecognizerIntent.EXTRA_PARTIAL_RESULTS, true)
            putExtra(RecognizerIntent.EXTRA_MAX_RESULTS, 5)
            putExtra(RecognizerIntent.EXTRA_CALLING_PACKAGE, packageName)
            putExtra(RecognizerIntent.EXTRA_SPEECH_INPUT_COMPLETE_SILENCE_LENGTH_MILLIS, 3000L)
            putExtra(RecognizerIntent.EXTRA_SPEECH_INPUT_POSSIBLY_COMPLETE_SILENCE_LENGTH_MILLIS, 2500L)
            putExtra(RecognizerIntent.EXTRA_SPEECH_INPUT_MINIMUM_LENGTH_MILLIS, 100L)
            // Online off: ask the phone's recognizer to stay on the phone (its offline language pack)
            // instead of sending the audio to its maker's servers.
            val online = getSharedPreferences("FlutterSharedPreferences", MODE_PRIVATE)
                .getBoolean("flutter.haley_online_allowed", false)
            if (!online) putExtra(RecognizerIntent.EXTRA_PREFER_OFFLINE, true)
        }
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        // Haley's own voice ships in the APK: unpack it once so first run speaks in it (owner, Dec 8).
        Thread({ com.local.haley.agent.HaleyKokoroBundle.ensure(applicationContext) }, "haley-voice-unpack").start()
        super.configureFlutterEngine(flutterEngine)
        com.local.haley.agent.HaleyHeadless.tappedFrom(intent)
        haleyShareInbox.register(flutterEngine.dartExecutor.binaryMessenger)
        HaleyReturn.register(this, flutterEngine.dartExecutor.binaryMessenger, HaleyReturn.SCREEN)
        haleyShareInbox.accept(intent)
        HaleyLink.register(applicationContext, flutterEngine.dartExecutor.binaryMessenger)
        HaleyChannels.registerAll(this, flutterEngine.dartExecutor.binaryMessenger)
        // Optional Office module (haley-office): present only in builds staged with -PhaleyOfficeBundle.
        runCatching {
            Class.forName("com.privateagent.private_agent.HaleyOfficeBridge")
                .getMethod("register", MainActivity::class.java, FlutterEngine::class.java)
                .invoke(null, this, flutterEngine)
        }
        haleyFolderAccess.register(flutterEngine.dartExecutor.binaryMessenger)
        HaleyAssistantRole.register(this, flutterEngine.dartExecutor.binaryMessenger)
        com.local.haley.agent.HaleyVoiceReadiness.register(this, flutterEngine.dartExecutor.binaryMessenger)
        com.local.haley.agent.HaleyPermissionSetup.register(this, flutterEngine.dartExecutor.binaryMessenger)
        com.local.haley.agent.HaleyLocation.register(this, flutterEngine.dartExecutor.binaryMessenger)
        com.local.haley.agent.HaleyDeviceFacts.register(this, flutterEngine.dartExecutor.binaryMessenger)
        com.local.haley.agent.HaleySpiritLevel.register(this, flutterEngine.dartExecutor.binaryMessenger)
        haleyVisibleVoice.register(flutterEngine.dartExecutor.binaryMessenger)
        com.local.haley.agent.memory.OwnerMemoryChannel.register(this, flutterEngine.dartExecutor.binaryMessenger)
        com.local.haley.agent.HaleyQueueLocks.register(this, flutterEngine.dartExecutor.binaryMessenger)
        haleyGeneratedImages.register(flutterEngine.dartExecutor.binaryMessenger)
        haleyGeneratedAudio.register(flutterEngine.dartExecutor.binaryMessenger)
        haleyDocuments.register(flutterEngine.dartExecutor.binaryMessenger)
        HaleyCodeLauncher.register(this, flutterEngine.dartExecutor.binaryMessenger)
        com.local.haley.agent.HaleyModelVault.register(this, flutterEngine.dartExecutor.binaryMessenger)
        embeddedHaleyChat.register(flutterEngine.dartExecutor.binaryMessenger)
        com.local.haley.agent.HaleyPhoneTheme(this).register(flutterEngine.dartExecutor.binaryMessenger)
        com.local.haley.agent.reader.HaleyReaderChannel.register(this, flutterEngine.dartExecutor.binaryMessenger)
        com.local.haley.agent.LocalVision.register(this, flutterEngine.dartExecutor.binaryMessenger)
        haleyPhotoPicker.register(flutterEngine.dartExecutor.binaryMessenger)
        HaleyStudioScript.register(this, flutterEngine.dartExecutor.binaryMessenger)

        // Native Continuous Speech Channel
        val sChannel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, speechChannelName)
        speechChannel = sChannel
        sChannel.setMethodCallHandler { call, result ->
            when (call.method) {
                "startListening" -> {
                    if (com.local.haley.agent.HaleyMicLease.busy() ||
                        com.local.haley.agent.HaleyBackgroundWakeService.busy()) {
                        result.error("microphone_busy", "Local Haley audio owns the microphone.", null)
                        return@setMethodCallHandler
                    }
                    val continuous = call.argument<Boolean>("continuous") ?: true
                    val manual = call.argument<Boolean>("manual") ?: false
                    startNativeListening(continuous, manual)
                    result.success(true)
                }
                "stopListening" -> {
                    stopNativeListening()
                    result.success(true)
                }
                "notifyMediaStarted" -> {
                    val durationMs = (call.argument<Number>("durationMs")?.toLong()) ?: 30000L
                    mediaSuppressionUntil = System.currentTimeMillis() + durationMs
                    android.util.Log.i("JARVIS_VOICE", "notifyMediaStarted: suppressing speech recognition for ${durationMs}ms")
                    safeCancelAndDestroy()
                    scheduleRestart(1500L)
                    result.success(true)
                }
                "isAvailable" -> {
                    val available = SpeechRecognizer.isRecognitionAvailable(this)
                    result.success(available)
                }
                else -> result.notImplemented()
            }
        }

        // Accessibility & System Channel
        val aChannel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, channelName)
        accessibilityChannel = aChannel
        com.local.haley.agent.HaleySentry.screen { told -> aChannel.invokeMethod("onSentryMovementDetected", told) }
        setupPowerReceiver()
        aChannel.setMethodCallHandler { call, result ->
                val service = AgentAccessibilityService.instance
                when (call.method) {
                    "isAccessibilityPackaged" -> result.success(
                        runCatching {
                            val info = packageManager.getServiceInfo(
                                android.content.ComponentName(this, AgentAccessibilityService::class.java),
                                0
                            )
                            info.enabled && info.permission == "android.permission.BIND_ACCESSIBILITY_SERVICE"
                        }.getOrDefault(false)
                    )
                    "isServiceEnabled" -> result.success(
                        AgentAccessibilityService.isConnected
                    )

                    "openAccessibilitySettings" -> {
                        startActivity(
                            Intent(Settings.ACTION_ACCESSIBILITY_SETTINGS)
                                .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                        )
                        result.success(true)
                    }

                    "openAppInfoSettings" -> {
                        val intent = Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS).apply {
                            data = Uri.fromParts("package", packageName, null)
                            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                        }
                        startActivity(intent)
                        result.success(true)
                    }

                    "sendSms" -> HaleySms.send(this, call.argument("to"), call.argument("body"), call.argument("who"), call.argument("attempt")) { result.success(it) }

                    "isNotificationListenerEnabled" -> {
                        result.success(com.local.haley.agent.HaleyNotificationGrant.granted(this))
                    }

                    "openNotificationListenerSettings" -> {
                        val intent = Intent(Settings.ACTION_NOTIFICATION_LISTENER_SETTINGS).apply {
                            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                        }
                        startActivity(intent)
                        result.success(true)
                    }

                    "openOverlaySettings" -> {
                        val intent = Intent(
                            Settings.ACTION_MANAGE_OVERLAY_PERMISSION,
                            Uri.parse("package:$packageName")
                        ).apply {
                            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                        }
                        startActivity(intent)
                        result.success(true)
                    }

                    "openBatteryOptimizationSettings" -> {
                        val intent = Intent(Settings.ACTION_IGNORE_BATTERY_OPTIMIZATION_SETTINGS).apply {
                            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                        }
                        startActivity(intent)
                        result.success(true)
                    }

                    "getScreenSize" -> {
                        val metrics = resources.displayMetrics
                        result.success(
                            mapOf(
                                "width" to metrics.widthPixels,
                                "height" to metrics.heightPixels
                            )
                        )
                    }

                    "screenHelp" -> com.local.haley.agent.HaleyScreenHelp.read(applicationContext, call.argument<Boolean>("readText") == true) { result.success(it) }
                    "dumpScreen" -> {
                        if (service == null) {
                            result.error(
                                "SERVICE_OFF",
                                "PrivateAgent accessibility service is not enabled",
                                null
                            )
                        } else {
                            try {
                                result.success(service.dumpScreen(call.argument<String>("formWindow")))
                            } catch (e: Exception) {
                                result.error("DUMP_FAILED", e.message, null)
                            }
                        }
                    }

                    "takeScreenshot" -> {
                        if (service == null) {
                            result.error(
                                "SERVICE_OFF",
                                "PrivateAgent accessibility service is not enabled",
                                null
                            )
                        } else {
                            service.takeScreenshotBase64(result)
                        }
                    }

                    "clickAt" -> {
                        val x = (call.argument<Number>("x") ?: 0).toFloat()
                        val y = (call.argument<Number>("y") ?: 0).toFloat()
                        if (service == null) {
                            result.error("SERVICE_OFF", "Accessibility service is not enabled", null)
                        } else {
                            service.clickAt(x, y, result)
                        }
                    }

                    "closeRecent" -> {
                        val app = applicationContext
                        val one = call.argument<String>("label")
                        HaleyRecents.close(this, call.argument("package"), one) { closed ->
                            // One app closed: back to her screen, where it was asked. All of them: her screen
                            // went too, with nobody left to say so.
                            if (one != null) try {
                                com.local.haley.agent.HaleyScreen.intent(app)?.let { app.startActivity(it.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)) }
                            } catch (_: RuntimeException) { }
                            else if (closed && isDestroyed) com.local.haley.agent.HaleySay.say(app, "I closed all your apps.")
                            result.success(closed)
                        }
                    }

                    "screenMark" -> result.success(try { service?.screenMark() } catch (_: RuntimeException) { null })
                    "ownerOnly" -> result.success(try { service?.ownerOnlyWhy() } catch (_: RuntimeException) { null })

                    "press" ->
                        if (service == null) result.error("SERVICE_OFF", "Accessibility service is not enabled", null)
                        else service.press(call.argument<Number>("x")?.toInt() ?: 0, call.argument<Number>("y")?.toInt() ?: 0, result)

                    "swipe" -> {
                        val sx = (call.argument<Number>("startX") ?: 0).toFloat()
                        val sy = (call.argument<Number>("startY") ?: 0).toFloat()
                        val ex = (call.argument<Number>("endX") ?: 0).toFloat()
                        val ey = (call.argument<Number>("endY") ?: 0).toFloat()
                        val duration = (call.argument<Number>("durationMs") ?: 350).toLong()
                        if (service == null) {
                            result.error("SERVICE_OFF", "Accessibility service is not enabled", null)
                        } else {
                            service.swipe(sx, sy, ex, ey, duration, result)
                        }
                    }

                    // Page by page, or to the top or the end (HaleyScreenScroll).
                    "move" -> com.local.haley.agent.HaleyScreenScroll.move(this, call.argument("way") ?: "down", call.argument<Number>("times")?.toInt() ?: 1) { result.success(it) }

                    "scroll" -> {
                        val direction = call.argument<String>("direction") ?: "down"
                        if (service == null) {
                            result.error("SERVICE_OFF", "Accessibility service is not enabled", null)
                        } else {
                            service.scroll(direction, result)
                        }
                    }

                    "typeText" -> {
                        val text = call.argument<String>("text") ?: ""
                        if (service == null) {
                            result.error("SERVICE_OFF", "Accessibility service is not enabled", null)
                        } else {
                            val x = call.argument<Int>("x")
                            val y = call.argument<Int>("y")
                            result.success(if (x != null && y != null) service.typeAt(x, y, text, call.argument("box"), call.argument<String>("formWindow")) else service.typeText(text))
                        }
                    }

                    "pressKey" -> {
                        val key = call.argument<String>("key") ?: ""
                        if (service == null) {
                            result.error("SERVICE_OFF", "Accessibility service is not enabled", null)
                        } else {
                            result.success(service.pressKey(key))
                        }
                    }

                    "getBatteryStatus" -> {
                        try {
                            val bm = getSystemService(android.content.Context.BATTERY_SERVICE) as? android.os.BatteryManager
                            val level = bm?.getIntProperty(android.os.BatteryManager.BATTERY_PROPERTY_CAPACITY) ?: -1
                            val isCharging = if (android.os.Build.VERSION.SDK_INT >= android.os.Build.VERSION_CODES.M) {
                                bm?.isCharging ?: false
                            } else {
                                false
                            }
                            result.success(mapOf("level" to level, "isCharging" to isCharging))
                        } catch (e: Exception) {
                            result.success(mapOf("level" to -1, "isCharging" to false))
                        }
                    }

                    "setTorch" -> {
                        result.success(com.local.haley.agent.HaleyTorch.set(this, call.argument<Boolean>("enable") ?: false))
                    }

                    "playAudioFile" -> {
                        val path = call.argument<String>("path")
                        if (path.isNullOrEmpty()) {
                            result.error("INVALID_PATH", "Audio file path is empty", null)
                            return@setMethodCallHandler
                        }
                        try {
                            playResult?.success(false)
                            playResult = result

                            mediaPlayer?.let {
                                if (it.isPlaying) it.stop()
                                it.release()
                            }
                            mediaPlayer = android.media.MediaPlayer().apply {
                                setDataSource(path)
                                setOnPreparedListener { start() }
                                setOnCompletionListener {
                                    release()
                                    mediaPlayer = null
                                    playResult?.success(true)
                                    playResult = null
                                }
                                setOnErrorListener { _, what, extra ->
                                    release()
                                    mediaPlayer = null
                                    playResult?.error("PLAY_ERROR", "MediaPlayer error $what extra $extra", null)
                                    playResult = null
                                    true
                                }
                                prepareAsync()
                            }
                        } catch (e: Exception) {
                            playResult = null
                            result.error("PLAY_FAILED", e.message, null)
                        }
                    }

                    "stopAudio" -> {
                        try {
                            mediaPlayer?.let {
                                if (it.isPlaying) it.stop()
                                it.release()
                            }
                            mediaPlayer = null
                            playResult?.success(false)
                            playResult = null
                            result.success(true)
                        } catch (e: Exception) {
                            result.success(false)
                        }
                    }

                    // ---------------------------------------------------------
                    // Jarvis Eye Optical Scanner (Camera Capture)
                    // ---------------------------------------------------------
                    "captureCameraPhoto" -> {
                        try {
                            val photoDir = File(cacheDir, "camera_snapshots").apply { mkdirs() }
                            val photoFile = File(photoDir, "jarvis_eye_${System.currentTimeMillis()}.jpg")
                            currentPhotoPath = photoFile.absolutePath
                            val photoUri = FileProvider.getUriForFile(
                                this,
                                "$packageName.fileprovider",
                                photoFile
                            )
                            val takePictureIntent = Intent(MediaStore.ACTION_IMAGE_CAPTURE).apply {
                                putExtra(MediaStore.EXTRA_OUTPUT, photoUri)
                                addFlags(Intent.FLAG_GRANT_WRITE_URI_PERMISSION)
                                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                            }
                            pendingCameraResult = result
                            startActivityForResult(takePictureIntent, cameraRequestCode)
                        } catch (e: Exception) {
                            pendingCameraResult = null
                            result.error("CAMERA_LAUNCH_FAILED", e.message, null)
                        }
                    }

                    // ---------------------------------------------------------
                    // Autonomous Macro Recorder (Hermes Self-Creating Skills)
                    // ---------------------------------------------------------
                    "startMacroRecording" -> {
                        val s = AgentAccessibilityService.instance
                        if (s == null) {
                            result.error("SERVICE_OFF", "Accessibility service is not enabled", null)
                        } else {
                            s.startMacroRecording()
                            result.success(true)
                        }
                    }

                    "stopMacroRecording" -> {
                        val s = AgentAccessibilityService.instance
                        if (s == null) {
                            result.error("SERVICE_OFF", "Accessibility service is not enabled", null)
                        } else {
                            val events = s.stopMacroRecording()
                            result.success(events)
                        }
                    }

                    "frontPackage" -> result.success(AgentAccessibilityService.instance?.frontPackage())
                    "appInFront" -> result.success(AgentAccessibilityService.instance?.packageUnderCard())
                    "homePackages" -> result.success(AgentAccessibilityService.instance?.homePackages() ?: emptyList<String>())

                    "isMacroRecording" -> {
                        val s = AgentAccessibilityService.instance
                        result.success(s?.getMacroRecordingStatus() ?: false)
                    }

                    // ---------------------------------------------------------
                    // 1. Direct Running System Specs Diagnostics (RAM, ROM, Battery, OS)
                    // ---------------------------------------------------------
                    "getSystemDiagnostics" -> {
                        try {
                            result.success(com.local.haley.agent.HaleyDeviceFacts.hardware(this))
                        } catch (e: Exception) {
                            result.error("DIAGNOSTICS_FAILED", e.message, null)
                        }
                    }

                    // ---------------------------------------------------------
                    // 2. Direct Top Installed Apps Tool
                    // ---------------------------------------------------------
                    "getInstalledApps" -> {
                        try {
                            val limit = (call.argument<Number>("limit") ?: 10).toInt()
                            result.success(com.local.haley.agent.HaleyAppUsage.installed(this, limit))
                        } catch (e: Exception) {
                            result.error("APPS_FAILED", e.message, null)
                        }
                    }

                    // ---------------------------------------------------------
                    // 3. Most Used Apps & Screen Time Tool
                    // ---------------------------------------------------------
                    "getAppUsageStats" -> {
                        try {
                            result.success(com.local.haley.agent.HaleyAppUsage.today(this))
                        } catch (e: Exception) {
                            result.error("USAGE_FAILED", e.message, null)
                        }
                    }

                    "hasUsageStatsPermission" -> {
                        result.success(com.local.haley.agent.HaleyAppUsage.allowed(this))
                    }

                    "openUsageStatsSettings" -> {
                        startActivity(Intent(Settings.ACTION_USAGE_ACCESS_SETTINGS).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
                        result.success(true)
                    }

                    // ---------------------------------------------------------
                    // 5. Tactical Sentry Mode Anti-Theft Watchdog
                    // ---------------------------------------------------------
                    "startSentryMode" -> com.local.haley.agent.HaleySentry.arm(this@MainActivity) { on -> result.success(on) }

                    "stopSentryMode" -> {
                        com.local.haley.agent.HaleySentry.disarm()
                        result.success(true)
                    }

                    "isSentryArmed" -> {
                        result.success(com.local.haley.agent.HaleySentry.armed())
                    }

                    // ---------------------------------------------------------
                    // 7. Arc Reactor Charging Telemetry
                    // ---------------------------------------------------------
                    "getChargingTelemetry" -> {
                        try {
                            val data = getBatteryTelemetryDetails()
                            result.success(data)
                        } catch (e: Exception) {
                            result.error("BATTERY_ERROR", e.message, null)
                        }
                    }

                    // ---------------------------------------------------------
                    // 8. Network Subnet ARP Table Scanner
                    // ---------------------------------------------------------
                    "getNetworkArpTable" -> {
                        try {
                            val arpList = mutableListOf<Map<String, String>>()
                            val file = File("/proc/net/arp")
                            if (file.exists() && file.canRead()) {
                                file.forEachLine { line ->
                                    val parts = line.trim().split("\\s+".toRegex())
                                    if (parts.size >= 4 && parts[0] != "IP" && parts[3] != "00:00:00:00:00:00") {
                                        arpList.add(mapOf(
                                            "ip" to parts[0],
                                            "mac" to parts[3],
                                            "device" to (if (parts.size > 5) parts[5] else "wlan0")
                                        ))
                                    }
                                }
                            }
                            result.success(arpList)
                        } catch (e: Exception) {
                            result.success(emptyList<Map<String, String>>())
                        }
                    }

                    else -> result.notImplemented()
                }
            }
    }
}
