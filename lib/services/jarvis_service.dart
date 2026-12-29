import 'haley_bubble.dart';
import 'haley_local_clock.dart';
import 'haley_listening_order.dart';
import 'haley_knowledge_route.dart';
import 'haley_foreground_media.dart';
import 'haley_screen_goal.dart';
import 'haley_screen_only.dart';
import 'haley_ask.dart';
import 'haley_saved_workflow_inventory.dart';
import 'haley_ops.dart';
import 'haley_permission_offer.dart';
import 'haley_skill_router.dart';
import 'haley_skill_run.dart';
import 'haley_reply_claims.dart';
import 'haley_message_route.dart';
import '../theme/haley_look.dart';
import 'dart:async';
import 'dart:io' show FileSystemEntity, FileSystemEntityType;

import 'package:flutter/foundation.dart' show kDebugMode, ValueNotifier;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:url_launcher/url_launcher.dart';

import '../widgets/haley_picture_viewer.dart';
import '../pipeline_studio/studio_voice.dart';
import '../app.dart';
import '../models/task_history_entry.dart';
import '../screens/settings/haley_document_screen.dart';
import '../screens/settings/haley_generated_audio_screen.dart';
import 'haley_media_studio_engine.dart' show haleyStudio;
import 'haley_phone_sounds.dart' show HaleyPhoneSounds;
import '../widgets/airspace_radar_dialog.dart';
import '../widgets/network_audit_dialog.dart';
import '../widgets/polyglot_diplomat_dialog.dart';
import 'ai_service.dart';
import 'tracked_speech.dart';
import 'voice_turn_timing.dart';
import 'jarvis_memory_gate.dart';
import 'memory_backend_channel.dart';
import 'haley_heard.dart';
import 'haley_circle.dart';
import 'haley_photo_search.dart';
import 'owner_memory.dart';
import 'device_semantic_scorer.dart';
import 'haley_document_result.dart';
import 'haley_document_tools.dart';
import 'haley_document_voice.dart';
import 'haley_code_scratchpad.dart';
import 'haley_code.dart';
import 'haley_code_reader.dart';
import 'package:share_plus/share_plus.dart';
import 'haley_captures.dart';
import 'haley_file_actions.dart' show FileRequest;
import 'haley_sensor_record.dart' show HaleySensorRecord;
import 'haley_dictation.dart';
import 'haley_document_workspace.dart';
import 'haley_audio_voice_adapter.dart';
import 'haley_audio_voice_intent.dart';
import 'haley_headless_turn.dart';
import 'haley_account_route.dart';
import 'haley_single_run.dart';
import 'haley_approvals.dart';
import 'haley_intercepts.dart';
import 'haley_fact_fallback.dart';
import 'haley_owner_actions.dart';
import 'haley_interpreter_words.dart';
import 'haley_voice_id.dart';
import 'polyglot_diplomat_service.dart';
import 'haley_experience.dart' show HaleyExperience;
import 'haley_standard_commands.dart' show HaleyStandardCommands;
import 'haley_calendar.dart' show HaleyCalendar;
import 'haley_companion_commands.dart' show HaleyCompanionCommands;
import 'haley_place_reminders.dart' show HaleyPlaceReminders;
import 'haley_first_slice.dart' show answerSharedFile, ForegroundCall, ForegroundReport, answerCalendarLaunch, answerFloatingBubble, answerForegroundApp, answerForegroundGrowth, requestedStoreApp, foregroundHandsFreeToggle, wantsForegroundGrowth, answerRetiredMultitaskHelp, answerSharedAccount, answerSharedDocumentOwner, answerSharedEmail,
        answerSharedMacroReplay, answerSharedMessageTurn, isDirectMessageTurn, wantsSharedMacroReplay;
import 'haley_multi_request.dart';
import 'haley_run.dart';
import 'haley_voice_runtime.dart';
import 'haley_speech_text.dart';
import 'air_gesture_service.dart';
import 'airspace_radar_service.dart';
import 'app_launcher_service.dart';
import 'haley_name_match.dart';
import 'explicit_media_route.dart';
import 'haley_image_voice_intent.dart';
import 'wake_image_tool.dart';
import 'calendar_reminder_service.dart';
import 'charging_telemetry_service.dart';
import 'code_black_service.dart';
import 'conversational_memory_service.dart';
import 'email_triage_service.dart';
import 'hermes_evolution_service.dart';
import 'haley_chat_reply.dart';
import 'haley_home_reads.dart';
import 'haley_look_up.dart';
import 'inbox_service.dart';
import 'jarvis_tools_service.dart';
import 'haley_shell.dart';
import 'haley_skill_phone.dart';
import 'haley_taught_skill.dart';
import 'macro_recorder_service.dart';
import 'message_drafting_service.dart';
import 'network_audit_service.dart';
import 'notes_knowledge_service.dart';
import 'personality_service.dart';
import 'proactive_agent_service.dart';
import 'screen_automation_service.dart';
import 'sentry_service.dart';
import 'haley_undo.dart';
import 'settings_service.dart';
import 'smart_home_service.dart';
import 'sound_radar_service.dart';
import 'system_control_service.dart';
import 'task_executor.dart';
import 'todo_service.dart';
import 'haley_live_camera.dart' show AndroidLiveCamera, HaleyLiveCamera, haleyLiveCamera;
import 'haley_online_photo_review.dart' show reviewOnlinePhoto;
import 'voice_service.dart';
import 'haley_card_modes.dart';
import 'workflow_service.dart';
import 'haley_internet_offer.dart';
import 'haley_place_hours.dart';
import 'haley_continuation.dart';
import 'haley_app_control.dart' show HaleyAppControl;
import 'haley_router.dart';
import 'haley_media_control.dart';
import 'haley_memory.dart';
import 'haley_files_access.dart';
import 'haley_phrasing.dart';
import 'haley_telling.dart';
import 'haley_personality_growth.dart';
import 'haley_questions.dart';
import 'haley_unclear_voice.dart';
import 'haley_sensor_fall.dart';

/// The UI can start the same owner turn at rules, the existing planner, or chat only.
enum AskStage { rules, planner, talk }

/// Active operational phase of JARVIS.
enum JarvisPhase {
  idle, // Standby, listening for wake word or prompt
  listening, // Actively recording user speech
  thinking, // Processing intent / AI reasoning
  executing, // Device automation or workflow in progress
  speaking, // Vocalizing audio reply via TTS
}

/// Central controller for JARVIS Mode:
/// - Always-On hands-free voice assistant with Wake Words ("Hey Jarvis", "Hello Jarvis", "Jarvis")
/// - Ignores ambient room chatter in standby until wake word is recognized
/// - Active conversational continuation window for hands-free follow-up queries
/// - Hermes Self-Evolving Workflow Engine integration (Study, Night, Work, Cinema)
/// - Uses the shared skill router and dispatches locally recognized device operations
/// - Dispatches automation directly to [TaskExecutor]
/// - Emits high-frequency telemetry for the HUD animation painter
class JarvisService extends ChangeNotifier {
  JarvisService._() {
    unawaited(HaleyChatReply.instance.learnNames()); // the phone's own chat apps, by name
    _initListeners();
  }
  static final JarvisService instance = JarvisService._();

  static const _wakePort = MethodChannel('com.local.haley/jarvis_wake');
  static const _voicePort = MethodChannel('com.local.haley/local_voice');
  final _wakeOwner = Object();
  bool _startingWake = false, _localWake = false, _packagedWake = false, _transportKnown = false;
  int _localEpoch = 0;
  int _manualStartEpoch = 0;
  final _localHistory = <Map<String,String>>[];
  /// When she last answered in conversation: within 10 minutes the next wake carries on from it
  /// (owner, Dec 14: working memory was wiped after every wake).
  DateTime? _localHistoryEnded;
  int? _chatBoundarySeen = 0;
  Future<bool>? _pendingChatEnd;

  Future<int?> _syncChatBoundary() async {
    await _pendingChatEnd;
    final current = await HaleyChatBoundary.current();
    if (current == null || current != _chatBoundarySeen) {
      _localHistory.clear();
      _localHistoryEnded = null;
      _dialogHistory.clear();
      _chatBoundarySeen = current;
    }
    return current;
  }

  List<Map<String, String>> _localHistoryNow() {
    final ended = _localHistoryEnded;
    if (ended != null && DateTime.now().difference(ended) > const Duration(minutes: 10)) _localHistory.clear();
    return List.of(_localHistory);
  }
  JarvisMemoryGate? _wakeMemory;
  /// Trusted lane (ownerTyped vs ownerVoice). Cross-lane clears pending yes/offers.
  JarvisTurnOrigin? _trustedLane;
  /// Exact typed memory read-back for owner chat UI.
  TypedMemoryReadBack? typedMemoryReadBack;
  int _typedOfferEpoch = 0;
  int _typedTurn = 0;

  /// Says Haley's answer about a text (a question, the read-back, or "Sent") and opens the
  /// messaging app when the answer carries one.
  Future<void> _deliverMessageTurn(HaleyTurnResult result, {bool Function()? stillActive}) async {
    _lastJarvisSpeech = _privately(result.spoken);
    await HaleyOpenTurn.endPrivate(by: HaleyOpenTurn.screen, asked: HaleyAsk.current?.at);
    _phase = JarvisPhase.speaking;
    _statusMessage = result.result?['messageLaunch'] == null ? 'MESSAGE' : 'MESSAGE OPEN';
    notifyListeners();
    await _voice.speak(result.spoken, privateAccount: true);
    if (stillActive?.call() != false) await _openSharedMessageDraft(result);
  }

  /// Only the messaging operation supplies this URI. Opening is not sending.
  Future<void> _openMessageDraft(Uri? uri) async {
    if (uri == null) return;
    try {
      await launchUrl(uri, mode: LaunchMode.externalApplication);
    } catch (_) {
      // No messaging app took it: it was read out; nothing was sent.
    }
  }

  Future<void> _openSharedMessageDraft(HaleyTurnResult result) async {
    final link = result.result?['messageLaunch'];
    if (link is String) await _openMessageDraft(Uri.tryParse(link));
  }

  /// Public processCommand FIFO tail (body starts only inside then-callback).
  Future<void> _processCommandTail = Future<void>.value();
  final wakeImages = WakeImageTool();
  final _wakeAudio = HaleyAudioVoiceAdapter();
  bool _wakeAudioRunning = false;

  void _cancelWakeAudio() {
    _wakeAudio.closeSelection();
    if (_wakeAudioRunning) unawaited(_wakeAudio.cancel());
  }
  final _voiceTiming = VoiceTurnTimer();
  @visibleForTesting
  List<VoiceTurnTimes> get localVoiceTiming => _voiceTiming.history;

  bool get hasTypedMemoryReadBack => typedMemoryReadBack != null;

  /// Home host only: arm yes after exact read-back card is current + resumed + rendered.
  void acknowledgeTypedReadBack(String id) {
    final current = typedMemoryReadBack;
    if (current == null || current.id != id) return;
    if (_wakeMemory?.readBackShown(id) != true) {
      _removeTypedMemoryCard(id);
      return;
    }
    if (!current.armed) {
      typedMemoryReadBack = current.copyArmed();
      notifyListeners();
    }
  }

  void _removeTypedMemoryCard(String id) {
    if (typedMemoryReadBack?.id != id) return;
    _typedOfferEpoch++;
    typedMemoryReadBack = null;
    notifyListeners();
  }

  /// An explicit tap on a rendered memory card is the same owner-typed yes;
  /// the widget passes the exact card, not whatever question happens to be next.
  Future<void> confirmTypedReadBack(String id) async {
    if (typedMemoryReadBack?.id != id) return;
    await processCommand('yes', origin: JarvisTurnOrigin.ownerTyped);
  }

  static bool _typedMemoryNo(String text) =>
      RegExp(r'^(no|nope|cancel)[.!]?$', caseSensitive: false).hasMatch(text);

  Future<void> _answerTypedReadBack(TypedMemoryReadBack submitted, String text) async {
    final gate = _wakeMemory;
    final current = typedMemoryReadBack;
    final id = submitted.id;
    final yes = OwnerMemory.isConfirmation(text);
    final matches = current?.id == id && !HaleyExperience.locked &&
        gate?.ownsTypedReadBack(id, armed: yes) == true;
    if (!matches || yes && (!submitted.armed || current?.armed != true)) {
      if (gate?.ownsTypedReadBack(id) != true) _removeTypedMemoryCard(id);
      if (HaleyExperience.locked) return;
      _lastJarvisSpeech = 'That memory confirmation is not available. Nothing changed.';
      notifyListeners();
      return;
    }
    final epoch = _typedOfferEpoch;
    final reply = await gate!.intercept(text, JarvisTurnOrigin.ownerTyped);
    if (epoch != _typedOfferEpoch || HaleyExperience.locked || typedMemoryReadBack?.id != id) return;
    _removeTypedMemoryCard(id);
    _lastUserSpeech = '';
    _lastJarvisSpeech = _privately(reply?.text ?? 'That memory confirmation is not available. Nothing changed.');
    _phase = JarvisPhase.idle;
    notifyListeners();
    await _voice.speak(_lastJarvisSpeech, privateAccount: true);
  }

  /// Suspend/nav/lane/supersede — sealed typed offer dies (late awaits must check epoch).
  void expireTypedMemoryReadBack({String? reason}) {
    _typedOfferEpoch++;
    final had = typedMemoryReadBack != null;
    typedMemoryReadBack = null;
    _wakeMemory?.interrupt();
    unawaited(HaleyIntercepts.instance?.handle('', JarvisTurnOrigin.unknown));
    if (had) notifyListeners();
  }

  /// A typed turn that stopped early (its lane ended under it) never leaves Home "computing".
  void _typedTurnDropped(int turnNo) {
    // Only the newest typed turn may settle the screen; a newer one is still working.
    if (turnNo != _typedTurn) return;
    if (_phase == JarvisPhase.thinking) {
      _phase = JarvisPhase.idle;
      notifyListeners();
    }
  }

  /// Says something she was not asked just now, like what to do with a file that was shared.
  Future<void> tell(HaleyTurnResult r) async {
    if (_phase == JarvisPhase.thinking || _phase == JarvisPhase.listening) return; // the owner comes first
    _lastJarvisSpeech = r.result?['privateRead'] == true ? _privately(r.spoken) : r.spoken;
    _phase = JarvisPhase.speaking;
    notifyListeners();
    await _voice.speak(r.spoken);
    if (_phase == JarvisPhase.speaking) _phase = JarvisPhase.idle;
    notifyListeners();
  }

  /// Older camera words ("what do you see", "solve this") now go to Haley's live camera, the one
  /// camera for looking and solving (owner, Dec 9), and say what it said.
  Future<void> _liveCameraTurn(String request) async {
    final stopped = _stopsSaid, epoch = _localEpoch;
    final fromWake = _localWake;
    bool active() => stopped == _stopsSaid && !HaleyExperience.locked &&
        (!fromWake || (_localWake && epoch == _localEpoch));
    if (!active()) return;
    _phase = JarvisPhase.thinking;
    notifyListeners();
    final answer = await haleyLiveCamera.answer(request, stillActive: active) ?? 'The camera did not open.';
    if (!active()) return;
    final said = answer == AndroidLiveCamera.cameraPermissionOffer
        ? HaleyPermissionOffer.instance.offer(answer)
        : answer;
    _lastJarvisSpeech = _privately(said);
    _phase = JarvisPhase.speaking;
    notifyListeners();
    await _voice.speak(said, privateAccount: true);
    _phase = JarvisPhase.idle;
    notifyListeners();
    if (active()) await _startFollowUpListening();
  }

  void _enterTrustedLane(JarvisTurnOrigin next) {
    if (_trustedLane != null && _trustedLane != next) {
      expireTypedMemoryReadBack(reason: 'lane');
    }
    _trustedLane = next;
  }

  Future<void> _ensureTypedInterceptsNoMic() async {
    if (HaleyIntercepts.instance != null) return;
    await HaleyVoiceRuntime.instance.start(); // no mic / wake transport
  }

  Future<JarvisMemoryGate?> _openSealedMemoryGate({int? wakeEpoch}) async {
    if (_wakeMemory != null) return _wakeMemory;
    try {
      final memory = await OwnerMemory.openBackend(ChannelMemoryBackend());
      memory.scorer = DeviceSemanticScorer(); // falls back to word match without the bundle
      if (wakeEpoch != null && (!_localWake || wakeEpoch != _localEpoch)) return null;
      return _wakeMemory = JarvisMemoryGate(memory, speech: _localSpeech, recallPermit: HaleyMemory.instance.readRecallPermit);
    } catch (_) {
      return null; // Never fall back to the legacy plaintext store.
    }
  }

  Future<JarvisMemoryGate?> _openWakeMemory(int epoch) async =>
      _openSealedMemoryGate(wakeEpoch: epoch);
  late final _localSpeech = NativeTrackedSpeech(
    start: (text) async {
      _voiceTiming.mark(VoicePhase.speakStart);
      return _voicePort.invokeMethod<String>('speakTracked', await HaleyPhrasing.instance.forSpeech(text));
    },
    cancelNative: () => unawaited(_voicePort.invokeMethod('cancelSpeech')),
  );

  /// A reply in the conversation after the wake word that is said while it is still being written.
  HaleyTellingVoice<SpeechResult> get _wakeTelling => (
        stopped: (end) => end.end == SpeechEnd.cancelled,
        open: (first) {
          _voiceTiming.mark(VoicePhase.speakStart);
          _phase = JarvisPhase.speaking;
          notifyListeners();
          return _localSpeech.speakOpen(haleyGeneratedVoiceReply(first),
              (text) => _voicePort.invokeMethod<String>('speakTracked', {'text': text, 'open': true}));
        },
        more: (words, last) => unawaited(_localSpeech.more((id) => unawaited(_voicePort
            .invokeMethod<Object?>('speakMore', {'id': id, 'text': words.trim().isEmpty ? '' : haleyGeneratedVoiceReply(words), 'last': last})
            .catchError((Object _) => null)))),
      );

  void _showTold(String soFar) {
    _lastJarvisSpeech = soFar;
    notifyListeners();
  }

  Future<bool> _beginPackagedConversation(String method) async {
    if (_startingWake || _localWake || _executor.isBusy) return false;
    final manual = method == 'startManual';
    final manualEpoch = _manualStartEpoch;
    _startingWake = true;
    _endGreeting();
    var reserved = false;
    try {
      reserved = await _voice.reserveForLocalConversation(_wakeOwner);
      if (!reserved) return false;
      await _refreshWakeLabel();
      if (manual && manualEpoch != _manualStartEpoch) return false;
      _enterTrustedLane(JarvisTurnOrigin.ownerVoice);
      _localWake = true;
      // The native session is not yet recording; do not mark it Listening
      // or busy. A trusted transcript may be handed over from the old surface.
      _phase = JarvisPhase.idle;
      _statusMessage = _microphoneStarting;
      notifyListeners();
      _voice.localSpeaker = _speakOnWake;
      if (await _wakePort.invokeMethod<bool>(method) != true) {
        _clearWake();
        return false;
      }
      if (!_localWake) return false;
      if (manual && manualEpoch != _manualStartEpoch) {
        await _stopWake();
        return false;
      }
      _pendingProactiveSuggestion = null;
      _wakeUp();
      _wakeWordsDue = !manual; // called by name: her name is usually taken off the words already
      // Android accepted the request. Only captureOpened says it is live.
      notifyListeners();
      return true;
    } on PlatformException {
      if (_localWake) _clearWake();
      return false;
    } on MissingPluginException {
      if (_localWake) _clearWake();
      return false;
    } finally {
      if (reserved && !_localWake) _voice.releaseLocalConversation(_wakeOwner);
      _startingWake = false;
    }
  }

  Future<void> attachWakeTransport() async {
    PolyglotDiplomatService.takeMicrophone = () async {
      if (_localWake) await _stopWake();
    };
    _wakePort.setMethodCallHandler((call) async {
      if (call.method == 'wake') {
        await _beginPackagedConversation('start');
      } else if (call.method == 'words' && call.arguments is String) {
        // The card opened this screen with a request and the microphone could not start.
        await processCommand(call.arguments as String, origin: JarvisTurnOrigin.ownerTyped);
      } else if (call.method == 'event' && _localWake) {
        final event = (call.arguments as Map).entries.single;
        final kind = event.key as String;
        if (kind == 'speakerBands' || kind == 'micBands') {
          if ((kind == 'speakerBands' && _phase == JarvisPhase.speaking) ||
              (kind == 'micBands' && _phase == JarvisPhase.listening)) {
            final values = event.value.toString().split(',').map(int.tryParse).toList();
            if (values.length == 3 && values.every((v) => v != null && v >= 0 && v <= 100)) {
              speechBands.value = [for (final v in values) v! / 100];
            }
          }
          return;
        }
        _localSpeech.onEvent(kind,event.value);
        if (kind == 'captureOpened' && _statusMessage == _microphoneStarting) {
          _phase = JarvisPhase.listening;
          _statusMessage = 'Listening locally';
          notifyListeners();
        }
        if (kind == 'captureEnd') _voiceTiming.mark(VoicePhase.captureEnd);
        if (kind == 'playbackRequested' && event.value is String) {
          _voiceTiming.mark(VoicePhase.playbackRequested);
        }
        // 'wakeAgain': called by name while she was speaking; her reply has stopped.
        if (kind == 'barge' || kind == 'wakeAgain') {
          // Invalidate the interrupted turn before it can resume from speech,
          // then accept the new transcript on the still-running native session.
          _localEpoch++;
          _held = null;
          _voiceTiming.abandon();
          expireTypedMemoryReadBack(reason: 'barge');
          wakeImages.clear();
          _cancelWakeAudio();
          _resumeAfterLocalInterruption();
        } else if (kind == 'state' &&
            event.value == 'Hearing you...' &&
            _isInFollowUp) {
          // The idle window is not a deadline for finishing a spoken request.
          // Native session and utterance watchdogs still bound capture.
          _followUpSilenceTimer?.cancel();
        }
        if (kind == 'stopped') {
          _clearWake();
          // Why she did not hear: she was not ready, or another app has the microphone.
          if (event.value is String &&
              _micReasons.any((event.value as String).startsWith)) {
            final reason = _statusMessage = _micNotice = event.value as String;
            _lastJarvisSpeech = reason;
            notifyListeners();
            // It tells about that one try: the other app may be gone a moment later.
            _micNoticeOver?.cancel();
            _micNoticeOver = Timer(const Duration(seconds: 30), () {
              if (_micNotice != reason) return;
              _micNotice = null;
              if (_statusMessage == reason) _statusMessage = 'READY // TAP TO TALK';
              notifyListeners();
            });
          }
        } else if (kind == 'transcript' && event.value is String) {
          _voiceTiming.mark(VoicePhase.transcript);
          await _handleSpeechResult(event.value as String,null,true);
          if (_held != null) await _takeHeld();
        }
      }
    });
    try { _packagedWake = await _wakePort.invokeMethod<bool>('ready') == true; } on MissingPluginException {
      // Builds without bundled speech keep their ordinary launch behavior.
    } finally {
      _transportKnown = true;
    }
  }

  Future<void> _refreshWakeLabel() async {
    try {
      final status = await _voicePort.invokeMethod<Object>('wakeStatus');
      final label = status is Map ? status['label'] : null;
      if (label is String) HermesEvolutionService.instance.setWakePhrase(label);
    } on MissingPluginException {
      // Optional native speech bundle is absent.
    } on PlatformException {
      // Retain the last known label on a failed read.
    }
  }

  void _clearWake() {
    _localWake = false;
    _held = null;
    _localEpoch++;
    _voiceTiming.abandon();
    expireTypedMemoryReadBack(reason: 'wake-clear');
    _wakeMemory = null;
    wakeImages.clear();
    _cancelWakeAudio();
    _localSpeech.cancel();
    _voice.releaseLocalConversation(_wakeOwner);
    _standDown();
  }

  void _resumeAfterLocalInterruption() {
    _followUpSilenceTimer?.cancel();
    _speechSilenceTimer?.cancel();
    _isInFollowUp = false;
    _phase = JarvisPhase.listening;
    _statusMessage = 'Listening locally';
    notifyListeners();
  }

  Future<bool> _finishLocalSpeech(SpeechResult result, int epoch) async {
    if (!_localWake || epoch != _localEpoch) return false;
    if (result.completed) return true;
    // The per-utterance cancellation can arrive before the barge event.
    // Keep capture alive; permission loss or explicit stop is handled natively.
    if (result.end == SpeechEnd.cancelled) {
      _resumeAfterLocalInterruption();
    } else {
      await _stopWake();
    }
    return false;
  }

  /// Speaks a typed-route reply with Haley's offline voice while her conversation is open.
  Future<void> _speakOnWake(String text) async {
    if (!_localWake) return;
    final result = await _localSpeech.speak(text);
    if (!result.completed && result.end != SpeechEnd.cancelled && _localWake) await _stopWake();
  }

  /// A priority clock answer must leave the same follow-up window as chat.
  /// If it was interrupted or the wake session ended, do not reopen hearing.
  Future<void> _speakClockOnWake(String text) async {
    final epoch = _localEpoch;
    final speech = await _localSpeech.speak(text);
    if (await _finishLocalSpeech(speech, epoch)) {
      await _startFollowUpListening(localWake: true);
    }
  }
  /// "Stop", "stop listening", "go to sleep" and the like, however the recogniser wrote them
  /// (capitals, a leading "Haley", "please", a full stop). Ends the conversation; the wake phrase
  /// stays armed.
  /// "Start listening", "listen again": turns the wake phrase back on when it is paused or off.
  /// It never means listening all the time (owner, Dec 5).
  static bool isStartListening(String said) {
    final words = said
        .toLowerCase()
        .replaceAll(RegExp(r"[^a-z' ]"), ' ')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim()
        .replaceFirst(RegExp(r'^(?:(?:hey|ok|okay) )?(?:haley|hailey|hayley) '), '')
        .replaceFirst(RegExp(r'^please '), '')
        .replaceFirst(RegExp(r' (?:please|haley|(?<!from )now)$'), '');
    return const {
      'start listening', 'listen again', 'resume listening', 'start listening again',
      'turn the wake word on', 'turn on the wake word', 'turn the wake word back on',
      'wake word on', 'unpause listening',
    }.contains(words);
  }

  /// "Let me type", on her own screen: the keyboard on her typing box (the home screen sets it).
  VoidCallback? onTypeHere;
  static final typeInstead = RegExp(
      r"^(?:let me type|i want to type|i will type|i'll type|type instead|open the keyboard)(?: it| that| this)?(?: instead)?[.!]*$",
      caseSensitive: false);
  static final _stopListeningWords = RegExp(r'\b(?:stop|quit) listening\b', caseSensitive: false);

  Future<void> _startWakeListening() async {
    var on = false;
    try {
      on = await const MethodChannel('com.local.haley/local_voice')
              .invokeMethod<bool>('startBackgroundWake') ??
          false;
    } catch (_) {}
    _lastJarvisSpeech = on
        ? 'Listening for Haley.'
        : 'I could not turn the wake phrase on. Open Wake phrase in settings.';
    notifyListeners();
  }

