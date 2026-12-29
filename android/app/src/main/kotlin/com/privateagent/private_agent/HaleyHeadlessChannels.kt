package com.privateagent.private_agent

import android.content.Context
import io.flutter.plugin.common.BinaryMessenger

/**
 * Haley's tool channels on the headless engine (HaleyHeadless: a second Flutter engine with no
 * window). Only channels whose native side works from the application Context are here; the screen
 * keeps its own copies, registered by MainActivity, unchanged. Each tool keeps its own gates: the
 * picture, sound and song bridges still require an unlocked phone, and anything that needs a picker
 * or a permission dialog answers that it needs the screen.
 *
 * Order follows the Tier 1 plan: storage (pure Dart, needs nothing here), device readings, pictures,
 * sounds and songs, then translation, memory and the offline chat and vision models the answers use.
 */
object HaleyHeadlessChannels {
    private var images: com.local.haley.agent.HaleyGeneratedImages? = null
    private var audio: com.local.haley.agent.HaleyGeneratedAudio? = null
    private var folders: HaleyFolderAccess? = null
    private var documents: HaleyDocumentBridge? = null

    @JvmStatic
    fun register(context: Context, messenger: BinaryMessenger) {
        val app = context.applicationContext
        HaleyVoiceApps.register(app, messenger)                                 // haley/voice_apps: the installed apps by name, and opening one
        com.local.haley.agent.HaleyModelVault.registerInventory(app, messenger)
        com.local.haley.agent.HaleyAppControlBridge.registerHomeModels(app, messenger)
        com.local.haley.agent.HaleyUndoChannel.register(app, messenger, "card")  // haley/undo: one undo for everything
        com.local.haley.agent.HaleyOwnerCheck.register(app, messenger, "card")  // haley/owner_check
        com.local.haley.agent.HaleyPlaybackSound.register(app, messenger)       // haley/sound_removal
        com.local.haley.agent.HaleyArrival.register(app, messenger)             // haley/arrival: did it really come up
        HaleyClockCommands.register(app, messenger)                             // haley/clock_commands
        com.local.haley.agent.HaleyQueueLocks.register(app, messenger)
        com.local.haley.agent.HaleyDeviceFacts.register(app, messenger)          // battery, storage, memory: real readings
        images = com.local.haley.agent.HaleyGeneratedImages(app).also { it.register(messenger) } // com.local.haley/generated_images
        audio = com.local.haley.agent.HaleyGeneratedAudio(app).also { it.register(messenger) }   // sounds and ACE-Step songs
        HaleyTranslationChannel.register(app, messenger)                         // haley/translate
        HaleyMemoryChannel.register(app, messenger)                              // haley/memory
        com.local.haley.agent.memory.OwnerMemoryChannel.register(app, messenger) // owner memory
        HaleySemanticChannel.register(app, messenger)                            // haley/semantic
        HaleyKnowledgeChannel.register(app, messenger)                           // haley/knowledge
        HaleyPictureChannel.register(app, messenger)                             // haley/picture: crop, turn, QR codes
        HaleyVoiceIdChannel.register(app, messenger)                 // haley/voice_id
        HaleyRecordingNotesChannel.register(app, messenger)                      // haley/recording_notes: "transcribe my last recording"
        com.local.haley.agent.HaleyPlaceReminder.register(app, messenger)
        HaleyPictureEdit.register(messenger)                                     // haley/picture_edit
        HaleyCodeGit.register(messenger)                                         // haley/code_git
        com.local.haley.agent.EmbeddedHaleyChat(app).register(messenger)         // offline chat model
        com.local.haley.agent.LocalVision.register(app, messenger)               // offline vision model
        HaleyDigest.register(app, messenger)                                     // haley/digest: "what did I miss"
        HaleySettingsTaps.register(messenger, "card")                            // haley/settings_taps: switches flipped by hand teach the faster way
        HaleyCircleBridge.register(app, messenger, "card")                       // haley/circle: circle to search, from the card
        HaleyLiveCameraBridge.register(app, messenger, "card")                   // haley/live_camera: pictures and looking, from the card
        HaleyCompanion.register(app, messenger)                                  // haley/companion
        HaleyReturn.register(app, messenger, HaleyReturn.CARD)                   // haley/return: back from a service's sign-in page
        HaleyChatReply.register(app, messenger)                                  // haley/chat: chat apps, reply from the notification
        HaleyMediaLibrary.register(app, messenger)                               // haley/media_library: studio "find and load"
        HaleyStudioBridge.register(messenger, "card")                           // haley/studio_bridge: her screen's recorder and player
        HaleyLink.register(app, messenger)
        HaleyMacroChannel.register(app, messenger)                                 // record and save macros
        com.local.haley.agent.HaleyAdbShell.register(app, messenger)             // haley/adb: her own shell
        com.local.haley.agent.reader.HaleyReaderChannel.register(app, messenger) // haley/reader: read me a book
        com.local.haley.agent.HaleyLocation.register(app, messenger)             // one fix when a lookup asks; needs the owner's grant
        HaleyPhoneCommands.register(app, messenger)                              // haley/phone_commands: ring, vibrate, silent, Do Not Disturb, calls
        HaleyLocalNetwork.register(app, messenger)                               // haley/local_network: may she reach the home network
        HaleyMediaChannel.register(app, messenger)                               // haley/media: the playing app's own controls
        HaleySecrets.register(app, messenger)                                    // haley/secrets: sealed provider keys
        // The owner's model order (haley/models). Without it here, "which model is first for chat" came back
        // empty on the card, so the router and the card's answers never asked the online model, whatever
        // Model selection showed (owner's phone, Dec 11: "card routed to none ... ms=1", no request sent).
        HaleyModelsChannel.register(app, messenger)
        HaleyCalendarChannel.register(app, messenger)                            // haley/calendar: the owner's own calendar, read only
        com.local.haley.agent.HaleySensorRecord.register(app, messenger)        // haley/sensor_record: charts and patterns from the card
        com.local.haley.agent.HaleyBubble.register(app, messenger, false)       // haley/bubble: the same from the card
        com.local.haley.agent.HaleyAirGestures.register(app, messenger, false)  // haley/air_gestures: the same from the card
        com.local.haley.agent.HaleyAway.register(app, messenger, false)         // haley/away: reminders and Telegram with her screen closed
        com.local.haley.agent.HaleySensorLive.register(app, messenger)          // haley/sensor_live: live readings on the card
        com.local.haley.agent.HaleyNearby.register(app, messenger)              // haley/nearby: home network, paired devices, USB, printing
        com.local.haley.agent.HaleyTimerGestures.register(app, messenger) // haley/timer_gestures: shake or flip stops a ringing timer (own switch)
        com.local.haley.agent.HaleyRecord.register(app, messenger) // haley/record: what both engines keep together
        HaleyInboxChannel.register(app, messenger)                               // haley/headless_inbox: texts and email notifications
        com.local.haley.agent.HaleyVoiceSettings.register(app, messenger)        // com.local.haley/local_voice: her listening settings, by voice on the card
        com.local.haley.agent.HaleyPhoneTheme(app).registerReadOnly(messenger)    // haley/phone_theme
        HaleyWritingToolsSwitch.register(app, messenger)                         // haley/writing_tools
        HaleyHearingChannel.register(app, messenger)                             // haley/hearing: speech filter, model stage
        // com.local.haley/folder_access: the approved Haley folder (list, read-back writes, new
        // documents). Unlocked phone only; choosing a folder needs the screen's picker.
        val folder = HaleyFolderAccess(app, null).also { it.register(messenger) }
        folders = folder
        // haley/document: reading, page turns and saving, as on her screen. Files she was given on the
        // card were readable only by opening her app.
        documents = HaleyDocumentBridge(app, null, { folder.currentReadableTree() },
            { folder.currentImageExportFolder() }, folder).also { it.register(messenger) }
    }

    /** Stops running jobs and frees the bridges when the headless engine is destroyed. */
    @JvmStatic
    fun release() {
        HaleyReturn.close(HaleyReturn.CARD)
        HaleyLiveCameraBridge.close("card")
        HaleyCircleBridge.close("card")
        HaleySettingsTaps.close("card")
        runCatching { images?.close() }
        runCatching { audio?.close() }
        runCatching { folders?.close() }
        runCatching { documents?.close() }
        images = null
        audio = null
        folders = null
        documents = null
    }
}
