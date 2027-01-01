package com.privateagent.private_agent

import android.app.Activity
import io.flutter.plugin.common.BinaryMessenger

/**
 * One registration point for Haley's first-slice native channels, so MainActivity needs one line in configureFlutterEngine:
 *   HaleyChannels.registerAll(this, flutterEngine.dartExecutor.binaryMessenger)
 * Channel names are all new (haley/...) and do not overlap the existing
 * com.local.haley/... or haley/owner_memory bindings, which stay the source of truth.
 * Optional modules (semantic, translation) are reached by reflection, so a
 * build without that bundle still registers the channel and answers "not installed".
 *
 * Staged, NOT registered in this slice: code_eval, models (vault), vision, audio, pilot,
 * sensors, share inbox, lock (device admin), vault.
 */
internal object HaleyChannels {
    fun registerAll(activity: Activity, messenger: BinaryMessenger) {
        HaleySemanticChannel.register(activity, messenger)    // haley/semantic
        HaleyTranslationChannel.register(activity, messenger) // haley/translate
        HaleyMemoryChannel.register(activity, messenger)      // haley/memory
        HaleyBackupChannel.register(activity, messenger)      // haley/backup (owner passphrase; nothing leaves without a tap)
        HaleyMove.register(activity, messenger)               // haley/move (bring my Haley over; screen only)
        HaleyKnowledgeChannel.register(activity, messenger)   // haley/knowledge
        com.local.haley.agent.HaleyAppControlBridge.register(activity, messenger) // haley/app_control
        com.local.haley.agent.HaleyUndoChannel.register(activity.applicationContext, messenger, "screen") // haley/undo
        com.local.haley.agent.HaleyOwnerCheck.register(activity.applicationContext, messenger, "screen") // haley/owner_check
        com.local.haley.agent.HaleyPlaybackSound.register(activity.applicationContext, messenger) // haley/sound_removal
        com.local.haley.agent.HaleyArrival.register(activity.applicationContext, messenger) // haley/arrival: did it really come up
        HaleyClockCommands.register(activity, messenger)      // haley/clock_commands
        HaleyPhoneCommands.register(activity, messenger)      // haley/phone_commands
        HaleyMediaChannel.register(activity, messenger)       // haley/media
        HaleyPictureChannel.register(activity, messenger)     // haley/picture
        HaleyPictureEdit.register(messenger)                  // haley/picture_edit
        HaleyShareFiles.register(activity, messenger)         // haley/share_files
        HaleyOtp.register(activity, messenger)                // haley/otp
        HaleyMediaLibrary.register(activity, messenger)       // haley/media_library
        HaleyStudioBridge.register(messenger, "screen")       // haley/studio_bridge: the card reaches her recorder and player
        HaleyCompanion.register(activity, messenger)          // haley/companion
        HaleyChatReply.register(activity, messenger)          // haley/chat (reply to chat apps from their notifications)
        HaleySecrets.register(activity, messenger)            // haley/secrets
        HaleyErase.register(activity, messenger)              // haley/erase (screen only, typed ERASE)
        HaleyWritingToolsSwitch.register(activity, messenger) // haley/writing_tools (owner switch)
        HaleyCalendarChannel.register(activity, messenger)    // haley/calendar (read only)
        HaleyDiagnosticsSave.register(activity, messenger)    // haley/diagnostics (owner taps Save diagnostics)
        HaleyModelsChannel.register(activity, messenger)      // haley/models (model selection screen)
        HaleyHearingChannel.register(activity, messenger)     // haley/hearing (speech filter, model stage)
        HaleyLocalNetwork.register(activity, messenger)       // haley/local_network
        com.local.haley.agent.HaleyNearby.register(activity.applicationContext, messenger) // haley/nearby: home network, paired devices, USB, printing
        HaleyDigest.register(activity, messenger)             // haley/digest
        com.local.haley.agent.HaleyRecord.register(activity, messenger) // haley/record: what both engines keep together
        HaleyInboxChannel.register(activity, messenger)       // haley/headless_inbox: texts and email notifications
        HaleyCodeGit.register(messenger)                      // haley/code_git (coding workspace history)
        HaleySettingsTaps.register(messenger, "screen")                  // haley/settings_taps (switches flipped by hand)
        HaleyCircleBridge.register(activity, messenger, "screen")       // haley/circle (circle to search)
        HaleyLiveCameraBridge.register(activity, messenger, "screen")   // haley/live_camera (Haley's own camera)
        com.local.haley.agent.HaleyAdbShell.register(activity, messenger) // haley/adb (her own shell)
        HaleyInterpreterChannel.register(activity, messenger)    // haley/interpreter
        HaleyVoiceIdChannel.register(activity, messenger)        // haley/voice_id
        HaleyRecordingNotesChannel.register(activity, messenger) // haley/recording_notes (on-phone transcription)
        com.local.haley.agent.HaleyPlaceReminder.register(activity, messenger)
        com.local.haley.agent.HaleySensorRecord.register(activity, messenger) // haley/sensor_record (owner's switches)
        com.local.haley.agent.HaleyBubble.register(activity, messenger, true) // haley/bubble: her symbol over other apps
        com.local.haley.agent.HaleyAirGestures.register(activity, messenger, true) // haley/air_gestures: a hand over the phone
        com.local.haley.agent.HaleyAway.register(activity, messenger, true)      // haley/away: reminders and Telegram with her screen closed
        com.local.haley.agent.HaleySensorLive.register(activity, messenger) // haley/sensor_live: a sensor page's live reading
        com.local.haley.agent.HaleyTimerGestures.register(activity, messenger) // haley/timer_gestures: shake or flip stops a ringing timer (own switch)
        StudioTriggerEvents.register(activity, messenger)     // com.local.haley/studio_triggers and its events: workflows that start by themselves
        HaleyVoiceApps.register(activity, messenger)          // haley/voice_apps: the installed apps by name, and opening one
        com.local.haley.agent.HaleySensorRecord.arm(activity)    // the record's 15-minute round follows the switches
    }
}