  /// The shared claim guard also runs in the wake panel's Dart fallback.
  static String honestChatReply(String reply, {String question = ''}) =>
      HaleyReplyClaims.filter(reply, question: question);

  static bool isStopListening(String said) =>
      HaleyListeningOrder.endsConversation(said, studioRecording: haleyStudio.recording || haleyLiveCamera.recording);

  int _heardLine = 0;

  Future<void> _endOwnerChat() async {
    // Even if the shared marker could not be stored, no old local context
    // remains in this presenter. This does not erase saved owner history.
    _dialogHistory.clear();
    _localHistory.clear();
    _localHistoryEnded = null;
    final pending = HaleyChatBoundary.startNew();
    _pendingChatEnd = pending;
    try {
      await pending;
    } finally {
      if (identical(_pendingChatEnd, pending)) _pendingChatEnd = null;
    }
  }

  Future<void> _stopExplicitly({required bool owner}) async {
    final ended = owner ? _endOwnerChat() : null;
    try {
      await _stopWake();
    } finally {
      await ended;
    }
  }

  Future<void> _stopWake() async {
    _localEpoch++;
    wakeImages.clear(keepPicture: true);
    _cancelWakeAudio();
    try { await _voicePort.invokeMethod('stop'); }
    finally { if (_localWake) _clearWake(); }
  }

  final VoiceService _voice = VoiceService.instance;
  final AiService _ai = AiService.instance;
  final TaskExecutor _executor = TaskExecutor.instance;
  final SystemControlService _system = SystemControlService.instance;
  final ScreenAutomationService _automation = ScreenAutomationService.instance;

  JarvisPhase _phase = JarvisPhase.idle;
  JarvisPhase get phase => _phase;

  String _lastUserSpeech = '';
  String get lastUserSpeech => _lastUserSpeech;

  String _lastJarvisSpeech = 'I’m Haley. Ready when you are.';
  String get lastJarvisSpeech => _lastJarvisSpeech;

  List<Uint8List> _lastJarvisImages = const [];
  /// The pictures Haley just made, shown in the Haley view until dismissed.
  List<Uint8List> get lastJarvisImages => _lastJarvisImages;
  void dismissJarvisImage() {
    debugPrint('[HaleyGoal] pictures dismissed');
    _lastJarvisImages = const [];
    notifyListeners();
  }

  /// What Haley says after a local goal: the question waiting for the owner, the media result,
  /// or the document status.
  String _goalReply(TaskStatus status, [String goal = '']) => goalReply(
        status,
        goal: goal,
        prompt: _executor.ownerPrompt,
        media: _executor.lastMediaNote,
        pictures: _executor.lastMediaImages.length,
      );

  /// The reply after a local goal. A failed goal names the open document only when it was
  /// a document goal: "play a rain sound" failing is not a document failure (Motorola, Dec 27).
  @visibleForTesting
  static String goalReply(TaskStatus status,
      {String goal = '', String? prompt, String? media, int pictures = 0}) {
    if (prompt != null) {
      return prompt == HaleyDocumentWorkspace.chartFolderRequired ||
              DocToolResult.noFolderNotes.contains(prompt)
          ? HaleyPermissionOffer.instance.offer(prompt)
          : prompt;
    }
    if (status == TaskStatus.success && media != null) {
      if (pictures > 1) {
        return 'Here are your $pictures pictures. Swipe to see each one. They are also kept in Generated images.';
      }
      return pictures == 1
          ? 'Here is your picture. It is also kept in Generated images to save or export.'
          : media;
    }
    if (status == TaskStatus.success) return HaleyDocumentWorkspace.instance.status;
    final aboutDocument = goal.isEmpty || HaleyDocumentTools.instance.routesGoal(goal);
    return aboutDocument
        ? 'I could not finish that with the document. ${HaleyDocumentWorkspace.instance.status}'
        : media ?? 'I could not finish that on this phone.';
  }

  /// Why the last try heard nothing, in the phone side's own words (HaleyOtherListener.java).
  static const _micReasons = ['Speech took too long to get ready', 'Another app is using the microphone', 'Android muted the microphone'];
  String? _micNotice;
  Timer? _micNoticeOver;
  String? get microphoneProblem => _phase == JarvisPhase.idle
      ? _statusMessage == _micNotice ? _micNotice : _statusMessage == 'MICROPHONE UNAVAILABLE' ? 'The microphone is not available. Check Voice readiness.' : null
      : null;
  bool get microphoneStarting => _localWake && _statusMessage == _microphoneStarting;
  static const _microphoneStarting = 'Getting the microphone ready…';
  String _statusMessage = 'STANDBY // CHECK WAKE SETTINGS';
  String get statusMessage => _statusMessage;

  String? _currentTaskGoal;
  String? get currentTaskGoal => _currentTaskGoal;

  int _currentStep = 0;
  int get currentStep => _currentStep;

  final speechBands = ValueNotifier<List<double>>(const [0, 0, 0]);
  double _soundLevel = 0.0;
  double get soundLevel => _soundLevel;

  bool _initialized = false;
  bool _isInJarvisMode = false;
  bool get isInJarvisMode => _isInJarvisMode;
  bool _isAwake = false;
  bool get isAwake => _isAwake;

  /// Her name was heard. The words that came with it once they are whole ('' when it came alone, and
  /// then again with what is said next); null while the sentence is still being said.
  void Function(String? words)? onWakeWordTriggered;
  bool _wakeWordsDue = false;

  Timer? _awakeTimer;
  Timer? _speechSilenceTimer;
  Timer? _proactiveConfirmationTimer;
  Timer? _followUpSilenceTimer;
  bool _isInFollowUp = false;
  bool get isInFollowUp => _isInFollowUp;
  ProactiveSuggestion? _pendingProactiveSuggestion;
  final List<Map<String, String>> _dialogHistory = [];

  bool get isAlwaysOn => SettingsService.instance.jarvisAlwaysOn;
  bool get _shouldListenContinuously => isAlwaysOn || _isInJarvisMode;
  ProactiveSuggestion? get pendingProactiveSuggestion => _pendingProactiveSuggestion;
  bool get isAwaitingProactiveConfirmation => _pendingProactiveSuggestion != null;

  @override
  void notifyListeners() {
    super.notifyListeners();
    _broadcastOverlayState();
  }

  void _broadcastOverlayState() => HaleyBubble.instance.working('talk', _phase == JarvisPhase.thinking || _phase == JarvisPhase.executing);

  void _initListeners() {
    if (_initialized) return;
    _initialized = true;

    // Ensure workflows and intelligence modules are initialized
    WorkflowService.instance.init();
    unawaited(HaleyPersonalityGrowth.instance.init()); // approved lines for the prompt
    HaleyInternetOffer.instance.onAuto = (r) async {
      _lastJarvisSpeech = r.spoken;
      notifyListeners();
      await _voice.speak(r.spoken);
      final again = r.retry;
      if (again != null) unawaited(processCommand(again, splitStep: true, again: HaleyAsk.current));
    };
    unawaited(HaleyMemory.instance.init().then((_) {
      HaleyMemory.instance.scorer = DeviceSemanticScorer(); // falls back to word match without the bundle
      return HaleyMemory.instance.dailyTidy();
    }));
    ConversationalMemoryService.instance.init();
    PersonalityService.instance.init();
    unawaited(HaleyPhrasing.instance.init());
    unawaited(HaleyMemory.instance.init());
    unawaited(CalendarReminderService.instance.load());
    TodoService.instance.init();
    NotesKnowledgeService.instance.init();
    MacroRecorderService.instance.init();
    unawaited(ProactiveAgentService.instance.evaluateProactiveNeeds());
    ProactiveAgentService.instance.startProactiveMonitor();

    _voice.soundLevel.addListener(() {
      _soundLevel = _voice.soundLevel.value;
      notifyListeners();
    });

    _voice.onSpeechStatus = (status) {
      if (status == 'endOfSpeech') {
        if (_isAwake && _lastUserSpeech.isNotEmpty) {
          _speechSilenceTimer?.cancel();
          _speechSilenceTimer = Timer(const Duration(milliseconds: 350), () {
            final trimmed = _lastUserSpeech.trim();
            if (trimmed.isNotEmpty) {
              unawaited(_handleSpeechResult(trimmed));
            }
          });
        }
      }
    };

    _voice.isSpeaking.addListener(() {
      if (_voice.isSpeaking.value) {
        _speechSilenceTimer?.cancel();
        if (_phase != JarvisPhase.executing) {
          _phase = JarvisPhase.speaking;
          notifyListeners();
        }
      } else {
        if (_phase == JarvisPhase.speaking) {
          _phase = _executor.isBusy ? JarvisPhase.executing : JarvisPhase.idle;
          notifyListeners();
        }
        // Continuous listening trigger: when speech output finishes, resume passive wake-word listening
        if (_shouldListenContinuously) {
          if (_isAwake) {
            _keepAwake();
          }
          startListening();
        }
      }
    });

    _voice.listeningNotifier.addListener(() {
      if (!_voice.listeningNotifier.value) {
        if (_phase == JarvisPhase.listening) {
          _phase = _executor.isBusy ? JarvisPhase.executing : JarvisPhase.idle;
          notifyListeners();
        }
      }
    });

    _executor.addListener(() {
      if (_phase == JarvisPhase.executing) {
        _currentStep = _executor.step;
        if (!_executor.isBusy) {
          _currentStep = 0;
          _currentTaskGoal = null;
          _phase =
              _voice.isSpeaking.value ? JarvisPhase.speaking : JarvisPhase.idle;
          notifyListeners();
          if (_shouldListenContinuously) {
            startListening();
          }
        }
      } else {
        notifyListeners();
      }
    });

    if (isAlwaysOn) {
      ensureAlwaysOnRunning();
    }
  }

  void _wakeUp() {
    _isAwake = true;
    _keepAwake();
  }

  void _keepAwake() {
    _awakeTimer?.cancel();
    _awakeTimer = Timer(const Duration(seconds: 15), () {
      if (_phase != JarvisPhase.executing) {
        _isAwake = false;
        _statusMessage = _shouldListenContinuously
            ? 'STANDBY // CHECK WAKE SETTINGS'
            : 'READY // TAP TO TALK';
        notifyListeners();
      }
    });
  }

  void _standDown() {
    _speechSilenceTimer?.cancel();
    _proactiveConfirmationTimer?.cancel();
    _followUpSilenceTimer?.cancel();
    _isInFollowUp = false;
    _pendingProactiveSuggestion = null;
    _isAwake = false;
    _wakeWordsDue = false;
    _awakeTimer?.cancel();
    _lastUserSpeech = '';
    _statusMessage = _shouldListenContinuously
        ? 'STANDBY // CHECK WAKE SETTINGS'
        : 'READY // TAP TO TALK';
    _phase = JarvisPhase.idle;
    notifyListeners();
  }

  /// One foreground adapter for the same lookup operation as the wake card.
  /// The adapter owns only progress, acknowledgment and speaking the result.
  Future<void> _presentLookUp(JarvisIntent intent, String said, {
    bool shortcut = false,
  }) async {
    final type = intent.type;
    final news = type == JarvisIntentType.news;
    final weather = type == JarvisIntentType.weather;
    final commute = type == JarvisIntentType.commute;
    final query = intent.toolArg ?? said;
    final stops = _stopsSaid;
    final personality = PersonalityService.instance;
    final ack = commute ? '' : news ? personality.getNewsAck(intent.toolArg)
        : weather ? personality.getWeatherAck(intent.toolArg ?? '')
        : personality.getWebSearchAck(query);
    final work = commute ? (shortcut ? 'LOOKING UP YOUR DRIVE' : 'COMPUTING // COMMUTE & TRAFFIC TELEMETRY')
        : news ? 'GATHERING NEWS HEADLINES'
        : weather ? 'METEOROLOGICAL TELEMETRY' : 'SEARCHING LIVE WEB RECORDS';
    final done = commute ? 'COMMUTE REPORT' : news ? 'NEWS TELEMETRY BROADCAST'
        : weather ? 'METEOROLOGICAL REPORT COMPLETE' : 'WEB INTELLIGENCE RETRIEVED';
    _phase = ack.isEmpty ? JarvisPhase.thinking : JarvisPhase.speaking;
    _statusMessage = work;
    if (ack.isNotEmpty) _lastJarvisSpeech = ack;
    notifyListeners();
    final spoke = ack.isEmpty ? Future<void>.value() : _voice.speak(ack);
    final place = !shortcut && type == JarvisIntentType.webSearch
        ? await HaleyPlaceHours.instance.answer(query,
            homeTown: HaleyMemory.instance.homeTown(),
            locate: HaleyPlaceHours.phoneFix,
            metric: HaleyMemory.instance.preferredUnits() == 'metric')
        : null;
    if (stops != _stopsSaid) {
      await spoke;
      return;
    }
    final response = place == null ? HaleyLookUp.answer(intent, said,
        history: commute ? const [] : _dialogHistory,
        onEvidence: shortcut && !commute ? () {
          if (stops != _stopsSaid) return;
          _phase = JarvisPhase.thinking;
          _statusMessage = news ? 'SYNTHESIZING INTELLIGENCE BRIEFING' : 'SYNTHESIZING WEB INTELLIGENCE';
          notifyListeners();
        } : null) : Future<String>.value(place);
    await spoke;
    final reply = await response;
    if (stops != _stopsSaid) return;
    _lastJarvisSpeech = reply;
    _phase = JarvisPhase.speaking;
    _statusMessage = place == null ? done : 'NEAREST PLACE // LISTED HOURS';
    notifyListeners();
    await _voice.speak(reply);
  }

  /// Arms, disarms or reports Sentry. Null: the words were not exactly one of those.
  Future<void> _sentryTurn(SentryAsk? ask) async {
    final sentry = SentryService.instance;
    String? say;
    switch (ask) {
      case SentryAsk.arm:
        _statusMessage = 'SENTRY PROTOCOL // ARMING WATCHDOG';
        notifyListeners();
        if (!await sentry.armSentry()) say = 'I could not arm Sentry. It is not watching the phone.';
      case SentryAsk.disarm:
        _statusMessage = 'SENTRY PROTOCOL // DISARMING';
        notifyListeners();
        if (!await sentry.disarmSentry()) say = 'I could not confirm that Sentry is off. Check it in settings.';
      case SentryAsk.status:
        say = sentry.isArmed ? 'Sentry is armed.' : 'Sentry is off.';
      case null:
        say = 'I left Sentry as it is. Say "arm sentry mode" or "disarm sentry mode" to change it.';
    }
    if (say == null) return;
    _lastJarvisSpeech = say;
    _phase = JarvisPhase.speaking;
    notifyListeners();
    await _voice.speak(say);
  }

  /// Engages immediate hands-free follow-up continuous listening after speaking.
  /// Allows the user to ask follow-up questions or give consecutive commands
  /// without repeating the wake word.
  Future<void> _startFollowUpListening({bool localWake = false, Duration window = const Duration(milliseconds: 7500)}) async {
    // A typed-route reply during Haley's offline conversation keeps that conversation.
    localWake = localWake || _localWake;
    final asked = HaleyQuestions.instance;
    if (asked.hasItself) return; // always allowed: answered at once, not waited for
    if (asked.takeNote() case final note?) await (localWake ? _speakOnWake(note) : _voice.speak(note));
    _followUpSilenceTimer?.cancel();
    _speechSilenceTimer?.cancel();

    _wakeUp();
    _isInFollowUp = true;
    _phase = JarvisPhase.listening;
    _statusMessage = 'LISTENING // ASK A FOLLOW-UP OR COMMAND';
    notifyListeners();

    if (!localWake) await startListening(manual: true);

    // 7.5 second conversational window before standing down
    _followUpSilenceTimer = Timer(window, () {
      if (localWake) { unawaited(_stopWake()); } else { _onFollowUpTimeout(); }
    });
  }

  void _onFollowUpTimeout() {
    _followUpSilenceTimer?.cancel();
    _isInFollowUp = false;
    _standDown();
    if (!_shouldListenContinuously) {
      stopListening();
    }
  }

  /// Ensures the Google Assistant style continuous listener is running.
  void ensureAlwaysOnRunning() {
    if (!SettingsService.instance.jarvisAlwaysOn) return;
    startListening();
  }

  /// Stops Always-On supervision.
  void stopAlwaysOn() {
    _standDown();
    stopListening();
  }

  /// Extracts the wake word command from speech with robust normalization.
  /// Supports J.A.R.V.I.S., phonetic variants, and Google Assistant wake phrases.
  /// Handles punctuation (commas like "Hey, Jarvis"), accents, and alternate STT hypotheses.
  /// Returns:
  /// - '' (empty string) if only wake word / greeting was spoken (to wake up and start listening)
  /// - the extracted user command if wake word + command was spoken
  /// - null if no wake word was spoken
  static String? extractWakeCommand(String speech) {
    final raw = speech.trim();
    if (raw.isEmpty) return null;

    // 1. Normalize acronyms, punctuation, and multiple spaces
    var normalized = raw
        .replaceAll(
          RegExp(r'j\s*\.?\s*a\s*\.?\s*r\s*\.?\s*v\s*\.?\s*i\s*\.?\s*s\.?', caseSensitive: false),
          'jarvis',
        )
        .replaceAll(RegExp(r'[,;:!?]+'), ' ')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();

    if (normalized.isEmpty) return null;

    // 2. Comprehensive Wake Phrase Pattern
    // Matches:
    // - (hey | hello | hi | ok | okay | yo | listen | wake up | dear) + [optional space] + (jarvis | javis | jervis | jarves | jarvice | travis | service | davis | davies | harvest | jarvi | google)
    // - standalone (jarvis | javis | jervis | jarves | jarvice | charvis | garvis | jarvi)
    // - (wake up jarvis | jarvis wake up | jarvis please)
    final wakePattern = RegExp(
      r'\b(?:(?:hey|hello|hi|okay|ok|yo|listen|wake\s+up|dear)\s+(?:jarvis|javis|jervis|jarves|jarvice|charvis|garvis|gervis|travis|service|davis|davies|harvest|jarvi|google)|(?:jarvis|javis|jervis|jarves|jarvice|charvis|garvis|jarvi)\s+(?:wake\s+up|please|online)|(?:jarvis|javis|jervis|jarves|jarvice|charvis|garvis|jarvi)|(?:hey|okay|ok|hello|hi)\s+google)\b',
      caseSensitive: false,
    );

    final match = wakePattern.firstMatch(normalized);
    if (match == null) return null;

    // Command after wake word: e.g. "Hey Jarvis, what time is it" -> "what time is it"
    final after = normalized
        .substring(match.end)
        .replaceAll(RegExp(r'^[,\s!?\-:;]+'), '')
        .trim();

    // Command before wake word: e.g. "What time is it, Jarvis" -> "What time is it"
    final before = normalized
        .substring(0, match.start)
        .replaceAll(RegExp(r'[,\s!?\-:;]+$'), '')
        .trim();

    if (after.isNotEmpty) {
      final cleanAfter = after.replaceFirst(
        RegExp(r'^(?:wake\s+up|please|online)\s*', caseSensitive: false),
        '',
      ).trim();
      return cleanAfter.isNotEmpty ? cleanAfter : '';
    }

    if (before.isNotEmpty) {
      final lowerBefore = before.toLowerCase();
      // If "before" was just a greeting prefix (e.g. "Hey" from "Hey, Jarvis"), return empty string so it wakes up
      if (lowerBefore == 'hey' ||
          lowerBefore == 'hello' ||
          lowerBefore == 'hi' ||
          lowerBefore == 'ok' ||
          lowerBefore == 'okay' ||
          lowerBefore == 'yo' ||
          lowerBefore == 'wake up') {
        return '';
      }
      return before;
    }

    // Only wake word was spoken: e.g. "Hey Jarvis" or "Jarvis"
    return '';
  }

  String? _extractWakeCommand(String speech) => extractWakeCommand(speech);

  /// Displays a modal dialog safely using the global navigation key.
  void _showModalSafely(Widget dialog) {
    try {
      final nav = PrivateAgentApp.navigatorKey.currentState;
      if (nav != null && nav.context.mounted) {
        showDialog(
          context: nav.context,
          barrierColor: const Color(0xB3000000),
          builder: (_) => dialog,
        );
      }
    } catch (e) {
      debugPrint('[JarvisService] Modal launch error (${e.runtimeType})');
    }
  }

  /// Called when user navigates into JARVIS mode.
  void onEnterJarvisMode() {
    _isInJarvisMode = true;
    _standDown();
    startListening();
    _statusMessage = 'STANDBY // CHECK WAKE SETTINGS';
    notifyListeners();
  }

  /// Called when user leaves JARVIS mode to prevent background audio captures.
  void onExitJarvisMode() {
    _isInJarvisMode = false;
    _manualStartEpoch++;
    if (_localWake) unawaited(_stopWake());
    // Always-On mode listens continuously across the app like Google Assistant
    if (!isAlwaysOn) {
      _standDown();
      if (_phase == JarvisPhase.listening) {
        stopListening();
      }
    }
  }

  /// Toggles Always-On Hands-Free continuous listening mode.
  Future<void> toggleAlwaysOn() async {
    final current = SettingsService.instance.jarvisAlwaysOn;
    final next = !current;
    await SettingsService.instance.setJarvisAlwaysOn(next);
    notifyListeners();

    if (next) {
      _wakeUp();
      ensureAlwaysOnRunning();
      const msg =
          'Listening is enabled. Check Wake settings for the active phrase.';
      _lastJarvisSpeech = msg;
      _statusMessage = 'STANDBY // CHECK WAKE SETTINGS';
      notifyListeners();
      await _voice.speak(msg);
    } else {
      stopAlwaysOn();
      const msg = 'Always-On listening standby.';
      _lastJarvisSpeech = msg;
      _statusMessage = 'READY // TAP TO TALK';
      notifyListeners();
      await _voice.speak(msg);
    }
  }

  /// Session guard to ensure rich executive greeting is spoken once per session upon launch
  bool _hasGreetedThisSession = false;

  /// The day's greeting gives way to the owner: a request or an open conversation ends it, and it
  /// never starts over one. It used to talk over the request her app was opened with, and its end
  /// stood her down in the middle of it (Dec 13).
  bool _greeting = false;
  void _endGreeting() {
    if (!_greeting) return;
    _greeting = false;
    unawaited(_voice.stopSpeaking());
    if (_turnBusy) _phase = JarvisPhase.idle;
  }

  /// Initial vocal greeting when user enters JARVIS mode.
  /// Dynamically synthesizes date, time, calendar meetings (e.g. Jack), and pending to-dos.
  Future<void> speakGreeting({bool force = false}) async {
    if (!force && _hasGreetedThisSession) return;
    _hasGreetedThisSession = true;
    if (_localWake || _startingWake || _turnBusy) return;
    final settings = SettingsService.instance;
    if (!force && !(settings.jarvisAutoSpeakEnabled && settings.proactiveGreeting)) return;
    if (!force && !await settings.claimAutomaticGreeting(DateTime.now())) return;
    if (_localWake || _startingWake || _turnBusy) return;

    _greeting = true;
    onEnterJarvisMode();
    _wakeUp();
    _phase = JarvisPhase.thinking;
    _statusMessage = 'SYNTHESIZING EXECUTIVE BRIEFING';
    notifyListeners();

    final greeting = await PersonalityService.instance.generateExecutiveGreeting();
    if (!_greeting) return;
    _lastJarvisSpeech = greeting;
    _phase = JarvisPhase.speaking;
    _statusMessage = 'EXECUTIVE BRIEFING // READY';
    notifyListeners();
    await _voice.speak(greeting);
    if (!_greeting) return;
    _greeting = false;
    _standDown();
  }

  /// Autonomously speaks a proactive question and opens a hands-free confirmation listening window.
  Future<void> proactivelySpeakAndAwaitConfirmation(
    ProactiveSuggestion suggestion, {
    bool Function()? stillActive,
    VoidCallback? onDispatch,
  }) async {
    final stopped = _stopsSaid;
    bool active() => !HaleyExperience.locked && stopped == _stopsSaid && (stillActive?.call() ?? true);
    if (_phase == JarvisPhase.executing || !active()) return;

    _proactiveConfirmationTimer?.cancel();
    _pendingProactiveSuggestion = null;
    _lastJarvisSpeech = _privately(suggestion.spokenPrompt);
    _statusMessage = 'PROACTIVE ALERT // ${suggestion.title.toUpperCase()}';
    _phase = JarvisPhase.speaking;
    notifyListeners();

    if (!active()) {
      if (_phase == JarvisPhase.speaking) _standDown();
      return;
    }
    onDispatch?.call(); // an audio attempt, not proof the owner heard it
    await _voice.speak(suggestion.spokenPrompt, privateAccount: true);

    if (active() && SettingsService.instance.proactiveVoiceConfirmationEnabled) {
      _pendingProactiveSuggestion = suggestion;
      _wakeUp();
      _phase = JarvisPhase.listening;
      _statusMessage = 'AWAITING RESPONSE // SAY "YES" OR "NO"';
      notifyListeners();

      await startListening(manual: true);
      if (!active()) {
        if (identical(_pendingProactiveSuggestion, suggestion)) _pendingProactiveSuggestion = null;
        return;
      }

      // 8-second confirmation window before gracefully standing down
      _proactiveConfirmationTimer?.cancel();
      _proactiveConfirmationTimer = Timer(const Duration(seconds: 8), () {
        if (_pendingProactiveSuggestion != null) {
          debugPrint('[JarvisService] Proactive confirmation timed out with no response');
          _pendingProactiveSuggestion = null;
          _standDown();
        }
      });
    } else {
      _pendingProactiveSuggestion = null;
      if (_shouldListenContinuously) {
        _standDown();
      } else {
        _phase = JarvisPhase.idle;
        _statusMessage = 'READY // TAP TO TALK';
        notifyListeners();
      }
    }
  }

  /// Cancels any active proactive confirmation window and returns to standby.
  void dismissProactiveConfirmation() {
    _proactiveConfirmationTimer?.cancel();
    _pendingProactiveSuggestion = null;
    if (_phase == JarvisPhase.listening) {
      _standDown();
    }
  }

  /// Checks if spoken response is an affirmative confirmation.
  static bool isAffirmativeResponse(String input) => HaleyReply.isYes(input,
      verbs: const {'please', 'turn it on', 'turn on', 'engage', 'activate', 'proceed', 'affirmative', 'why not', 'lets do it'});

  /// Checks if spoken response is a negative dismissal.
  static bool isNegativeResponse(String input) => HaleyReply.isNo(input);

  /// Toggles speech recognition manually via the UI.
  Future<void> toggleListening() async {
    // Do not start the legacy Android recognizer on packaged builds.
    if (_localWake) {
      await _stopWake();
      return;
    }
    if (!_transportKnown || _startingWake) return;
    if (_packagedWake) {
      final manualEpoch = _manualStartEpoch;
      // A tap while she is listening or answering always ends that conversation, whoever
      // started it (owner, Dec 6: after the wake word the tap did nothing and only saying
      // "stop listening" worked). The wake word itself stays on.
      final busyBefore = _phase != JarvisPhase.idle;
      final started = await _beginPackagedConversation('startManual');
      if (!started && !_localWake && manualEpoch == _manualStartEpoch) {
        if (busyBefore) {
          _localEpoch++;
          _cancelWakeAudio();
          try {
            await _voicePort.invokeMethod('stop');
          } on PlatformException {
            // Nothing was running natively.
          } on MissingPluginException {
            // Optional Android feature.
          }
          _phase = JarvisPhase.idle;
          _statusMessage = 'STANDBY // SAY THE WAKE WORD OR TAP';
        } else {
          _statusMessage = 'Local microphone unavailable. Check Voice readiness.';
        }
        notifyListeners();
      }
      return;
    }

    if (_phase == JarvisPhase.listening) {
      await stopListening();
      if (_shouldListenContinuously) {
        _standDown();
        await startListening();
      }
    } else {
      _wakeUp();
      await startListening(manual: true);
    }
  }

  /// Begins recording voice input.
  Future<bool> startListening({bool manual = false}) async {
    if (_startingWake || _localWake || !_transportKnown || _packagedWake) return false;
    await _voice.stopSpeaking();

    if (manual) {
      _wakeUp();
    }

    // Google Home / Google Assistant Architecture:
    // Only set phase to listening if awake or manual tap.
    // In passive standby background waiting for wake-word, stay in idle so UI is calm and does NOT flicker!
    if (_isAwake || !_shouldListenContinuously) {
      _phase = JarvisPhase.listening;
      _statusMessage = 'LISTENING // AUDIO RECEPTORS ACTIVE';
    } else {
      _phase = JarvisPhase.idle;
      _statusMessage = 'STANDBY // CHECK WAKE SETTINGS';
    }
    notifyListeners();

    final started = await _voice.startListening(
      continuous: _shouldListenContinuously,
      manual: manual,
      onResult: (words, isFinal, candidates) {
        _lastUserSpeech = words;
        debugPrint('[JarvisService] Speech received (isFinal: $isFinal, isAwake: $_isAwake)');

        // Immediate wake detection on partial speech stream
        if (_shouldListenContinuously && !_isAwake) {
          String? wakeCmd = _extractWakeCommand(words);
          if (wakeCmd == null) {
            for (final cand in candidates) {
              final cCmd = _extractWakeCommand(cand);
              if (cCmd != null) {
                wakeCmd = cCmd;
                break;
              }
            }
          }
          if (wakeCmd != null) {
            _wakeUp();
            onWakeWordTriggered?.call(null);
            HapticFeedback.mediumImpact();

            // Set visual listening state immediately, but NEVER cut off the user!
            // Let the user finish speaking their full command until silence / isFinal.
            _phase = JarvisPhase.listening;
            _statusMessage = 'LISTENING // AUDIO RECEPTORS ACTIVE';
            notifyListeners();
          }
        } else if (_isAwake) {
          notifyListeners();
        }

        // Voice Activity / Silence Debounce Timer:
        // When awake or wake-word is present, whenever user stops speaking (silence for ~950ms),
        // automatically trigger command processing so the user never gets stuck waiting on Android's silence detector!
        final hasWake = _extractWakeCommand(words) != null ||
            candidates.any((c) => _extractWakeCommand(c) != null);
        if (_isAwake || hasWake) {
          _speechSilenceTimer?.cancel();
          _speechSilenceTimer = Timer(const Duration(milliseconds: 950), () {
            final trimmed = _lastUserSpeech.trim();
            if (trimmed.isNotEmpty) {
              debugPrint('[JarvisService] Silence debounce timer fired');
              unawaited(_handleSpeechResult(trimmed, candidates));
            }
          });
        }

        if (isFinal) {
          _speechSilenceTimer?.cancel();
          final trimmed = words.trim();
          if (trimmed.isNotEmpty) {
            unawaited(_handleSpeechResult(trimmed, candidates));
          } else {
            _phase = _executor.isBusy ? JarvisPhase.executing : JarvisPhase.idle;
            _statusMessage = _shouldListenContinuously
                ? (_isAwake
                    ? 'LISTENING // AUDIO RECEPTORS ACTIVE'
                    : 'STANDBY // CHECK WAKE SETTINGS')
                : 'READY // TAP TO TALK';
            notifyListeners();
          }
        }
      },
    );

    if (!started) {
      _phase = _executor.isBusy ? JarvisPhase.executing : JarvisPhase.idle;
      _statusMessage = 'MICROPHONE UNAVAILABLE';
      notifyListeners();
    }
    return started;
  }

  /// What was said in her open conversation while she was still working on the last request.
  (String, DateTime)? _held;
  static const _heldFor = Duration(seconds: 30);

  /// Words said while she worked are done next, never dropped (phone, Dec 13: after her app opened
  /// with a request in hand, everything said until that one ended was thrown away unseen).
  Future<void> _takeHeld() async {
    while (_held != null && _localWake && !_startingWake && !_turnBusy) {
      final (words, at) = _held!;
      _held = null;
      if (DateTime.now().difference(at) > _heldFor) return;
      // Said before she asked: never the answer to a question that came after it.
      if (HaleyQuestions.instance.current != null || isAffirmativeResponse(words.trim().toLowerCase()) || _lastJarvisSpeech.trim().endsWith('?') || _lastJarvisSpeech.toLowerCase().contains('say yes')) return;
      await _handleSpeechResult(words, null, true);
    }
  }

  bool get _turnBusy => _phase == JarvisPhase.thinking || _phase == JarvisPhase.executing || _phase == JarvisPhase.speaking;

  /// Handles incoming speech results, applying wake-word filtering in continuous mode.
  static final _privateDebugSpeech = RegExp(
    r'\b(?:remember|forget|keep in mind|my name is|call me|my favou?rite|i prefer'
    r'|texts?|sms|e[- ]?mails?|whats ?app|inbox|contacts?|messages?|dial|call|phone number'
    r'|take a note|make a note|new note|my notes|my list|to[ -]?do|my calendar)\b',
    caseSensitive: false,
  );
  Future<void> _handleSpeechResult(String speech, [List<String>? candidates, bool localWake = false]) async {
    _speechSilenceTimer?.cancel();

    if (_localWake != localWake || _startingWake) return;

    // Guard against duplicate execution while already busy
    if (_turnBusy) {
      // Not while she speaks: that could be her own voice. Being called by name ends her reply first.
      if (!localWake || _phase == JarvisPhase.speaking || speech.trim().isEmpty) return;
      // "Stop" is for what she is doing now, not for when it is done.
      final plain = HaleyHeard.normalize(speech).replaceFirst(RegExp(r'^(?:(?:hey|ok|okay) )?(?:haley|hailey|hayley) '), '');
      if (isStopListening(plain) || HaleyListeningOrder.interruptsTask(plain)) {
        _held = null;
        _stopsSaid++;
        HaleySkillPhone.stop();
        HaleyMessageRoute.stop();
        await abortTask();
        return;
      }
      _held = (speech, DateTime.now());
      return;
    }
    _held = null; // newer words: what was held before them is not done after them

    final trimmed = speech.trim();
    if (trimmed.isEmpty) return;

    _followUpSilenceTimer?.cancel();
    _isInFollowUp = false;

    _lastUserSpeech = '';
    // Preserve a debug recognition phase without logging any recognized words.
    // Private and pending confirmation paths still omit this extra event.
    if (kDebugMode && localWake &&
        _wakeMemory?.awaitingAnswer != true && typedMemoryReadBack == null &&
        !HaleyMessageRoute.waiting &&
        OwnerMemory.commandOf(trimmed) == MemoryCommand.none &&
        !HaleyAccountRoute.instance.touches(HaleyHeard.normalize(trimmed)) &&
        !_privateDebugSpeech.hasMatch(trimmed)) {
      debugPrint('[JarvisService] Recognized speech');
    }

    // Proactive conversational confirmation check:
    // If Jarvis just asked a proactive question (e.g. "It's night time. Should I turn on the night mode?"),
    // interpret the user's natural answer ("yes", "sure", "no", "later") immediately without requiring a wake word.
    if (!localWake && _pendingProactiveSuggestion != null) {
      final suggestion = _pendingProactiveSuggestion!;
      _pendingProactiveSuggestion = null;
      _proactiveConfirmationTimer?.cancel();

      final answer = trimmed.toLowerCase();
      final isAffirmative = isAffirmativeResponse(answer);
      final isNegative = isNegativeResponse(answer);

      debugPrint('[JarvisService] Proactive response classified (yes: $isAffirmative, no: $isNegative)');

      if (isAffirmative) {
        _wakeUp();
        _phase = JarvisPhase.thinking;
        _statusMessage = 'CONFIRMED // ENGAGING ${suggestion.title.toUpperCase()}';
        notifyListeners();

        const ack = 'Right away. Executing now.';
        _lastJarvisSpeech = ack;
        _phase = JarvisPhase.speaking;
        notifyListeners();
        await _voice.speak(ack);

        await processCommand(
          suggestion.actionGoal,
          origin: JarvisTurnOrigin.proactive,
        );
        return;
      } else if (isNegative) {
        _phase = JarvisPhase.speaking;
        _statusMessage = 'DISMISSED // STANDING DOWN';
        const ack = 'Understood. Standing by.';
        _lastJarvisSpeech = ack;
        notifyListeners();
        await _voice.speak(ack);
        _standDown();
        return;
      }
    }

    // 1. If continuous listening is NOT active (user explicitly pressed talk button in Agent/Chat mode):
    if (!localWake && !_shouldListenContinuously) {
      _wakeUp();
      await processCommand(trimmed, source: AskSource.ownerVoice);
      return;
    }

    // 2. Continuous listening is active (Jarvis HUD or Always-On): Check for wake word across speech and candidates
    final configuredPhrase = HermesEvolutionService.instance.wakePhrase;
    final phrasePattern = configuredPhrase.split(' ').map(RegExp.escape).join(r'\s+');
    final localGreeting = localWake
        ? RegExp(
            '^$phrasePattern' r'(?=$|[\s,.:!?-])[\s,.:!?-]*',
            caseSensitive: false,
          ).firstMatch(trimmed)
        : null;
    var wakeCommand = localWake
        ? (localGreeting == null ? null : trimmed.substring(localGreeting.end).trim())
        : _extractWakeCommand(trimmed);
    if (wakeCommand == null && candidates != null) {
      for (final cand in candidates) {
        final cCmd = _extractWakeCommand(cand);
        if (cCmd != null) {
          wakeCommand = cCmd;
          break;
        }
      }
    }

    if (wakeCommand != null) {
      _wakeUp();
      _wakeWordsDue = wakeCommand.isEmpty;
      onWakeWordTriggered?.call(wakeCommand);
      HapticFeedback.mediumImpact();

      if (wakeCommand.isEmpty) {
        // User said ONLY "Hey Jarvis" or "Jarvis" -> Stay in LISTENING state waiting for command
        _wakeUp();
        _phase = JarvisPhase.listening;
        _statusMessage = 'LISTENING // AUDIO RECEPTORS ACTIVE';
        notifyListeners();
        return;
      } else {
        // User said "Hey Jarvis [command]" e.g. "Hey Jarvis, what are today to new headlines"
        await processCommand(wakeCommand, localWake: localWake,
            origin: localWake ? JarvisTurnOrigin.ownerVoice : JarvisTurnOrigin.unknown, source: AskSource.ownerVoice);
        return;
      }
    }

    // 3. Already awake, or her own conversation is open and shows that it listens: what is said is
    // for her without her name, however long ago it opened. It closes by itself when nothing is said
    // (phone, Dec 13: from 15 seconds after her app opened she heard every word and ignored it).
    if (_isAwake || localWake) {
      if (_wakeWordsDue) {
        _wakeWordsDue = false;
        onWakeWordTriggered?.call(trimmed);
      }
      await processCommand(trimmed, localWake: localWake,
          origin: localWake ? JarvisTurnOrigin.ownerVoice : JarvisTurnOrigin.unknown, source: AskSource.ownerVoice);
      return;
    }

    // 4. In background standby mode, user spoke WITHOUT wake word:
    // (e.g. talking to a friend on the desk):
    // COMPLETELY IGNORE ambient chatter to never interrupt room conversation!
    debugPrint('[JarvisService] Ambient conversation ignored');
    _standDown();
  }

  /// Stops voice input.
  Future<void> stopListening() async {
    if (_localWake) { await _stopWake(); return; }
    _followUpSilenceTimer?.cancel();
    _isInFollowUp = false;
    _speechSilenceTimer?.cancel();
    await _voice.stopListening();
    if (_phase == JarvisPhase.listening) {
      _phase = _executor.isBusy ? JarvisPhase.executing : JarvisPhase.idle;
      _statusMessage = _shouldListenContinuously
          ? 'STANDBY // CHECK WAKE SETTINGS'
          : 'READY // TAP TO TALK';
      notifyListeners();
    }
  }

  /// Aborts any running task immediately.
  Future<void> abortTask() async {
    if (_localWake) { _executor.cancel(); await _stopWake(); return; }
    _standDown();
    if (_executor.isBusy) {
      _executor.cancel();
      _phase = JarvisPhase.speaking;
      _statusMessage = 'PROTOCOL ABORTED // STANDING DOWN';
      const speech = 'Aborting task immediately.';
      _lastJarvisSpeech = speech;
      notifyListeners();
      await _voice.speak(speech);
    } else {
      await _voice.stopSpeaking();
      _phase = JarvisPhase.idle;
      _statusMessage = _shouldListenContinuously
          ? 'STANDBY // CHECK WAKE SETTINGS'
          : 'READY // TAP TO TALK';
      notifyListeners();
    }
  }

  bool _isTimeRequest(String lower) => JarvisIntent.clockAsked(lower);

  HaleyHeadlessTurn? _typedJobs;

  /// What Haley was making when she was closed (HaleyHeadlessTurn.resumeCutOff), from her own screen.
  Future<void> resumeCutOff() => (_typedJobs ??= HaleyHeadlessTurn(announce: _typedJobNews))
      .resumeCutOff(track: (request, job) => unawaited(HaleySingleRun.track(request, job, push: (_) {})));

  /// Starts a picture, sound or song on the one shared job queue and returns what to say now,
  /// or null when the words ask for none of these. Typed and spoken requests in Haley's own
  /// screen both come here, as on the wake panel (#1077 item 2): one job record, and the run
  /// follows that job (its step, or a run of its own), so the HaleyRuns card rule applies.
  Future<String?> _startLongJob(String trimmed) async {
    final jobs = _typedJobs ??= HaleyHeadlessTurn(announce: _typedJobNews);
    final started = await jobs.startLongJob(trimmed);
    final spoken = started?['spoken'];
    if (spoken is! String) return null;
    final job = jobs.lastJob;
    if (started!['working'] == true && job != null) {
      if (_inStep) {
        _stepJob = job;
      } else {
        unawaited(HaleySingleRun.track(trimmed, job, push: (_) {}));
      }
    }
    return spoken;
  }

  /// A spoken picture, sound or song: on the shared queue, then she says so and listens on.
  /// True when the words asked for one (the job goes on even if the conversation ended).
  Future<bool> _spokenLongJob(String trimmed, int epoch) async {
    final started = await _startLongJob(trimmed);
    if (started == null) return false;
    if (!_localWake || epoch != _localEpoch) return true;
    _lastJarvisSpeech = started;
    _phase = JarvisPhase.speaking;
    notifyListeners();
    final speech = await _localSpeech.speak(started);
    if (!await _finishLocalSpeech(speech, epoch)) {
      return true;
    }
    await _startFollowUpListening(localWake: true);
    return true;
  }

  /// Haley was opened by a tap on a "result is ready" notification: open that result.
  Future<void> openTappedResult() async {
    Map<Object?, Object?>? news;
    try {
      news = await _voicePort.invokeMethod<Map<Object?, Object?>>('takeTapped');
    } on Object {
      return;
    }
    if (news != null) openResult(news.cast<String, Object?>());
  }

  /// Opens one made thing (a picture or a sound) from what identifies it.
  void openResult(Map<String, Object?> news) {
    final nav = PrivateAgentApp.navigatorKey.currentState;
    if (nav == null || !nav.mounted) return;
    final id = news['id'], version = news['version'];
    if (news['kind'] == 'studio' && id is String) {
      unawaited(haleyStudio.openEditor(id));
    } else if (news['kind'] == 'code' && id is String) {
      unawaited(_openCodeResult(nav, id, news['action'], version));
    } else if (news['kind'] == 'office' && id is String && news['action'] == 'adopt') {
      unawaited(_adoptOffice(nav, id));
    } else if (news['kind'] == 'document' && id is String) {
      unawaited(_openDocumentResult(nav, id, news['action']));
    } else if (news['kind'] == 'picture') {
      unawaited(wakeImages.run(const ShowLatestGeneratedImage()));
    } else if (news['kind'] == 'audio' && id is String && news['action'] == 'edit') {
      unawaited(() async {
        if (!await haleyStudio.openGenerated(id, version is String ? version : null) && nav.mounted) {
          ScaffoldMessenger.maybeOf(nav.context)?.showSnackBar(const SnackBar(content: Text('That audio version is no longer available.')));
        }
      }());
    } else if (news['kind'] == 'audio' && id is String) {
      unawaited(nav.push<void>(MaterialPageRoute<void>(
        builder: (_) => HaleyGeneratedAudioScreen(initialId: id, initialVersion: version is String ? version : null,
          reviewSound: HaleyPhoneSounds.reviewKind(news['action'], version),
        ),
      )));
    }
  }

  Future<void> _openCodeResult(NavigatorState nav, String id, Object? action, Object? version) async {
    void notice(String message) {
      if (nav.mounted) {
        ScaffoldMessenger.maybeOf(nav.context)?.showSnackBar(SnackBar(content: Text(message)));
      }
    }
    try {
      final code = await haleyCodeReady();
      if (!nav.mounted) return;
      if (version != null && version != haleyCodeResultLocation(code.ws)) {
        notice('This project is in a different coding workspace. Nothing was opened.');
        return;
      }
      if (!await code.openResult(id, livePage: action == 'preview')) {
        notice(code.keptTypingRefused
            ? "Your typing in the code view isn't saved yet, or another file is opening, so I opened nothing. Tap Save, then try again."
            : 'This coding project is no longer available.');
        return;
      }
      if (!nav.mounted) return;
      if (action == 'details') {
        final files = await code.ws.files();
        if (!nav.mounted) return;
        await showDialog<void>(context: nav.context, builder: (context) => AlertDialog(
          title: Text(id),
          content: Text('Code project · ${files.length} files'),
          actions: [TextButton(onPressed: () => Navigator.of(context).pop(), child: const Text('Close'))],
        ));
      } else if (action == 'share') {
        final file = code.ws.fileAt('index.html');
        if (file == null || await FileSystemEntity.type(file.path, followLinks: false) != FileSystemEntityType.file) {
          notice('This project has no main page to share.');
          return;
        }
        if (!nav.mounted) return;
        await SharePlus.instance.share(ShareParams(files: [XFile(file.path, mimeType: 'text/html')]));
      }
    } on Object {
      notice('Haley could not open that coding result.');
    }
  }

  /// The live Office card's "full screen": the screen takes up that exact open session (its
  /// unsaved edits, page and owner's hold) and never opens the file again. Leaving the screen
  /// leaves the document open for the card.
  Future<void> _adoptOffice(NavigatorState nav, String id) async {
    final session = int.tryParse(id);
    final ws = HaleyDocumentWorkspace.instance;
    if (session == null || session <= 0 || !await ws.adoptOffice(session)) {
      if (nav.mounted) {
        // Kept for unsaved work in Haley's screen: say that, not "no longer open".
        ScaffoldMessenger.maybeOf(nav.context)?.showSnackBar(SnackBar(content: Text(ws.unsavedWork
            ? ws.status
            : 'That document is no longer open. Ask me to open it again.')));
      }
      return;
    }
    if (nav.mounted) await HaleyDocumentScreen.present(nav, ws);
  }

  /// A document Haley saved (the Home document card): open that exact file in the document
  /// screen, or show its details. A file that is gone or ambiguous is said, never guessed.
  Future<void> _openDocumentResult(NavigatorState nav, String id, Object? action) async {
    void notice(String message) {
      if (nav.mounted) {
        ScaffoldMessenger.maybeOf(nav.context)?.showSnackBar(SnackBar(content: Text(message)));
      }
    }
    try {
      final result = HaleyDocumentResult();
      if (action == 'details') {
        final d = await result.details(id);
        if (!nav.mounted) return;
        await showDialog<void>(context: nav.context, builder: (context) => AlertDialog(
          title: Text(d.title),
          content: Text(d.body),
          actions: [TextButton(onPressed: () => Navigator.of(context).pop(), child: const Text('Close'))],
        ));
        return;
      }
      final opened = await result.open(id);
      if (!nav.mounted) return;
      if (opened is DocFailed || opened is DocHandoff) {
        notice(opened.spoken);
        return;
      }
      await HaleyDocumentScreen.present(nav, HaleyDocumentWorkspace.instance);
    } on Object {
      notice('Haley could not open that document.');
    }
  }

  /// A typed long job finished: say so on Haley's screen.
  void _typedJobNews(Map<String, Object?> news) {
    var spoken = news['spoken'];
    if (spoken is! String || spoken.isEmpty) return;
    // On Haley's own screen the finished thing opens in its own place (the picture as a card
    // over the screen, the sound or song in its review screen); "tap to" is for the card
    // outside the app, which cannot open them.
    final nav = PrivateAgentApp.navigatorKey.currentState;
    final inFront = nav != null && nav.mounted && WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;
    final id = news['id'], version = news['version'];
    if (inFront && news['kind'] == 'picture') {
      unawaited(wakeImages.run(const ShowLatestGeneratedImage()));
      spoken = spoken.replaceFirst(' Tap to see it.', ' Here it is.');
    } else if (inFront && news['kind'] == 'audio' && id is String) {
      unawaited(nav.push<void>(MaterialPageRoute<void>(
        builder: (_) => HaleyGeneratedAudioScreen(initialId: id, initialVersion: version is String ? version : null),
      )));
      spoken = spoken.replaceFirst(' Tap to listen.', ' Opening it for you.');
    }
    _lastJarvisSpeech = spoken;
    notifyListeners();
    unawaited(_voice.speak(spoken));
  }

  /// Processes a command through JARVIS intelligence.
  ///
  /// Public entrypoints always FIFO-queue (lazy body). Independent typed/voice/
  /// proactive submissions never bypass the queue. [origin] must be [JarvisTurnOrigin.ownerTyped] for home typed.
  /// "Open budget.xlsx", spoken or typed: the exact name in the folder Haley was given, then
  /// the editor. Null when the turn was replaced meanwhile ([current] turned false).
  Future<String?> _openNamedDocument(String name, {required bool Function() current}) async {
    final nav = PrivateAgentApp.navigatorKey.currentState;
    bool visible() => nav != null && nav.mounted && WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;
    if (!visible()) return 'Unlock the phone and bring Haley forward to open that document.';
    final workspace = HaleyDocumentWorkspace.instance;
    final outcome = await workspace.openExactFromVoice(name);
    if (!current()) return null;
    // Not in her Haley folder: the same exact name anywhere she may read opens through her file tools
    // (owner, Dec 19: full voice control of files), never a guess at a similar name.
    if (outcome is DocFailed && outcome.missingNamedFile && current()) {
      final ask = FileRequest.parse('open $name');
      if (ask != null && ask.op == 'open' && ask.named) {
        // Exact name only: a lone similar file is never opened in its place.
        final exact = FileRequest('openPicker', ask.path, named: true, exactName: true);
        final shared = await answerSharedFile(exact, withoutScreen: false,
            stillActive: () => current() && visible());
        return current() ? shared.spoken : null;
      }
    }
    if (outcome is DocDone && visible()) {
      if (!await _presentOfficeEditor(workspace)) {
        return current() ? 'The document opened, but the editor is not visible. Bring Haley to the foreground.' : null;
      }
      if (!current()) return null;
    }
    return outcome.spoken;
  }

  Future<bool> _presentOfficeEditor(HaleyDocumentWorkspace workspace) async {
    final navigator = PrivateAgentApp.navigatorKey.currentState;
    if (navigator == null || !navigator.mounted ||
        WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed) {
      return false;
    }
    return HaleyDocumentScreen.present(navigator, workspace);
  }

  /// The long job (picture, sound, song) the running step started; its news ends the step.
  HaleyLongJob? _stepJob;
  bool _inStep = false;
  final _stepGate = HaleyRunTurns();

  /// Runs one owner request as an ordered run of steps (the queue card's record). Each
  /// step is an ordinary turn with its ordinary route, checks and approvals; the next one
  /// starts only when this one has truly ended, and a cancelled run starts nothing more.
  Future<void> _runSteps(String said, List<String> steps, {
    required bool localWake,
    required JarvisTurnOrigin origin,
    required TypedMemoryReadBack? cardAtSubmission,
    required Object? growthAtSubmission,
  }) async {
    final runs = HaleyRuns.instance;
    final run = runs.begin(said, steps, expected: runs.expected(steps));
    final several = steps.length > 1;
    final ask = HaleyAsk.current!;
    // One step's turn at a time, so each step reads its own reply and its own long job.
    Future<(String, HaleyLongJob?)?> turn(RunStep step, String words) {
      return _stepGate.enter(run, step, () async {
        _stepJob = null;
        _inStep = true;
        // What an earlier task that is over ended on is not this request's question.
        if (!_executor.isBusy) _executor.ownerPrompt = null;
        try {
          await ask.step(words).take(() => runZoned(
              () => HaleyUndo.asOne(() => _submitCommand(words, localWake: localWake, origin: origin,
                  splitStep: true, cardAtSubmission: cardAtSubmission,
                  growthAtSubmission: growthAtSubmission)),
              zoneValues: {#haleyScreenSeveralSteps: several}));
          return (_lastJarvisSpeech.trim(), _stepJob);
        } finally {
          _inStep = false;
          _stepJob = null;
        }
      }, stop: () async {
        _executor.cancel();
        HaleySkillPhone.stop();
        HaleyMessageRoute.stop();
      });
    }

    Future<void> work(RunStep step) async {
      if (several && (step.text == HaleyMultiRequest.privateMemoryStep ||
          step.text == HaleyPhotoSearch.privateQueueLabel ||
          step.text == FileRequest.privateQueueLabel ||
          step.text == HaleyScreenOnly.privateQueueLabel ||
          step.text == HaleySensorRecord.privateStepsQueueLabel ||
          step.text == HaleySensorRecord.privateCalendarQueueLabel ||
          step.text == openDocumentFindQueueLabel)) {
        step
          ..state = RunState.failed
          ..note = switch (step.text) {
            HaleyPhotoSearch.privateQueueLabel => HaleyPhotoSearch.privateQueueNote,
            FileRequest.privateQueueLabel => FileRequest.privateQueueNote,
            HaleyScreenOnly.privateQueueLabel => HaleyScreenOnly.privateQueueNote,
            HaleySensorRecord.privateStepsQueueLabel => HaleySensorRecord.privateStepsQueueNote,
            HaleySensorRecord.privateCalendarQueueLabel => HaleySensorRecord.privateCalendarQueueNote,
            openDocumentFindQueueLabel => openDocumentFindQueueNote,
            _ => HaleyMultiRequest.privateMemoryNote,
          }
          ..endedAt = DateTime.now();
        run.touch();
        return;
      }
      var words = step.text;
      int said() => _voice.saidMs + NativeTrackedSpeech.saidMs;
      final saidBefore = said();
      while (true) {
        final turnClock = Stopwatch()..start();
        // Spoken to after the wake phrase and nothing said back within two seconds: a ready
        // line tells the owner they were heard; the answer follows when it is done.
        Timer? heardTimer;
        final speech = _localSpeech;
        if (localWake) {
          heardTimer = Timer(const Duration(seconds: 2), () {
            if (step.state == RunState.running && _localWake && NativeTrackedSpeech.active == 0 && said() == saidBefore) {
              unawaited(speech.acknowledge(const ['One moment.', 'On it.', 'Working on it.'][_heardLine++ % 3]));
            }
          });
        }
        (String, HaleyLongJob?)? outcome;
        try {
          outcome = await turn(step, words);
        } catch (_) {
          step
            ..state = RunState.failed
            ..note = 'I could not verify that this step finished.'
            ..endedAt = DateTime.now();
          run.touch();
          return;
        } finally {
          heardTimer?.cancel();
        }
        if (outcome == null) return;
        var (reply, job) = outcome;
        // One line per step for the diagnostics file: how long it took and how much of that was speech.
        unawaited(_voicePort
            .invokeMethod('diag', 'turn ms=${turnClock.elapsedMilliseconds} saidMs=${said() - saidBefore} steps=${run.steps.length} card=${run.shown}')
            .catchError((Object _) => null));
        Map<String, Object?>? news;
        if (job != null) {
          // Made in the background: the step stays Running until the result really exists. The
          // card follows the HaleyRuns rule (30 s, several steps, overlap), as on the wake panel.
          step.note = '';
          news = await job.follow(run, step);
          if (news['cancelled'] == true) break; // taken out of the line: its row already says so
          reply = '${news['spoken'] ?? ''}'.trim();
        }
        // A question to the owner pauses the run on this step, with quick answers on the card.
        final asked = job != null
            ? null
            : (several || _executor.ownerPrompt != null || reply.contains('Do you confirm') ? stepQuestion(reply) : null);
        if (asked != null && !run.cancelled) {
          final answer = await runs.ask(run, step, reply, asked);
          if (answer == null || run.cancelled || step.state.over) break; // cancelled while waiting
          step
            ..state = RunState.queued
            ..choices = const []
            ..paused = Completer<void>();
          run.touch();
          words = answer;
          continue;
        }
        step
          ..note = reply
          ..endedAt = DateTime.now();
        if (news != null) {
          step.state = news['kind'] is String
              ? RunState.done
              : (news['stopped'] == true ? RunState.cancelled : RunState.failed);
          if (news['kind'] is String) step.result = {'kind': news['kind'], 'id': news['id'], 'version': news['version'], if (news['job'] != null) 'job': news['job']};
        } else {
          final ended = stepOutcome(reply);
          step.state = (run.cancelled || step.stopAsked) && ended != RunState.done ? RunState.cancelled : ended;
        }
        break;
      }
      if (step.state == RunState.done && step.startedAt != null && step.endedAt != null) {
        // The time the work took, without the time spent saying the answer.
        final took = step.endedAt!.difference(step.startedAt!) - Duration(milliseconds: said() - saidBefore);
        runs.learned(step.text, took.isNegative ? Duration.zero : took);
      }
      run.touch();
    }

    // In order; a step that stops to ask the owner something waits by itself while the
    // steps after it carry on (a step that needs an earlier one is already part of it).
    final open = <Future<void>>[];
    for (final step in run.steps) {
      if (step.state != RunState.queued) continue; // cancelled on the card meanwhile
      final doing = work(step);
      open.add(doing);
      await Future.any([doing, step.paused.future]);
    }
    await Future.wait(open);
    if (several) {
      // The reply line holds every step's answer, in order, not only the last one's.
      final all = [for (final s in run.steps) if (s.note.trim().isNotEmpty) s.note.trim()];
      if (all.length > 1) {
        _lastJarvisSpeech = all.join('\n');
        notifyListeners();
      }
    }
    if (several && run.shown) {
      final summary = run.doneCount == run.steps.length ? 'All ${run.steps.length} steps are done.' : 'Finished: ${run.count}.';
      _statusMessage = summary.toUpperCase();
      notifyListeners();
    }
  }

  /// Debug-only parity observer. No request text is collected.
  @visibleForTesting
  static void Function(String block)? parityBlockForTest;

  Future<void> _presentForegroundReport(ForegroundReport report, String said) async {
    _phase = JarvisPhase.thinking;
    _statusMessage = report.starting;
    notifyListeners();
    final answer = await report.answerer.answer(said);
    if (answer == null) return;
    _lastJarvisSpeech = answer.spoken;
    _phase = JarvisPhase.speaking;
    _statusMessage = report.finished;
    notifyListeners();
    await _voice.speak(answer.spoken);
    await _startFollowUpListening();
    assert(_parityBlock('shared:foreground-report:${report.name}'));
  }

  static bool _parityBlock(String block) {
    parityBlockForTest?.call(block);
    return true;
  }

  Future<void> processCommand(
    String command, {
    bool localWake = false,
    JarvisTurnOrigin origin = JarvisTurnOrigin.unknown,
    bool splitStep = false,
    AskSurface surface = AskSurface.screen,
    AskSource? source,
    HaleyAsk? again,
    AskStage stage = AskStage.rules,
    String? telegramChatId,
    void Function(String reason)? onRefused,
  }) {
    final ask = again?.step(command) ??
        HaleyAsk(command, surface: surface, source: source ?? HaleyAsk.sourceOf(origin));
    HaleyFilesAccess.trace('processCommand stage=${stage.name} origin=${origin.name}');
    final words = command.trim();
    if (words.isEmpty) return Future.value();
    _endGreeting();
    final detached = ask.source == AskSource.ownerTap || ask.source == AskSource.ownerRemote;
    if (detached) {
      final waiting = HaleyQuestions.instance.current;
      final choices = HaleyQuestions.choices;
      final queueChoices = [
        for (final run in HaleyRuns.instance.runs)
          if (!run.peer && run.waiting != null) ...run.waiting!.choices,
      ];
      final queueWaits = HaleyRuns.instance.runs.any((run) => !run.peer && run.waiting != null);
      final sameChoice = [...choices, ...queueChoices].any((c) => HaleyReply.plain(c) == HaleyReply.plain(words));
      final yesOrNo = HaleyReply.read(words, verbs: waiting?.verbs ?? const {}) != null;
      final ordinal = (choices.isNotEmpty || queueChoices.isNotEmpty) &&
          RegExp(r'^(?:the )?(?:first|second|third|fourth|fifth|last)(?: one)?$').hasMatch(HaleyReply.plain(words));
      // Reject before take(): counting this as a new turn can expire a live choice.
      final refused = (waiting != null || queueWaits || choices.isNotEmpty) && (yesOrNo || sameChoice || ordinal) ||
          stage == AskStage.planner && HaleyDocumentTools.instance.hasPendingReply;
      if (refused) {
        const reason = 'Haley is waiting for an answer on the phone.';
        if (onRefused != null) {
          onRefused(reason);
        } else if (ask.source == AskSource.ownerTap) {
          _statusMessage = 'WAITING FOR YOU';
          notifyListeners();
        }
        return Future.value();
      }
      if (ask.source == AskSource.ownerTap && stage == AskStage.rules) {
        if (waiting?.free == true) HaleyQuestions.instance.clear();
        if (HaleyNameMatch.instance.waiting) HaleyNameMatch.instance.clear();
      }
    }
    return ask.take(() => _taken(command, localWake: localWake, origin: origin, splitStep: splitStep,
        stage: stage, telegramChatId: telegramChatId, detached: detached));
  }

  Future<void> _taken(String command, {required bool localWake, required JarvisTurnOrigin origin,
      required bool splitStep, required AskStage stage, required bool detached, String? telegramChatId}) async {
    final words = command.trim();
    final ask = HaleyAsk.current;
    final why = splitStep || !HaleyVoiceId.spokenAsk(ask, spoken: localWake) ? null
        : await HaleyVoiceId.instance.stops(ask!, HaleyHeadlessTurn.private, spoken: localWake);
    if (why != null) {
      _lastJarvisSpeech = why;
      _phase = JarvisPhase.speaking;
      notifyListeners();
      await _voice.speak(why);
      _phase = JarvisPhase.idle;
      notifyListeners();
      return;
    }
    HaleyFilesAccess.trace('turn stage=${stage?.name} origin=${origin.name} wake=$localWake');
    if (origin.isOwnerInput && !splitStep && !detached) {
      HaleyQuestions.instance.dropOnUnrelated(words);
    }
    if (stage == AskStage.rules && localWake && origin == JarvisTurnOrigin.ownerVoice &&
        !splitStep && !detached && ask?.parent == null && ask?.locked != true &&
        !HaleyExperience.locked && HaleyUnclearVoice.matches(words)) {
      const reply = HaleyUnclearVoice.reply;
      final epoch = _stopsSaid;
      _lastUserSpeech = '';
      _lastJarvisSpeech = reply;
      _phase = JarvisPhase.speaking;
      notifyListeners();
      if (_localWake) {
        await _speakClockOnWake(reply);
      } else {
        await _voice.speak(reply);
      }
      if (epoch == _stopsSaid) {
        _phase = JarvisPhase.idle;
        notifyListeners();
      }
      return;
    }
    if (HaleyAccountRoute.privateCredentialReply(words) case final reply?) {
      final epoch = _stopsSaid;
      _lastUserSpeech = '';
      if (ask != null && ask.parent == null && !detached && origin.isOwnerInput) {
        await HaleyOpenTurn.endPrivate(by: HaleyOpenTurn.screen, asked: ask.at);
      }
      if (epoch != _stopsSaid) return;
      _lastJarvisSpeech = _privately(reply);
      _phase = JarvisPhase.idle;
      notifyListeners();
      if (!detached && origin.isOwnerInput && !HaleyExperience.locked && ask?.locked != true) {
        await _voice.speak(reply, privateAccount: true);
      }
      return;
    }
    if (HaleyDictation.ownsLiteral(command)) {
      final epoch = _stopsSaid;
      final result = await HaleyDictation.insertLiteral(command, withoutScreen: false);
      if (epoch != _stopsSaid) return;
      if (ask != null && ask.parent == null && origin.isOwnerInput) {
        await HaleyOpenTurn.endPrivate(by: HaleyOpenTurn.screen, asked: ask.at);
      }
      if (epoch != _stopsSaid) return;
      _lastUserSpeech = '';
      _lastJarvisSpeech = _privately(result.spoken);
      _phase = JarvisPhase.speaking;
      notifyListeners();
      if (localWake && _localWake) {
        await _speakClockOnWake(result.spoken);
      } else {
        await _voice.speak(result.spoken);
      }
      if (epoch == _stopsSaid) {
        _phase = JarvisPhase.idle;
        notifyListeners();
      }
      return;
    }
    final chartDraftTo = matchChartEmailDraft(words);
    if (chartDraftTo != null) {
      final epoch = _stopsSaid;
      final session = HaleyDocumentTools.sessionGeneration;
      final allowed = !detached && origin.isOwnerInput && ask != null &&
          ask.parent == null && const {AskSource.ownerTyped, AskSource.ownerVoice}.contains(ask.source) &&
          Zone.current[HaleyDocumentTools.turnKey] == null;
      bool current() => !HaleyExperience.locked && ask?.locked != true &&
          epoch == _stopsSaid && session == HaleyDocumentTools.sessionGeneration;
      final reply = allowed && current()
          ? (await HaleyDocumentWorkspace.instance.reviewDraft(chartDraftTo,
              chartAttachment: true, stillActive: current)).spoken
          : 'Ask me directly on the unlocked phone to review the chart draft.';
      if (epoch != _stopsSaid || session != HaleyDocumentTools.sessionGeneration) return;
      _lastUserSpeech = '';
      _lastJarvisSpeech = _privately(current() ? reply : 'Unlock your phone to review a chart draft.');
      _phase = JarvisPhase.speaking;
      notifyListeners();
      if (current() && !detached) await _voice.speak(reply, privateAccount: true);
      if (epoch == _stopsSaid) {
        _phase = JarvisPhase.idle;
        notifyListeners();
      }
      return;
    }
    final asksCameraPreview = HaleyLiveCamera.previewDescriptionWords(words);
    final asksMacroList = HaleyHeadlessTurn.macroListWords(words);
    final asksWorkflowList = HaleySavedWorkflowInventory.wants(words);
    final phoneSpeed = HaleyFactFallback.asksSpeed(words);
    final fileSize = HaleyCaptures.wantsFileSize(words);
    final localIp = HaleyFactFallback.asksLocalIp(words);
    final directPrivateRead = asksCameraPreview || asksMacroList ||
        (!localWake && (asksWorkflowList || phoneSpeed || fileSize || localIp));
    if (directPrivateRead && !splitStep && !detached && origin.isOwnerInput &&
        ask != null && ask.parent == null &&
        const {AskSource.ownerVoice, AskSource.ownerTyped}.contains(ask.source) &&
        Zone.current[HaleyDocumentTools.turnKey] == null) {
      // Match the wake card: retire only the older public follow-up, before
      // slow reads begin. This marker has no private words or answer.
      final epoch = _stopsSaid;
      await HaleyOpenTurn.endPrivate(by: HaleyOpenTurn.screen, asked: ask.at);
      if (epoch != _stopsSaid) return;
    }
    if (asksCameraPreview) {
      final epoch = _stopsSaid;
      final authorized = !detached && origin.isOwnerInput && ask != null &&
          ask.parent == null && const {AskSource.ownerVoice, AskSource.ownerTyped}.contains(ask.source) &&
          Zone.current[HaleyDocumentTools.turnKey] == null;
      bool current() => ask?.locked != true && !HaleyExperience.locked && epoch == _stopsSaid;
      final reply = authorized ? await haleyLiveCamera.describePreview(
          active: current, onlineReview: reviewOnlinePhoto)
          : 'Ask about the camera preview directly on the phone.';
      if (epoch != _stopsSaid) return;
      _lastUserSpeech = '';
      _lastJarvisSpeech = _privately(current() ? reply : 'Unlock your phone to describe the camera preview.');
      _phase = JarvisPhase.speaking;
      notifyListeners();
      if (current() && !detached) await _voice.speak(reply, privateAccount: true);
      if (epoch == _stopsSaid) {
        _phase = JarvisPhase.idle;
        notifyListeners();
      }
      return;
    }
    if (asksMacroList) {
      final epoch = _stopsSaid;
      final authorized = !detached && origin.isOwnerInput && ask != null &&
          ask.parent == null && const {AskSource.ownerVoice, AskSource.ownerTyped}.contains(ask.source) &&
          Zone.current[HaleyDocumentTools.turnKey] == null;
      bool current() => ask?.locked != true && !HaleyExperience.locked && epoch == _stopsSaid;
      final reply = authorized
          ? await HaleyHeadlessTurn.macroTitles(active: current)
          : 'Ask for saved macros directly on the phone.';
      if (epoch != _stopsSaid) return;
      _lastUserSpeech = '';
      _lastJarvisSpeech = _privately(current() ? reply : 'Unlock your phone to list saved macros.');
      _phase = JarvisPhase.speaking;
      notifyListeners();
      if (current() && !detached) await _voice.speak(reply, privateAccount: true);
      if (epoch == _stopsSaid) {
        _phase = JarvisPhase.idle;
        notifyListeners();
      }
      return;
    }
    // This asks about the saved shelf, not the things made by a workflow.
    if (!localWake && !detached && origin.isOwnerInput &&
        Zone.current[HaleyDocumentTools.turnKey] == null &&
        asksWorkflowList) {
      final epoch = _stopsSaid;
      bool current() => !HaleyExperience.locked && epoch == _stopsSaid;
      final reply = await HaleySavedWorkflowInventory.answer(active: current);
      if (epoch != _stopsSaid) return;
      _lastUserSpeech = '';
      _lastJarvisSpeech = _privately(current() ? reply : 'Unlock your phone to list saved workflows.');
      _phase = JarvisPhase.speaking;
      notifyListeners();
      if (current()) await _voice.speak(reply, privateAccount: true);
      if (epoch == _stopsSaid) {
        _phase = JarvisPhase.idle;
        notifyListeners();
      }
      return;
    }
    // Keep direct answers about this device private even in Chat mode.
    if (!localWake && !detached && origin.isOwnerInput &&
        Zone.current[HaleyDocumentTools.turnKey] == null &&
        (fileSize || phoneSpeed || localIp)) {
      final epoch = _stopsSaid;
      bool current() => !HaleyExperience.locked && epoch == _stopsSaid;
      final reply = fileSize ? (await HaleyCaptures.instance.fileSize(stillActive: current)).spoken
          : phoneSpeed ? await HaleyFactFallback.speedReply(allowed: current)
          : await HaleyFactFallback.localIpReply(words,
              () => const MethodChannel('com.local.haley/device_facts').invokeMethod<String>('answer', words),
              allowed: current);
      if (epoch != _stopsSaid) return;
      _lastUserSpeech = '';
      _lastJarvisSpeech = _privately(current() ? reply : 'Unlock your phone to check that.');
      _phase = JarvisPhase.speaking;
      notifyListeners();
      if (current()) await _voice.speak(reply, privateAccount: true);
      if (epoch == _stopsSaid) {
        _phase = JarvisPhase.idle;
        notifyListeners();
      }
      return;
    }
    unawaited(HaleyMemory.instance.beginOwnerTurn(ask));
    // A question about what she was told ("what is my dog name") is answered from her memory
    // first, at this one door for every typed turn (phone, Dec 15: a typed memory question went
    // through an earlier step to the model with no memory, which guessed the owner's name).
    if (!localWake && stage != AskStage.planner && origin.isOwnerInput &&
        OwnerMemory.commandOf(words) == MemoryCommand.read) {
      if (HaleyExperience.locked) return;
      final known = await HaleyMemory.instance.answerQuestion(words);
      // A lock during the read is a stop, not permission to send the question to Chat.
      if (HaleyExperience.locked) return;
      HaleyFilesAccess.trace('memory first known=${known != null}');
      if (known != null) {
        _lastJarvisSpeech = known;
        if (stage == AskStage.talk) _executor.addExchange(words, known);
        _phase = JarvisPhase.speaking;
        notifyListeners();
        await _voice.speak(known, privateAccount: true);
        _phase = JarvisPhase.idle;
        notifyListeners();
        return;
      }
    }
    if (stage == AskStage.talk) {
      // Chat mode is still Haley: what she remembers goes with the question, and the turn is kept.
      if (origin.isOwnerInput) await _recall(words);
      await _executor.sendChatMessage(words);
      if (origin.isOwnerInput) {
        final said = _executor.lastChatReply;
        if (said != null) unawaited(HaleyMemory.instance.afterTurn(words, said).catchError((Object _) => null));
      }
      return;
    }
    if (stage == AskStage.planner) {
      final stop = const {'stop', 'cancel', 'abort', 'stop it', 'cancel that', 'never mind'}.contains(words.toLowerCase());
      if (stop && _executor.isBusy && !detached && origin.isOwnerInput) {
        _executor.cancel();
        return;
      }
      // The existing explicit Agent/Telegram mode calls the same executor as before.
      // A remote submission cannot answer a local question or override its device gates.
      await _doGoal(words, '', telegramChatId: telegramChatId, announce: false);
      return;
    }
    final card = origin == JarvisTurnOrigin.ownerTyped ? typedMemoryReadBack : null;
    final growth = origin.isOwnerInput ? HaleyPersonalityGrowth.instance.approvalAtSubmission : null;
    // Everything this request changes goes back with one "undo".
    return HaleyUndo.asOne(() => _submitCommand(command, localWake: localWake, origin: origin, splitStep: splitStep,
        cardAtSubmission: card, growthAtSubmission: growth));
  }

  /// Times the owner said stop: a request whose model was still thinking then does nothing more.
  int _stopsSaid = 0;
  int _studioEditEpoch = 0;

  Future<void> _submitCommand(
    String command, {
    required bool localWake,
    required JarvisTurnOrigin origin,
    required bool splitStep,
    required TypedMemoryReadBack? cardAtSubmission,
    required Object? growthAtSubmission,
    bool mixedPart = false,
    bool lastPart = false,
  }) async {
    final account = HaleyAccountRoute.instance;
    if (origin.isOwnerInput || localWake) _studioEditEpoch++;
    final raw = command.trim();
    if (raw.toLowerCase().startsWith(StudioVoice.editHandoffPrefix) &&
        (origin.isOwnerInput || localWake) && !splitStep && !mixedPart) {
      final epoch = _studioEditEpoch, stopped = _stopsSaid, wake = _localEpoch;
      final voice = StudioVoice.wakeEditVoiceForTest ?? StudioVoice.instance;
      final answer = await voice.applyWakeEdit(
        raw.substring(StudioVoice.editHandoffPrefix.length),
        active: () => epoch == _studioEditEpoch && stopped == _stopsSaid &&
            !HaleyExperience.locked && (!localWake || _localWake && wake == _localEpoch),
      );
      if (answer != null && epoch == _studioEditEpoch) {
        if (localWake && _localWake) {
          await _speakClockOnWake(answer);
        } else {
          _lastJarvisSpeech = answer;
          _phase = JarvisPhase.speaking;
          notifyListeners();
          await _voice.speak(answer);
          _phase = JarvisPhase.idle;
          notifyListeners();
        }
      }
      return;
    }
    if (!localWake && !mixedPart && !splitStep && origin == JarvisTurnOrigin.ownerTyped &&
        cardAtSubmission != null &&
        (OwnerMemory.isConfirmation(raw) || _typedMemoryNo(raw))) {
      // A response to this visible review must never reach a queued run,
      // the model, or an unrelated question even if this card has expired.
      await _answerTypedReadBack(cardAtSubmission, raw);
      return;
    }
    if (HaleySensorFall.response(command) != null && !splitStep && !mixedPart && origin.isOwnerInput) {
      if (await HaleySensorFall.handle(command) case final answer?) {
        await _voice.speak(answer);
        return;
      }
    }
    if (HaleyQuestions.instance.current != null && (origin.isOwnerInput || localWake)) command = await HaleyQuestions.instance.heard(command);
    final normalized = command.trim().toLowerCase();
    final owned = origin != JarvisTurnOrigin.proactive && origin != JarvisTurnOrigin.external;
    final parts = owned && !mixedPart && !splitStep ? HaleyMultiRequest.split(command) : null;
    // An account request mixed with others: each account part is answered by its own route, so its
    // content stays out of the run's record, and the rest is an ordinary request. A part that ends
    // in a question for the owner comes last, so a yes can only mean that one.
    if (parts != null && parts.any(account.wants) && !account.whole(command)) {
      Future<void> part(String words, {bool last = false}) => _submitCommand(words, localWake: localWake, origin: origin,
          splitStep: false, cardAtSubmission: cardAtSubmission, growthAtSubmission: growthAtSubmission, mixedPart: true, lastPart: last);
      final ask = HaleyAsk.current!;
      final mine = parts.where(account.wants).toList();
      final rest = [for (final p in parts) if (!mine.contains(p)) p];
      account.clearContext();
      final asking = mine.where(account.asksFirst).toList();
      final plain = [for (final p in mine) if (!asking.contains(p)) p];
      for (final (i, p) in plain.indexed) {
        await ask.step(p).take(() => part(p, last: rest.isEmpty && asking.isEmpty && i == plain.length - 1));
      }
      if (rest.isNotEmpty) await ask.step(rest.join('; ')).take(() => part(rest.join('; ')));
      for (final p in asking) {
        if (account.waiting) {
          await _voice.speak('Answer that one first, then ask me again for the other.');
          break;
        }
        await ask.step(p).take(() => part(p, last: true));
      }
      return;
    }
    if (origin != JarvisTurnOrigin.proactive && origin != JarvisTurnOrigin.external && account.wants(command)) {
      final stopped = _stopsSaid;
      final generation = HaleyDocumentTools.sessionGeneration;
      bool active() => stopped == _stopsSaid &&
          generation == HaleyDocumentTools.sessionGeneration && (!localWake || _localWake);
      var answer = await HaleyQuestions.answeringItself(
          () => answerSharedAccount(command, withoutScreen: false, active: active));
      if (answer != null && active() && !HaleyExperience.locked && HaleyQuestions.instance.takeItself()) {
        final settled = await answerSharedAccount('yes', withoutScreen: false, active: active);
        if (settled != null) {
          answer = HaleyTurnResult(active() && !HaleyExperience.locked
              ? '${answer.spoken} ${settled.spoken}'.trim() : settled.spoken,
              result: {...?answer.result, ...?settled.result});
        }
      }
      final note = answer == null ? null : HaleyQuestions.instance.takeNote();
      if (answer != null && note != null) answer = HaleyTurnResult('${answer.spoken} $note', result: answer.result);
      if (answer != null) {
        await HaleyOpenTurn.endPrivate(by: HaleyOpenTurn.screen, asked: HaleyAsk.current?.at);
        if (!active() || HaleyExperience.locked) return;
        if (!mixedPart) _lastJarvisSpeech = '';
        _lastUserSpeech = '';
        _statusMessage = 'CONNECTED ACCOUNTS';
        _phase = JarvisPhase.speaking;
        notifyListeners();
        if (localWake && _localWake && (!mixedPart || lastPart)) {
          // As after any answer, she listens for what comes next ("yes", "next email").
          await _speakClockOnWake(answer.spoken);
          return;
        }
        await _voice.speak(answer.spoken, privateAccount: true);
        _phase = JarvisPhase.idle;
        notifyListeners();
        return;
      }
    } else if ((origin.isOwnerInput || localWake) && !splitStep && !mixedPart) {
      account.clearContext();
    }
    // Any new words from the owner end a media wait in progress ("open Audible and play"
    // followed by "stop"): nothing is started after that.
    if (origin != JarvisTurnOrigin.proactive) HaleyMediaControl.cancelPending();
    final endsConversation = isStopListening(normalized);
    if (endsConversation || HaleyListeningOrder.interruptsTask(normalized)) {
      _stopsSaid++;
      HaleySkillPhone.stop();
      HaleyMessageRoute.stop();
    }
    if (localWake && _localWake && endsConversation) {
      _executor.cancel();
      // Every way of ending the talk is answered at once with a ready line, then she lets go.
      // The wake phrase keeps working.
      final bye = RegExp(r'\b(?:goodnight|good night)\b').hasMatch(normalized)
          ? 'Good night.'
          : RegExp(r'\b(?:goodbye|good bye|bye)\b').hasMatch(normalized) ? 'Goodbye.' : 'Okay.';
      _lastJarvisSpeech = bye;
      notifyListeners();
      return _speakOnWake(bye).then((_) => _stopExplicitly(owner: true),
          onError: (Object _) => _stopExplicitly(owner: true));
    }
    // A typed or tapped "stop" must not wait in line behind the task it is meant to stop.
    if (!localWake && _executor.isBusy &&
        HaleyListeningOrder.interruptsTask(normalized)) {
      _executor.cancel();
      _lastJarvisSpeech = 'Stopping.';
      notifyListeners();
      return Future.value();
    }
    if (isStartListening(normalized)) {
      return _startWakeListening();
    }
    // The same words as the wake panel (HaleyAssistantSessionService TYPE_INSTEAD, STOP_LISTENING).
    if (typeInstead.hasMatch(normalized)) {
      onTypeHere?.call();
      _lastJarvisSpeech = 'Go ahead and type it.';
      notifyListeners();
      return Future.value();
    }
    if (endsConversation && _stopListeningWords.hasMatch(normalized)) {
      _lastJarvisSpeech = 'Okay. I only listen for my name now.';
      notifyListeners();
      return _stopExplicitly(owner: origin.isOwnerInput);
    }
    // Several requests in one breath: each step becomes its own turn, queued in
    // order with the same origin, so each takes its normal route (and the planner
    // when nothing else owns it). Proactive goals stay whole.
    if (!splitStep && origin != JarvisTurnOrigin.proactive) {
      final runs = HaleyRuns.instance;
      runs.stopActive ??= () {
        _executor.cancel();
        HaleySkillPhone.stop();
        HaleyMessageRoute.stop();
      };
      // Queue buttons answer the run they are on via HaleyRuns.tap, not the global ask.
      runs.saying ??= () => _voice.saying || NativeTrackedSpeech.active > 0;
      runs.saidMs ??= () => _voice.saidMs + NativeTrackedSpeech.saidMs;
      // A step is waiting for the owner: these words are the answer to it, and the run
      // carries them on (the card's buttons arrive here too).
      final source = HaleyAsk.current?.source;
      if (source != AskSource.ownerTap && source != AskSource.ownerRemote &&
          runs.answerFromOwner(command.trim(), origin)) return Future.value();
      // Words about the run itself: "what's left", "cancel the rest", "skip step two".
      final about = origin.isOwnerInput ? runs.voice(command.trim()) : null;
      if (about != null) {
        _lastUserSpeech = command.trim();
        _lastJarvisSpeech = about;
        notifyListeners();
        return _voice.speak(about);
      }
      // The clock never waits in line (owner, Dec 8: "what time is it" sat behind a slow turn,
      // got the queue card, then said nothing). It is answered at once, in front of any work.
      if (_isTimeRequest(command.trim().toLowerCase())) {
        final now = HaleyLocalClock.reply(command, JarvisToolsService.instance.clockFor);
        _lastUserSpeech = command.trim();
        _lastJarvisSpeech = now;
        notifyListeners();
        return localWake && _localWake ? _speakClockOnWake(now) : _voice.speak(now);
      }
      // Every request is a run of one or more steps. The queue card shows only when the
      // run takes real time (HaleyRuns.quick); a quick one leaves no card behind.
      // A taught skill is one request by its whole name, even when the name has an "and" in it.
      final parts = HaleyTaughtSkills.named(command) ||
              HaleyTaughtSkills.instance.matching(command).isNotEmpty
          ? [command.trim()]
          : HaleyMultiRequest.split(command) ?? [command.trim()];
      final steps = parts.length == 1 ? parts : [
        for (final part in parts)
          if (HaleyMultiRequest.isPrivateMemoryStep(part) || HaleyAppControl.wantsLocalMemorySearch(part))
            HaleyMultiRequest.privateMemoryStep
          else if (HaleyPhotoSearch.privateLookupWords(part))
            HaleyPhotoSearch.privateQueueLabel
          else if (FileRequest.privateLookupWords(part))
            FileRequest.privateQueueLabel
          else if (HaleyScreenOnly.wantsVisibleScreenSummary(part))
            HaleyScreenOnly.privateQueueLabel
          else if (HaleySensorRecord.privateRecordedStepsWords(part))
            HaleySensorRecord.privateStepsQueueLabel
          else if (HaleySensorRecord.privateCalendarComparisonWords(part))
            HaleySensorRecord.privateCalendarQueueLabel
          else if (matchOpenDocumentFind(part) != null)
            openDocumentFindQueueLabel
          else
            part,
      ];
      final queueTitle = (steps.contains(HaleyMultiRequest.privateMemoryStep) ||
          steps.contains(HaleyPhotoSearch.privateQueueLabel) ||
          steps.contains(FileRequest.privateQueueLabel) ||
          steps.contains(HaleyScreenOnly.privateQueueLabel) ||
          steps.contains(HaleySensorRecord.privateStepsQueueLabel) ||
          steps.contains(HaleySensorRecord.privateCalendarQueueLabel) ||
          steps.contains(openDocumentFindQueueLabel))
          ? steps.join('; ') : command.trim();
      if (steps.length > 1) {
        _statusMessage = 'STEPS // ${HaleyMultiRequest.describe(steps)}';
        notifyListeners();
      }
      Future<void> go() {
        if (parts.length == 1 && origin.isOwnerInput &&
            ((!localWake && origin == JarvisTurnOrigin.ownerTyped &&
                OwnerMemory.commandOf(parts.single) == MemoryCommand.write) ||
                haleyCircle.wants(HaleyHeard.normalize(parts.single)) ||
                HaleyAppControl.wantsLocalMemorySearch(parts.single) ||
                HaleyPhotoSearch.privateLookupWords(parts.single) ||
                FileRequest.privateLookupWords(parts.single) ||
                HaleyScreenOnly.wantsVisibleScreenSummary(parts.single) ||
                HaleySensorRecord.privateRecordedStepsWords(parts.single) ||
                HaleySensorRecord.privateCalendarComparisonWords(parts.single) ||
                matchOpenDocumentFind(parts.single) != null)) {
          // These private flows have their own review and approval. Overlap can
          // force even a one-step card into shared history, so don't create one.
          final ask = HaleyAsk.current!;
          return ask.step(parts.single).take(() => _submitCommand(
              parts.single, localWake: localWake, origin: origin, splitStep: true,
              cardAtSubmission: cardAtSubmission, growthAtSubmission: growthAtSubmission));
        }
        return _runSteps(queueTitle, steps, localWake: localWake, origin: origin,
            cardAtSubmission: cardAtSubmission, growthAtSubmission: growthAtSubmission);
      }
      // A new request while she is only talking ends the talking: it does not wait behind a whole
      // story (two and a half minutes on the phone, Dec 14). What she was saying stays on the screen.
      if (origin.isOwnerInput && !localWake && _voice.saying && HaleyQuestions.instance.current == null && typedMemoryReadBack == null) {
        return _voice.stopSpeaking().then((_) => go());
      }
      return go();
    }
    final wakeEpochAtSubmission = _localEpoch;
    final run = _processCommandTail.then((_) async {
      if (localWake && (!_localWake || wakeEpochAtSubmission != _localEpoch)) {
        return;
      }
      try {
        final body = _answered(
          command,
          localWake: localWake,
          origin: origin,
          cardAtSubmission: cardAtSubmission,
          growthAtSubmission: growthAtSubmission,
        );
        // No turn may hold the screen on "computing" for good (owner, Dec 6: "It's definitely
        // stuck in computing mode"). Every three minutes: if she is still only thinking, with
        // no task running and nothing being said or heard, the wait ends and the next request
        // can run. A turn that is visibly working is left alone.
        while (true) {
          final finished = await Future.any<bool>([
            body.then((_) => true),
            Future<bool>.delayed(const Duration(minutes: 3), () => false),
          ]);
          if (finished) {
            await _keepReply(command, origin, localWake);
            break;
          }
          if (_executor.isBusy || _phase != JarvisPhase.thinking) continue;
          unawaited(body.then((_) {}, onError: (Object _) {}));
          debugPrint('[HaleyRouter] turn timed out while thinking');
          _lastJarvisSpeech = 'That took too long, so I stopped waiting on it. Ask me again.';
          _phase = JarvisPhase.idle;
          _statusMessage = '';
          notifyListeners();
          break;
        }
      } catch (error) {
        // A failed branch must never leave Haley stuck on "thinking".
        debugPrint('[HaleyRouter] command failed (${error.runtimeType})');
        if (localWake) rethrow;
        _lastJarvisSpeech = error is AiException
            ? error.toString()
            : "Something went wrong with that, so I stopped. Nothing else was changed.";
        _phase = JarvisPhase.idle;
        _statusMessage = '';
        notifyListeners();
      }
    });
    _processCommandTail = run.catchError((_) {});
    return run;
  }

  /// What she answered, beside the request, so that the card knows it too ("say that again", and a
  /// follow-up to her question). Not what is private.
  /// The private thing she said last (a text, an email, a code): shown and said, never kept.
  String? _privateSpeech;
  String _privately(String words) => _privateSpeech = words;

  /// [lastJarvisSpeech] is private: a history only says that she read something.
  bool get lastReplyPrivate => _lastJarvisSpeech.isNotEmpty && _privateSpeech == _lastJarvisSpeech;

  Future<void> _keepReply(String command, JarvisTurnOrigin origin, bool localWake) async {
    final asked = HaleyAsk.current?.at, reply = _lastJarvisSpeech.trim();
    if (asked == null || lastReplyPrivate || reply.isEmpty || !(origin.isOwnerInput || localWake)) return;
    if (HaleyHeadlessTurn.privateWords(command) || HaleyHeadlessTurn.privateWords(_lastUserSpeech)) return;
    await HaleyOpenTurn.replied(reply, asked: asked, by: HaleyOpenTurn.screen);
  }

  /// One request, and the yes to what it asked when the owner said not to ask that again.
  Future<void> _answered(String command,
      {required bool localWake, required JarvisTurnOrigin origin, required TypedMemoryReadBack? cardAtSubmission, required Object? growthAtSubmission}) async {
    final asked = HaleyQuestions.instance;
    await HaleyQuestions.answeringItself(() => _processCommandBody(command,
        localWake: localWake, origin: origin, cardAtSubmission: cardAtSubmission, growthAtSubmission: growthAtSubmission));
    for (var i = 0; i < 2 && (origin.isOwnerInput || localWake) && asked.takeItself(); i++) {
      final readBack = _lastJarvisSpeech;
      await HaleyQuestions.answeringItself(() => _processCommandBody('yes',
          localWake: localWake, origin: origin, cardAtSubmission: null, growthAtSubmission: null));
      if (readBack.isNotEmpty && _lastJarvisSpeech != readBack) {
        final private = lastReplyPrivate || _privateSpeech == readBack;
        _lastJarvisSpeech = '$readBack $_lastJarvisSpeech';
        if (private) _privately(_lastJarvisSpeech);
        notifyListeners();
      }
    }
    if (asked.takeNote() case final note?) {
      final private = lastReplyPrivate;
      _lastJarvisSpeech = '$_lastJarvisSpeech $note'.trim();
      if (private) _privately(_lastJarvisSpeech);
      notifyListeners();
      await _voice.speak(note);
    }
  }

  Future<void> _processCommandBody(
    String command, {
    required bool localWake,
    required JarvisTurnOrigin origin,
    required TypedMemoryReadBack? cardAtSubmission,
    required Object? growthAtSubmission,
  }) async {
    _wakeUp();
    if (origin.isOwnerInput) await HaleyApprovals.instance.refresh();
    final chatBoundary = await _syncChatBoundary();

    // A spoken turn gets the commonest mishearings of command words fixed ("opened the camra");
    // typed text is taken as written.
    final spoken = localWake || origin != JarvisTurnOrigin.ownerTyped;
    var trimmed = spoken ? HaleyHeard.normalize(command) : HaleyHeard.typed(command);
    final originalRouterWords = trimmed;
    JarvisIntent? wordsIntent;
    String? classifiedWords;
    JarvisIntent localIntent() {
      if (classifiedWords != trimmed) {
        wordsIntent = JarvisIntent.fallback(trimmed);
        classifiedWords = trimmed;
      }
      return wordsIntent!;
    }
    if (trimmed.isEmpty) return;

    // Teaching a skill comes before every other route: while Haley is watching, "save macro"
    // (typed, said or tapped) ends the demonstration and nothing else may take the word
    // "save" (an open document once did). Starting one is asked for by name. The pairing
    // code for her own shell is taken here too, so no other route reads the digits.
    if (origin != JarvisTurnOrigin.proactive &&
        (HaleyHeadlessTurn.macroWants(trimmed) || HaleyShell.wantsCode(trimmed))) {
      // Null: the words ("done", "save that") were not about a demonstration, because none
      // is running. They go on to whoever else wants them.
      final reply = HaleyShell.wantsCode(trimmed)
          ? await HaleyShell.pairWith(trimmed)
          : await HaleyHeadlessTurn.macroAnswer(trimmed);
      if (reply != null) {
        _lastUserSpeech = trimmed;
        _lastJarvisSpeech = reply;
        _phase = JarvisPhase.speaking;
        notifyListeners();
        await _voice.speak(reply);
        _phase = JarvisPhase.idle;
        notifyListeners();
        return;
      }
    }

    // The words go on exactly as heard: no name snapping and no rewriting by a model first
    // (owner, Dec 7: the hearing filter changed and blocked real words).

    _lastUserSpeech = trimmed;
    _phase = JarvisPhase.thinking;
    _statusMessage = 'COMPUTING // ANALYZING COMMAND';
    notifyListeners();

    final lower = trimmed.toLowerCase();

    // Self-evolve's "Save this?": a yes saves the read-back lines, anything else drops them.
    final grew = await HaleyPersonalityGrowth.instance.answerSubmitted(trimmed, growthAtSubmission);
    if (grew != null) {
      _lastJarvisSpeech = grew;
      _phase = JarvisPhase.speaking;
      notifyListeners();
      await _voice.speak(grew);
      _phase = JarvisPhase.idle;
      notifyListeners();
      return;
    }
    // A taught skill, asked for by its name or one of its sayings, comes before every built-in
    // route: the owner taught it to mean this. It runs as taught and reports honestly; it never
    // falls through to free planning.
    if (origin != JarvisTurnOrigin.proactive &&
        (wantsSharedMacroReplay(trimmed) || !MacroRecorderService.instance.isRecording)) {
      final named = wantsSharedMacroReplay(trimmed);
      final taught = named
          ? (origin.isOwnerInput || localWake
              ? (await answerSharedMacroReplay(trimmed, withoutScreen: false))?.spoken
              : 'Ask for that macro directly in Haley.')
          : await HaleySkillPhone.answer(trimmed);
      if (taught != null) {
        _lastJarvisSpeech = taught;
        _phase = JarvisPhase.speaking;
        _statusMessage = 'TAUGHT SKILL';
        notifyListeners();
        await _voice.speak(taught);
        _phase = JarvisPhase.idle;
        notifyListeners();
        return;
      }
    }

    if (!localWake && origin.isOwnerInput) {
      final noteSearch = await NotesKnowledgeService.instance.answerSearch(
        trimmed, unlocked: () => !HaleyExperience.locked,
      );
      if (noteSearch != null) {
        _lastJarvisSpeech = noteSearch;
        _phase = JarvisPhase.speaking;
        notifyListeners();
        await _voice.speak(noteSearch);
        _phase = JarvisPhase.idle;
        notifyListeners();
        return;
      }
    }

    // "Open budget.xlsx" typed: the same exact-name opener the spoken request uses.
    if (!localWake && origin == JarvisTurnOrigin.ownerTyped) {
      final typedName = matchApprovedDocumentName(trimmed);
      if (typedName != null) {
        final opened = await _openNamedDocument(typedName, current: () => true) ?? '';
        _lastJarvisSpeech = opened;
        _phase = JarvisPhase.speaking;
        notifyListeners();
        await _voice.speak(opened);
        _phase = JarvisPhase.idle;
        notifyListeners();
        return;
      }
    }
    // Learning switches are on by default and can be turned off; see HaleyPersonalityGrowth.
    unawaited(HaleyPersonalityGrowth.instance.observe(trimmed));

    // Haley's one memory by voice: "what do you remember about me", "tidy your memory",
    // "turn off learning", "stop asking me before saving memories", and the yes to
    // "want me to remember that…?". App text and proactive turns never reach it.
    // "Give me the details", "what was the file path?", "keep going": the full text behind a
    // short spoken summary (HaleyPhrasing).
    if (origin != JarvisTurnOrigin.proactive && HaleyPhrasing.instance.wantsDetails(trimmed)) {
      final detail = await HaleyPhrasing.instance.details(trimmed);
      if (detail != null) {
        _lastJarvisSpeech = detail;
        _phase = JarvisPhase.speaking;
        notifyListeners();
        await _voice.speak(detail);
        _phase = JarvisPhase.idle;
        notifyListeners();
        return;
      }
    }

    // Haley's look: "match my phone's theme", "go back to classic", "learn my home screen".
    // An answer to Haley's own question, or a correction of the last request ("no, the grapes
    // of wrath"): the on-phone model writes the request out in full and that takes the normal
    // route. Feature-blind, so every route keeps its context across two turns.
    var triedMessage = false;
    if (origin == JarvisTurnOrigin.ownerVoice || origin == JarvisTurnOrigin.ownerTyped || localWake) {
      // Haley's own question about a text ("Did you mean Alary?", "Send it?") gets the answer
      // as said: never joined, rewritten or sent to the chat model (owner, Dec 8).
      if (await _goalAnswered(trimmed)) return;
      final source = HaleyAsk.current?.source;
      final directOwner = source != AskSource.ownerTap && source != AskSource.ownerRemote &&
          Zone.current[HaleyDocumentTools.turnKey] == null;
      final email = directOwner ? answerSharedEmail(trimmed) : null;
      if (email != null) {
        final epoch = _localEpoch, stopped = _stopsSaid;
        bool active() => !HaleyExperience.locked && stopped == _stopsSaid &&
            (!localWake || _localWake && epoch == _localEpoch);
        await _deliverMessageTurn(email, stillActive: active);
        if (localWake && active()) {
          await _startFollowUpListening(localWake: true);
        } else {
          _phase = JarvisPhase.idle;
          notifyListeners();
        }
        return;
      }
      if (directOwner && (HaleyMessageRoute.waiting || isDirectMessageTurn(trimmed))) {
        triedMessage = true;
        final texting = await answerSharedMessageTurn(trimmed);
        if (texting != null) {
          final epoch = _localEpoch;
          await _deliverMessageTurn(texting);
          if (localWake && _localWake && epoch == _localEpoch) {
            await _startFollowUpListening(localWake: true);
          } else {
            _phase = JarvisPhase.idle;
            notifyListeners();
          }
          return;
        }
      }
      // Any question of hers that waits gets its answer as said, never joined to the request before.
      final reading = HaleyQuestions.instance.current;
      bool privateTurn(String text) => HaleyHeadlessTurn.privateWords(text) ||
          (origin == JarvisTurnOrigin.ownerTyped &&
              OwnerMemory.commandOf(text) == MemoryCommand.write);
      if (!privateTurn(trimmed) &&
          !HaleyLook.instance.awaitingAnswer && !HaleyMemory.instance.awaitingAnswer &&
          (reading == null || reading.free || HaleyReply.read(trimmed, verbs: reading.verbs) == null)) {
        final said = trimmed;
        trimmed = await HaleyOpenTurn.resolve(trimmed,
            by: HaleyOpenTurn.screen,
            made: HaleyRuns.instance.lastMade,
            ownReply: lastReplyPrivate ? null : _lastJarvisSpeech,
            ask: (prompt) {
              _phase = JarvisPhase.thinking;
              notifyListeners();
              return _ai.chat(message: prompt, offlineVoice: true).timeout(const Duration(seconds: 30));
            });
        if (trimmed != said) {
          unawaited(_voicePort.invokeMethod('diag', 'continued [$said] -> [$trimmed]').catchError((Object _) => null));
        }
      }
      // Private messages and typed memory proposals stay in their own routes,
      // never in the shared turn a later model-assisted follow-up would read.
      if (privateTurn(trimmed)) {
        await HaleyOpenTurn.endPrivate(by: HaleyOpenTurn.screen, asked: HaleyAsk.current?.at);
      } else {
        await HaleyOpenTurn.write(request: trimmed, reply: '', by: HaleyOpenTurn.screen, asked: HaleyAsk.current?.at);
      }
    }
    if (origin != JarvisTurnOrigin.proactive && origin != JarvisTurnOrigin.external &&
        HaleyLook.instance.wantsVoice(trimmed)) {
      final look = await HaleyLook.instance.handleVoice(trimmed);
      if (look != null) {
        _lastJarvisSpeech = look;
        _phase = JarvisPhase.speaking;
        notifyListeners();
        await _voice.speak(look);
        if (HaleyLook.instance.awaitingAnswer) {
          await _startFollowUpListening();
        } else {
          _phase = JarvisPhase.idle;
          notifyListeners();
        }
        return;
      }
    }
    if (origin != JarvisTurnOrigin.proactive && origin != JarvisTurnOrigin.external) {
      final remembered = await HaleyMemory.instance.handleVoice(trimmed);
      if (remembered != null) {
        _lastJarvisSpeech = remembered;
        _phase = JarvisPhase.speaking;
        notifyListeners();
        await _voice.speak(remembered);
        if (HaleyMemory.instance.awaitingAnswer) {
          await _startFollowUpListening();
        } else {
          _phase = JarvisPhase.idle;
          notifyListeners();
        }
        return;
      }
    }

    // Documents, texts and email notifications, read by the same code as on the wake card. Said and
    // shown here only: never in what a model is told of the conversation.
    if (origin != JarvisTurnOrigin.proactive && origin != JarvisTurnOrigin.external) {
      final read = await HaleyHomeReads.answer(trimmed);
      if (read != null) {
        final reply = DocToolResult.noFolderNotes.contains(read)
            ? HaleyPermissionOffer.instance.offer(read)
            : read;
        _lastJarvisSpeech = _privately(reply);
        _phase = JarvisPhase.speaking;
        notifyListeners();
        await _voice.speak(reply, privateAccount: true);
        _phase = JarvisPhase.idle;
        notifyListeners();
        return;
      }
    }

    // A question about a place (any kind, any wording) goes to the place lookup. The
    // on-phone model reads the request; no list of phrasings decides it.
    if (origin != JarvisTurnOrigin.proactive &&
        origin != JarvisTurnOrigin.external &&
        matchOpenDocumentFind(trimmed) == null &&
        !HaleyOwnerActions.wants(trimmed) && HaleyPlaceHours.maybePlace(trimmed) &&
        HaleyPlaceHours.instance.followUp(trimmed) == null) {
      ({String place, String? town, String want})? asked;
      try {
        asked = HaleyPlaceHours.read(await _ai
            .chat(message: HaleyPlaceHours.question(trimmed), offlineVoice: true)
            // Long enough for the first request after a start, while the model is still loading.
            .timeout(const Duration(seconds: 60)));
      } on Object {
        asked = null;
      }
      if (asked != null) {
        Future<void> sayAndRest(String words, {Duration? window}) async {
          _lastJarvisSpeech = words;
          _phase = JarvisPhase.speaking;
          notifyListeners();
          await _voice.speak(words);
          if (origin == JarvisTurnOrigin.ownerTyped && !_localWake) {
            _phase = JarvisPhase.idle;
            notifyListeners();
          } else if (window != null) {
            await _startFollowUpListening(window: window);
          } else {
            await _startFollowUpListening();
          }
        }

        if (!SettingsService.instance.onlineAllowed) {
          _statusMessage = 'ONLINE FEATURES OFF';
          await sayAndRest(
              HaleyInternetOffer.instance.offer(trimmed,
                  lead: 'I need the internet to look up places, and online features are off, so I will not guess.'),
              window: const Duration(seconds: 20));
          return;
        }
        _statusMessage = 'LOOKING UP // ${asked.place.toUpperCase()}';
        _phase = JarvisPhase.thinking;
        notifyListeners();
        final found = await HaleyPlaceHours.instance.answerFor(asked,
            homeTown: HaleyMemory.instance.homeTown(),
            locate: HaleyPlaceHours.phoneFix,
            metric: HaleyMemory.instance.preferredUnits() == 'metric');
        await sayAndRest(found ??
            'I looked on the map for ${asked.place}${asked.town == null ? ' near you' : ' in ${asked.town}'} and found nothing. '
                'Try the full name, or add the town.');
        return;
      }
    }

    // A follow-up about the place she just found ("what is its telephone number").
    if (origin != JarvisTurnOrigin.proactive && origin != JarvisTurnOrigin.external) {
      final about = HaleyPlaceHours.instance.followUp(trimmed);
      if (about != null) {
        _lastJarvisSpeech = about;
        _phase = JarvisPhase.speaking;
        notifyListeners();
        await _voice.speak(about);
        if (origin == JarvisTurnOrigin.ownerTyped && !_localWake) {
          _phase = JarvisPhase.idle;
          notifyListeners();
        } else {
          await _startFollowUpListening();
        }
        return;
      }
    }

    // Memory first: a personal question that a saved fact answers is answered from that
    // fact, whatever the wording, before any other route (it once went to a web search).
    if (origin != JarvisTurnOrigin.proactive && origin != JarvisTurnOrigin.external) {
      final fact = await HaleyMemory.instance.factFor(trimmed);
      if (fact != null) {
        _statusMessage = 'MEMORY // RECALLING';
        notifyListeners();
        final plain = HaleyMemory.sayFact(fact);
        var reply = plain;
        // The chat model words it so only the part asked is said ("who" gets the name).
        try {
          final drafted = (await _ai
                  .chat(
                    message: 'From my memory of you: "$plain" Using only that, answer this in one short '
                        'sentence and give only the part that was asked: "$trimmed"',
                    offlineVoice: true,
                  )
                  .timeout(const Duration(seconds: 25)))
              .trim();
          // Kept only when it is short and built from the saved fact, never from a guess.
          final words = RegExp(r"[a-z0-9']+").allMatches(fact.value.toLowerCase()).map((m) => m[0]!).where((w) => w.length > 1);
          final low = drafted.toLowerCase();
          if (drafted.isNotEmpty && drafted.length <= 160 && words.any(low.contains)) reply = drafted;
        } on Object {
          // The plain sentence stands.
        }
        _lastJarvisSpeech = reply;
        _phase = JarvisPhase.speaking;
        notifyListeners();
        await _voice.speak(reply);
        if (origin == JarvisTurnOrigin.ownerTyped && !_localWake) {
          _phase = JarvisPhase.idle;
          notifyListeners();
        } else {
          await _startFollowUpListening();
        }
        return;
      }
    }

    // The answer to "Want me to turn them on?" (online features); a yes runs the request again.
    final onlineStop = _stopsSaid, wakeEpoch = _localEpoch;
    final onlineEpoch = SettingsService.instance.onlineTurn;
    bool onlineRequestActive() => origin.isOwnerInput && !HaleyExperience.locked &&
        _stopsSaid == onlineStop && (!localWake || _localWake && _localEpoch == wakeEpoch);
    final internet = !onlineRequestActive() ? null :
        await HaleyInternetOffer.instance.answer(trimmed, active: onlineRequestActive, say: (doing) async {
      _lastJarvisSpeech = doing;
      _phase = JarvisPhase.speaking;
      _statusMessage = 'ONLINE FEATURES';
      notifyListeners();
      await _voice.speak(doing);
    });
    if (internet != null) {
      if (!onlineRequestActive()) return;
      _lastJarvisSpeech = internet.spoken;
      _phase = JarvisPhase.speaking;
      notifyListeners();
      await _voice.speak(internet.spoken);
      _phase = JarvisPhase.idle;
      notifyListeners();
      final again = internet.retry;
      await SettingsService.instance.reread();
      if (!onlineRequestActive()) return;
      if (again != null && SettingsService.instance.onlineAllowed && SettingsService.instance.onlineTurn == onlineEpoch) {
        unawaited(processCommand(again, localWake: localWake, origin: origin, splitStep: true, again: HaleyAsk.current));
      } else if (origin != JarvisTurnOrigin.ownerTyped) {
        await _startFollowUpListening();
      }
      return;
    }

    // Owner-typed only: sealed gate + HaleyIntercepts; no mic; no legacy auto-workflow.
    if (!localWake && origin == JarvisTurnOrigin.ownerTyped) {
      final currentCard = typedMemoryReadBack;
      final affirmative = OwnerMemory.isConfirmation(trimmed);
      if (affirmative &&
          (currentCard != null || cardAtSubmission != null) &&
          (currentCard == null ||
              cardAtSubmission?.id != currentCard.id ||
              cardAtSubmission?.armed != true || !currentCard.armed)) {
        _lastJarvisSpeech = 'That confirmation was not ready when you sent it. Nothing changed.';
        _phase = JarvisPhase.idle;
        notifyListeners();
        return;
      }
      final answeringPending = currentCard != null &&
          (affirmative ||
              RegExp(r'^(no|nope|cancel)[.!]?$', caseSensitive: false)
                  .hasMatch(trimmed));
      if (!answeringPending && typedMemoryReadBack != null) {
        expireTypedMemoryReadBack(reason: 'supersede');
      }
      _enterTrustedLane(JarvisTurnOrigin.ownerTyped);
      final offerEpoch = _typedOfferEpoch;
      final turnNo = ++_typedTurn;
      await _ensureTypedInterceptsNoMic();
      if (offerEpoch != _typedOfferEpoch) return _typedTurnDropped(turnNo);
      final gate = await _openSealedMemoryGate();
      if (offerEpoch != _typedOfferEpoch) return _typedTurnDropped(turnNo);
      final mem = await gate?.intercept(trimmed, JarvisTurnOrigin.ownerTyped);
      HaleyFilesAccess.trace('typed gate=${gate != null} cmd=${OwnerMemory.commandOf(trimmed).name} mem=${mem != null}');
      if (offerEpoch != _typedOfferEpoch) return _typedTurnDropped(turnNo);
      if (mem != null ||
          (gate == null && OwnerMemory.commandOf(trimmed) != MemoryCommand.none)) {
        final text = mem?.text ??
            'I can’t open my local memory right now. Nothing changed.';
        final id = mem?.readBackId;
        if (offerEpoch != _typedOfferEpoch) return _typedTurnDropped(turnNo);
        typedMemoryReadBack =
            id == null ? null : TypedMemoryReadBack(id: id, text: text);
        _lastJarvisSpeech = _privately(text);
        _phase = JarvisPhase.speaking;
        notifyListeners();
        if (mem?.alreadySpoken != true) await _voice.speak(text, privateAccount: true);
        if (offerEpoch != _typedOfferEpoch) {
          if (id != null) _removeTypedMemoryCard(id);
          return;
        }
        _phase = JarvisPhase.idle;
        notifyListeners();
        return; // Next typed line confirms; never open mic.
      }
      if (offerEpoch != _typedOfferEpoch) return _typedTurnDropped(turnNo);
      typedMemoryReadBack = null;
      // A typed "sing me a song", "make a picture of..." or "make the sound of..." is made
      // here, like the spoken one. It once fell through to the screen agent.
      final started = await _startLongJob(trimmed);
      if (started != null) {
        _lastJarvisSpeech = started;
        _phase = JarvisPhase.speaking;
        notifyListeners();
        await _voice.speak(started);
        if (offerEpoch != _typedOfferEpoch) return _typedTurnDropped(turnNo);
        _phase = JarvisPhase.idle;
        notifyListeners();
        return;
      }
      // "discard Shed note", as her unsaved-document message says, is asked here too (Dec 29).
      final documentReply = HaleyQuestions.instance.current?.owner == 'documents' ||
              HaleyDocumentTools.instance.discardWords(trimmed)
          ? await answerSharedDocumentOwner(trimmed)
          : null;
      final hit = documentReply ?? await HaleyIntercepts.instance
          ?.handle(trimmed, JarvisTurnOrigin.ownerTyped);
      final privateHit = hit != null && (hit.result?['privateRead'] == true ||
          HaleyNameMatch.instance.takeDid()?['privateRead'] == true ||
          HaleyHeadlessTurn.privateWords(trimmed));
      if (hit != null && privateHit) _privately(hit.spoken);
      if (offerEpoch != _typedOfferEpoch) {
        // The request already ran (for example it opened the live camera, which put Haley in the
        // background and ended the typed lane). Show its answer and stop "computing" rather than
        // leave the last reply and a spinner up (emulator, Dec 9).
        if (hit != null && turnNo == _typedTurn) _lastJarvisSpeech = hit.spoken;
        return _typedTurnDropped(turnNo);
      }
      if (hit != null) {
        _lastJarvisSpeech = hit.spoken;
        _phase = JarvisPhase.speaking;
        notifyListeners();
        // Preserve the private route through speech, not just the visible reply.
        await _voice.speak(
          hit.spoken,
          privateAccount: privateHit || HaleyCompanionCommands.readsCaller(trimmed) || HaleyPlaceReminders.wants(trimmed),
        );
        if (offerEpoch != _typedOfferEpoch) return _typedTurnDropped(turnNo);
        await _openSharedMessageDraft(hit);
        if (offerEpoch != _typedOfferEpoch) return _typedTurnDropped(turnNo);
        _phase = JarvisPhase.idle;
        notifyListeners();
        return;
      }
      // Same scratchpad open path as wake + settings button (no script over bridge).
      if (matchOpenScratchpad(trimmed) != null) {
        final message = await HaleyCodeScratchpad().openFromOwner();
        if (offerEpoch != _typedOfferEpoch) return _typedTurnDropped(turnNo);
        _lastJarvisSpeech = message;
        _phase = JarvisPhase.speaking;
        notifyListeners();
        await _voice.speak(message);
        _phase = JarvisPhase.idle;
        notifyListeners();
        return;
      }
    } else if (!localWake && origin != JarvisTurnOrigin.ownerTyped) {
      if (_trustedLane == JarvisTurnOrigin.ownerTyped) {
        _enterTrustedLane(
          origin == JarvisTurnOrigin.ownerVoice
              ? JarvisTurnOrigin.ownerVoice
              : JarvisTurnOrigin.unknown,
        );
      } else {
        expireTypedMemoryReadBack(reason: 'non-typed');
        await HaleyIntercepts.instance?.handle(trimmed, origin);
      }
    }

    if (localWake) {
      _enterTrustedLane(JarvisTurnOrigin.ownerVoice);
      if (!_localWake) return;
      if (isStopListening(lower)) {
        _executor.cancel();
        await _stopWake(); return;
      }
      final epoch = _localEpoch;
      var handOff = false;
      _phase = JarvisPhase.thinking;
      notifyListeners();
      try {
        // Preserve root audio / document / image / barge routes unchanged below.
        final audioIntent = HaleyAudioVoiceIntent.fromOwnerTranscript(trimmed);
        // Making a sound or song is a job on the shared queue (#1077 item 2); the rest is here.
        if ((audioIntent is GenerateLocalAudio || audioIntent is GenerateLocalSong) &&
            await _spokenLongJob(trimmed, epoch)) {
          return;
        }
        if (audioIntent != null) {
          final nav = PrivateAgentApp.navigatorKey.currentState;
          bool visible() => nav != null && nav.mounted &&
              WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;
          var message = 'Bring Haley to the foreground to generate and review audio.';
          if (visible() && !_wakeAudioRunning) {
            _wakeAudioRunning = true;
            try {
              final outcome = await switch (audioIntent) {
                GenerateLocalAudio() => _wakeAudio.generate(audioIntent),
                GenerateLocalSong() => _wakeAudio.song(audioIntent),
                ListGeneratedAudio() => _wakeAudio.list(),
                _ => _wakeAudio.recall(audioIntent),
              };
              if (!_localWake || epoch != _localEpoch ||
                  outcome is AudioTurnSuperseded) return;
              message = outcome.spoken;
              if (outcome is PresentAudioReview) {
                if (visible()) {
                  unawaited(nav!.push<void>(MaterialPageRoute<void>(
                    builder: (_) => HaleyGeneratedAudioScreen(
                      initialId: outcome.id,
                      initialVersion: outcome.version,
                    ),
                  )));
                } else {
                  message = 'Audio ready. Open Haley to review it.';
                }
              }
            } finally {
              _wakeAudioRunning = false;
            }
          } else if (_wakeAudioRunning) {
            message = 'The previous audio request is still finishing.';
          }
          _lastJarvisSpeech = message;
          _phase = JarvisPhase.speaking;
          notifyListeners();
          final speech = await _localSpeech.speak(message);
          if (!await _finishLocalSpeech(speech, epoch)) return;
          await _startFollowUpListening(localWake: true);
          return;
        }
        final noteSearch = await NotesKnowledgeService.instance.answerSearch(trimmed,
          unlocked: () => _localWake && epoch == _localEpoch &&
              !HaleyExperience.locked &&
              WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed);
        if (noteSearch != null) {
          if (!_localWake || epoch != _localEpoch) return;
          _lastJarvisSpeech = noteSearch;
          _phase = JarvisPhase.speaking;
          notifyListeners();
          final speech = await _localSpeech.speak(noteSearch);
          if (!await _finishLocalSpeech(speech, epoch)) return;
          await _startFollowUpListening(localWake: true);
          return;
        }
        // The answer to "as a document?" (the same logic as Home: HaleyDocumentTools
        // .clarifyAnswer): a no is said; a yes or "as a document" runs the waiting request
        // as a document goal below, without asking again.
        var documentChosen = false;
        final docChoice = HaleyDocumentTools.instance.clarifyAnswer(lower);
        if (docChoice != null && docChoice.goal == null) {
          final no = docChoice.spoken ?? 'Okay, no document.';
          _lastJarvisSpeech = no;
          _phase = JarvisPhase.speaking;
          notifyListeners();
          final speech = await _localSpeech.speak(no);
          if (!await _finishLocalSpeech(speech, epoch)) return;
          await _startFollowUpListening(localWake: true);
          return;
        }
        if (docChoice != null) {
          trimmed = docChoice.goal!;
          documentChosen = true;
        }
        // The owner's turn right after a document read-back from a goal:
        // "yes" saves through the same confirm the screen uses.
        final docReply = documentChosen ? null : await answerSharedDocumentOwner(trimmed);
        if (docReply != null) {
          if (!_localWake || epoch != _localEpoch) return;
          _lastJarvisSpeech = docReply.spoken;
          _phase = JarvisPhase.speaking;
          notifyListeners();
          final speech = await _localSpeech.speak(docReply.spoken);
          if (!await _finishLocalSpeech(speech, epoch)) return;
          await _startFollowUpListening(localWake: true);
          return;
        }
        final documentWorkspace = HaleyDocumentWorkspace.instance;
        if (const {'read this document', 'read the open document',
                   'take over the document', 'resume the document'}.contains(lower)) {
          final DocOutcome result;
          if (documentWorkspace.capture == null && !documentWorkspace.isOffice) {
            result = const DocFailed('Open a document first.');
          } else if (lower == 'take over the document') {
            result = documentWorkspace.takeOver();
          } else if (lower == 'resume the document') {
            result = await documentWorkspace.resume();
          } else {
            result = await documentWorkspace.readFromVoice();
          }
          if (!_localWake || epoch != _localEpoch) return;
          // Only report the operation status; recognized text stays as document data.
          _lastJarvisSpeech = result.spoken;
          _phase = JarvisPhase.speaking;
          notifyListeners();
          final speech = await _localSpeech.speak(result.spoken);
          if (!await _finishLocalSpeech(speech, epoch)) return;
          await _startFollowUpListening(localWake: true);
          return;
        }
        final cellEdit = matchOfficeNumericEdit(trimmed);
        if (cellEdit != null) {
          bool stillActive() => _localWake && epoch == _localEpoch &&
              WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;
          final outcome = stillActive()
              ? await documentWorkspace.officeSetCell(
                  cellEdit.cell, cellEdit.value, stillActive: stillActive)
              : const DocFailed('Bring Haley forward to edit the open spreadsheet.');
          if (!_localWake || epoch != _localEpoch) return;
          _lastJarvisSpeech = outcome.spoken;
          _phase = JarvisPhase.speaking;
          notifyListeners();
          final speech = await _localSpeech.speak(outcome.spoken);
          if (!await _finishLocalSpeech(speech, epoch)) return;
          await _startFollowUpListening(localWake: true);
          return;
        }
        // Existing QuickJS scratchpad: open UI only (same channel as settings button).
        if (matchOpenScratchpad(trimmed) != null) {
          final message = await HaleyCodeScratchpad().openFromOwner();
          if (!_localWake || epoch != _localEpoch) return;
          _lastJarvisSpeech = message;
          _phase = JarvisPhase.speaking;
          notifyListeners();
          final speech = await _localSpeech.speak(message);
          if (!await _finishLocalSpeech(speech, epoch)) return;
          await _startFollowUpListening(localWake: true);
          return;
        }
        // Translate the reviewed text; never the source file, and nothing is
        // saved here: the owner reviews it and taps Save as PDF.
        final docTranslation = matchDocumentTranslation(trimmed);
        if (docTranslation != null) {
          final outcome = await documentWorkspace.translateText(
            docTranslation.to,
            from: docTranslation.from,
            stillActive: () => _localWake && epoch == _localEpoch &&
                WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed,
          );
          if (!_localWake || epoch != _localEpoch) return;
          // Only the operation status is spoken; the translated text stays document data.
          // A spoken "and save it as a PDF" never saves: saving stays its own reviewed step.
          final spoken = outcome is DocDone && docTranslation.pdf
              ? '${outcome.spoken} I have not saved anything. Tap Save as PDF when it looks right.'
              : outcome.spoken;
          _lastJarvisSpeech = spoken;
          _phase = JarvisPhase.speaking;
          notifyListeners();
          final speech = await _localSpeech.speak(spoken);
          if (!await _finishLocalSpeech(speech, epoch)) return;
          await _startFollowUpListening(localWake: true);
          return;
        }
        // Email draft: Android's own review dialog shows the recipient and the
        // attachment and takes the owner's tap; nothing is sent from voice.
        final draftTo = matchDocumentEmailDraft(trimmed);
        if (draftTo != null) {
          bool stillActive() => _localWake && epoch == _localEpoch &&
              WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;
          final outcome = await documentWorkspace.reviewDraft(
            draftTo,
            stillActive: stillActive,
          );
          if (!_localWake || epoch != _localEpoch) return;
          _lastJarvisSpeech = outcome.spoken;
          _phase = JarvisPhase.speaking;
          notifyListeners();
          final speech = await _localSpeech.speak(outcome.spoken);
          if (!await _finishLocalSpeech(speech, epoch)) return;
          await _startFollowUpListening(localWake: true);
          return;
        }
        final documentName = matchApprovedDocumentName(trimmed);
        if (documentName != null) {
          final message = await _openNamedDocument(documentName, current: () => _localWake && epoch == _localEpoch);
          if (message == null) return;
          _lastJarvisSpeech = message;
          _phase = JarvisPhase.speaking;
          notifyListeners();
          final speech = await _localSpeech.speak(message);
          if (!await _finishLocalSpeech(speech, epoch)) return;
          await _startFollowUpListening(localWake: true);
          return;
        }
        final documentAction = matchDocumentRequest(trimmed);
        if (documentAction != null) {
          final available = await HaleyDocumentScreen.isAvailable();
          if (!_localWake || epoch != _localEpoch) return;
          final nav = PrivateAgentApp.navigatorKey.currentState;
          if (available &&
              nav != null &&
              nav.mounted &&
              WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed) {
            // Release capture before showing the system picker or camera.
            await _stopWake();
            if (!_localWake &&
                nav.mounted &&
                WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed) {
              unawaited(nav.push<void>(MaterialPageRoute<void>(
                builder: (_) => HaleyDocumentScreen(initialAction: documentAction),
              )));
            }
            return;
          }
          final message = available
              ? 'Open Haley to use the document tools.'
              : 'Offline document reading is not available in this build.';
          _lastJarvisSpeech = message;
          _phase = JarvisPhase.speaking;
          notifyListeners();
          final speech = await _localSpeech.speak(message);
          if (!await _finishLocalSpeech(speech, epoch)) return;
          await _startFollowUpListening(localWake: true);
          return;
        }
        // An open picture takes picture commands first ("zoom in", "rotate it", "next",
        // "save it", "share it", "close").
        final pictureReply = HaleyCodeReader.instance.claims(trimmed) ? null : HaleyPictureViewer.handleVoice(trimmed);
        if (pictureReply != null) {
          _lastJarvisSpeech = pictureReply;
          _phase = JarvisPhase.speaking;
          notifyListeners();
          final speech = await _localSpeech.speak(pictureReply);
          if (!await _finishLocalSpeech(speech, epoch)) return;
          await _startFollowUpListening(localWake: true);
          return;
        }
        // Pipeline Studio: Haley builds and runs node workflows on the live
        // session the owner can watch ("add make picture to the workflow").
        final studioReply = StudioVoice.instance.wants(trimmed)
            ? await StudioVoice.instance.handle(trimmed)
            : null;
        if (!_localWake || epoch != _localEpoch) return;
        if (studioReply != null) {
          _lastJarvisSpeech = studioReply;
          _phase = JarvisPhase.speaking;
          notifyListeners();
          final speech = await _localSpeech.speak(studioReply);
          if (!await _finishLocalSpeech(speech, epoch)) return;
          await _startFollowUpListening(localWake: true);
          return;
        }
        final imageIntent = HaleyImageVoiceIntent.fromOwnerTranscript(trimmed);
        final imageReview = await wakeImages.interceptPicturesReview(trimmed);
        if (!_localWake || epoch != _localEpoch) return;
        // Making a picture is a job on the shared queue (#1077 item 2).
        if (imageReview == null && imageIntent is GenerateLocalImage &&
            await _spokenLongJob(trimmed, epoch)) {
          return;
        }
        if (imageReview != null || imageIntent != null) {
          _wakeMemory?.interrupt();
          String reply;
          if (imageReview != null) {
            reply = imageReview;
          } else {
            // Keep the existing bounded native session alive only while it is
            // servicing an explicitly requested render, not while idle.
            Timer? keepAlive;
            if (imageIntent is GenerateLocalImage) {
              keepAlive = Timer.periodic(const Duration(seconds: 8), (_) async {
                if (!_localWake || epoch != _localEpoch) return;
                try {
                  await _voicePort.invokeMethod<void>('keepAlive');
                } on PlatformException {
                  // Native idle/permission policy remains authoritative.
                } on MissingPluginException {
                  // Optional transport method on older builds.
                }
              });
            }
            try {
              reply = await wakeImages.run(imageIntent!);
            } finally {
              keepAlive?.cancel();
            }
          }
          if (!_localWake || epoch != _localEpoch || reply.isEmpty) return;
          _lastJarvisSpeech = reply;
          _phase = JarvisPhase.speaking;
          notifyListeners();
          final speech = await _localSpeech.speak(reply);
          if (!await _finishLocalSpeech(speech, epoch)) return;
          if (imageIntent is SaveShownImageToPictures) {
            wakeImages.armPicturesReview();
          }
          await _startFollowUpListening(localWake: true);
          return;
        }
        final memory = await _openWakeMemory(epoch);
        if (!_localWake || epoch != _localEpoch) return;
        final mem = await memory?.intercept(trimmed, JarvisTurnOrigin.ownerVoice);
        if (!_localWake || epoch != _localEpoch) return;
        if (mem != null || (memory == null && OwnerMemory.commandOf(trimmed) != MemoryCommand.none)) {
          final text = mem?.text ?? 'I can’t open my local memory right now. Nothing changed.';
          _lastJarvisSpeech = 'Local memory reply';
          _phase = JarvisPhase.speaking;
          notifyListeners();
          if (mem?.alreadySpoken != true) {
            final speech = await _localSpeech.speak(text);
            if (!await _finishLocalSpeech(speech, epoch)) return;
          }
          if (!_localWake || epoch != _localEpoch) return;
          await _startFollowUpListening(localWake: true);
          return; // Never supply memory commands or replies to the model.
        }
        // Haley features on the same owner turn (workflows, coding, translation,
        // model slots). Owner transcript only; null means not a Haley feature.
        final hit = await HaleyIntercepts.instance?.handle(trimmed, JarvisTurnOrigin.ownerVoice);
        if (hit != null && (hit.result?['privateRead'] == true || HaleyNameMatch.instance.takeDid()?['privateRead'] == true || HaleyHeadlessTurn.privateWords(trimmed))) _privately(hit.spoken);
        if (!_localWake || epoch != _localEpoch) return;
        if (hit != null) {
          _lastJarvisSpeech = hit.spoken;
          _phase = JarvisPhase.speaking;
          notifyListeners();
          final text = hit.spoken;
          final speech = await _localSpeech.speak(text);
          if (!await _finishLocalSpeech(speech, epoch)) return;
          if (!_localWake || epoch != _localEpoch) return;
          await _openSharedMessageDraft(hit);
          if (!_localWake || epoch != _localEpoch) return;
          await _startFollowUpListening(localWake: true);
          return;
        }
        // Open document goals ("look at this document and make me a chart")
        // go to Jarvis's goal loop, which picks Haley's document actions.
        if (_executor.supportsLocalGoal(trimmed)) {
          // A list or story that may be meant to be said: ask first, exactly as Home does.
          final question = documentChosen ? null : HaleyDocumentTools.instance.askIfDocument(trimmed);
          if (question != null) {
            _lastJarvisSpeech = question;
            _phase = JarvisPhase.speaking;
            notifyListeners();
            final speech = await _localSpeech.speak(question);
            if (!await _finishLocalSpeech(speech, epoch)) return;
            await _startFollowUpListening(localWake: true);
            return;
          }
          // A recognized document goal never falls through to other routes;
          // behind another running task it waits its turn.
          if (_executor.isBusy) {
            const wait = 'I will start that when the current task finishes.';
            _lastJarvisSpeech = wait;
            notifyListeners();
            await _localSpeech.speak(wait);
            while (_executor.isBusy) {
              await _executor.whenIdle();
            }
            if (!_localWake || epoch != _localEpoch) return;
          }
          final status = await _executor.executeTask(
            trimmed,
            offline: true,
            presentOfficeEditor: _presentOfficeEditor,
            // A barge (any speech or noise picked up while Haley works) starts a new
            // turn but must not cancel a running document task; leaving voice mode
            // or Haley leaving the foreground still stops it.
            // The listening window is short and a goal is long: the voice session
            // ending by itself must not cancel the work. Only the owner's stop
            // (which cancels the executor) or Haley leaving the foreground does.
            foregroundTurnActive: () =>
                WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed,
            narrate: (phrase) => unawaited(_localSpeech.speak(phrase)),
          );
          // Pictures made during the turn are shown even if the voice session ended while
          // they were being drawn (a long generation can outlast the listening window).
          debugPrint('[HaleyGoal] voice goal status=$status pictures=${_executor.lastMediaImages.length} note=${_executor.lastMediaNote != null} wake=$_localWake epoch=${epoch == _localEpoch}');
          if (_executor.lastMediaImages.isNotEmpty) {
            _lastJarvisImages = _executor.lastMediaImages;
            notifyListeners();
          }
          final said = _goalReply(status, trimmed);
          if (!_localWake) {
            // The voice session ended while she worked: show the result, do not speak.
            _lastJarvisSpeech = said;
            _phase = JarvisPhase.idle;
            notifyListeners();
            return;
          }
          _lastJarvisSpeech = said;
          _phase = JarvisPhase.speaking;
          notifyListeners();
          final speech = await _localSpeech.speak(said);
          if (!await _finishLocalSpeech(speech, epoch)) return;
          await _startFollowUpListening(localWake: true);
          return;
        }
        // A direct function (battery, torch, volume, to-do, notes, opening an app...)
        // runs on the same route as a typed request; its reply is spoken by Haley's
        // offline voice through VoiceService.localSpeaker. Only real conversation goes
        // to the chat model.
        handOff = !_isTimeRequest(lower) &&
            ExplicitMediaRoute.parse(trimmed) == null &&
            (localIntent().type != JarvisIntentType.chat ||
                HaleyScreenOnly.wantsScreenSummary(trimmed) ||
                AcousticRequest.fromWords(trimmed) != null ||
                requestedStoreApp(trimmed) != null);
        if (!handOff) {
        final String reply;
        var generatedReply = false;
        var rememberReply = false;
        final explicitMedia = ExplicitMediaRoute.parse(trimmed);
        if (explicitMedia != null) {
          reply = await explicitMedia.reply(
            AppLauncherService.instance.openKnownMediaApp,
          );
        } else if (_isTimeRequest(lower)) {
          reply = HaleyLocalClock.reply(trimmed, JarvisToolsService.instance.clockFor);
        } else {
          final routeStop = _stopsSaid, routeSession = HaleyDocumentTools.sessionGeneration;
          bool routeActive() => _localWake && epoch == _localEpoch && !HaleyExperience.locked &&
              routeStop == _stopsSaid && routeSession == HaleyDocumentTools.sessionGeneration;
          final streamed = await _speakRouted(trimmed, routeActive, _wakeTelling);
          final routed = streamed.reply;
          if (!routeActive()) return;
          if (routed != null) {
            reply = routed.text;
            generatedReply = routed.generated;
            rememberReply = routed.remember;
            if (streamed.end case final end?) {
              if (await _finishLocalSpeech(end, epoch)) {
                if (rememberReply && chatBoundary != null && await _syncChatBoundary() == chatBoundary && routeActive()) {
                  _rememberWakeAnswer(trimmed, reply);
                }
                if (routeActive()) await _startFollowUpListening(localWake: true);
              }
              return;
            }
          } else {
          generatedReply = true;
          rememberReply = !HaleyHeadlessTurn.private(trimmed);
          _voiceTiming.mark(VoicePhase.chatStart);
          await _recall(trimmed);
          final offline = !await _ai.conversationOnline();
          final told = await haleyTell<SpeechResult>(
            question: trimmed,
            write: (onWords) => _ai.chat(message: trimmed, history: _localHistoryNow(), offlineVoice: offline, inFull: true, onWords: onWords),
            voice: _wakeTelling,
            stopWriting: _ai.stopWriting,
            show: (soFar) { if (_localWake && epoch == _localEpoch) _showTold(soFar); },
          );
          final drafted = told.text;
          if (told.end case final end?) {
            if (!_localWake || epoch != _localEpoch) return;
            if (await _finishLocalSpeech(end, epoch)) {
              if (rememberReply && chatBoundary != null && await _syncChatBoundary() == chatBoundary &&
                  _localWake && epoch == _localEpoch && !HaleyExperience.locked) {
                _rememberWakeAnswer(trimmed, drafted);
              }
              if (_localWake && epoch == _localEpoch) await _startFollowUpListening(localWake: true);
            }
            return;
          }
          reply = honestChatReply(drafted, question: trimmed);
          if (!identical(reply, drafted)) debugPrint('[HaleyChat] reply claimed an action: replaced');
          if (_localWake && epoch == _localEpoch) _voiceTiming.mark(VoicePhase.chatDone);
          }
        }
        if (!_localWake || epoch != _localEpoch) return;
        _lastJarvisSpeech = reply;
        _phase = JarvisPhase.speaking;
        notifyListeners();
        final speechText = generatedReply
            ? haleyGeneratedVoiceReply(reply)
            : reply;
        final spoken = await _localSpeech.speak(speechText);
        if (!await _finishLocalSpeech(spoken, epoch)) return;
        if (rememberReply && chatBoundary != null && await _syncChatBoundary() == chatBoundary &&
                  _localWake && epoch == _localEpoch && !HaleyExperience.locked) {
          _rememberWakeAnswer(trimmed, reply);
        }
        if (_localWake && epoch == _localEpoch) await _startFollowUpListening(localWake: true);
        }
      } catch (error) {
        handOff = false;
        if (_localWake && epoch == _localEpoch) {
          // She was spoken to: a failure is said, never met with silence.
          final why = error is AiException ? error.message : 'Something went wrong with that. Please ask me again.';
          _lastJarvisSpeech = why;
          _phase = JarvisPhase.speaking;
          notifyListeners();
          try {
            final told = await _localSpeech.speak(why);
            if (await _finishLocalSpeech(told, epoch)) await _startFollowUpListening(localWake: true);
          } catch (_) {
            if (_localWake && epoch == _localEpoch) await _stopWake();
          }
        }
      }
      if (!handOff) return;
    }

    // Owner document goals reach the goal loop before the legacy keyword
    // routes ("look at this" would otherwise open the camera eye).
    if ((origin == JarvisTurnOrigin.ownerTyped ||
            origin == JarvisTurnOrigin.ownerVoice) &&
        _executor.supportsLocalGoal(trimmed)) {
      // A recognized document goal never falls through to the camera eye;
      // behind another running task it waits its turn.
      if (_executor.isBusy) {
        const wait = 'I will start that when the current task finishes.';
        _lastJarvisSpeech = wait;
        notifyListeners();
        await _voice.speak(wait);
        while (_executor.isBusy) {
          await _executor.whenIdle();
        }
      }
      final status = await _executor.executeTask(
        trimmed,
        offline: true,
        presentOfficeEditor: _presentOfficeEditor,
        narrate: (phrase) => unawaited(_voice.speak(phrase)),
      );
      debugPrint('[HaleyGoal] typed goal status=$status pictures=${_executor.lastMediaImages.length}');
      _lastJarvisImages = _executor.lastMediaImages;
      final said = _goalReply(status, trimmed);
      _lastJarvisSpeech = said;
      _phase = JarvisPhase.speaking;
      notifyListeners();
      await _voice.speak(said);
      _phase = JarvisPhase.idle;
      notifyListeners();
      return;
    }
    // What the words plainly name. These have one place that does them (the switch below), and no
    // looser rule in between takes them first.
    final known = localIntent();
    final fixed = _fixedOrders.contains(known.type);
    final explicitMedia = ExplicitMediaRoute.parse(trimmed);
    if (explicitMedia != null) {
      final reply = await explicitMedia.reply(
        AppLauncherService.instance.openKnownMediaApp,
      );
      _lastJarvisSpeech = reply;
      _phase = JarvisPhase.speaking;
      _statusMessage = 'APP REQUEST';
      notifyListeners();
      await _voice.speak(reply);
      await _startFollowUpListening();
      return;
    }

    final listeningOrder = HaleyListeningOrder.forScreen(lower);
    if (listeningOrder == HaleyListeningOrder.cancelTask) {
      await abortTask();
      assert(_parityBlock('shared:cancel-task'));
      return;
    }
    if (listeningOrder == HaleyListeningOrder.standDown) {
      _standDown();
      final ended = origin.isOwnerInput ? _endOwnerChat() : null;
      await _voice.stopListening();
      await ended;
      final reply = PersonalityService.instance.getStandDown();
      _lastJarvisSpeech = reply;
      _phase = JarvisPhase.speaking;
      _statusMessage = _shouldListenContinuously
          ? 'STANDBY // CHECK WAKE SETTINGS'
          : 'READY // TAP TO TALK';
      notifyListeners();
      await _voice.speak(reply);
      assert(_parityBlock('shared:stand-down'));
      return;
    }

    if (foregroundHandsFreeToggle(trimmed) case final enabled?) {
      await SettingsService.instance.setJarvisAlwaysOn(enabled);
      if (enabled) {
        ensureAlwaysOnRunning();
      } else {
        stopAlwaysOn();
      }
      final reply = enabled
          ? 'Always-on continuous listening engaged.'
          : 'Always-on continuous listening deactivated.';
      _lastJarvisSpeech = reply;
      _phase = JarvisPhase.speaking;
      _statusMessage = enabled ? 'ALWAYS-ON RECEPTORS ACTIVE' : 'READY // TAP TO TALK';
      notifyListeners();
      await _voice.speak(reply);
      assert(_parityBlock('shared:foreground-hands-free'));
      return;
    }

    if (wantsForegroundGrowth(trimmed)) {
      _phase = JarvisPhase.thinking;
      notifyListeners();
      final grew = await answerForegroundGrowth(trimmed);
      if (grew != null) {
        _lastJarvisSpeech = grew.spoken;
        _phase = JarvisPhase.speaking;
        notifyListeners();
        await _voice.speak(grew.spoken);
        if (HaleyPersonalityGrowth.instance.awaitingAnswer) {
          await _startFollowUpListening();
        } else {
          _phase = JarvisPhase.idle;
          notifyListeners();
        }
        assert(_parityBlock('shared:foreground-growth'));
        return;
      }
    }

    // The older in-app listener does not deliver the optional intercept result.
    // Present the same help here at its old priority, without a second matcher
    // or copy of the explanation. Typed and local-wake turns get it above.
    final retiredMultitask = await answerRetiredMultitaskHelp(trimmed);
    if (retiredMultitask != null) {
      _lastJarvisSpeech = retiredMultitask.spoken;
      _phase = JarvisPhase.speaking;
      _statusMessage = 'QUEUE HELP';
      notifyListeners();
      await _voice.speak(retiredMultitask.spoken);
      await _startFollowUpListening();
      assert(_parityBlock('shared:multitask-help-voice-delivery'));
      return;
    }

    final commuteIntent = HaleyLookUp.commuteRequest(trimmed);
    if (commuteIntent != null && SettingsService.instance.onlineAllowed) {
      await _presentLookUp(commuteIntent, trimmed, shortcut: true);
      await _startFollowUpListening();
      assert(_parityBlock('shared:commute-lookup'));
      return;
    }

    if (HaleyScreenOnly.wantsScreenSummary(trimmed)) {
      final visibleOnly = HaleyScreenOnly.wantsVisibleScreenSummary(trimmed);
      if (visibleOnly && Zone.current[#haleyScreenSeveralSteps] == true) {
        _lastJarvisSpeech = HaleyScreenOnly.privateQueueNote;
        return;
      }
      final stopped = _stopsSaid, epoch = _localEpoch;
      bool active() => stopped == _stopsSaid && !HaleyExperience.locked &&
          (!localWake || (_localWake && epoch == _localEpoch));
      if (!active()) {
        const locked = 'Unlock your phone to summarize the screen.';
        _lastJarvisSpeech = locked;
        await _voice.speak(locked);
        return;
      }
      _phase = JarvisPhase.thinking;
      _statusMessage = 'SUMMARIZING SCREEN';
      notifyListeners();
      final summary = await JarvisToolsService.instance.summarizeForegroundScreen(
        active: active, visibleOnly: HaleyScreenOnly.wantsVisibleScreenSummary(trimmed));
      if (summary == null || !active()) {
        _phase = JarvisPhase.idle;
        notifyListeners();
        return;
      }
      final words = summary == JarvisToolsService.screenControlOffer
          ? HaleyPermissionOffer.instance.offer(summary)
          : summary;
      _lastJarvisSpeech = _privately(words);
      _phase = JarvisPhase.speaking;
      _statusMessage = 'SCREEN SUMMARY';
      notifyListeners();
      await _voice.speak(words, privateAccount: true);
      await _startFollowUpListening();
      assert(_parityBlock('shared:screen-summary'));
      return;
    }

    // 3e-2. Sentry: only the exact words arm it, disarm it or ask about it.
    final sentryAsk = SentryWords.askOf(trimmed, armed: SentryService.instance.isArmed);
    if (sentryAsk != null) {
      _phase = JarvisPhase.thinking;
      notifyListeners();
      await _sentryTurn(sentryAsk);
      _phase = JarvisPhase.idle;
      notifyListeners();
      if (_shouldListenContinuously) _standDown();
      assert(_parityBlock('legacy:3e-2-sentry'));
      return;
    }

    // -----------------------------------------------------------------
    final bubble = await answerFloatingBubble(trimmed, onMatched: () {
      _phase = JarvisPhase.thinking;
      _statusMessage = 'FLOATING BUBBLE';
      notifyListeners();
    });
    if (bubble != null) {
      _lastJarvisSpeech = bubble.spoken;
      _phase = JarvisPhase.speaking;
      _statusMessage = 'FLOATING BUBBLE';
      notifyListeners();
      await _voice.speak(bubble.spoken);
      await _startFollowUpListening();
      assert(_parityBlock('shared:foreground-floating-bubble'));
      return;
    }

    if (ForegroundReport.beforeApps(lower) case final report?) {
      await _presentForegroundReport(report, trimmed);
      return;
    }

    final acoustic = AcousticRequest.fromWords(trimmed);
    if (acoustic != null) {
      _phase = JarvisPhase.thinking;
      _statusMessage = 'CHECKING AUDIO';
      notifyListeners();
      final result = HaleyExperience.locked
          ? 'Unlock your phone to check audio.'
          : await acoustic.report();
      if (HaleyExperience.locked && result != 'Unlock your phone to check audio.') {
        _phase = JarvisPhase.idle;
        notifyListeners();
        return;
      }
      _lastJarvisSpeech = _privately(result);
      _phase = JarvisPhase.speaking;
      _statusMessage = 'AUDIO REPORT';
      notifyListeners();
      await _voice.speak(result, privateAccount: true);
      await _startFollowUpListening();
      assert(_parityBlock('shared:foreground-audio-report'));
      return;
    }

    final install = fixed || !(origin.isOwnerInput || localWake)
        ? null : requestedStoreApp(trimmed);
    if (install != null) {
      // The existing goal runner opens Play Store, checks screen state and
      // owns cancellation or a question. Do not start a second store route.
      await _doGoal('install $install from Google Play Store',
          'I will look for $install in the Play Store.');
      await _startFollowUpListening();
      assert(_parityBlock('shared:store-install-goal'));
      return;
    }

    // Resolve explicit Calendar orders before the fuzzy app finder.
    final calendarLaunch = await answerCalendarLaunch(trimmed, withoutScreen: false);
    if (calendarLaunch != null) {
      _lastJarvisSpeech = calendarLaunch.spoken;
      _phase = JarvisPhase.speaking;
      _statusMessage = 'APP REQUEST';
      notifyListeners();
      await _voice.speak(calendarLaunch.spoken);
      await _startFollowUpListening();
      assert(_parityBlock('shared:calendar-app'));
      return;
    }
    final directApp = await answerForegroundApp(trimmed, hasTool: fixed);
    if (directApp != null) {
      _lastJarvisSpeech = directApp.spoken;
      _phase = JarvisPhase.speaking;
      if (directApp.result?['openedApp'] case final String name) {
        _statusMessage = 'LAUNCHING: ${name.toUpperCase()}';
      }
      notifyListeners();
      await _voice.speak(directApp.spoken);
      await _startFollowUpListening();
      assert(_parityBlock('shared:foreground-app'));
      return;
    }

    if (HaleyForegroundMedia.read(trimmed) case final media?) {
      final stopped = _stopsSaid, epoch = _localEpoch;
      bool active() => _stopsSaid == stopped && (!localWake || _localWake && epoch == _localEpoch);
      _phase = JarvisPhase.thinking;
      _statusMessage = 'FINDING A PLAYER';
      notifyListeners();
      final answer = await media.answer(
        onlineAllowed: () => SettingsService.instance.onlineAllowed,
        stillActive: active,
        findVideo: _resolveTopYouTubeVideoId,
        open: (uri) => launchUrl(uri, mode: LaunchMode.externalApplication),
      );
      if (!active()) return;
      _lastJarvisSpeech = answer.spoken;
      _phase = JarvisPhase.speaking;
      _statusMessage = 'MEDIA REQUEST';
      notifyListeners();
      await _voice.speak(answer.spoken);
      if (answer.opened) {
        await _voice.notifyMediaPlaybackStarted(duration: const Duration(seconds: 60));
        if (_shouldListenContinuously) _standDown();
      } else {
        await _startFollowUpListening();
      }
      assert(_parityBlock('shared:foreground-media-fallback'));
      return;
    }

    // Keep device/owner tools above knowledge, and its reply above workflows.
    final isKnowledgeQuestion = HaleyKnowledgeRoute.mightMatch(trimmed);
    final hasTool = fixed ||
        _ownTools.contains(known.type) &&
            (!isKnowledgeQuestion || asksForNow(trimmed, known.type));
    if (HaleyKnowledgeRoute.wants(trimmed, hasTool: hasTool)) {
      _phase = JarvisPhase.thinking;
      _statusMessage = 'PROCESSING INQUIRY // NEURAL CORE';
      notifyListeners();
      final knowledge = HaleyKnowledgeRoute.answerer(
        hasTool: hasTool,
        onlineAllowed: () => SettingsService.instance.onlineAllowed,
        acknowledge: (words) {
          final ack = PersonalityService.instance.getQuestionAck(words);
          _lastJarvisSpeech = ack;
          _phase = JarvisPhase.speaking;
          notifyListeners();
          return _voice.speak(ack);
        },
        search: JarvisToolsService.instance.searchWeb,
        beforeReply: (words) async {
          _phase = JarvisPhase.thinking;
          _statusMessage = 'SYNTHESIZING EXPLANATION';
          notifyListeners();
          await _recall(words);
        },
        fromTool: (words, source) => _ai.answerWithToolResult(
          userQuestion: words, toolResult: source, history: _dialogHistory,
        ),
        fromChat: (words) => _ai.chat(message: words, history: _dialogHistory),
      );
      final answer = (await knowledge.answer(trimmed))!.spoken;
      _lastJarvisSpeech = answer;
      _phase = JarvisPhase.speaking;
      _statusMessage = 'EXPLANATION COMPLETE';
      notifyListeners();
      await _voice.speak(answer);

      // Record in conversational history and memory
      _dialogHistory.add({'role': 'user', 'content': trimmed});
      _dialogHistory.add({'role': 'assistant', 'content': answer});
      if (_dialogHistory.length > 10) _dialogHistory.removeRange(0, 2);
      await _afterTurn(trimmed, answer, origin);

      // Immediate hands-free follow-up continuous listening
      await _startFollowUpListening();
      assert(_parityBlock('shared:foreground-knowledge'));
      return;
    }

    if (ForegroundReport.afterWorkflows(lower) case final report?) {
      await _presentForegroundReport(report, trimmed);
      return;
    }

    if (ForegroundCall.forOrder(trimmed) case final order?) {
      final ack = order.acknowledgment;
      _phase = JarvisPhase.speaking;
      _lastJarvisSpeech = _privately(ack);
      _statusMessage = 'CONTACT DIALER';
      notifyListeners();
      final stopped = _stopsSaid, epoch = _localEpoch;
      final generation = HaleyDocumentTools.sessionGeneration;
      bool active() => stopped == _stopsSaid && generation == HaleyDocumentTools.sessionGeneration &&
          (!localWake || _localWake && epoch == _localEpoch);
      await _voice.speak(ack);

      final answer = (await order.answerer(active: active).answer(trimmed))!.spoken;
      if (!active() || HaleyExperience.locked) return;
      final reply = answer == HaleyCompanionCommands.contactsOffer
          ? HaleyPermissionOffer.instance.offer(answer)
          : answer;
      _lastJarvisSpeech = _privately(reply);
      await HaleyOpenTurn.endPrivate(by: HaleyOpenTurn.screen, asked: HaleyAsk.current?.at);
      if (!active() || HaleyExperience.locked) return;
      notifyListeners();
      await _voice.speak(reply);
      if (HaleyNameMatch.instance.waiting) {
        await _startFollowUpListening();
      } else if (_shouldListenContinuously) {
        _standDown();
      }
      assert(_parityBlock('shared:foreground-call'));
      return;
    }

    final quickLookup = HaleyLookUp.screenShortcut(trimmed,
        onlineAllowed: SettingsService.instance.onlineAllowed);
    if (quickLookup != null) {
      await _presentLookUp(quickLookup, trimmed, shortcut: true);
      await _startFollowUpListening();
      assert(_parityBlock('shared:foreground-lookup:${quickLookup.type.name}'));
      return;
    }

    // Final fallback: ask the shared skill router once for unmatched owner
    // wording. Then dispatch an already-recognized device operation or use
    // the usual conversation model. Do not ask a second classifier to invent
    // a tool, a destination or a new action goal.
    final stops = _stopsSaid, epoch = _localEpoch;
    final generation = HaleyDocumentTools.sessionGeneration;
    final startedUnlocked = !HaleyExperience.locked;
    bool still() => stops == _stopsSaid &&
        generation == HaleyDocumentTools.sessionGeneration &&
        (!startedUnlocked || !HaleyExperience.locked) &&
        (!localWake || (_localWake && epoch == _localEpoch));
    await _recall(trimmed);
    await HaleyRouter.refreshStores();
    if (!still()) {
      _phase = JarvisPhase.idle;
      notifyListeners();
      return;
    }
    if (origin.isOwnerInput && known.type == JarvisIntentType.chat) {
      _phase = JarvisPhase.thinking;
      notifyListeners();
      final streamed = await _speakRouted(trimmed, still, _voice.telling);
      final routed = streamed.reply;
      if (!still()) {
        _phase = JarvisPhase.idle;
        notifyListeners();
        return;
      }
      if (routed != null) {
        _lastJarvisSpeech = routed.text;
        _phase = JarvisPhase.speaking;
        notifyListeners();
        if (streamed.end == null) await _voice.speak(routed.text);
        if (routed.remember && chatBoundary != null && await _syncChatBoundary() == chatBoundary &&
            still() && streamed.end != false && !HaleyHeadlessTurn.private(trimmed) &&
            HaleyQuestions.instance.current == null) {
          _dialogHistory.addAll([{'role':'user','content':trimmed},{'role':'assistant','content':routed.text}]);
          if (_dialogHistory.length>10) _dialogHistory.removeRange(0,2);
          await _afterTurn(trimmed,routed.text,origin);
        }
        if (origin == JarvisTurnOrigin.ownerTyped && !_localWake) {
          _phase = JarvisPhase.idle;
          notifyListeners();
        } else {
          await _startFollowUpListening();
        }
        return;
      }
    }
    final intent = known;

    // Online-only functions say so plainly instead of failing vaguely or inventing a result.
    const onlineOnly = {
      ...HaleyLookUp.kinds, ...HaleyRouter.needsInternet,
      JarvisIntentType.commute, JarvisIntentType.smartHome, JarvisIntentType.airspaceRadar,
    };
    if (onlineOnly.contains(intent.type) && !SettingsService.instance.onlineAllowed) {
      final off = HaleyInternetOffer.instance.offer(trimmed,
          lead: intent.type == JarvisIntentType.webSearch && JarvisIntent.liveFactQuery(trimmed) != null
              ? 'I need the internet for that, and online features are off, so I will not guess.'
              : HaleyInternetOffer.lead);
      _lastJarvisSpeech = off;
      _phase = JarvisPhase.speaking;
      _statusMessage = 'ONLINE FEATURES OFF';
      notifyListeners();
      await _voice.speak(off);
      // She asked a question: go back to listening for the answer, and for longer than
      // an ordinary follow-up. Leaving the phase on "speaking" here dropped the owner's
      // spoken yes (Dec 6: "I tried to say yes, and it looks like it's stuck").
      if (origin == JarvisTurnOrigin.ownerTyped && !_localWake) {
        _phase = JarvisPhase.idle;
        notifyListeners();
      } else {
        await _startFollowUpListening(window: const Duration(seconds: 20));
      }
      return;
    }

    // A generated chat reply is saved only after it is delivered. The
    // classifier's placeholder is not what Haley said in the conversation.
    var chatDelivered = false;
    if (intent.type != JarvisIntentType.chat) {
      _dialogHistory.add({'role': 'user', 'content': trimmed});
      _dialogHistory.add({'role': 'assistant', 'content': intent.spoken});
      if (_dialogHistory.length > 10) _dialogHistory.removeRange(0, 2);
    }

    assert(_parityBlock('intent:${intent.type.name}'));
    switch (intent.type) {
      case JarvisIntentType.news:
      case JarvisIntentType.webSearch:
      case JarvisIntentType.weather:
      case JarvisIntentType.commute:
        await _presentLookUp(intent, trimmed);
        break;

      case JarvisIntentType.workflow:
        // A model label or filled-in argument is not a direct mode request.
        if (SentryWords.askOf(trimmed, armed: SentryService.instance.isArmed)
            case final ask?) {
          await _sentryTurn(ask);
          break;
        }
        final reply = await HaleyCardModes.answer(trimmed) ?? "I don't have a routine that matches that, so nothing changed.";
        _lastJarvisSpeech = reply;
        _phase = JarvisPhase.speaking;
        _statusMessage = 'ROUTINES';
        notifyListeners();
        await _voice.speak(reply);
        break;

      case JarvisIntentType.battery:
        _phase = JarvisPhase.thinking;
        _statusMessage = 'COMPUTING // BATTERY DIAGNOSTICS';
        notifyListeners();

        final battery =
            await JarvisToolsService.instance.getBatteryStatus();
        final level = battery['level'] as int;
        final isCharging = battery['isCharging'] as bool;
        final battReply = level >= 0 && level <= 100
            ? 'Your battery is at $level%${isCharging ? ' and charging' : ''}.${!isCharging && level <= 20 ? ' It is getting low; you may want to plug in.' : ''}'
            : 'Battery level telemetry is currently unavailable. Is there anything else I can check?';

        _lastJarvisSpeech = battReply;
        _phase = JarvisPhase.speaking;
        notifyListeners();
        await _voice.speak(battReply);
        break;

      case JarvisIntentType.datetime:
        _phase = JarvisPhase.speaking;
        _statusMessage = 'TEMPORAL DIAGNOSTICS';
        notifyListeners();

        final reply = HaleyLocalClock.reply(trimmed, JarvisToolsService.instance.clockFor);
        _lastJarvisSpeech = reply;
        notifyListeners();
        await _voice.speak(reply);
        break;

      case JarvisIntentType.torch:
        final result = await HaleyStandardCommands.switchTorch(trimmed);
        final reply = result?.spoken ??
            'Say turn the flashlight on or off. I have not changed it.';
        _lastJarvisSpeech = reply;
        _phase = JarvisPhase.speaking;
        _statusMessage = result == null ? 'FLASHLIGHT UNCHANGED'
            : !result.applied ? 'FLASHLIGHT UNAVAILABLE'
            : result.on ? 'TORCH ACTIVE' : 'TORCH OFFLINE';
        notifyListeners();
        await _voice.speak(reply);
        break;

      case JarvisIntentType.todo:
      case JarvisIntentType.notes:
        final queued = Zone.current[#haleyScreenSeveralSteps] == true || Zone.current[HaleyDocumentTools.turnKey] != null;
        final direct = (origin == JarvisTurnOrigin.ownerVoice || origin == JarvisTurnOrigin.ownerTyped) &&
            HaleyRuns.instance.active == null && trimmed == originalRouterWords;
        final result = await HaleyRouter.answerPersonalList(intent, trimmed,
            direct: direct, locked: HaleyExperience.locked, queued: queued);
        final said = result?.spoken ?? '';
        if (result?.result?['privateRead'] == true) {
          await HaleyOpenTurn.endPrivate(by: HaleyOpenTurn.screen, asked: HaleyAsk.current?.at);
        }
        _lastJarvisSpeech = result?.result?['privateRead'] == true ? _privately(said) : said;
        _phase = JarvisPhase.speaking;
        notifyListeners();
        await _voice.speak(said);
        break;

      // Shared non-list routes only show their phase and speak what HaleyRouter returns.
      case JarvisIntentType.routine:
      case JarvisIntentType.finance:
      case JarvisIntentType.sports:
      case JarvisIntentType.calendar:
        final working = HaleyRouter.working(intent, trimmed);
        if (working != null) {
          _phase = JarvisPhase.thinking;
          _statusMessage = working;
          notifyListeners();
        }
        final queued = Zone.current[#haleyScreenSeveralSteps] == true || Zone.current[HaleyDocumentTools.turnKey] != null;
        final routed = await HaleyRouter.answer(intent, trimmed, allowPrivateListRead: !queued) ?? '';
        final words = routed == HaleyCalendar.accessOffer
            ? HaleyPermissionOffer.instance.offer(routed)
            : routed;
        _lastJarvisSpeech = intent.type == JarvisIntentType.routine ? _privately(words) : words;
        _phase = JarvisPhase.speaking;
        notifyListeners();
        await _voice.speak(words);
        break;

      case JarvisIntentType.email:
        final lowerEmail = trimmed.toLowerCase();
        final isInboxCheck = lowerEmail.contains('read') ||
            lowerEmail.contains('check') ||
            lowerEmail.contains('inbox') ||
            lowerEmail.contains('what are') ||
            lowerEmail.contains('new') ||
            lowerEmail.contains('recent');

        String emailReply;
        if (isInboxCheck) {
          emailReply = _privately(HaleyHomeReads.say(await HaleyHomeReads.still(InboxService.instance.emails())));
        } else {
          final triage = await EmailTriageService.instance.triageEmail(trimmed);
          emailReply = '${triage.summary} Priority is flagged as ${triage.priority.name}. Would you like me to open a draft reply for you?';
        }

        _lastJarvisSpeech = emailReply;
        _phase = JarvisPhase.speaking;
        _statusMessage = 'EMAIL INBOX PROCESSED';
        notifyListeners();
        await _voice.speak(emailReply);
        break;

      case JarvisIntentType.message:
        final lowerMsg = trimmed.toLowerCase();
        final isSmsCheck = lowerMsg.contains('read') ||
            lowerMsg.contains('check') ||
            lowerMsg.contains('inbox') ||
            lowerMsg.contains('what are') ||
            lowerMsg.contains('recent message') ||
            lowerMsg.contains('new message') ||
            lowerMsg.contains('read my sms');

        final parsed = HaleyMessageRoute.read(trimmed) != null;
        // The unparsed inbox still wins before loose wording, but an operation never runs twice.
        final texting = !triedMessage && (parsed || !isSmsCheck) ? await answerSharedMessageTurn(trimmed) : null;
        if (texting != null) {
          await _deliverMessageTurn(texting);
        } else if (isSmsCheck) {
          final smsReply = _privately(HaleyHomeReads.say(await HaleyHomeReads.still(InboxService.instance.messages(app: HaleyChatReply.appIn(trimmed)))));
          _lastJarvisSpeech = smsReply;
          _phase = JarvisPhase.speaking;
          _statusMessage = 'SMS INBOX PROCESSED';
          notifyListeners();
          await _voice.speak(smsReply);
        } else if (RegExp(r'\b(?:write|draft|compose|come up with|word)\b', caseSensitive: false).hasMatch(trimmed)) {
          // Only when asked to write it: "draft a text to my boss about the delay".
          final draftText = await MessageDraftingService.instance.draftMessageContent(prompt: trimmed);
          final reply = 'Here is the draft: "$draftText". I am opening it for you to review; nothing is sent until you send it.';
          _lastJarvisSpeech = reply;
          _phase = JarvisPhase.speaking;
          _statusMessage = 'MESSAGE DRAFT PREPARED';
          notifyListeners();
          await _voice.speak(reply);
          await MessageDraftingService.instance.dispatchDraft(
            MessageDraft(
              channel: trimmed.toLowerCase().contains('whatsapp') ? MessageChannel.whatsapp : MessageChannel.sms,
              recipient: '',
              body: draftText,
            ),
          );
        } else {
          // Never her own words in the owner's text (owner, Dec 8): she asks for theirs.
          const ask = 'Who should I text, and what should it say?';
          _lastJarvisSpeech = ask;
          _phase = JarvisPhase.speaking;
          _statusMessage = 'MESSAGE';
          notifyListeners();
          await _voice.speak(ask);
        }
        break;

      case JarvisIntentType.vision:
        final isScreen = trimmed.toLowerCase().contains('screen');
        if (!isScreen) {
          // Looking with the camera is Haley's live camera (owner, Dec 9: Camera look merged).
          await _liveCameraTurn(HaleyLiveCamera.lookFor(JarvisIntentType.vision, trimmed)!);
          return;
        }
        // The inherited intent must not pass the accessibility tree or its
        // answer to an online model or speech provider.
        final stopped = _stopsSaid, epoch = _localEpoch;
        final ownerDirect = origin.isOwnerInput || HaleyAsk.current?.source == AskSource.ownerTap;
        bool stillLooking() => ownerDirect && stopped == _stopsSaid && !HaleyExperience.locked &&
            (!localWake || (_localWake && epoch == _localEpoch));
        if (!stillLooking()) return;
        _phase = JarvisPhase.thinking;
        _statusMessage = 'SUMMARIZING SCREEN';
        notifyListeners();
        final analysis = await ProactiveAgentService.instance
            .analyzeCurrentScreen(active: stillLooking);
        if (analysis == null || !stillLooking()) {
          _phase = JarvisPhase.idle;
          notifyListeners();
          return;
        }
        final words = analysis == JarvisToolsService.screenControlOffer
            ? HaleyPermissionOffer.instance.offer(analysis) : analysis;
        _lastJarvisSpeech = _privately(words);
        _phase = JarvisPhase.speaking;
        _statusMessage = 'SCREEN SUMMARY';
        notifyListeners();
        await _voice.speak(words, privateAccount: true);
        if (stillLooking()) await _startFollowUpListening();
        return; // Private screen words do not enter conversation history.

      case JarvisIntentType.smartHome:
        _phase = JarvisPhase.thinking;
        _statusMessage = 'SMART HOME IOT // DISPATCHING';
        notifyListeners();

        final reply = await SmartHomeService.instance.handleVoiceCommand(trimmed);
        _lastJarvisSpeech = reply;
        _phase = JarvisPhase.speaking;
        _statusMessage = 'SMART HOME ACTIVE';
        notifyListeners();
        await _voice.speak(reply);
        break;

      case JarvisIntentType.macro:
        // The classifier does not grant permission to record. Only the
        // owner's actual macro words can start, finish, or replay one.
        final owner = origin.isOwnerInput || localWake;
        final macroReply = !owner
            ? 'Ask for that macro directly in Haley.'
            : wantsSharedMacroReplay(trimmed)
            ? (await answerSharedMacroReplay(trimmed, withoutScreen: false))?.spoken
            : HaleyHeadlessTurn.macroWants(trimmed)
            ? await HaleyHeadlessTurn.macroAnswer(trimmed)
            : null;
        final reply = macroReply ?? 'Say "record macro" and a name, or "save macro" while I am watching.';
        _lastJarvisSpeech = reply;
        _phase = JarvisPhase.speaking;
        notifyListeners();
        await _voice.speak(reply);
        break;

      case JarvisIntentType.airGestures:
        _phase = JarvisPhase.thinking;
        _statusMessage = 'AIR GESTURES';
        notifyListeners();
        final gestureReply = await AirGestureService.instance.answer(trimmed);
        _lastJarvisSpeech = gestureReply;
        _phase = JarvisPhase.speaking;
        notifyListeners();
        await _voice.speak(gestureReply);
        break;

      case JarvisIntentType.chargingTelemetry:
        _phase = JarvisPhase.thinking;
        _statusMessage = 'CHARGING READOUT';
        notifyListeners();
        ChargingTelemetryService.instance.showCinematicHud.value = true;
        final chargingReport = await ChargingTelemetryService.instance.getSpokenTelemetry();
        _lastJarvisSpeech = chargingReport;
        _phase = JarvisPhase.speaking;
        notifyListeners();
        await _voice.speak(chargingReport);
        break;

      case JarvisIntentType.polyglotDiplomat:
        _phase = JarvisPhase.thinking;
        _statusMessage = 'LIVE INTERPRETER';
        notifyListeners();
        final between = PolyglotDiplomatService.instance;
        await between.prepare(HaleyInterpreterWords.ask(command) ?? const []);
        final ears = await between.hasEars();
        final transAck = ears
            ? 'I am interpreting between ${between.sourceLanguage} and ${between.targetLanguage}. Just talk, one at a time.'
            : 'The live interpreter is open. It can only hear English until its model for other languages is on the phone. '
                'Get hearing on its page downloads it.';
        _lastJarvisSpeech = transAck;
        _phase = JarvisPhase.speaking;
        notifyListeners();
        await _voice.speak(transAck);
        _showModalSafely(PolyglotDiplomatDialog(start: ears));
        break;

      case JarvisIntentType.codeBlack:
        _phase = JarvisPhase.thinking;
        _statusMessage = 'CODE BLACK // HARDWARE LOCKOUT';
        notifyListeners();
        await CodeBlackService.instance.arm();
        _phase = JarvisPhase.idle;
        notifyListeners();
        break;

      case JarvisIntentType.floatingCopilot:
        _phase = JarvisPhase.thinking;
        _statusMessage = 'FLOATING BUBBLE';
        notifyListeners();
        final copilotReply = (await answerFloatingBubble(trimmed))?.spoken ??
            'Say "show the floating bubble" or "hide the floating bubble."';
        _lastJarvisSpeech = copilotReply;
        _phase = JarvisPhase.speaking;
        notifyListeners();
        await _voice.speak(copilotReply);
        break;

      case JarvisIntentType.airspaceRadar:
        _phase = JarvisPhase.thinking;
        _statusMessage = 'AIRSPACE & SATELLITE RADAR';
        notifyListeners();
        _showModalSafely(const AirspaceRadarDialog());
        final radarReport = await AirspaceRadarService.instance.getSpokenAirspaceReport();
        _lastJarvisSpeech = radarReport;
        _phase = JarvisPhase.speaking;
        notifyListeners();
        await _voice.speak(radarReport);
        break;

      case JarvisIntentType.multiTaskDump:
        // Compatibility with older classifiers: the regular queue owns
        // explicit lists. A model label is not a second way to run them.
        final help = await answerRetiredMultitaskHelp(trimmed);
        final reply = help?.spoken ??
            'Tell me what you want me to do first, and put and then between separate requests.';
        _lastJarvisSpeech = reply;
        _phase = JarvisPhase.speaking;
        _statusMessage = 'QUEUE HELP';
        notifyListeners();
        await _voice.speak(reply);
        break;

      case JarvisIntentType.opticalSolver:
        await _liveCameraTurn('open my camera and solve this');
        return;

      case JarvisIntentType.networkAudit:
        _phase = JarvisPhase.thinking;
        _statusMessage = 'NETWORK SECURITY AUDIT';
        notifyListeners();
        _showModalSafely(const NetworkAuditDialog());
        final netReport = await NetworkAuditService.instance.getSpokenAuditReport();
        _lastJarvisSpeech = netReport;
        _phase = JarvisPhase.speaking;
        notifyListeners();
        await _voice.speak(netReport);
        break;

      case JarvisIntentType.system:
        await _handleSystemCommand(intent.systemCommand ?? '', intent.spoken);
        break;

      // A multi-step request is a goal like any other: the goal loop runs it for real.
      case JarvisIntentType.multistep:
      case JarvisIntentType.action:
        final goal = intent.actionGoal ?? trimmed;

        // The owner's "ask before sensitive actions" switch: one question like any other, whose yes
        // does exactly this. What has its own question (a text, a delete) never comes this way.
        if (await HaleyScreenGoal.question(goal) case final ask?) {
          _statusMessage = 'WAITING FOR YOUR YES';
          await _askGoal(goal, ask.words, always: ask.always, quiet: '');
          return;
        }

        await _doGoal(goal, intent.spoken);
        break;

      case JarvisIntentType.chat:
        String chatAnswer = intent.spoken;
        if (chatAnswer.trim().isEmpty ||
            chatAnswer.length < 25 ||
            chatAnswer.toLowerCase().contains('at your service') ||
            chatAnswer.toLowerCase().contains('what would you like me to do')) {
          _phase = JarvisPhase.thinking;
          _statusMessage = 'PROCESSING // NEURAL CORE';
          notifyListeners();
          Future<String> write(void Function(String words)? onWords) =>
              _ai.chat(message: trimmed, history: _dialogHistory, inFull: true, onWords: onWords);
          final voice = _voice.telling;
          if (voice == null) {
            chatAnswer = await write(null);
          } else {
            final told = await haleyTell<bool>(
              question: trimmed,
              write: write,
              voice: voice,
              stopWriting: _ai.stopWriting,
              show: (soFar) {
                _phase = JarvisPhase.speaking;
                _showTold(soFar);
              },
            );
            chatAnswer = told.text;
            if (told.end != null) {
              _lastJarvisSpeech = chatAnswer;
              chatDelivered = told.end == true;
              _statusMessage = 'VOCAL RESPONSE COMPLETE';
              notifyListeners();
              break;
            }
          }
        }
        // Model text either way (the intent's own line or a chat answer): never a claimed action.
        chatAnswer = honestChatReply(chatAnswer, question: trimmed);
        _lastJarvisSpeech = chatAnswer;
        _phase = JarvisPhase.speaking;
        _statusMessage = 'VOCAL RESPONSE COMPLETE';
        notifyListeners();
        await _voice.speak(chatAnswer);
        chatDelivered = true;
        break;
    }

    if (chatDelivered && origin.isOwnerInput && chatBoundary != null && await _syncChatBoundary() == chatBoundary &&
        still() && !HaleyExperience.locked &&
        !HaleyHeadlessTurn.private(trimmed) &&
        HaleyQuestions.instance.current == null && _lastJarvisSpeech.trim().isNotEmpty) {
      _dialogHistory.addAll([
        {'role': 'user', 'content': trimmed},
        {'role': 'assistant', 'content': _lastJarvisSpeech},
      ]);
      if (_dialogHistory.length > 10) _dialogHistory.removeRange(0, 2);
    }

    // Conversation memory (encrypted), and "want me to remember that…?" when the owner said
    // something worth keeping (HaleyMemory; saved only on a yes or Always allow).
    await _afterTurn(trimmed, _lastJarvisSpeech, origin);

    // Follow-up hands-free continuous listening
    await _startFollowUpListening();
  }

  /// A goal that waits for the owner's yes, exactly as it was read back.
  ({String goal, DateTime until})? _goalAsked;

  Future<void> _askGoal(String goal, String words, {String? always, String? quiet}) async {
    final it = _goalAsked = (goal: goal, until: DateTime.now().add(const Duration(seconds: 90)));
    final said = HaleyQuestions.instance.ask('goal', words,
        waiting: () => identical(_goalAsked, it) && DateTime.now().isBefore(it.until), drop: () => _goalAsked = null,
        verbs: const {'try again', 'please'}, always: always, quiet: quiet);
    _lastJarvisSpeech = said;
    _phase = JarvisPhase.speaking;
    notifyListeners();
    if (said.isNotEmpty) await _voice.speak(said);
    await _startFollowUpListening();
  }

  /// The answer to [_askGoal]; null when [said] is none.
  Future<bool> _goalAnswered(String said) async {
    final it = _goalAsked;
    _goalAsked = null;
    if (it == null || !DateTime.now().isBefore(it.until)) return false;
    switch (HaleyReply.read(said, verbs: const {'try again', 'please'})) {
      case null:
        return false;
      case HaleyReply.no:
        _lastJarvisSpeech = 'Okay, I left it.';
        _phase = JarvisPhase.speaking;
        notifyListeners();
        await _voice.speak(_lastJarvisSpeech);
        _phase = JarvisPhase.idle;
        notifyListeners();
      case HaleyReply.yes || HaleyReply.always:
        await _doGoal(it.goal, '');
        if (_goalAsked == null) await _startFollowUpListening();
    }
    return true;
  }

  Future<void> _doGoal(String goal, String spoken, {String? telegramChatId, bool announce = true}) async {
    if (!announce) {
      await _executor.executeTask(goal, telegramChatId: telegramChatId);
      return;
    }
    _currentTaskGoal = goal;
    final ack = spoken.isNotEmpty
        ? spoken
        : 'Right away. I will take care of that on your device right now.';
    _lastJarvisSpeech = ack;
    _phase = JarvisPhase.speaking;
    _statusMessage = 'PROTOCOL ENGAGED // $goal'.toUpperCase();
    notifyListeners();

    // 1. Speak acknowledgment completely
    await _voice.speak(ack);

    // 2. Execute automation task on device
    _phase = JarvisPhase.executing;
    notifyListeners();
    final status = await _executor.executeTask(goal);

    // 3. Deliver completion with caring follow-up
    _phase = JarvisPhase.speaking;
    if (status == TaskStatus.success) {
      final successSpeech = _executor.ownerPrompt ??
          'I have completed that task for you. Is there anything else you need?';
      _lastJarvisSpeech = successSpeech;
      _statusMessage = 'PROTOCOL FINISHED // SUCCESS';
      notifyListeners();
      await _voice.speak(successSpeech);
    } else if (status == TaskStatus.waitingForOwner) {
      final message = _executor.ownerPrompt ?? 'I need your input to continue.';
      _lastJarvisSpeech = message;
      _statusMessage = 'WAITING FOR YOU';
      notifyListeners();
      // The executor speaks this itself only for screen-control runs.
      if (!SettingsService.instance.voiceFeedback || _executor.lastRunDocsOnly) {
        await _voice.speak(message);
      }
    } else if (status == TaskStatus.cancelled) {
      const cancelledSpeech = HaleyScreenGoal.gone;
      _lastJarvisSpeech = cancelledSpeech;
      _statusMessage = 'PROTOCOL CANCELLED';
      notifyListeners();
      await _voice.speak(cancelledSpeech);
    } else {
      _statusMessage = 'PROTOCOL FAILED';
      await _askGoal(goal, HaleyScreenGoal.failed);
    }
  }

  /// Orders whose words are enough, each done in one place: no model is asked what they mean.
  static const _fixedOrders = {
    JarvisIntentType.vision, JarvisIntentType.smartHome, JarvisIntentType.airGestures, JarvisIntentType.chargingTelemetry,
    JarvisIntentType.polyglotDiplomat, JarvisIntentType.codeBlack, JarvisIntentType.airspaceRadar, JarvisIntentType.opticalSolver,
    JarvisIntentType.networkAudit, JarvisIntentType.battery, JarvisIntentType.torch, JarvisIntentType.system,
  };

  /// Requests read from their words alone, with a tool that answers them; the wake card has the same.
  static const _ownTools = {
    ...HaleyRouter.withoutScreen, JarvisIntentType.weather, JarvisIntentType.news,
  };

  /// A question that begins like one about the world but asks for what a tool has now: "what's the
  /// weather", "what's on my list". "How does weather work", "what is bitcoin" and "what are the rules
  /// of cricket" are not that.
  @visibleForTesting
  static bool asksForNow(String said, JarvisIntentType type) {
    final t = said.toLowerCase().trim();
    if (!RegExp(r"^what(?:'s|s| is| are) (?:the|on|in|my|next|new|today's|tomorrow's)\b").hasMatch(t)) return false;
    return !const {JarvisIntentType.finance, JarvisIntentType.sports}.contains(type) ||
        RegExp(r'\b(?:prices?|worth|scores?|today|tonight|right now|now|results?)\b').hasMatch(t);
  }

  /// Words no rule took, about to be answered as talk: the same router as on the wake card looks
  /// whether they ask for one of her skills. So far it runs only what looks or opens; for anything
  /// else, and for plain talk, null, and the turn goes on as it did.
  ///
  /// [still]: this request is still the one being answered. The model may think for a while, and
  /// nothing is run or asked for a request that was stopped or replaced meanwhile. The
  /// words go to the online model only where they would go there as talk anyway.
  void _rememberWakeAnswer(String said, String answer) {
    _localHistory.addAll([{'role':'user','content':said},{'role':'assistant','content':answer}]);
    _localHistoryEnded = DateTime.now();
    if (_localHistory.length > 6) _localHistory.removeRange(0, 2);
    // Store the spoken turn without sending a memory/tidy prompt to the screen voice.
    unawaited(HaleyMemory.instance.afterTurn(said, answer).catchError((Object _) => null));
  }

  Future<({({String text, bool generated, bool remember})? reply, T? end})>
      _speakRouted<T extends Object>(String said, bool Function() still, HaleyTellingVoice<T>? voice) async {
    if (voice == null) {
      var preview = '';
      final reply = await _routed(said, still: still, onWords: (piece) {
        if (!still()) return;
        preview = preview.isEmpty ? piece : '$preview $piece';
        _showTold(preview);
      });
      return (reply: reply, end: null);
    }
    ({String text, bool generated, bool remember})? reply;
    final told = await haleyTell<T>(
      question: said,
      write: (onWords) async {
        reply = await _routed(said, still: still, onWords: onWords);
        return reply?.text ?? '';
      },
      voice: voice,
      stopWriting: _ai.stopWriting,
      show: (words) { if (still()) _showTold(words); },
    );
    final routed = reply;
    return (reply: routed == null ? null :
        (text: told.text, generated: routed.generated, remember: routed.remember), end: told.end);
  }

  Future<({String text, bool generated, bool remember})?> _routed(
      String said, {required bool Function() still, void Function(String)? onWords}) async {
    ({String text, bool generated, bool remember}) direct(String text) =>
        (text: text, generated: false, remember: false);
    // The card sends these here; with nothing open for them, her screen says what they need.
    final only = HaleyScreenOnly.find(said);
    if (only != null) return direct(only.say);
    // A memory question is answered from the owner's own words, before any router rewording
    // ("what is my dog name" was restated as "what is my name", phone, Dec 15).
    if (OwnerMemory.commandOf(said) == MemoryCommand.read) {
      if (HaleyExperience.locked) return direct('Unlock to read saved memory.');
      final known = await HaleyMemory.instance.answerQuestion(said);
      if (!still()) return null;
      if (HaleyExperience.locked) return direct('Unlock to read saved memory.');
      if (known != null) return direct(known);
    }
    final here = HaleyIntercepts.instance?.byId;
    if (here == null) return null;
    final screen = HaleyHeadlessTurn.routerScreen();
    final consult = !_inStep && !HaleyExperience.locked && !HaleyHeadlessTurn.private(said) &&
        HaleyHeadlessTurn.restateForTest == null ? HaleyConsult(
        _localWake ? _localHistoryNow() : List.of(_dialogHistory), still,
        prepare: _localWake ? () => _recall(said) : null,
        onWords: onWords, canOffer: (skill) => offersConversationTool(skill, here)) : null;
    final p = await pickSkill(said, conversation:consult, screen: screen.label, onScreen: screen.skills,
        apps: () => HaleyHeadlessTurn.launcherNamesMentioned(said), talkFirst: true,
        mayOnline: HaleyHeadlessTurn.mayRouteOnline(said, unlocked: !HaleyExperience.locked, inStep: _inStep),
        ask: HaleyHeadlessTurn.restateForTest);
    if (p == null || !still()) return null;
    if (consult?.answer case final String answer) {
      return (text: answer, generated: true, remember: true);
    }
    if (consult?.rejected == true) return direct(HaleyConsult.unavailable);
    if (p.noModel && !_inStep && (p.cued != null || HaleyHeadlessTurn.isJob(said))) {
      // Another question of hers is waiting for a yes or no: no second one beside it.
      final waiting = _wakeMemory?.awaitingAnswer == true || typedMemoryReadBack != null || HaleyMemory.instance.awaitingAnswer ||
          HaleyLook.instance.awaitingAnswer || HaleyPermissionOffer.instance.waiting;
      final prompt = waiting ? null : askWhichSkill(said, p, here, notOn: OpPlace.cardOnly);
      return prompt == null ? null : direct(prompt);
    }
    final skill = p.pick?.skill;
    if (skill == null) return null;
    var ran = await runSkillById(skill, said, here);
    if (still() && ran.mayTryNext && said != p.pick!.request &&
        (consult == null || !HaleySkillRouter.confirmFirst(skill, p.pick!.request))) {
      ran = await runSkillById(skill, p.pick!.request, here);
    }
    if (!still()) return null;
    if (ran.mayTryNext) {
      if (routedRepairSkill(skill) && !_inStep && !HaleyExperience.locked) {
        final repaired = await repairRoutedAction(skill, said, p.pick!.request, here,
            active: () => still() && !HaleyExperience.locked);
        if (!still()) return null;
        return direct(repaired ?? routedRepairUnavailable(skill));
      }
      return p.why == 'conversation' ? direct(HaleyConsult.unavailable) : null;
    }
    // Never store arbitrary routed output or pass it to a model. The allowlist is ops-based,
    // not guessed from the owner's phrasing. Only clean dictionary data can be reworded.
    if (ran.op != 'dictionary' || ran.extra.isNotEmpty || ran.choices.isNotEmpty ||
        (!ran.worked && ran.state != TurnState.unreported) || HaleyHeadlessTurn.private(said)) {
      return direct(ran.spoken);
    }
    final words = await consult?.finish(said, ran) ?? ran.spoken;
    return (text: words, generated: false, remember: true);
  }

  /// Picks the memories for [request] (word match, on-phone meaning match, recency).
  Future<void> _recall(String request) async {
    try {
      await HaleyMemory.instance.prepare(request).timeout(const Duration(milliseconds: 900));
    } on Object {
      // Memory locked, busy or slow: answer without it.
    }
  }

  /// After an answered owner turn: the episode is kept, and a short question follows when
  /// something worth remembering came up (or a once-a-day tidy note).
  Future<void> _afterTurn(String said, String answer, JarvisTurnOrigin origin) async {
    if (origin == JarvisTurnOrigin.proactive || origin == JarvisTurnOrigin.external) return;
    String? line;
    try {
      line = await HaleyMemory.instance.afterTurn(said, answer) ?? HaleyMemory.instance.takeTidyNote();
    } on Object {
      line = null;
    }
    if (line == null) return;
    _lastJarvisSpeech = line;
    _phase = JarvisPhase.speaking;
    notifyListeners();
    await _voice.speak(line);
  }

  Future<void> _handleSystemCommand(String cmd, String spoken) async {
    final speech = spoken.isNotEmpty ? spoken : PersonalityService.instance.getGeneralAck();
    _lastJarvisSpeech = speech;
    _phase = JarvisPhase.speaking;
    _statusMessage = 'SYSTEM OVERRIDE // $cmd'.toUpperCase();
    notifyListeners();

    await _voice.speak(speech);

    switch (cmd) {
      case 'volume_up':
        await _system.volumeUp();
        break;
      case 'volume_down':
        await _system.volumeDown();
        break;
      case 'mute':
        await _system.setMuted(true);
        break;
      case 'unmute':
        await _system.setMuted(false);
        break;
      case 'brightness_up':
        final current = await _system.getBrightness() ?? 0.5;
        await _system.setBrightness((current + 0.2).clamp(0.0, 1.0));
        break;
      case 'brightness_down':
        final current = await _system.getBrightness() ?? 0.5;
        await _system.setBrightness((current - 0.2).clamp(0.0, 1.0));
        break;
      case 'screenshot':
        await _automation.takeScreenshotBase64();
        break;
      case 'home':
        await _automation.pressHome();
        break;
      case 'back':
        await _automation.pressBack();
        break;
    }

    if (_shouldListenContinuously) {
      _standDown();
    }
  }

  /// Resolves the exact top YouTube video ID for instant playback without search friction.
  Future<String?> _resolveTopYouTubeVideoId(String query) async {
    try {
      final url = Uri.parse(
        'https://www.youtube.com/results?search_query=${Uri.encodeComponent(query)}',
      );
      final resp = await http.get(url, headers: {
        'User-Agent':
            'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36',
      }).timeout(const Duration(seconds: 4));
      if (resp.statusCode == 200) {
        final match =
            RegExp(r'watch\?v=([a-zA-Z0-9_-]{11})').firstMatch(resp.body);
        if (match != null) {
          return match.group(1);
        }
      }
    } catch (e) {
      debugPrint('[JarvisService] YouTube top video lookup error (${e.runtimeType})');
    }
    return null;
  }
}

/// Exact typed memory read-back for the owner chat UI host.
final class TypedMemoryReadBack {
  const TypedMemoryReadBack({
    required this.id,
    required this.text,
    this.armed = false,
  });
  final String id;
  final String text;
  final bool armed;
  TypedMemoryReadBack copyArmed() =>
      TypedMemoryReadBack(id: id, text: text, armed: true);
}
