import 'system_control_service.dart';
import 'haley_studio_bridge.dart';
import 'haley_files_view.dart';
import 'proactive_agent_service.dart';
import 'haley_home_voice.dart';
import 'haley_own_settings.dart';
import 'haley_macro_words.dart';
import 'haley_local_clock.dart';
import 'airspace_radar_service.dart';
import 'haley_approvals.dart';
import 'haley_ask.dart';
import 'haley_internet_offer.dart';
import 'haley_permission_offer.dart';
import 'haley_sound_removal_offer.dart';
import 'haley_nearby_voice.dart';
import 'haley_name_match.dart';
import 'haley_learned_meaning.dart';
import 'haley_picture_options.dart';
import 'haley_picture_board.dart' show HaleyPictureBoard;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:flutter/foundation.dart' show debugPrint, visibleForTesting;
import 'haley_experience.dart';
import 'haley_reply_claims.dart';
import 'haley_fact_fallback.dart';
import 'haley_output_history.dart';
import 'haley_file_actions.dart';
import 'haley_sensor_record.dart' show HaleySensorRecord;
import 'haley_sensor_fall.dart';
import 'haley_calendar.dart';
import 'haley_captures.dart';
import 'hermes_evolution_service.dart';
import 'personality_service.dart';
import 'haley_media_control.dart';
import 'haley_listening_order.dart';
import 'haley_open_then.dart';
import 'haley_screen_goal.dart';
import 'haley_screen_only.dart';
import 'sound_radar_service.dart' show AcousticRequest;
import 'haley_email_route.dart';
import 'haley_home_reads.dart';
import 'haley_look_up.dart';
import 'haley_otp.dart';
import '../models/task_step.dart';
import 'haley_work.dart';
import 'haley_job_queue.dart';
import 'haley_chat_reply.dart';
import 'haley_message_route.dart';
import 'haley_multi_request.dart';
import 'haley_run.dart';
import 'haley_single_run.dart';
import '../theme/haley_look.dart';
import 'haley_phrasing.dart';
import 'dart:async';
import 'dart:convert';
import 'package:crypto/crypto.dart';

import 'package:flutter/services.dart';

import 'haley_audio_voice_adapter.dart';
import 'haley_audio_voice_intent.dart';
import 'notes_knowledge_service.dart';
import 'haley_online_audio.dart';
import 'haley_image_voice_intent.dart';
import 'haley_skill_book.dart';
import 'haley_photo_trash.dart';
import 'haley_pictures.dart' show haleyPictureBoard;
import 'haley_media_studio.dart' show HaleyMediaStudio;
import 'haley_ops.dart';
import 'haley_skill_run.dart';
import 'haley_skill_router.dart';
import 'haley_skill_phone.dart';
import 'haley_taught_skill.dart';
import 'macro_recorder_service.dart';
import 'haley_pipeline_store.dart';
import 'haley_voice_runtime.dart';
import 'workflow_service.dart';
import 'haley_translation.dart';
import 'jarvis_tools_service.dart';
import 'app_launcher_service.dart';
import 'explicit_media_route.dart';
import 'haley_memory.dart';
import 'haley_files_access.dart';
import 'owner_memory.dart';
import 'haley_model_pick_voice.dart';
import 'haley_model_vault_voice.dart';
import '../pipeline_studio/studio_session.dart';
import 'haley_app_control.dart';
import 'jarvis_memory_gate.dart';
import 'memory_backend_channel.dart';
import 'haley_first_slice.dart';
import 'haley_pc_link.dart';
import 'haley_live_camera.dart';
import 'haley_shared_files.dart';
import 'haley_saved_workflow_inventory.dart';
import 'haley_account_route.dart';
import 'haley_web_download.dart';
import 'haley_intercepts.dart' show HaleyIntercepts, HaleyTurnResult;
import 'haley_code_voice.dart';
import 'haley_notes_check.dart';
import 'haley_shell.dart';
import 'haley_companion_commands.dart';
import 'haley_notification_digest.dart';
import 'haley_document_tools.dart';
import 'haley_document_voice.dart' show matchChartEmailDraft, matchOpenDocumentFind, openDocumentFindQueueLabel, openDocumentFindQueueNote;
import 'haley_home_document_chart.dart';
import 'haley_heard.dart';
import 'haley_photo_search.dart';
import 'haley_dictation.dart';
import 'haley_document_workspace.dart' show HaleyDocumentWorkspace;
import 'task_executor.dart';
import '../models/task_history_entry.dart' show TaskStatus;
import 'ai_service.dart';
import 'air_gesture_service.dart';
import 'haley_place_hours.dart';
import 'haley_continuation.dart';
import 'haley_router.dart';
import 'haley_standard_commands.dart';
import 'haley_place_reminders.dart';
import 'haley_screen_help.dart';
import 'haley_undo.dart';
import 'haley_voice_id.dart';
import 'screen_automation_service.dart';
import 'settings_service.dart';
import 'haley_online_pictures.dart';
import 'haley_questions.dart';

/// One owner turn answered without Haley's screen (the headless engine, see
/// HaleyHeadless.java and HaleyHeadlessChannels.kt). It reuses the app's own intent
/// reading and services; an ability is added here only once its native side works
/// without an Activity. Anything else returns handled=false and the wake panel
/// carries on as before.
///
/// Quick answers (time, device readings, Haley's library, translation) come back in
/// the turn. Long jobs (a picture, a sound, a song) answer at once that they started,
/// keep running while Haley's screen stays closed, and report when done through
/// `announce` (a notification, and the panel if it is up).
///
/// Hard rule: `spoken` is produced only from a result a service returned, never from
/// the chat model.
typedef HeadlessCall = Future<Object?> Function(String method, [Object? args]);
typedef HeadlessAnswer = Future<String?> Function(String said);

/// A document step of the turn; null when it is not for the document tools.
typedef HeadlessDocuments = Future<HaleyTurnResult?> Function(String said);

class HaleyHeadlessTurn {
  /// Card answers the phone's model is writing now.
  static int _writing = 0;

  HaleyHeadlessTurn({
    HeadlessCall? deviceFacts,
    HeadlessCall? images,
    HeadlessCall? audio,
    HaleyOnlineAudio Function()? onlineAudioForTest,
    void Function(Map<String, Object?> news)? announce,
    List<({bool Function(String) wants, HeadlessAnswer answer})>? quick,
    String Function()? now,
    HaleyCodeVoice? coding,
    Future<HaleyJobQueue?> Function()? jobs,
    Future<void> Function(int count)? pendingJobs,
    HeadlessDocuments? documentReply,
    HeadlessDocuments? documentGoal,
    Duration stepQuick = HaleyRuns.quick,
  })  : _stepQuick = stepQuick, _jobs = jobs ?? HaleyJobQueue.shared,
        // Keep the public callback name for existing callers.
        // ignore: prefer_initializing_formals
        _pendingJobs = pendingJobs,
        _docReply = documentReply ?? pendingDocumentReply,
        _docGoal = documentGoal ?? documentGoalTurn,
        _facts = deviceFacts ?? const MethodChannel('com.local.haley/device_facts').invokeMethod<Object?>,
        _imagesGiven = images,
        _audioAdapter = HaleyAudioVoiceAdapter(
            call: audio ?? const MethodChannel('com.local.haley/generated_audio').invokeMethod<Object?>),
        _onlineAudio = onlineAudioForTest ?? HaleyOnlineAudio.new,
        _announce = announce ?? _toNative,
        _quick = quick == null ? _defaultQuick(coding) : [
          for (final q in quick)
            (op: '', wants: q.wants, answer: (String t) async {
              final words = await q.answer(t);
              return words == null ? null : HaleyTurnResult(words);
            }),
        ],
        _now = now == null ? JarvisToolsService.instance.clockFor : ((_) => now());

  static const _port = MethodChannel('com.local.haley/headless_turn');
  static const _previewToken = #haleyConsultPreviewToken;

  static void _beginConsultWrite() {
    _writing++;
    final token = Zone.current[_previewToken];
    if (token is int) {
      _port.invokeMethod<void>('announce', {'kind':'consultPreview','token':token,'started':true})
          .catchError((Object _) {});
    }
  }

  static void Function(String)? get _consultPreview {
    final token = Zone.current[_previewToken];
    if (token is! int) return null;
    var written = '';
    return (String piece) {
      written = written.isEmpty ? piece : '$written $piece';
      if (written.length > 3500) written = written.substring(0, 3500);
      _port.invokeMethod<void>('announce', {'kind':'consultPreview','token':token,'text':written})
          .catchError((Object _) {});
    };
  }
  static HaleyHeadlessTurn? _instance;

  final Duration _stepQuick;
  final HeadlessDocuments _docReply;
  final HeadlessDocuments _docGoal;
  final HeadlessCall _facts;
  final HeadlessCall? _imagesGiven;
  final HaleyAudioVoiceAdapter _audioAdapter;
  final HaleyOnlineAudio Function() _onlineAudio;
  final void Function(Map<String, Object?>) _announce;
  final List<OpAnswerer> _quick;
  final String Function(String asked) _now;

  /// The one queue shared with the other engine (Haley's screen or the windowless one);
  /// null where there is no app storage, and then this engine's own line is all there is.
  final Future<HaleyJobQueue?> Function() _jobs;
  final Future<void> Function(int count)? _pendingJobs;
  int _reservations = 0;

  /// The long jobs in line (one is made at a time).
  Future<void>? job;


  /// The long job started last, for the step that asked for it.
  HaleyLongJob? lastJob;

  /// Every long job not yet finished, in the order they will be made.
  final List<HaleyLongJob> _line = [];

  void _moved() {
    for (final j in _line) {
      j.onChange?.call();
    }
  }

  // At most one in-process observation. No transcript, response or deferred
  // job survives the active panel. It cannot confer permission.
  static Object? _nativeHistoryPending;
  static ({Object tag, String id, String digest, AskSource source, int epoch, int session,
    Stopwatch age, HistoryWriteFence fence})? _nativeHistory;
  static final _nativeHistoryId = RegExp(r'^[0-9a-f]{32}$');
  static const _nativeHistoryLifetime = Duration(minutes: 4);

  static void _dropNativeHistory() {
    _nativeHistoryPending = null;
    _nativeHistory = null;
  }

  static Future<void> _beginNativeHistory(Object? args) async {
    _dropNativeHistory();
    if (!cardUnlocked || args is! Map) return;
    final id = args['turnId'], words = args['words'];
    final source = AskSource.values.asNameMap()[args['by']];
    if (id is! String || !_nativeHistoryId.hasMatch(id) ||
        words is! String || words.trim().isEmpty || words.length > 2000 ||
        (source != AskSource.ownerVoice && source != AskSource.ownerTyped) ||
        _lockedAsk(words) || OwnerMemory.commandOf(words) != MemoryCommand.none ||
        HaleyMemory.mayRecall(words) || HaleyMemory.instance.wantsVoice(words)) return;
    final tag = _nativeHistoryPending = Object();
    final epoch = _lockEpoch, session = HaleyDocumentTools.sessionGeneration;
    final age = Stopwatch()..start();
    bool ended() => !cardUnlocked || epoch != _lockEpoch ||
        session != HaleyDocumentTools.sessionGeneration ||
        !identical(_nativeHistoryPending, tag);
    final hub = HaleyMemory.instance;
    await hub.init();
    if (ended() || !await hub.nativeHistoryAllowed() || ended()) return;
    final memory = await hub.memory();
    final fence = await memory?.observeHistoryWrite(id);
    if (fence == null || ended() || !hub.isOn('conversations') ||
        age.elapsed >= _nativeHistoryLifetime) return;
    _nativeHistory = (tag: tag, id: id, digest: sha256.convert(utf8.encode(words)).toString(),
        source: source!, epoch: epoch, session: session, age: age, fence: fence);
  }

  static Future<void> _completeNativeHistory(Object? args) async {
    final ticket = _nativeHistory;
    final id = args is Map ? args['turnId'] : null;
    if (ticket == null || id != ticket.id) return;
    _nativeHistory = null; // Consume before awaiting. No duplicate delivery.
    final words = args is Map ? args['words'] : null;
    final reply = args is Map ? args['reply'] : null;
    bool ended() => !cardUnlocked || ticket.epoch != _lockEpoch ||
        ticket.session != HaleyDocumentTools.sessionGeneration ||
        !identical(_nativeHistoryPending, ticket.tag) ||
        ticket.age.elapsed >= _nativeHistoryLifetime;
    if (ended() || words is! String || words.length > 2000 || reply is! String ||
        reply.trim().isEmpty || reply.length > 20000 ||
        sha256.convert(utf8.encode(words)).toString() != ticket.digest) return;
    final ask = HaleyAsk.nativeCard(words, source: ticket.source, locked: false, nativeTurnId: ticket.id);
    await runZoned(() => HaleyMemory.instance.recordCompletedNativeEpisode(words, reply,
        ask, ticket.fence),
      zoneValues: {HaleyExperience.lockedZoneKey: ended});
  }

  static void serve() {
    _dropNativeHistory();
    final turn = _instance ??= HaleyHeadlessTurn(
      pendingJobs: (count) => _port.invokeMethod<void>('queuePending', count),
    );
    // Only here, on the card itself: her own screen makes one of these too, for its long jobs, and
    // was then told the phone is locked whenever one of her settings was asked for (Motorola, Dec 14).
    HaleyHomeVoice.instance.cardOnly = true;
    HaleyOwnSettings.locked = () => !cardUnlocked;
    HaleyAccountRoute.tellLater = turn.tellLater;
    HaleyWebDownload.tellLater = turn.tellLater;
    HaleyWebDownload.locked = () => !cardUnlocked;
    HaleyOutputHistory.instance
      ..onCard = true
      ..present = _pictureOnCard;
    // A read-back is answered only after this card was given it, within its own session.
    HaleyDocumentTools.instance.requireDelivery = true;
    HaleyDocumentWorkspace.inFront = () => officeCardInFront && cardUnlocked;
    _port.setMethodCallHandler((call) async {
      if (call.method == 'officeFront') {
        officeCardInFront = call.arguments == true;
        return null;
      }
      if (call.method == 'syncDevices') return HaleyPcLink.instance.run('auto');
      if (call.method == 'queueSnapshot') {
        final runs = HaleyRuns.instance;
        await runs.load(quiet: true);
        return [
          for (final run in runs.runs.reversed.where((r) => r.peer && r.shown))
            {'kind': 'run', 'shown': true, 'over': run.over, 'count': run.count, 'run': run.toJson()},
        ];
      }
      if (call.method == 'unlocked') {
        cardUnlocked = call.arguments == true;
        if (!cardUnlocked) {
          _dropNativeHistory();
          HaleyAccountRoute.instance.clearContext();
          HaleyScreenHelp.close();
          _lockEpoch++;
          _turns.clear(); // the last card answers are not carried past a lock
          _savedTopic = null;
          if (_writing > 0) unawaited(AiService.instance.stopWriting());
          HaleyQuestions.instance.clear();
          HaleyNameMatch.instance.clear();
          HaleyMessageRoute.clear();
          HaleyPhotoTrash.instance.drop();
          HaleyRouter.endNoteUndo();
          memorySpoken(null);
        }
        return null;
      }
      // What the owner turned on to be told unasked (HaleyAway.java).
      if (call.method == 'remind') {
        final how = call.arguments as Map;
        return ProactiveAgentService.instance.due(locked: how['locked'] == true, forVoice: how['say'] == true);
      }
      if (call.method == 'reminded') {
        final args = call.arguments;
        final Object? id = args is Map ? args['id'] : args;
        final Object? receipt = args is Map ? args['voiceReceipt'] : null;
        if (id is! String) return null;
        final told = await ProactiveAgentService.instance.told(id, voiceReceipt: receipt is String ? receipt : null);
        if (told != null && !HaleyExperience.locked) turn.offer(told.words, told.goal);
        return null;
      }
      if (call.method == 'memorySpoken') {
        memorySpoken(call.arguments is String ? call.arguments as String : null);
        return null;
      }
      if (call.method == 'documentChart') {
        // This endpoint is used only by the exact-card native path, not by voice
        // routing, queued commands, or the planner.
        if (!cardUnlocked || call.arguments is! String) return null;
        try { return await HaleyHomeDocumentChart.preview(call.arguments as String); }
        on Object { return null; }
      }
      // Only the in-process native panel sends these. No return text, tool,
      // model call, approval, persistent spool, or secondary writer.
      if (call.method == 'nativeHistoryBegin') {
        await _beginNativeHistory(call.arguments);
        return null;
      }
      if (call.method == 'nativeHistoryComplete') {
        await _completeNativeHistory(call.arguments);
        return null;
      }
      // Native intake and fallback carry plain words plus their shared identity.
      final nativeIntake = call.method == 'turn' || call.method == 'answer';
      if (call.arguments is! String &&
          !(nativeIntake && call.arguments is Map && call.arguments['words'] is String)) return null;
      // The speech filter's model stage, asked by the panel before it routes the words.
      // A plain question the panel's own model could not answer: her full answer path, here.
      if (call.method == 'answer') {
        if (!cardUnlocked) return null;
        final epoch = _lockEpoch;
        final request = call.arguments;
        final question = request is Map ? request['words'] : request;
        if (question is! String) return null;
        final by = request is Map ? AskSource.values.asNameMap()[request['by']] : null;
        final ask = HaleyAsk.nativeCard(question, source: by ?? AskSource.ownerVoice, locked: false,
            nativeTurnId: request is Map ? request['turnId'] : null);
        final session = HaleyDocumentTools.sessionGeneration;
        bool ended() => !cardUnlocked || epoch != _lockEpoch ||
            session != HaleyDocumentTools.sessionGeneration;
        final reply = await ask.take(() => runZoned(() => answerInPlace(question),
            zoneValues: {HaleyExperience.lockedZoneKey: ended}));
        return ended() ? null : reply;
      }

      // The card closed, was cancelled or the phone locked: no waiting read-back survives.
      if (call.method == 'sessionEnded') {
        _dropNativeHistory();
        _savedTopic = null;
        HaleyScreenHelp.close();
        if (_writing > 0) unawaited(AiService.instance.stopWriting()); // nobody is there for the rest
        HaleyAccountRoute.instance.clearContext();
        HaleyDocumentTools.endSession();
        HaleyPhotoTrash.instance.drop();
        HaleyCaptures.instance.drop();
        HaleyRouter.endNoteUndo();
        memorySpoken(null);
        return null;
      }
      // The card displayed a document prompt: only that prompt, in the session still open,
      // can now take the owner's yes (a late or stale one changes nothing).
      if (call.method == 'delivered') {
        HaleyDocumentTools.instance.acknowledge(call.arguments as String);
        return null;
      }
      if (call.method != 'turn') return null;
      _dropNativeHistory(); // a new panel request supersedes a pending native answer
      final given = call.arguments;
      final said = (given is Map ? given['words'] : given) as String;
      if (HaleyAccountRoute.privateCredentialReply(said) case final reply?) {
        return _private(reply);
      }
      final by = given is Map ? AskSource.values.asNameMap()[given['by']] : null;
      final ask = HaleyAsk.nativeCard(said.startsWith(stepsMark) ? said.substring(stepsMark.length) : said,
          source: by ?? AskSource.ownerVoice, locked: !cardUnlocked,
          nativeTurnId: given is Map ? given['turnId'] : null);
      if (cardUnlocked) unawaited(turn.resumeCutOff());
      // The card asks first whether these words are several steps, or about a run in progress.
      // From the lock screen the card sends the words here only to ask one thing: is this
      // private? Then she says to unlock, and it runs after the unlock. The sound and the player
      // in use are steered from here as they are with the phone's own buttons (owner, Dec 13);
      // nothing else runs locked, and other questions go on to the chat answer as before.
      if (!cardUnlocked) {
        if (_lockedParts(said) != null) {
          if (await ask.take(() => HaleyUndo.asOne(() => turn.lockedControls(said))) case final done?) return done;
        }
        return (HaleyScreenHelp.wants(said) || HaleyAccountRoute.instance.touches(said) || _lockedAsk(said))
            ? {..._private('Unlock your phone and I will get that.'), 'needsUnlock': true}
            : <String, Object?>{'handled': false};
      }
      // Something was added on the card and nothing was said: she asks what to do with it.
      if (said.startsWith(HaleyCaptures.mark)) {
        final asked = await ask.take(() => HaleyUndo.asOne(() => HaleyCaptures.instance.answer(said)));
        return {'handled': true, 'spoken': asked!.spoken, 'privateRead': true, ..._choices()};
      }
      await HaleyApprovals.instance.refresh();
      if (HaleyVoiceId.spokenAsk(ask)) {
        if (await HaleyVoiceId.instance.stops(ask, private) case final why?) return _private(why);
      }
      // Everything this request changes goes back with one "undo".
      final token = given is Map ? given['previewToken'] : null;
      final out = await runZoned(
        () => ask.take(() => HaleyUndo.asOne(() => turn.dispatchFromHome(said))),
        zoneValues: {_previewToken: token},
      );
      // A new, unsaved document is open: the card sends "type ..." here next, not to the app
      // behind it (phone, Dec 11: "type hello" after a new document found no field to type in).
      return {
        ...out,
        'dictating': HaleyDocumentWorkspace.instance.takesDictation,
        if (out['handled'] != true) 'job': isJob(said),
      };
    });
    _port.invokeMethod<void>('ready');
  }

  /// Keeps this engine until [ends] is known, then says it: on the open card, or as a notice.
  Future<void> tellLater(Future<String> ends) async {
    _reservations++;
    try {
      try { await _pendingJobs?.call(_reservations); } on Object { /* said as long as the engine stays */ }
      _announce({'spoken': await ends});
    } finally {
      _reservations--;
      try { await _pendingJobs?.call(_reservations); } on Object { /* nothing more to release */ }
    }
  }

  /// A picture she made, asked for on the card, comes up on the card itself.
  static Future<bool> _pictureOnCard(OutputLink link) async {
    if (link.kind != OutputKind.picture) return false;
    try {
      final bytes = await link.pictureBytes();
      if (bytes == null) return false;
      haleyPictureBoard.show(bytes, link.title);
      return true;
    } on Object {
      return false;
    }
  }

  static void _toNative(Map<String, Object?> news) {
    _port.invokeMethod<void>('announce', news).catchError((_) {});
  }

  /// Answerers whose native side is on the headless engine (or that need none).
  /// The panel's own answerers, for the test that no suggested phrase goes in a circle.
  @visibleForTesting
  static List<OpAnswerer> quickForTest() => _defaultQuick(null);

  static List<OpAnswerer> _defaultQuick(HaleyCodeVoice? coding) {
    final tr = HaleyTranslation();
    Future<HaleyTurnResult?> Function(String) plain(HeadlessAnswer answer) => (t) async {
      final words = await answer(t);
      return words == null ? null : HaleyTurnResult(words);
    };
    return [
      // Macros: "record macro <name>" starts watching, "save macro" (or "stop recording" while
      // a macro is being recorded) saves it. Plain "start recording" stays the audio studio's.
      (op: 'taught_skill', wants: macroWants, answer: plain(macroAnswer)),
      // "Give me the details" is handled even with no earlier summary to read.
      (op: 'details', wants: HaleyPhrasing.instance.wantsPanelDetails, answer: plain(HaleyPhrasing.instance.panelDetails)),
      // Cold Home wake requests use the same queue as the already-running steps route.
      (op: 'runs', wants: HaleyRuns.wantsQueue, answer: plain((said) async {
        final runs = HaleyRuns.instance;
        await runs.load(quiet: true);
        runs.onChange ??= (run) {
          if (run.shown) _instance?._push(run);
        };
        return runs.voice(said);
      })),
      // A taught skill by its name or a saying: direct and shell ways work without the screen.
      (op: 'taught_skill', wants: skillWants, answer: (t) async {
        HaleyNameMatch.instance.did(null);
        final said = await skillAnswer(t);
        return said == null ? null : HaleyTurnResult(said, result: HaleyNameMatch.instance.takeDid());
      }),
      // "Match my phone's theme", "go back to classic".
      (op: 'look', wants: HaleyLook.instance.wantsVoice, answer: (t) async {
        final match = HaleyLook.matchesPhoneTheme(t);
        final learn = HaleyLook.needsPaletteScreen(t);
        if (!match && !learn) return plain(HaleyLook.instance.handleVoice)(t);
        if (!cardUnlocked) return const HaleyTurnResult('Unlock your phone to change Haley’s look.');
        if (Zone.current[HaleyDocumentTools.turnKey] != null) {
          return const HaleyTurnResult('Ask to change Haley’s look separately.');
        }
        if (match) {
          await HaleyLook.instance.reloadSaved();
          if (!cardUnlocked) return const HaleyTurnResult('Unlock your phone to change Haley’s look.');
          return plain(HaleyLook.instance.handleVoice)(t);
        }
        const why = 'Haley reads the phone palette and reviews any home-screen sample on her screen.';
        return HaleyTurnResult('$why Opening Haley.', result: {'launch': 'haley-app', 'words': t});
      }),
      // Haley's one memory without her screen: "what do you remember about me", "tidy your
      // memory", "turn off learning", "what's my …", "stop asking me before …".
      (op: 'memory', wants: HaleyMemory.instance.wantsVoice, answer: plain(HaleyMemory.instance.handleVoice)),
      (
        op: 'memory', wants: (t) => OwnerMemory.commandOf(t) == MemoryCommand.read,
        answer: plain(HaleyMemory.instance.answerQuestion),
      ),
      // The passphrase is typed there, never said.
      (op: '', wants: backupScreenRequired,
          answer: (t) => HaleyAppControl.instance.answer(t, withoutScreen: true,
              launchAllowed: cardUnlocked && Zone.current[HaleyDocumentTools.turnKey] == null)),
      (op: '', wants: HaleyScreenOnly.studioPhotoPicker, answer: (_) async {
        if (!cardUnlocked) return const HaleyTurnResult('Unlock your phone to open the photo picker.');
        const why = 'Android needs Haley’s screen to show the Studio photo picker.';
        if (Zone.current[HaleyDocumentTools.turnKey] != null) return const HaleyTurnResult(why);
        return const HaleyTurnResult('$why Opening Studio.',
            result: {'launch': 'haley-app', 'words': 'open pipeline studio'});
      }),
      // After an unlock (table rows 8 and 15): her recordings open on her screen, with the same
      // warning if it can't come up; never the stop again.
      (op: 'media_studio', wants: (t) => t == checkRecordingWords, answer: (_) async {
        const open = 'Opening Haley so you can check your recording.';
        if (Zone.current[HaleyDocumentTools.turnKey] != null) return const HaleyTurnResult(open);
        return const HaleyTurnResult(open, result: {
          'launch': 'haley-app',
          'words': 'show my recordings',
          'openSay': open,
          'notUpSay': "I couldn't bring up Haley's screen, and I can't tell whether it is recording. Open Haley and tap Stop if it is still recording.",
        });
      }),
      // Everything else the card can do comes from the screen's own list of answerers
      // (haley_first_slice.dart), cut down to those that need no window.
      for (final a in firstSliceAnswerers(translation: tr, standard: _cardCommands(), coding: coding, withoutScreen: true))
          if (a.answerer.name == 'media_studio') (op: a.answerer.name, wants: a.wants, answer: (t) => studioOnCard(t, a.answerer.answer))
          else if (a.answerer.name != 'call') (op: a.answerer.name, wants: a.wants, answer: !_unlockedOnly.contains(a.answerer.name) ? a.answerer.answer : (t) async =>
              cardUnlocked || (a.answerer.name == 'nearby' && !HaleyNearbyVoice.instance.private(t)) ? a.answerer.answer(t) : const HaleyTurnResult('Unlock your phone first, then ask again.')),
    ];
  }

  /// Recording runs on Haley's screen: the recorder there keeps going and "stop recording" there
  /// stops it, so the panel opens her screen with the owner's words (Motorola, Dec 29: "start
  /// recording" from the panel went in a circle and nothing recorded). The studio's other words
  /// are answered here; one that fails here goes to her screen the same way, never in silence.
  static Future<HaleyTurnResult?> studioOnCard(String t, Future<HaleyTurnResult?> Function(String) answer) async {
    final ask = HaleyMediaStudio.parse(t);
    HaleyTurnResult toScreen(String why, {Map<String, Object?> extra = const {}}) => Zone.current[HaleyDocumentTools.turnKey] != null
        ? HaleyTurnResult('$why Ask me on Haley\'s screen.')
        : HaleyTurnResult('$why Opening it now.', result: {'launch': 'haley-app', 'words': t, ...extra});
    if (ask?.action == 'record') return toScreen("Recording happens on Haley's screen.");
    if (ask?.action == 'stop_recording' || ask?.action == 'recording_hold') {
      // Her screen's engine is asked first: it stops and saves the recording there, locked or not.
      final there = await HaleyStudioBridge.ask('recording', t);
      if (there['status'] == 'OK' && there['spoken'] is String) return HaleyTurnResult(there['spoken'] as String);
      if (there['status'] == 'NO_SCREEN') return const HaleyTurnResult('I am not recording.');
      // Her screen didn't answer: it may be stopping it now, so no second stop is sent. Her
      // recordings open for the owner to check, and she says plainly what is not known (Dec 29).
      return recordingUnknown(stop: ask?.action == 'stop_recording');
    }
    try {
      return await answer(t);
    } on Object {
      // Never sent on to be done again: an edit may already have made its copy, or a delete moved
      // the file (Dot, Dec 29), so she says to check.
      return const HaleyTurnResult("I couldn't confirm that finished. Open Haley's screen and check your recordings before you ask again.");
    }
  }

  /// Said again by the panel after an unlock: opens her recordings on her screen to check (rows 8, 15).
  static const checkRecordingWords = 'check my recording on haley screen';

  /// The panel could not reach her screen's recorder (table rows 7-10 and 15).
  static HaleyTurnResult recordingUnknown({required bool stop}) {
    final what = stop ? "I can't tell whether the recording stopped" : "I can't tell whether it is recording";
    final open = stop
        ? "Haley's screen didn't answer, so $what. I'm opening Haley so you can check; tap Stop if it is still recording."
        : "Haley's screen didn't answer, so $what. If it is, it keeps recording; say \"stop recording\" to save it.";
    if (Zone.current[HaleyDocumentTools.turnKey] != null) return HaleyTurnResult("Haley's screen didn't answer, so $what. Open Haley to check.");
    return HaleyTurnResult(open, result: {
      'launch': 'haley-app',
      'words': 'show my recordings',
      'unlockWords': checkRecordingWords,
      'openSay': open,
      'lockedSay': "Haley's screen didn't answer, so $what. Unlock your phone and I'll open Haley so you can check.",
      'notUpSay': "I couldn't bring up Haley's screen, and $what. Open Haley and tap Stop if it is still recording.",
    });
  }

  /// Her own pages that are asked for by what they do; her screen has the same rule.
  static bool backupScreenRequired(String said) => HaleyAppControl.sealedPage(said) != null;


  /// The owner's photos, whereabouts, screen, recordings and devices.
  static const _unlockedOnly = {'nearby', 'photo_search', 'sensor_record', 'screenshot', 'recording_notes'};

  /// What the card last said, for "say that again".
  static String lastSpoken = '';

  /// The everyday commands, with the card's own way to what her screen does through a window.
  static HaleyStandardCommands _cardCommands() {
    return HaleyStandardCommands(
      lastReply: () => HaleyOpenTurn.lastReply(by: HaleyOpenTurn.card, own: lastSpoken),
      // Keys through the owner's shell route when it is on (back, recent apps, notifications,
      // quick settings, lock); otherwise Screen Control, from here: her app is not opened for a key.
      screenKey: (key) async {
        final cmd = HaleyStandardCommands.shellKey(key);
        // Unavailable is decided before anything is sent: only then is the other way tried.
        if (cmd == null || (await HaleyShell.run('echo HALEY_READY'))?.contains('HALEY_READY') != true) {
          try {
            return await ScreenAutomationService.instance.pressKey(key);
          } on PlatformException {
            return false; // Screen Control is off: said so, with where to turn it on
          }
        }
        final out = await HaleyShell.run('$cmd >/dev/null 2>&1 && echo HALEY_OK');
        if (out?.contains('HALEY_OK') == true) return true;
        // Sent, with no clear answer: say so, never send it again through the screen.
        throw StateError('I asked Android for that, but I could not hear back, so I am not sure it happened.');
      },
      // The owner's shell route when it is on, otherwise Android's own permission for it.
      setBrightness: (v) async => await HaleyStandardCommands.shellBrightness((c) => HaleyShell.run(c), v) ||
          await SystemControlService.instance.setCheckedSystemBrightness(v),
    );
  }

  static final _recordMacro =
      RegExp(r'^(?:record\s+macro(?:\s+(.+))?|(?:teach\s+haley|teach\s+jarvis)\s+(.+))$', caseSensitive: false);
  // While a demonstration is being watched, any plain way of saying "I am finished" saves it,
  // typed or spoken, and wins over every other route. Outside a demonstration these words
  // are left to whoever else wants them.
  static final _lead = r"(?:(?:ok(?:ay)?|alright|all right|hey haley|haley|please)[, ]+)*";
  static final _saveAs = RegExp(
      "^$_lead" r"(?:save|call|name)(?: (?:the |this |that |my )?(?:macro|skill|recording|that|it|this))? as (.+?)[.!]*$",
      caseSensitive: false);
  static final _dropMacro = RegExp(
      "^$_lead" r"(?:cancel|discard|throw away|forget|never ?mind)(?: (?:the |this |that )?(?:recording|macro|skill|it|that))?[.!]*$",
      caseSensitive: false);

  /// Words that can only mean a demonstration ("save macro"), said when none is running.
  static final _onlyMacro = RegExp(r'^(?:save|stop|finish|cancel) (?:the )?macro\b', caseSensitive: false);

  /// Asked every turn (the answer is null when the words are no skill): the list may have
  /// changed on Haley's screen since this engine last read it.
  static bool skillWants(String t) => !MacroRecorderService.instance.isRecording;

  static Future<String?> skillAnswer(String t) async =>
      await HaleySkillPhone.answer(t, inApp: false) ?? await HaleySkillPhone.unknown(t);

  /// Teaching, and the owner's own skills by name, before every other route: "battery look" is
  /// what the owner called it, not a question about the battery. Her screen has the same order.
  static Future<Map<String, Object?>?> _ownSkill(String t) async {
    if (macroListWords(t)) return _private('Ask for your macros directly on the phone.');
    if (macroWants(t)) {
      final taught = await macroAnswer(t);
      if (taught != null) return _done(taught);
    }
    if (wantsSharedMacroReplay(t)) HaleyNameMatch.instance.did(null);
    final replay = await answerSharedMacroReplay(t, withoutScreen: true);
    if (replay != null) return {..._done(replay.spoken), ...?HaleyNameMatch.instance.takeDid()};
    if (!skillWants(t)) return null;
    final store = HaleyTaughtSkills.instance;
    await store.load(again: true);
    if (!HaleyTaughtSkills.named(t) && store.matching(t).isEmpty) return null;
    HaleyNameMatch.instance.did(null);
    final said = await HaleySkillPhone.answer(t, inApp: false);
    return said == null ? null : {..._done(said), ...?HaleyNameMatch.instance.takeDid()};
  }

  static const _macroKind = r'(?:macros?|routines?|taught skills?)';
  static final _listMacros = RegExp(
      "^$_lead" r"(?:(?:what|which) (?:macros|routines|taught skills)(?: (?:do i have|have i (?:made|recorded|taught you|got|saved)|are there|do you (?:have|know)|can you run))?|(?:list|show|tell|read)(?: me)?(?: (?:all|the|my|of))* (?:macros|routines|taught skills))[?.! ]*$",
      caseSensitive: false);
  static final _deleteMacro = RegExp(
      "^$_lead(?:delete|remove|erase|forget|get rid of) (?:the |my )?(?:$_macroKind (?:called |named )?(.+?)|(.+?) $_macroKind)" r"(?: please)?[.!]*$",
      caseSensitive: false);

  static bool macroListWords(String t) => _listMacros.hasMatch(t.trim());

  static bool macroWants(String t) {
    final said = t.trim();
    return _listMacros.hasMatch(said) || _deleteMacro.hasMatch(said) ||
        _recordMacro.hasMatch(said) || HaleyMacroWords.saves(said) || _saveAs.hasMatch(said) || _dropMacro.hasMatch(said);
  }

  static Future<String> macroTitles({bool Function()? active}) async {
    bool allowed() => !HaleyExperience.locked && active?.call() != false;
    if (!allowed()) return 'Unlock your phone to list saved macros.';
    final names = await HaleyTaughtSkills.savedTitles();
    if (!allowed()) return 'That macro list request ended. Ask again with the phone unlocked.';
    if (names == null) return 'I could not read your saved macros on this phone.';
    if (names.isEmpty) return 'You have no macros yet. Say "record macro" and a name to make one.';
    return 'You have ${names.length == 1 ? 'one macro' : '${names.length} macros'}: ${names.take(8).join(', ')}${names.length > 8 ? ', and ${names.length - 8} more' : ''}.';
  }

  /// Deleted at once: "undo" brings it back whole. Null when there is no such macro and the owner
  /// did not say "macro": a routine, a workflow or a memory may be what they mean.
  static Future<String?> _macroDelete(String said, {required bool meant}) async {
    final store = HaleyTaughtSkills.instance;
    await store.load(again: true);
    String plain(String x) => x.toLowerCase().replaceAll(RegExp('[^a-z0-9]+'), ' ').trim();
    final want = plain(said);
    final same = [for (final s in store.skills) if (plain(s.name) == want) s];
    final fit = same.isNotEmpty ? same : [for (final s in store.skills) if (want.isNotEmpty && ' ${plain(s.name)} '.contains(' $want ')) s];
    Future<String> drop(String name) async {
      final s = store.skills.where((x) => x.name == name).firstOrNull;
      if (s == null) return 'That macro is already gone.';
      await store.remove(s.id);
      return 'I deleted the macro "${s.name}". Say undo to bring it back.';
    }

    if (fit.isEmpty && !meant) return null;
    if (fit.isEmpty) return 'I have no macro called "$said".';
    // "Routine" can also mean a workflow of that name: never guessed between the two.
    if (!meant) {
      final wf = WorkflowService.instance, drawn = HaleyPipelineStore.instance;
      await wf.refresh();
      await drawn.load();
      final also = <String, Future<bool> Function()>{
        for (final n in drawn.names)
          if (' ${plain(n)} '.contains(' $want ')) 'the workflow $n': () async { await drawn.remove(n); return true; },
      };
      for (final w in wf.workflows) {
        final label = w.name.split(RegExp(r' [/(]| Protocol')).first.trim();
        if (w.id != 'sentry' && (plain(label) == want || ' ${plain(w.name)} '.contains(' $want '))) also[also.containsKey('the workflow $label') ? 'the mode $label' : 'the workflow $label'] = () => wf.removeWorkflow(w.id);
      }
      if (also.isNotEmpty) {
        final mine = {for (final s in fit) 'the macro ${s.name}': s.name};
        return HaleyNameMatch.instance.choose('routine to delete', said, [...mine.keys, ...also.keys], (pick) async {
          if (mine[pick] case final name?) return drop(name);
          return await also[pick]?.call() == true
              ? 'I deleted $pick. Say undo to bring it back.' : 'That workflow is already gone.';
        });
      }
    }
    if (fit.length == 1) return drop(fit.single.name);
    return HaleyNameMatch.instance.choose('macro to delete', said, [for (final s in fit) s.name], drop);
  }

  static Future<String?> macroAnswer(String t) async {
    if (macroListWords(t)) {
      final ask = HaleyAsk.current;
      if (Zone.current[HaleyDocumentTools.turnKey] != null || (ask != null &&
          (ask.parent != null || !const {AskSource.ownerTyped, AskSource.ownerVoice}.contains(ask.source)))) {
        return 'Ask for your macros directly on the phone.';
      }
      return macroTitles();
    }
    if (_deleteMacro.firstMatch(t.trim()) case final d?) {
      return _macroDelete((d[1] ?? d[2])!.trim(), meant: RegExp(r'\bmacros?\b', caseSensitive: false).hasMatch(t));
    }
    final m = _recordMacro.firstMatch(t.trim());
    final macros = MacroRecorderService.instance;
    if (m != null) {
      if (HaleyExperience.locked) return 'Unlock your phone before starting a demonstration.';
      if (Zone.current[HaleyDocumentTools.turnKey] != null) {
        return 'Ask me to record the macro on its own. I did not start watching.';
      }
      final goal = (m.group(1) ?? m.group(2) ?? '').trim();
      if (!await macros.startRecording(goal.isEmpty ? 'Custom Task' : goal)) {
        return 'I could not start watching. Screen control needs to be on for me to learn by watching.';
      }
      return goal.isEmpty
          ? 'I am watching. Do it on the screen, then say "save macro". I will name it after what you did.'
          : 'I am watching. Show me "$goal" on the screen, then say "save macro".';
    }
    // Asked of the phone, not of this engine's memory: the demonstration may have been
    // started on Haley's screen and finished by voice through the wake panel, or the reverse.
    if (!await macros.recordingNow()) {
      return _onlyMacro.hasMatch(t.trim()) ? 'I am not watching anything right now.' : null;
    }
    if (_dropMacro.hasMatch(t.trim())) {
      await macros.cancelRecording();
      return 'I stopped watching and kept nothing.';
    }
    final named = _saveAs.firstMatch(t.trim())?.group(1);
    if (named != null) macros.nameIt(named);
    final skill = await macros.stopRecording();
    return skill != null ? HaleySkillPhone.learned(skill) : 'I stopped watching, but I did not see anything to learn.';
  }

  static bool plainClock(String t) => HaleyLocalClock.wants(t);

  static const Map<String, Object?> _notHandled = {'handled': false};

  static Map<String, Object?> _done(String spoken, {bool working = false}) {
    final words = HaleyPhrasing.instance.forPanel(spoken);
    if (!working) lastSpoken = words;
    return {'handled': true, 'spoken': words, if (working) 'working': true};
  }

  /// Injected in tests: the full answer path.
  /// Full model fallback invoked by the Home voice service. It has no action
  /// or device-reading evidence; its wording goes through the chat guard.
  @visibleForTesting
  static Future<String?> answerInPlace(String question) async {
    if (HaleyAccountRoute.privateCredentialReply(question) case final reply?) {
      return reply;
    }
    HaleyFilesAccess.trace('answerInPlace');
    try {
      final boundary = await _syncChatBoundary();
      if (boundary == null) return null;
      // What Haley remembers that bears on this question is picked first, as the app's own chat
      // does, and the last few turns on the card go along, so "and tomorrow?" has something to
      // stand on (seen from the model's side, Dec 10: neither reached it from the card).
      if (answerForTest == null) {
        await _settingsFresh();
        if (HaleyExperience.locked) return null;
        final saved = await HaleyMemory.instance.answerQuestion(question);
        if (saved != null || HaleyExperience.locked) return HaleyExperience.locked ? null : saved;
        try {
          await HaleyMemory.instance.prepare(question).timeout(const Duration(milliseconds: 900));
        } on Object {
          // Memory locked, busy or slow: answered without it.
        }
      }
      _writing++;
      String text;
      try {
        text = await (answerForTest?.call(question) ??
            AiService.instance.chat(message: question, history: recentTurns(), inFull: true).timeout(const Duration(seconds: 210)));
      } finally {
        _writing--;
      }
      // The router's own reply format is never an answer and is never spoken ("Skill chat
      // request ..." was read out on the phone, Dec 11): the phone's model answers instead.
      if (RegExp(r'^\s*(?:SKILL|REQUEST)\s*:', caseSensitive: false).hasMatch(text)) text = '';
      if (text.trim().isEmpty) {
        HaleyFilesAccess.trace('answerInPlace: the model gave no words');
        return null;
      }
      final out = HaleyPhrasing.instance.forPanel(
        HaleyReplyClaims.filter(text.trim(), question: question),
      );
      if (await _syncChatBoundary() != boundary || HaleyExperience.locked) return null;
      keepTurn(question, out);
      // The whole after-turn step, as on her screen: the episode, facts kept, the rest read later.
      if (answerForTest == null) unawaited(HaleyMemory.instance.afterTurn(question, out).catchError((Object _) => null));
      return out;
    } on Object catch (failed) {
      // Said nowhere else: the card only learns there was no answer (Dec 19, cold "owls").
      HaleyFilesAccess.trace('answerInPlace failed: ${failed.runtimeType}');
      return null;
    }
  }

  // The last few things said on the card, for follow-ups. Kept in memory only, and dropped
  // after ten quiet minutes.
  static final List<Map<String, String>> _turns = [];
  static DateTime _turnsAt = DateTime.fromMillisecondsSinceEpoch(0);
  static DateTime Function() turnClock = DateTime.now;
  static int? _chatBoundarySeen = 0;

  static Future<int?> _syncChatBoundary() async {
    final current = await HaleyChatBoundary.current();
    if (current == null || current != _chatBoundarySeen) {
      _turns.clear();
      _chatBoundarySeen = current;
    }
    return current;
  }

  // The first request of this engine loads the owner's settings whole (the online provider's
  // key too); later ones only read the switches again. Without this the card never reached the
  // online model: its settings were still empty (owner's phone, Dec 10, 8:41 PM).
  static bool _settingsLoaded = false;
  static DateTime _settingsAt = DateTime.fromMillisecondsSinceEpoch(0);
  static String _settingsFor = '';
  static Future<void> _settingsFresh() async {
    try {
      final s = SettingsService.instance;
      if (_settingsLoaded) await s.reloadFlags().timeout(const Duration(milliseconds: 400));
      // Everything again, key included, when the owner changed the provider, address or model
      // on Haley's screen (another engine), when no key is held for it here, and once a minute:
      // a key saved or replaced in the app reaches the card without restarting Haley.
      final now = '${s.provider}|${s.baseUrl}|${s.model}';
      if (!_settingsLoaded || now != _settingsFor || !s.connected(s.provider) || DateTime.now().difference(_settingsAt) > const Duration(seconds: 60)) {
        await s.refresh().timeout(const Duration(seconds: 4));
        _settingsLoaded = true;
        _settingsAt = DateTime.now();
        _settingsFor = '${s.provider}|${s.baseUrl}|${s.model}';
      }
    } on Object {
      // storage slow: the values already held stand
    }
  }

  /// Injected in tests: the names of the installed apps.
  static Future<List<String>> Function()? appNamesForTest;

  static bool mayRouteOnline(String said, {required bool unlocked, required bool inStep}) =>
      unlocked && !inStep && !private(said);

  static Future<List<String>> launcherNamesMentioned(String said) async {
    try {
      final names = await (appNamesForTest?.call() ??
              HaleySkillPhone.launcherLabels())
          .timeout(const Duration(milliseconds: 700));
      final words = RegExp(r'[a-z0-9]{3,}').allMatches(said.toLowerCase()).map((m) => m[0]!).toSet();
      return [
        for (final n in names)
          if (RegExp(r'[a-z0-9]{3,}').allMatches(n.toLowerCase()).any((m) => words.contains(m[0]))) n,
      ].take(8).toList();
    } on Object {
      return const [];
    }
  }

  static final _hello = RegExp(r"^(?:(?:hi|hello|hey|good (?:morning|afternoon|evening))(?: there| haley)? ?)?(?:how are you(?: doing| feeling)?(?: today| tonight| this (?:morning|afternoon|evening))?|how's it going|what'?s up)?(?: haley)?$");

  /// Another model (a picture, a song) is at work, so the chat model has to wait.
  static Future<bool> _chipTaken() async {
    try {
      return await const MethodChannel('com.local.haley/embedded_chat').invokeMethod<bool>('busy') ?? false;
    } on Object {
      return false;
    }
  }

  static Future<bool> _residentNow() async {
    try {
      return await const MethodChannel('com.local.haley/embedded_chat').invokeMethod<bool>('resident') ?? false;
    } on Object {
      return false;
    }
  }

  static List<Map<String, String>> recentTurns() {
    if (turnClock().difference(_turnsAt) > const Duration(minutes: 10)) _turns.clear();
    return List.unmodifiable(_turns);
  }

  static void keepTurn(String said, String answer) {
    final a = answer.trim(), q = said.trim();
    if (q.isEmpty || a.isEmpty) return;
    recentTurns();
    String cut(String t) => t.length > 400 ? '${t.substring(0, 400)}…' : t;
    _turns
      ..add({'role': 'user', 'content': cut(q)})
      ..add({'role': 'assistant', 'content': cut(a)});
    while (_turns.length > 8) {
      _turns.removeAt(0);
    }
    _turnsAt = turnClock();
  }

  static Future<String> Function(String said)? answerForTest;

  /// Injected in tests: the on-phone model that joins a follow-up to its request.
  static Future<String> Function(String prompt)? askForTest;

  Future<void> _stepGate = Future<void>.value();

  static const stepsMark = '\u0001steps ';

  /// Use the same splitter when the native card starts the engine cold or
  /// when the owner separated their requests with punctuation.
  @visibleForTesting
  Future<Map<String, Object?>> dispatchFromHome(String said) async {
    // A stop ends whatever of an earlier request is still to come (its next quick step, the rest
    // after "which one?"), as a lock does; the stop itself is routed as before.
    if (isStop(said)) _stopsHeard++;
    if (HaleyAccountRoute.privateCredentialReply(said) case final reply?) {
      return _private(reply);
    }
    final marked = said.startsWith(stepsMark);
    if (marked) said = said.substring(stepsMark.length);
    final ask = HaleyAsk.current;
    if (ask != null && ask.parent == null &&
        const {AskSource.ownerVoice, AskSource.ownerTyped}.contains(ask.source)) {
      HaleyQuestions.instance.dropOnUnrelated(said);
    }
    if (HaleyDictation.ownsLiteral(said)) return _insertLiteral(said);
    if (!marked) said = await HaleyQuestions.instance.heard(said);
    if (HaleyMultiRequest.split(said) case final parts?) {
      final account = HaleyAccountRoute.instance;
      final mine = [for (final p in parts) if (account.wants(HaleyHeard.normalize(p))) p];
      if (mine.isEmpty && cardUnlocked && Zone.current[HaleyDocumentTools.turnKey] == null &&
          HaleyMultiRequest.opensThenOwn(parts)) {
        return _inOrder(parts);
      }
      if (mine.isEmpty) return steps(said);
      if (!account.whole(HaleyHeard.normalize(said))) return _withAccounts(parts, mine);
    } else if (marked) {
      return steps(said);
    }
    final whole = HaleyHeard.normalize(said);
    // "Open WhatsApp and read my last message": one job in that app, done on the screen in the
    // owner's own words, for any app on the phone (RedMagic, Dec 30: such words went to no route).
    // Words one of her own routes takes whole ("open Spotify and play my liked songs") go there.
    if (cardUnlocked && Zone.current[HaleyDocumentTools.turnKey] == null &&
        // Her app opener (taught_skill) wants every "open ..."; a skill the owner taught by these words still runs.
        !_quick.any((a) => a.op != 'taught_skill' && a.wants(whole)) && !HaleyAccountRoute.instance.wants(whole) &&
        HaleyTaughtSkills.instance.matching(whole).isEmpty) {
      if (await HaleyOpenThen.read(whole, HaleySkillPhone.launcherLabels) case final it?) return _openThen(whole, it);
    }
    return run(whole);
  }

  static int _stopsHeard = 0;
  static final _stopWords = RegExp(
      r"^(?:(?:hey )?(?:haley|jarvis),? )?(?:please )?(?:stop|cancel|halt|abort|never ?mind|forget (?:it|that)|enough|that'?s enough|don'?t)(?: (?:it|that|this|everything|all of it|all|the rest|now|please|then))*$");

  /// The owner's words are a stop ("stop", "cancel that", "never mind", "stop listening").
  @visibleForTesting
  static bool isStop(String said) {
    final t = said.toLowerCase().replaceAll(RegExp(r"[^a-z' ]"), ' ').replaceAll(RegExp(r'\s+'), ' ').trim();
    return _stopWords.hasMatch(t) || HaleyListeningOrder.endsConversation(said, studioRecording: false);
  }

  /// "Open the clock app" and what her own routes then do alone: one after the other, in this
  /// turn, as each runs when asked by itself. A step that asks ("which Clock?") holds the rest
  /// until it is answered; they then carry on. A step that could not be done ends it.
  Future<Map<String, Object?>> _inOrder(List<String> parts) async {
    final epoch = _lockEpoch, session = HaleyDocumentTools.sessionGeneration, stops = _stopsHeard;
    // Locked, the card closed, or a stop said: nothing more of this request runs.
    bool active() => cardUnlocked && epoch == _lockEpoch && session == HaleyDocumentTools.sessionGeneration && stops == _stopsHeard;
    final said = <String>[];
    var last = <String, Object?>{};
    var opened = <String, Object?>{};
    for (var i = 0; i < parts.length; i++) {
      if (!active()) break;
      final asking = HaleyNameMatch.instance.questionId;
      final took = Stopwatch()..start();
      last = await run(HaleyHeard.normalize(parts[i]));
      // How long each step took, by its number only (RedMagic, Dec 31: 20 s for two quick steps).
      debugPrint('[HaleyPanel] in order step=${i + 1}/${parts.length} ms=${took.elapsedMilliseconds} handled=${last['handled'] == true}');
      final spoken = '${last['spoken'] ?? ''}'.trim();
      if (last['handled'] != true) {
        said.add(i == 0 ? 'I could not do "${parts[i]}", so I did not go on.' : 'I could not do "${parts[i]}".');
        break;
      }
      if (spoken.isNotEmpty) said.add(spoken);
      // An app the card opens itself ("open my calendar") is still opened when more follows.
      if (last['launch'] != null && opened.isEmpty) opened = {'launch': last['launch']};
      final now = HaleyNameMatch.instance.questionId;
      if (now != null && now != asking) {
        final rest = parts.sublist(i + 1);
        if (rest.isNotEmpty) {
          HaleyNameMatch.instance.carryOn((_) async {
            if (!active()) return null;
            return '${(await _inOrder(rest))['spoken'] ?? ''}'.trim();
          });
        }
        return {...opened, ...last, 'spoken': said.join(' ')};
      }
      if (spoken.endsWith('?') || last['choices'] != null) {
        final rest = parts.sublist(i + 1);
        if (rest.isNotEmpty) said.add('After that, ask me for ${rest.map((r) => '"$r"').join(' and ')} again.');
        break;
      }
    }
    return {...opened, ...last, 'handled': true, 'spoken': said.join(' ')};
  }

  /// [words] open an app and do something in it: on the screen when she can; else the app opens
  /// and she says what was left undone.
  Future<Map<String, Object?>> _openThen(String words, ({String app, String rest}) it) async {
    if (HaleyScreenGoal.can) return _askScreenGoal(words);
    final opened = await run('open ${it.app}');
    final spoken = opened['spoken'];
    if (opened['handled'] != true || spoken is! String || spoken.trim().endsWith('?')) return opened;
    return {...opened, 'spoken': '${spoken.trim()} Doing "${it.rest}" in it needs my online model, so I did not do that part.'};
  }

  /// Account requests mixed with others: the others run first as their own request, with their own
  /// records; then each account part is answered on its own, outside the queue, and everything
  /// comes back in one private reply. One that ends in a question for the owner comes last.
  Future<Map<String, Object?>> _withAccounts(List<String> parts, List<String> mine) async {
    final account = HaleyAccountRoute.instance;
    final epoch = _lockEpoch;
    final ask = HaleyAsk.current;
    Future<Map<String, Object?>> part(String p) => _as(ask, p, () => run(HaleyHeard.normalize(p)));
    final rest = [for (final p in parts) if (!mine.contains(p)) p];
    Map<String, Object?> other = const {};
    final said = <String>[];
    if (rest.length == 1) {
      other = await part(rest.single);
      if (other['handled'] != true) {
        final answer = await answerInPlace(rest.single);
        other = const {};
        said.add(answer == null || answer.trim().isEmpty ? 'I could not do "${rest.single}" from here. Ask for it by itself.' : answer.trim());
      }
    } else if (rest.isNotEmpty) {
      other = await steps(rest.join('; '));
    }
    if ('${other['spoken'] ?? ''}'.trim() case final words when words.isNotEmpty) said.add(words);
    final asked = stepQuestion('${other['spoken'] ?? ''}') != null || other['dictating'] == true;
    Object? launch = other['launch'];
    Object? words = other['words'];
    for (final p in [...mine.where((p) => !account.asksFirst(p)), ...mine.where(account.asksFirst)]) {
      if (account.waiting || (asked && account.asksFirst(p))) {
        said.add('Answer that one first, then ask me again for the other.');
        break;
      }
      final out = await part(p);
      if (out['launch'] != null && launch != null) {
        said.add('Ask for the other one on its own and I will open it.');
        continue;
      }
      launch ??= out['launch'];
      words ??= out['words'];
      if ('${out['spoken'] ?? ''}'.trim() case final s when s.isNotEmpty) said.add(s);
    }
    lastSpoken = '';
    if (!cardUnlocked || epoch != _lockEpoch) {
      account.clearContext();
      return _private('That account request ended.');
    }
    return {...other, 'handled': true, 'spoken': said.join(' '), 'launch': ?launch, 'words': ?words, 'privateRead': true};
  }

  /// [words] as a step of [ask], where there is one.
  static T _as<T>(HaleyAsk? ask, String words, T Function() run) => ask == null ? run() : ask.step(words).take(run);

  /// The answer to these is the owner's private content (texts, mail, notifications, the clipboard, a
  /// contact): said and shown, never stored or given to the other surface.
  static bool privateWords(String said) {
    if (HaleyAccountRoute.privateCredentialReply(said) != null) return true;
    if (HaleyDictation.ownsLiteral(said)) return true;
    final heard = HaleyHeard.normalize(said);
    return HaleySensorRecord.privateRecordedStepsWords(heard) ||
        HaleySensorRecord.privateCalendarComparisonWords(heard) || matchOpenDocumentFind(heard) != null ||
        HaleyScreenOnly.wantsVisibleScreenSummary(heard) || FileRequest.privateLookupWords(heard) || HaleyPhotoSearch.privateLookupWords(heard) || HaleyLiveCamera.previewDescriptionWords(heard) || macroListWords(heard) || HaleySavedWorkflowInventory.wants(heard) || HaleyCaptures.wantsFileSize(heard) || HaleyFactFallback.asksSpeed(heard) || HaleyFactFallback.asksLocalIp(heard) || HaleyOutputHistory.wantsNamedShare(heard) ||
        HaleyAppControl.wantsLocalMemorySearch(heard) || HaleyMemory.wantsDayHistory(heard) ||
        _standaloneMessage(heard) || HaleyCompanionCommands.privateRead(heard) || HaleyHomeReads.wantsMessages(heard) ||
        HaleyNotificationDigest.wants(heard) || HaleyPlaceReminders.wants(heard) ||
        HaleySharedFiles.wants(heard) || HaleyOtp.wants(heard) ||
        HaleyRouter.personalListTypes.contains(JarvisIntent.fallback(heard).type);
  }

  static const _privateMessageStep = 'Private message or email request';
  static bool _standaloneMessage(String heard) => HaleyAccountRoute.instance.wants(heard) || HaleyEmailRoute.read(heard) != null ||
      HaleyMessageRoute.wants(heard) ||
      HaleyHomeReads.wantsEmail(heard) || HaleyCompanionCommands.wantsCall(heard);

  void _push(HaleyRun run, {String spoken = ''}) =>
      _announce({'kind': 'run', 'spoken': spoken, 'shown': run.shown, 'over': run.over, 'count': run.count, 'run': run.toJson()});

  /// Several steps in one request from the Home card, or words about the run in progress.
  /// Not handled (so the card routes the words as usual) when they are neither. A quick run
  /// answers in one reply; one that takes time answers at once and reports through the
  /// queue card (the time rule, HaleyRuns.quick).
  Future<Map<String, Object?>> steps(String said) async {
    if (HaleyAccountRoute.privateCredentialReply(said) case final reply?) {
      return _private(reply);
    }
    final heard = said.trim();
    final runs = HaleyRuns.instance;
    await runs.load(quiet: true);
    runs.onChange ??= (run) {
      if (run.shown) _push(run);
    };
    if (runs.answer(heard)) return _done('Okay.');
    final about = runs.voice(heard);
    if (about != null) return _done(about);
    final parts = HaleyMultiRequest.split(heard);
    if (parts == null) return _notHandled;
    await runs.loadTimes();
    final safeParts = [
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
          _standaloneMessage(HaleyHeard.normalize(part)) ? _privateMessageStep : part,
    ];
    final hasPrivate = safeParts.contains(_privateMessageStep) ||
        safeParts.contains(HaleyMultiRequest.privateMemoryStep) ||
        safeParts.contains(HaleyPhotoSearch.privateQueueLabel) ||
        safeParts.contains(FileRequest.privateQueueLabel) ||
        safeParts.contains(HaleyScreenOnly.privateQueueLabel) ||
        safeParts.contains(HaleySensorRecord.privateStepsQueueLabel) ||
        safeParts.contains(HaleySensorRecord.privateCalendarQueueLabel) ||
        safeParts.contains(openDocumentFindQueueLabel);
    final run = runs.begin(hasPrivate ? safeParts.join('; ') : heard, safeParts,
        expected: runs.expected(safeParts));
    final quick = Completer<Map<String, Object?>>();
    final ask = HaleyAsk.current;
    unawaited(() async {
      final said = <String>[];
      // One step's turn at a time, so each reads its own reply and its own long job.
      Future<(Map<String, Object?>, HaleyLongJob?)> turn(String words, RunStep step) {
        final mine = _stepGate.then((_) async {
          lastJob = null;
          // Each step's turn is its own: a document read-back it hears is answered only by
          // this step's own Yes or No, never by another step's words.
          final out = await runZoned(() => _as(ask, words, () => HaleyUndo.asOne(() => this.run(HaleyHeard.normalize(words)))), zoneValues: {HaleyDocumentTools.turnKey: step});
          return (out, lastJob);
        });
        _stepGate = mine.then((_) {}, onError: (Object _) {});
        return mine;
      }

      Future<void> work(RunStep step) async {
        var words = step.text;
        while (true) {
          final normalized = HaleyHeard.normalize(words);
          if (words == HaleyMultiRequest.privateMemoryStep || words == HaleyPhotoSearch.privateQueueLabel ||
              words == FileRequest.privateQueueLabel || words == HaleyScreenOnly.privateQueueLabel ||
              words == HaleySensorRecord.privateStepsQueueLabel ||
              words == HaleySensorRecord.privateCalendarQueueLabel || words == openDocumentFindQueueLabel) {
            step
              ..state = RunState.failed
              ..note = switch (words) {
                HaleyPhotoSearch.privateQueueLabel => HaleyPhotoSearch.privateQueueNote,
                FileRequest.privateQueueLabel => FileRequest.privateQueueNote,
                HaleyScreenOnly.privateQueueLabel => HaleyScreenOnly.privateQueueNote,
                HaleySensorRecord.privateStepsQueueLabel => HaleySensorRecord.privateStepsQueueNote,
                HaleySensorRecord.privateCalendarQueueLabel => HaleySensorRecord.privateCalendarQueueNote,
                openDocumentFindQueueLabel => openDocumentFindQueueNote,
                _ => HaleyMultiRequest.privateMemoryNote,
              };
            break;
          }
          if (words == _privateMessageStep || privateWords(normalized)) {
            step
              ..state = RunState.failed
              ..note = 'Private results are not shown in the queue. Ask for this step on its own.';
            break;
          }
          final (out, news) = await turn(words, step);
          var reply = '${out['spoken'] ?? ''}'.trim();
          if (out['handled'] != true) {
            step
              ..state = RunState.failed
              // What is missing and what to do next, here: never "go to Haley's screen".
              ..note = out['needsUnlock'] == true
                  ? (reply.isNotEmpty ? reply : 'Unlock your phone, then ask for this one again.')
                  : 'I could not do "$words" as one of several. Ask me for just that one.';
            break;
          }
          // Queue rows go into history. Only the standalone native turn may
          // deliver a private result or launch an app/composer for review.
          if (out['privateRead'] == true || out['launch'] != null) {
            step
              ..state = RunState.failed
              ..note = out['privateRead'] == true
                  ? 'Private results are not shown in the queue. Ask for this step on its own.'
                  : 'This step needs a separate request to open its app or review screen. Nothing was opened by the queue.';
            break;
          }
          Map<String, Object?>? made;
          if (out['working'] == true && news != null) {
            step.note = '';
            run.show();
            made = await news.follow(run, step);
            if (made['cancelled'] == true) break; // taken out of the line: its row already says so
            reply = '${made['spoken'] ?? ''}'.trim();
          } else {
            final asked = stepQuestion(reply);
            if (asked != null && !run.cancelled) {
              final answer = await runs.ask(run, step, reply, asked);
              if (answer == null) break;
              step
                ..state = RunState.running
                ..choices = const []
                ..paused = Completer<void>();
              run.touch();
              words = answer;
              continue;
            }
          }
          if (out['kind'] == 'studio' && out['id'] is String) _announce(out);
          if ((out['kind'] == 'code' || out['kind'] == 'document') && out['id'] is String) {
            step.result = {'kind': out['kind'], 'id': out['id'], 'title': out['title'],
              if (out['version'] is String) 'version': out['version']};
            _announce(out);
          }
          step.note = reply;
          if (made != null) {
            step.state = made['kind'] is String
                ? RunState.done
                : (made['stopped'] == true ? RunState.cancelled : RunState.failed);
            if (made['kind'] is String) step.result = {'kind': made['kind'], 'id': made['id'], 'version': made['version'], if (made['job'] != null) 'job': made['job']};
          } else {
            final ended = out['working'] == true ? RunState.uncertain : stepOutcome(reply);
            step.state = (run.cancelled || step.stopAsked) && ended != RunState.done ? RunState.cancelled : ended;
          }
          break;
        }
        step.endedAt = DateTime.now();
        if (step.state == RunState.done && step.startedAt != null) {
          runs.learned(step.text, step.endedAt!.difference(step.startedAt!));
        }
        if (step.note.isNotEmpty) said.add(step.note);
        run.touch();
      }

      final open = <Future<void>>[];
      for (final step in run.steps) {
        if (step.state != RunState.queued) continue;
        step
          ..state = RunState.running
          ..startedAt = DateTime.now();
        run.touch();
        final doing = work(step).catchError((Object _) {
          step
            ..state = RunState.failed
            ..note = 'This step stopped unexpectedly. I could not verify its result.'
            ..endedAt = DateTime.now();
          said.add(step.note);
          run.touch();
        });
        open.add(doing);
        await Future.any([doing, step.paused.future]);
      }
      await Future.wait(open);
      if (!quick.isCompleted) {
        quick.complete(_done(said.join(' ')));
      } else {
        _push(run, spoken: run.completionSpoken);
      }
    }());
    Map<String, Object?> later() {
      run.show();
      return _done('Working on ${parts.length} steps. They are on the queue card.', working: true);
    }

    if (run.shown) {
      unawaited(quick.future.then((_) {}));
      quick.complete(later());
      return quick.future;
    }
    return Future.any([quick.future, Future.delayed(_stepQuick, () {
      if (quick.isCompleted) return quick.future;
      final m = later();
      quick.complete(m);
      return m;
    })]);
  }

  Future<Map<String, Object?>> _insertLiteral(String said) async {
    final result = await HaleyDictation.insertLiteral(said, withoutScreen: true);
    final ask = HaleyAsk.current;
    if (ask != null && ask.parent == null &&
        const {AskSource.ownerVoice, AskSource.ownerTyped}.contains(ask.source)) {
      _savedTopic = null;
      await HaleyOpenTurn.endPrivate(by: HaleyOpenTurn.card, asked: ask.at);
    }
    return {..._private(result.spoken), ...?result.result};
  }

  /// A card turn: while the phone is locked nothing learned is used or recorded (learning plan v3).
  /// A turn that saw the phone lock stays locked even after a later unlock: it
  /// counts the locks since it began.
  Future<Map<String, Object?>> run(String said) async {
    if (HaleyAccountRoute.privateCredentialReply(said) case final reply?) {
      return _private(reply);
    }
    if (HaleyLiveCamera.previewDescriptionWords(said)) {
      final ask = HaleyAsk.current;
      if (!cardUnlocked || ask?.locked == true) return {
        ..._private('Unlock your phone to describe the camera preview.'), 'needsUnlock': true,
      };
      if (ask == null || ask.parent != null || ask.surface != AskSurface.card ||
          !HaleyLiveCamera.previewDescriptionWords(ask.words) ||
          Zone.current[HaleyDocumentTools.turnKey] != null ||
          !const {AskSource.ownerVoice, AskSource.ownerTyped}.contains(ask.source)) {
        return _private('Ask about the camera preview directly on the phone.');
      }
      final epoch = _lockEpoch, session = HaleyDocumentTools.sessionGeneration;
      bool current() => cardUnlocked && epoch == _lockEpoch && session == HaleyDocumentTools.sessionGeneration;
      _savedTopic = null;
      await HaleyOpenTurn.endPrivate(by: HaleyOpenTurn.card, asked: ask.at);
      final reply = await haleyCardCamera().describePreview(active: current);
      return _private(current() ? reply : 'That camera request ended.');
    }
    final macros = macroListWords(said);
    if (macros || HaleySavedWorkflowInventory.wants(said)) {
      final ask = HaleyAsk.current;
      final label = macros ? 'macros' : 'workflows';
      final matches = macros ? macroListWords : HaleySavedWorkflowInventory.wants;
      if (!cardUnlocked || ask?.locked == true) return {
        ..._private('Unlock your phone to list saved $label.'), 'needsUnlock': true,
      };
      if (ask == null || ask.parent != null || ask.surface != AskSurface.card ||
          !matches(HaleyHeard.normalize(ask.words)) ||
          Zone.current[HaleyDocumentTools.turnKey] != null ||
          !const {AskSource.ownerVoice, AskSource.ownerTyped}.contains(ask.source)) {
        return _private('Ask for saved $label directly on the phone.');
      }
      final epoch = _lockEpoch, session = HaleyDocumentTools.sessionGeneration;
      bool current() => cardUnlocked && epoch == _lockEpoch && session == HaleyDocumentTools.sessionGeneration;
      final reply = macros ? await macroTitles(active: current) : await HaleySavedWorkflowInventory.answer(active: current);
      _savedTopic = null;
      await HaleyOpenTurn.endPrivate(by: HaleyOpenTurn.card, asked: ask.at);
      return _private(current() ? reply : 'That list request ended.');
    }
    final fileSize = HaleyCaptures.wantsFileSize(said);
    if (fileSize || HaleyFactFallback.asksSpeed(said)) {
      final ask = HaleyAsk.current;
      if (!cardUnlocked) return {
        ..._private(fileSize ? 'Unlock your phone to check the file size.' : 'Unlock your phone to check its GPS speed.'),
        'needsUnlock': true,
      };
      if (ask == null || ask.parent != null || Zone.current[HaleyDocumentTools.turnKey] != null ||
          !const {AskSource.ownerVoice, AskSource.ownerTyped}.contains(ask.source)) {
        return _private(fileSize ? 'Ask for that file size directly on the phone.' : 'Ask for your GPS speed directly on the phone.');
      }
      final epoch = _lockEpoch, session = HaleyDocumentTools.sessionGeneration;
      bool current() => cardUnlocked && epoch == _lockEpoch && session == HaleyDocumentTools.sessionGeneration;
      final reply = fileSize ? (await HaleyCaptures.instance.fileSize(stillActive: current)).spoken
          : await HaleyFactFallback.speedReply(allowed: current);
      _savedTopic = null;
      await HaleyOpenTurn.endPrivate(by: HaleyOpenTurn.card, asked: ask.at);
      return _private(reply);
    }
    if (HaleyDictation.ownsLiteral(said)) return _insertLiteral(said);
    if (HaleySensorFall.response(said) != null && Zone.current[HaleyDocumentTools.turnKey] == null &&
        (HaleyAsk.current == null || const {AskSource.ownerVoice,AskSource.ownerTyped,AskSource.ownerTap}.contains(HaleyAsk.current?.source))) {
      if (await HaleySensorFall.handle(said) case final answer?) return {'handled':true,'spoken':answer};
    }
    // Direct entry (including resumed runs) must not consume a private
    // follow-up before applying the same lock check as the native channel.
    if (!cardUnlocked && (HaleyAccountRoute.instance.touches(said) || _lockedAsk(said))) {
      return {..._private('Unlock your phone and I will get that.'), 'needsUnlock': true};
    }
    if (Zone.current[HaleyDocumentTools.turnKey] != null) return _runOnce(said); // a step of a queue
    final lockAt = _lockEpoch;
    final boundary = await _syncChatBoundary();
    unawaited(HaleyMemory.instance.beginOwnerTurn(HaleyAsk.current));
    final turnAt = HaleyAsk.current?.at ?? DateTime.now();
    final asked = HaleyQuestions.instance;
    final previous = _savedTopic;
    _savedTopic = null;
    var words = await asked.heard(said);
    Map<String, Object?>? before;
    while (true) {
      final follow = before == null && previous != null && asked.current == null &&
          _keepsSavedTopic(words) ? await _answerSavedTopic(previous) : null;
      Map<String, Object?> out = follow ??
          await HaleyQuestions.answeringItself<Future<Map<String, Object?>>>(() => _runOnce(words));
      if (before != null) {
        // What she read back, and then what came of it, as one reply.
        out = {...before, ...out, 'spoken': [before['spoken'], out['spoken']].whereType<String>().where((s) => s.isNotEmpty).join(' ')};
      }
      // "Don't ask again" was said to this before: its yes is hers to give. The second time only for a
      // question that came of the first ("that chat just changed").
      if (cardUnlocked && before?['itself'] == null && asked.takeItself()) {
        before = {...out, if (before != null) 'itself': true};
        words = 'yes';
        continue;
      }
      final note = asked.takeNote();
      // A turn a tool answered is part of the conversation too: kept for follow-ups and as an
      // episode for later days (memory audit, Dec 15). Private reads are never kept.
      final heard = '${out['spoken'] ?? ''}'.trim();
      if (out['handled'] == true && out['privateRead'] != true && out['working'] != true && heard.isNotEmpty &&
          answerForTest == null && cardUnlocked && lockAt == _lockEpoch && !privateWords(said)) {
        if (boundary != null && await _syncChatBoundary() == boundary && cardUnlocked && lockAt == _lockEpoch) {
          keepTurn(said, heard);
        }
        unawaited(HaleyMemory.instance.afterTurn(said, heard).catchError((Object _) => null));
      }
      if (out['handled'] == true && out['privateRead'] == true) {
        await HaleyOpenTurn.endPrivate(by: HaleyOpenTurn.card, asked: turnAt);
      }
      return {
        ...out,
        if (note != null && out['handled'] == true) 'spoken': '${out['spoken'] ?? ''} $note'.trim(),
        ..._choices(),
      }..remove('itself');
    }
  }

  Future<Map<String, Object?>> _runOnce(String said) {
    final epoch = _lockEpoch;
    return runZoned(() async {
      // The owner's switches as they are now: this engine may have started before the screen
      // changed one ("my online features are off" while they were on, Dec 10).
      await _settingsFresh();
      unawaited(HaleyChatReply.instance.learnNames()); // "is Threema connected": the phone's own chat apps
      // A reply that named a permission or switch to turn on offered to open Permissions
      // (HaleyPermissionOffer); the owner's yes opens Haley there, from the card too.
      // "Did you mean: ...? Say yes." from the router: only a yes within the minute runs it.
      final net = await _onlineReply(said);
      if (net != null) return net;
      final account = HaleyAccountRoute.instance;
      if (account.wants(said)) {
        if (!cardUnlocked || Zone.current[HaleyDocumentTools.turnKey] != null) {
          return _private('Ask for that account on its own with the phone unlocked.');
        }
        final session = HaleyDocumentTools.sessionGeneration;
        final answer = await answerSharedAccount(said, withoutScreen: true,
            active: () => cardUnlocked && epoch == _lockEpoch &&
                session == HaleyDocumentTools.sessionGeneration);
        if (answer != null) {
          lastSpoken = '';
          _routerAsk = null;
          return {'handled': true, 'spoken': answer.spoken, ...?answer.result};
        }
      } else if (Zone.current[HaleyDocumentTools.turnKey] == null) {
        // A queue step is part of an earlier request, not a new one.
        account.clearContext();
      }
      final asked = _routerAsk;
      _routerAsk = null;
      if (asked != null && DateTime.now().isBefore(asked.until)) {
        final reply = HaleyReply.read(said, verbs: const {'open it'});
        if (reply == HaleyReply.no) return _done('Okay.');
        if (reply != null) {
          if (asked.asked) {
            final out = await _runOnce(asked.request);
            return out['handled'] == true ? out : {..._done('Opening Haley for that.'), 'launch': 'haley-app', 'words': asked.request};
          }
          if (asked.screen) return {..._done('Opening Haley for that.'), 'launch': 'haley-app', 'words': asked.request};
          if (asked.skill == null) return _screenGoal(asked.request);
          // The skill she named, by its id and in the words she said: never sorted again, which could
          // end in another one.
          final ran = cardUnlocked ? await runSkillById(asked.skill!, asked.request, _quick) : HaleyOutcome.notMine;
          if (!ran.mayTryNext) return {..._done(ran.spoken), ...ran.asResult};
          // Nothing was started by id (only looking and opening run that way). The owner has just
          // said yes to these very words, read back to them, so they are done as if the owner had
          // said them (review Dec 30, #7: "can you please call Mom", yes, then "I could not do
          // that one" for every call and text that was reworded).
          // Marked as said yes to, so the same words are not asked about a second time.
          _yesTo = asked.request;
          final Map<String, Object?>? tried;
          try {
            tried = cardUnlocked ? await _runOnce(asked.request) : null;
          } finally {
            _yesTo = null;
          }
          return tried?['handled'] == true ? tried! : _done('I could not do that one. Nothing was changed.');
        }
      }
      final removal = await HaleySoundRemovalOffer.instance.answer(said);
      if (removal != null) return _done(removal);
      final open = HaleyPermissionOffer.instance.answer(said);
      if (open == true) return {..._done('Opening Permissions.'), 'launch': 'haley-permissions'};
      if (open == false) return _done('Okay.');
      // Her "which one?" first, whatever it was about: no other route may take the pick.
      final names = HaleyNameMatch.instance;
      if (cardUnlocked && Zone.current[HaleyDocumentTools.turnKey] == null) {
        final apps = names.waitingKind == 'app';
        // An app she did not offer, said to "which app?", opens as well.
        String? picked;
        // An app she did not offer is still the answer, and the rest of the request carries on
        // (asked before the reply, which drops the question when the words are none of its choices).
        final offered = HaleyQuestions.choices.any((c) => HaleyNameMatch.plain(c) == HaleyNameMatch.plain(said));
        if (apps && !offered) {
          final bare = await HaleySkillPhone.bareApp(said);
          if (bare != null) {
            picked = await names.carryOnWith(bare);
            names.clear();
          }
        }
        picked ??= await names.reply(said);
        final did = _pickedDid;
        _pickedDid = null;
        if (picked != null) return {'handled': true, 'spoken': picked, ...?names.takeDid(), ...?did, ..._choices()};
      }
      var out = {...await _runTurn(said), ..._choices()};
      // "Always" was said to this before: no question.
      if (HaleyInternetOffer.instance.pending != null) {
        await HaleyApprovals.instance.init();
        if (HaleyApprovals.instance.isAlways('online.turn_on')) out = await _onlineReply('yes') ?? out;
      }
      final spoken = out['spoken'];
      if (out['handled'] != true || spoken is! String || out['working'] == true) {
        HaleyPermissionOffer.instance.offer('');
        return out;
      }
      if (HaleyNotesCheck.promises(spoken)) await HaleyNotesCheck.refresh();
      final told = HaleyPermissionOffer.instance.offer(spoken);
      return {...out, 'spoken': cardUnlocked && out['launch'] == null ? await HaleySoundRemovalOffer.instance.offer(told) : told};
    },
        zoneValues: {HaleyExperience.lockedZoneKey: () => !cardUnlocked || _lockEpoch != epoch});
  }

  /// What a waiting question offers, shown as buttons by the card. None while locked.
  static Map<String, Object?> _choices() {
    if (!cardUnlocked) return const {};
    final open = HaleyQuestions.choices;
    return open.isEmpty ? const {} : {'choices': open};
  }

  static int _lockEpoch = 0;
  /// Changes on every lock: work begun before a lock never finishes into the unlocked phone.
  static int get lockEpoch => _lockEpoch;
  @visibleForTesting
  static void lockedForTest() => _lockEpoch++;

  Future<Map<String, Object?>> _runTurn(String said) async {
    final heard = said.trim();
    if (heard.isEmpty || heard.length > 2000) return _notHandled;
    if (cardUnlocked && Zone.current[HaleyDocumentTools.turnKey] == null) {
      final own = await _ownSkill(heard);
      if (own != null) return own;
    }
    // Who Haley is (SOUL.md, USER.md, AGENT.md, her manner and the owner's name) as saved on
    // her screen, so the card's offline replies speak as the same Haley (master list,
    // Personality). Before this the card engine never loaded them and used the defaults.
    await refreshPersona();
    // Owner memory on the card (the memory-on-card design, Dec 9): "remember that ...",
    // "forget ...", and the answer to its read-back, through the same sealed memory and gate
    // as the screen. Nothing is written until the card has spoken the read-back in full and
    // the owner then says yes; the card refuses all of it while the phone is locked.
    final memory = await _memoryTurn(heard);
    if (memory != null) return memory;
    // Documents: the owner's own answer to a waiting read-back ("Save ...? Say yes to save.")
    // comes first, exactly as said; anything else drops it and the turn carries on.
    final docs = HaleyDocumentTools.instance;
    // The Home session this turn belongs to: if the card closes while it runs, its prompt is
    // a late continuation and is never armed for the next session.
    final session = HaleyDocumentTools.sessionGeneration;
    final reply = docs.hasPendingReply || docs.canSaveAs || docs.clarifying != null
        ? await _documentTransaction(() => _docReply(heard))
        : await _docReply(heard);
    if (reply != null) return _withDelivery(session, {..._done(reply.spoken), ...?reply.result});
    // The Files list in front on the card: "open the second one", "go up", "file 3" mean that
    // list, ahead of the photo, attachment and card pickers below (B25; card words stay cards).
    if (HaleyFilesView.showing && HaleyFilesView.words(FileRequest.plainAsk(heard)) != null) {
      final ask = FileRequest.parse(heard);
      if (ask != null) {
        final r = await answerSharedFile(ask, withoutScreen: true,
            stillActive: () => cardUnlocked && session == HaleyDocumentTools.sessionGeneration);
        return {..._private(r.spoken), ...?r.result};
      }
    }
    // The table is a private surface, not an image title or a command to
    // open the app. The board is the same handler used by the app.
    if (HaleyPictureBoard.requestsTable(heard)) {
      bool active() => !HaleyExperience.locked && session == HaleyDocumentTools.sessionGeneration;
      if (!active()) return _private('Unlock your phone to open the picture table.');
      final words = await haleyPictureBoard.answerLoosely(heard, stillActive: active);
      if (!active()) return _private('That picture request ended.');
      return _private(words ?? 'I could not open the picture table.');
    }
    final restricted = HaleyScreenOnly.privateHandoff(heard);
    if (restricted != null) return _private(restricted);
    if (Zone.current[HaleyDocumentTools.turnKey] == null) {
      if (cardUnlocked && HaleyCaptures.instance.wants(heard)) {
        final given = await HaleyCaptures.instance.answer(heard);
        if (given != null) return {..._private(given.spoken), ...?given.result};
      }
      if (HaleySharedFiles.wants(heard)) {
        final shared = await HaleySharedFiles.instance.answer(heard, withoutScreen: true);
        if (shared != null) return {'handled': true, 'spoken': shared.spoken, 'privateRead': true};
      }
      if (HaleyHomeReads.wantsMessages(heard) && !cardUnlocked) {
        return _private('Unlock your phone to check your message notifications.');
      }
      final privateRead = await HaleyHomeReads.read(heard);
      if (HaleyHomeReads.notificationRead(heard) &&
          (!cardUnlocked || session != HaleyDocumentTools.sessionGeneration)) {
        return _private('That message request ended. Ask again with the phone unlocked.');
      }
      if (privateRead != null) {
        // Do not put filenames or notification titles into repeat/continuation state.
        return {
          ..._private(HaleyHomeReads.say(privateRead)),
          // Texts from the phone's own inbox do not hang on notification access.
          if (HaleyHomeReads.notificationRead(heard) && !privateRead.fromPhone) 'privateKind': 'notifications',
        };
      }
    }
    if (HaleyPlaceReminders.wants(heard)) {
      lastSpoken = '';
      if (!cardUnlocked) return _private('Unlock your phone to manage location reminders.');
      if (Zone.current[HaleyDocumentTools.turnKey] != null) {
        return _private('Ask for the location reminder on its own. The queue changed nothing.');
      }
      bool current() => cardUnlocked && HaleyDocumentTools.sessionGeneration == session;
      final route = _quick.where((q) => q.op == 'standard_commands').firstOrNull;
      if (route == null) return _private('I could not check that location reminder.');
      final answer = await runZoned(() => route.answer(heard),
          zoneValues: {HaleyStandardCommands.placeReminderActiveKey: current});
      return _private(current()
          ? answer?.spoken ?? 'I could not check that location reminder.'
          : 'That location reminder request ended. Ask again to check it.');
    }
    if (HaleyCompanionCommands.readsCaller(heard)) {
      lastSpoken = '';
      if (!cardUnlocked) return _private('Unlock your phone to check who is calling.');
      final answer = await HaleyCompanionCommands.instance.answer(
        heard,
        active: () => cardUnlocked && HaleyDocumentTools.sessionGeneration == session,
      );
      if (!cardUnlocked || HaleyDocumentTools.sessionGeneration != session) {
        return _private('That private request ended. Nothing was shown.');
      }
      if (answer != null) return {..._private(answer.spoken), 'privateKind': 'notifications'};
    }
    if (HaleyCompanionCommands.readsClipboard(heard)) {
      lastSpoken = '';
      if (!cardUnlocked) return _private('Unlock your phone before asking to read the clipboard.');
      if (Zone.current[HaleyDocumentTools.turnKey] != null) {
        return _private('Ask to read the clipboard on its own. The queue did not read it.');
      }
      final answer = await HaleyCompanionCommands.instance.answer(heard);
      if (!cardUnlocked || HaleyDocumentTools.sessionGeneration != session) {
        return _private('That private request ended. Nothing was shown.');
      }
      if (answer != null) return _private(answer.spoken);
    }
    // An answer to Haley's question, or a correction, joins the request it belongs to: the same
    // record the screen uses. Written only when the card answers; a request handed to the
    // screen is joined there, once.
    // Only the owner's original, standalone words may address a person or answer a pending
    // draft: the queue and the model cannot approve it. The owner's own yes to the read-back
    // sends, as on Haley's screen (owner, Dec 11: texting as good as any phone assistant's);
    // without the Text messages permission the draft opens for the owner to send.
    // A document attachment is never a reply to the last conversation.
    // Without a document the owner must first select the item to share.
    if (matchChartEmailDraft(heard) == null && HaleyDocumentWorkspace.instance.source == null &&
        HaleyScreenOnly.find(heard) != null &&
        HaleySkillBook.match(heard)?.id == 'doc.email_draft') {
      return _private(cardUnlocked
          ? 'Choose a document, chart or table first. No email was drafted.'
          : 'Unlock your phone to work with documents.');
    }
    if (matchChartEmailDraft(heard) != null) {
      if (!cardUnlocked || HaleyExperience.locked) {
        return _private('Unlock your phone to review the chart draft.');
      }
      final source = HaleyAsk.current?.source;
      if (Zone.current[HaleyDocumentTools.turnKey] != null ||
          source == AskSource.ownerRemote || source == AskSource.proactive ||
          source == AskSource.external) {
        return _private('Ask for that chart draft directly in Haley.');
      }
      return {..._askRouted(heard,
        'Haley needs to be on screen to review the chart attachment. Want me to open it? Say yes.'),
        'privateRead': true};
    }
    if (HaleyDocumentTools.photoChartGoal(heard)) {
      if (!cardUnlocked || HaleyExperience.locked) {
        return _private('Unlock your phone to use the document camera.');
      }
      final source = HaleyAsk.current?.source;
      if (Zone.current[HaleyDocumentTools.turnKey] != null ||
          source == AskSource.ownerRemote || source == AskSource.proactive ||
          source == AskSource.external) {
        return _private('Ask for the document camera directly in Haley.');
      }
      return _askRouted(heard,
          'The document camera needs Haley on screen. Want me to open it? Say yes.');
    }
    final email = HaleyEmailRoute.read(heard);
    final isText = HaleyMessageRoute.wants(heard);
    final standalone = Zone.current[HaleyDocumentTools.turnKey] == null;
    if (!standalone && _standaloneMessage(heard)) {
      return _private('Ask for messages or email on their own. The queue did not do this step.');
    }
    if (standalone && HaleyCompanionCommands.wantsCall(heard)) {
      HaleyMessageRoute.clear();
      if (!cardUnlocked) return _private('Unlock your phone to ask for a call.');
      final call = await answerSharedCall(heard, withoutScreen: true,
          active: () => cardUnlocked && HaleyDocumentTools.sessionGeneration == session);
      if (!cardUnlocked || HaleyDocumentTools.sessionGeneration != session) {
        return _private('That call request ended. Check your phone before trying again.');
      }
      if (call != null) return {..._private(call.spoken), ...?call.result};
    }
    if (standalone && (email != null || isText || HaleyMessageRoute.waiting)) {
      if (!cardUnlocked) {
        HaleyMessageRoute.clear();
        return _private('Unlock your phone before asking about messages.');
      }
      // "Reply to that" answers the message she read out last; the read-back names who it goes to.
      if (HaleyMessageRoute.wantsReply(heard) && HaleyMessageRoute.read(heard) == null) {
        HaleyMessageRoute.clear();
        final missing = HaleyMessageRoute.missing(heard);
        if (missing != null) return _private(missing);
      }
      if (email != null) {
        final draft = answerSharedEmail(heard)!;
        return {
          ..._private(draft.spoken),
          if (draft.result?['messageLaunch'] case final String uri) 'launch': uri,
        };
      }
      final texting = await answerSharedMessageTurn(heard);
      if (texting != null) {
        if (!cardUnlocked || HaleyDocumentTools.sessionGeneration != session) {
          HaleyMessageRoute.clear();
          return _private('That message request ended. Check your messaging app before trying again.');
        }
        final delivery = texting.result!;
        return {
          ..._private(texting.spoken),
          'privateDraftPending': delivery['privateDraftPending'],
          if (delivery['messageLaunch'] case final String uri) 'launch': uri,
        };
      }
    }
    // Before the file jobs, whose batch delete is for Haley's folder: the phone's own photos.
    if (HaleyPhotoTrash.instance.wants(heard)) {
      final gone = await answerSharedPhotoTrash(heard,
          active: () => cardUnlocked && session == HaleyDocumentTools.sessionGeneration);
      if (gone != null) {
        return gone.result?['privateRead'] == true
            ? _private(gone.spoken) : {..._done(gone.spoken), ...?gone.result};
      }
    }
    // Use the owner's words, not text rewritten by a model or the planner.
    if (Zone.current[HaleyDocumentTools.turnKey] == null) {
      final pick = await HaleyModelPickVoice.instance.answer(heard, unlocked: cardUnlocked);
      if (pick != null && HaleyModelPickVoice.instance.neededScreen && cardUnlocked) {
        // Downloads, checks and new models are served by her screen only: it takes the owner's words.
        return {..._done('Model downloads and checks run on Haley\'s screen. Opening it now.'), 'launch': 'haley-app', 'words': heard};
      }
      if (pick != null) return _done(pick);
    }
    final model = await HaleyAppControl.instance.answerHomeModel(heard,
        direct: Zone.current[HaleyDocumentTools.turnKey] == null);
    if (model != null) return _done(model.spoken);
    final workflow = RegExp(r'^(?:please )?run (?:the )?(?:workflow|pipeline) (.+?)(?: with input (.+))?[.!?]*$',
        caseSensitive: false).firstMatch(heard);
    if (workflow != null && !RegExp(r'^(?:with|on) ',caseSensitive:false).hasMatch(workflow[1]!) && (workflow[1]?.length ?? 0) <= 60) {
      if (!cardUnlocked) return _private('Unlock your phone before running a saved workflow.');
      if (Zone.current[HaleyDocumentTools.turnKey] != null) {
        return _private('Ask for this workflow on its own. The queue did not start it.');
      }
      final source = HaleyAsk.current?.source;
      if (source == AskSource.ownerRemote || source == AskSource.proactive || source == AskSource.external) {
        return _private('Ask for this workflow directly in Haley.');
      }
      bool current() => cardUnlocked && session == HaleyDocumentTools.sessionGeneration && !HaleyExperience.locked;
      final legacy = await HaleyVoiceRuntime.instance.existingTextWorkflowFromCard(heard, current: current);
      if (!current()) return _private('That workflow request ended. Check Pipeline Studio before trying again.');
      if (legacy != null) return _private(legacy);
      final result = await StudioSession.instance.runSavedHomeText(workflow[1]!, workflow[2] ?? '');
      return current() ? _private(result) : _private('That workflow request ended. Check Pipeline Studio before trying again.');
    }
    final vaultEpoch = _lockEpoch;
    final vaultSession = HaleyDocumentTools.sessionGeneration;
    bool modelSetupCurrent() => cardUnlocked && _lockEpoch == vaultEpoch &&
        HaleyDocumentTools.sessionGeneration == vaultSession;
    final vault = await ModelVaultVoice.instance.answerFromHome(heard, current: modelSetupCurrent);
    if (vault != null) {
      if (!modelSetupCurrent()) return _private('Unlock your phone to check or change your models.');
      return vault.isEmpty ? _toScreen(heard) : _done(vault);
    }
    final exactApp = AppLauncherService.cardApp(heard);
    if (exactApp != null) return _done(await AppLauncherService.instance.launchFromCard(exactApp));
    if (ExplicitMediaRoute.parse(heard) == ExplicitMediaRoute.pandoraStation) {
      return _done("I don't have a verified Pandora station shortcut for that request yet.");
    }
    await HaleyRuns.instance.load(quiet: true);
    final made = HaleyRuns.instance.lastMade;
    // Putting right what she just made is worth loading the model for.
    final redo = made != null && HaleyContinuation.corrects(heard, DateTime.now().difference(made.at));
    final t = HaleyContinuation.dropContrast(await HaleyOpenTurn.resolve(heard,
        made: made,
        by: HaleyOpenTurn.card,
        ownReply: lastSpoken,
        // Asked without her whole persona, of whichever model is ready now (the online one when
        // it is first, the phone's only when it is already loaded), and never waited on for long.
        ask: askForTest ??
            (prompt) => AiService.instance
                .plainRoute(system: 'You join a follow-up to the request it belongs to. Reply as told, nothing else.', message: prompt, phone: redo ? () async => true : _residentNow)
                .timeout(Duration(seconds: redo ? 30 : 8))));
    // An email to one address ("draft an email to sam@example.com saying ..."): the card opens
    // the phone's mail composer with it for review (the 'launch' entry); never sent, no model,
    // one answer. Read before the document routes: with a document open, the word "email" made
    // this a document goal and the offline planner wandered through ~10 steps).
    // "List everything we made" is the made-things list, never a document goal (owner, Dec 8:
    // "can I get a list of all of the files that we have generated?").
    // Dictation into the new document that is open and not saved yet: typed at once, no model.
    final typed = HaleyDocumentWorkspace.instance.dictate(t);
    if (typed != null) return _done(typed);
    final listAsk = HaleyOutputHistory.instance.parse(t);
    if (listAsk != null && !listAsk.open) {
      final made = await HaleyOutputHistory.instance.answer(t);
      if (made != null) return _done(made.spoken);
    }
    // A document goal ("write a letter to my landlord") goes to the goal loop the app uses,
    // before the skill-book restate by the model.
    // With no document open, words that only name "the/this file, photo, page" are tried on the
    // other routes first (role-play, Dec 9: "what do you see in this photo", "where did that
    // PDF go" got "I could not finish that with the document. No document open.").
    final open = HaleyDocumentWorkspace.instance.source != null;
    final noneNamed = !HaleyDocumentTools.newDocumentGoal(t) &&
        !HaleyDocumentTools.folderGoal(t) &&
        !RegExp(r'\b(?:spread[\s-]*sheet|work[\s-]*book|excel|cell)\b', caseSensitive: false).hasMatch(t);
    // What another tool takes by its words is that tool's, as on her screen: "translate good morning
    // to French" is not about the open document, and "delete this file" is asked of what is there.
    // An explicit new draft already has an owner and must reach the document
    // review even when the optional skill router cannot make a pick.
    // The live document on the card takes its plain edits first, with no model, exactly as on
    // her screen: "change cell B3 to 7", "type ...", "let me edit", "resume", undo and redo.
    if (HaleyDocumentWorkspace.instance.isOffice) {
      final control = await HaleyIntercepts.documentControl(t);
      if (control != null) return _withDelivery(session, _done(control));
    }
    final explicitDraft = HaleyDocumentTools.newDocumentGoal(t);
    if (!explicitDraft && docs.routesGoal(t) &&
        (!_namedSpreadsheet.hasMatch(t) && !_namedOfficeFile.hasMatch(t) && _quick.any((a) => a.wants(t)) ||
         (!open && noneNamed && FileRequest.parse(t) == null))) {
      final first = await _answer(t, allowFallback: false, direct: t.trim().toLowerCase() == heard.toLowerCase());
      if (first['handled'] == true) return _withDelivery(session, first);
    }
    final doc = docs.routesGoal(t) ? await _documentTransaction(() => _docGoal(t)) : await _docGoal(t);
    final out = doc != null ? _withDelivery(session, {..._done(doc.spoken), ...?doc.result})
        // Another tool's read-back on the same gate (deleting a made thing) is acknowledged too.
        : _withDelivery(session, await _answer(t, direct: t.trim().toLowerCase() == heard.toLowerCase()));
    // Notification previews are private: the card shows them only while the phone is still
    // unlocked, and they never go into the follow-up record.
    final notes = doc == null && HaleyNotificationDigest.wants(t);
    if (notes && out['handled'] == true) {
      // Not for "say that again" either.
      lastSpoken = '';
      return {...out, 'privateRead': true, 'privateKind': 'notifications'};
    }
    if (doc == null && out['handled'] == true && HaleyCompanionCommands.privateRead(t)) {
      lastSpoken = '';
      return {...out, 'privateRead': true};
    }
    if (out['privateRead'] == true) return out; // private results never become a continuation
    if (out['handled'] == true && out['spoken'] is String) {
      await HaleyOpenTurn.write(request: t, reply: out['spoken'] as String, by: HaleyOpenTurn.card, asked: HaleyAsk.current?.at);
    }
    return out;
  }

  /// A document turn's answer. Its prompt becomes answerable only when the card reports it
  /// displayed it (native "delivered" with this "docAck"); a turn whose Home session ended
  /// while it ran arms nothing for the next one.
  /// The card's memory gate, opened on first use (the sealed store is on this engine).
  static JarvisMemoryGate? _memoryGate;
  static Future<JarvisMemoryGate?> Function()? memoryGateForTest;
  static void resetMemoryForTest() => _memoryGate = null;

  /// Loads the saved persona for this engine; a failure keeps what it had (never blocks a turn).
  static Future<void> refreshPersona() async {
    try {
      await (await SharedPreferences.getInstance()).reload();
      await HermesEvolutionService.instance.reload();
      await PersonalityService.instance.reload();
    } on Object {
      // Storage unreadable: the defaults or the last loaded persona stay.
    }
  }

  /// Set by the card before each turn: the phone is unlocked (fail closed until told).
  static bool cardUnlocked = false;

  Future<Map<String, Object?>?> _memoryTurn(String heard) async {
    final waiting = _memoryGate?.awaitingAnswer == true;
    if (!waiting && OwnerMemory.commandOf(heard) != MemoryCommand.write && !JarvisMemoryGate.aboutName(heard)) {
      if (cardUnlocked && JarvisMemoryGate.needsSubject(heard)) {
        return _private(JarvisMemoryGate.noSubject);
      }
      return null;
    }
    // A step of a queued request is never a memory change or its answer: the
    // owner asks for that on its own, and the queue never holds a read-back.
    if (Zone.current[HaleyDocumentTools.turnKey] != null) {
      _memoryGate?.interrupt();
      return _private('I change my memory only when you ask for that on its own. Nothing changed.');
    }
    if (!cardUnlocked) {
      _memoryGate?.interrupt();
      return _private('Unlock your phone to change my memory. Nothing changed.');
    }
    JarvisMemoryGate? gate;
    try {
      gate = _memoryGate ??= await (memoryGateForTest?.call() ??
          OwnerMemory.openBackend(ChannelMemoryBackend()).then((m) => JarvisMemoryGate(m, speaksLater: true, recallPermit: HaleyMemory.instance.readRecallPermit)));
    } on Object {
      gate = null;
    }
    if (gate == null) {
      return waiting ? null : _private('I can\u2019t open my memory right now. Nothing changed.');
    }
    final reply = await gate.intercept(heard, JarvisTurnOrigin.ownerVoice);
    if (reply == null) return null;
    return {
      ..._private(reply.text),
      if (reply.readBackId != null) 'memoryAck': reply.readBackId,
    };
  }

  /// A private answer: never kept for "say that again" or the follow-up record.
  static Map<String, Object?> _private(String spoken) {
    lastSpoken = '';
    return {'handled': true, 'spoken': HaleyPhrasing.instance.forPanel(spoken), 'privateRead': true};
  }

  /// The card spoke the read-back [id] to its end, or it was cut off ([id] null).
  static void memorySpoken(String? id) {
    final gate = _memoryGate;
    if (gate == null) return;
    if (id == null && gate.awaitingAnswer) lastSpoken = '';
    if (id == null) {
      gate.interrupt();
    } else {
      gate.readBackSpoken(id);
    }
  }

  Map<String, Object?> _withDelivery(int session, Map<String, Object?> out) {
    final docs = HaleyDocumentTools.instance;
    if (session != HaleyDocumentTools.sessionGeneration) {
      docs.dropPending();
      return out;
    }
    final ack = docs.deliveryAck;
    return ack == null ? out : {...out, 'docAck': ack};
  }

  /// One document transaction (a goal through doc_write to its read-back, or the yes through
  /// the native commit) holds the engine the way a long job does (pendingJobs), through the
  /// shared queue's reservation count, so wake-off cannot stop the engine mid-write. The
  /// work runs only once native has admitted the hold; if that handshake fails nothing is
  /// written. A read-back waiting for its yes holds nothing: wake-off ends it unsaved.
  Future<HaleyTurnResult?> _documentTransaction(Future<HaleyTurnResult?> Function() work) async {
    _reservations++;
    try {
      try {
        await _pendingJobs?.call(_reservations);
      } on Object {
        HaleyDocumentTools.instance.dropPending();
        return const HaleyTurnResult('I could not keep Haley ready for that, so nothing was written. Ask me again.');
      }
      return await work();
    } finally {
      _reservations--;
      try { await _pendingJobs?.call(_reservations); } on Object { /* nothing more to release */ }
    }
  }

  /// The owner's answer to a document or folder read-back (HaleyDocumentTools.ownerReply):
  /// a yes saves, a no drops it. A saved new document brings its news (kind "document").
  static Future<HaleyTurnResult?> pendingDocumentReply(String said) async {
    final docs = HaleyDocumentTools.instance;
    // The answer to "as a document?" (the same logic as the app, HaleyDocumentTools
    // .clarifyAnswer): a no first, then a plain yes or a whole-turn choice; only from the
    // turn that asked, in its session, before it expires, and on Home once it was shown.
    final choice = docs.clarifyAnswer(said);
    if (choice != null) {
      final goal = choice.goal;
      return goal == null ? HaleyTurnResult(choice.spoken!) : documentGoalTurn(goal, clarified: true);
    }
    // The store still owns delivery, queue-step identity and expiry.
    return answerSharedDocumentOwner(said);
  }

  /// A document goal runs in the same goal loop the app uses (offline: document actions,
  /// planned on the phone). Its read-back is the answer; the yes comes in the next turn.
  static final _namedSpreadsheet = RegExp(
    r'^(?:open|load|pull up) (?:(?:the|my) )?(.+?) (spreadsheet|workbook|document|doc|presentation|slides|slide deck|deck)[.!?]*$',
    caseSensitive: false,
  );

  /// "Open Garden plan.docx": an Office file by its own name opens live in the card, the same
  /// as by voice in the app. The shared file list has no queue on the card.
  static final _namedOfficeFile = RegExp(
    // Spoken, the dot may come as " dot " or not at all ("open fruit stock xlsx").
    r'^(?:open|load|pull up|bring up) (?:(?:the|my) )?(.+?)(?:\.| dot | )(docx?|xlsx?|pptx?|odt|ods|odp|csv)[.!?]*$',
    caseSensitive: false,
  );

  /// Shows the open Office document live in its own card: the native card hosts the shared
  /// session's surface and answers true only once that exact session is on screen (unlocked,
  /// approved). Haley edits only after that; a card of an earlier document never matches.
  static Future<bool> Function(HaleyDocumentWorkspace ws) showOfficeOnCard = (ws) async {
    final id = ws.officeSessionId;
    if (!ws.isOffice || id == 0) return false;
    try {
      // The card answers true only once it shows this exact session (hosted, unlocked).
      final shown = await _port.invokeMethod<Object?>('announce', {
        'kind': 'office', 'officeSessionId': id, 'id': '$id', 'title': ws.source?.name,
      });
      if (shown != true) return false;
    } on Object {
      return false;
    }
    // The card shows only a current, unlocked, approved session; the same snapshot says so here.
    return ws.adoptOffice(id);
  };

  /// The live document card is on top and no other app's text box has the cursor: "type ..."
  /// is for the document. The card layer reports it ('officeFront').
  static bool officeCardInFront = false;

  static Future<HaleyTurnResult?> documentGoalTurn(String goal, {bool clarified = false}) async {
    final docs = HaleyDocumentTools.instance;
    // "My pictures" can be the gallery or hers: asked once, then remembered. Taken as a folder here
    // first, the card never asked and never used the pick (owner's phone, Dec 12).
    if (HaleyLearnedMeaning.instance.wants(goal)) return null;
    final officeMatch = _namedOfficeFile.firstMatch(goal.trim());
    final officeFile = officeMatch == null ? null : '${officeMatch[1]!.trim()}.${officeMatch[2]!.toLowerCase()}';
    final named = officeFile == null ? _namedSpreadsheet.firstMatch(goal.trim()) : null;
    final file = officeFile == null && named == null ? FileRequest.parse(goal) : null;
    // Looking and opening go to the one list her screen uses too (W3 step D).
    if (file?.looksOnly ?? false) return null;
    if (file != null) return answerSharedFile(file, withoutScreen: true);
    final sheet = officeFile ?? named?[1]?.trim();
    final kind = named?[2]?.toLowerCase();
    if (sheet != null &&
        !RegExp(r'^(?:this|that|current|active|latest|last|new|another)$|\bthen\b',
          caseSensitive: false).hasMatch(sheet)) {
      final generation = HaleyDocumentTools.sessionGeneration;
      final result = await docs.run(
        TaskStep(action: 'doc_open', params: {
          'name': sheet,
          if (kind == 'spreadsheet' || kind == 'workbook') 'type': 'spreadsheet',
        }),
        stillActive: () => generation == HaleyDocumentTools.sessionGeneration,
        presentOfficeEditor: showOfficeOnCard,
      );
      return HaleyTurnResult(result.note);
    }
    if (HaleyDocumentTools.wantsDirectReview(goal) || !docs.routesGoal(goal)) return null;
    // "Make a list of ...", "create a story about ...": a file, or just said? Ask first.
    final question = clarified ? null : docs.askIfDocument(goal);
    if (question != null) return HaleyTurnResult(question);
    final executor = TaskExecutor.instance;
    if (executor.isBusy) {
      return const HaleyTurnResult('I am still working on the last document. Ask again when it is done.');
    }
    final status = await executor.executeTask(goal, offline: true, presentOfficeEditor: showOfficeOnCard);
    final ws = HaleyDocumentWorkspace.instance;
    return HaleyTurnResult(executor.ownerPrompt ??
        (status == TaskStatus.success ? ws.status : 'I could not finish that with the document. ${ws.status}'));
  }


  /// Injected in tests; the real one asks the on-phone model.
  static Future<String> Function(String system, String prompt)? restateForTest;

  /// What is on screen for the router: a few plain words, and the skill-id prefixes that go
  /// with it (a picture card open adds the picture skills). The card layer sets it.
  static ({String label, List<String> skills}) Function() routerScreen = () => (label: 'home screen', skills: const <String>[]);

  /// A routed request that sends, deletes or spends, waiting for the owner's yes.
  static final _lockedPrivate = RegExp(r'^(?:phone\.(?:contacts|messages|email|call|digest|notifications|chat_apps|clipboard|otp_type)|online\.(?:mail_account|drive|youtube_account|accounts)|plan\.(?:calendar|notes|reminder|todo|braindump|finance)|files\.|media\.photo_search|memory\.)');
  static final _someonesNumber = RegExp(r"\b[a-z]+(?:'s|s) (?:(?:phone|cell|mobile|home|work|office|new) )?(?:number|address|email|birthday)\b", caseSensitive: false);
  /// Words that are plainly a job and not talk: they match a skill Haley has, and are an order
  /// or a look-up of the owner's own things. When no tool takes such words the card says so in
  /// one line; the chat model is not asked to talk about it.
  static bool isJob(String said) {
    final t = said.trim();
    if (_someonesNumber.hasMatch(t)) return true;
    final job = HaleySkillBook.match(t);
    if (job == null || job.id.startsWith('talk.') || job.status == SkillStatus.notBuilt) return false;
    final mine = _someonesNumber.hasMatch(t) || RegExp(r'\bmy\b', caseSensitive: false).hasMatch(t);
    final order = RegExp(
            r'^(?:please )?(?:give me|get me|find|look up|pull up|bring up|show me|read me|read|open|call|text|message|email|send|play|start|stop|cancel|delete|remove|add|set|turn|save|share|move|copy|rename|create|make)\b',
            caseSensitive: false)
        .hasMatch(t);
    final question = RegExp(r'^(?:what|why|how|who|when|where|which|is|are|does|do|can|could|should|would)\b', caseSensitive: false).hasMatch(t);
    return order || (mine && !question) || _someonesNumber.hasMatch(t);
  }

  /// Volumes, the sound mode, Wi-Fi, Bluetooth and the player in use, in one request or several; null when any of it is
  /// something else, so nothing is half done. They show and read nothing, and need no unlock.
  static List<String>? _lockedParts(String said) {
    final words = said.startsWith(stepsMark) ? said.substring(stepsMark.length) : said;
    if (HaleySensorFall.response(words) != null) return [words];
    final parts = [for (final p in HaleyMultiRequest.split(words) ?? [words]) HaleyHeard.normalize(p)];
    return parts.every((p) => _lockedMedia.wants(p) || HaleyStandardCommands.soundOnly(p) || HaleyStandardCommands.radio(p) != null) ? parts : null;
  }

  static final _lockedMedia = HaleyMediaControl(locked: true);

  Future<Map<String, Object?>?> lockedControls(String said) async {
    if (HaleySensorFall.response(said) != null) {
      if (HaleyAsk.current != null && !const {AskSource.ownerVoice, AskSource.ownerTyped, AskSource.ownerTap}.contains(HaleyAsk.current?.source)) return null;
      final reply = await HaleySensorFall.handle(said);
      return reply == null ? null : {'handled':true,'spoken':reply};
    }
    final parts = _lockedParts(said), everyday = _cardCommands();
    if (parts == null) return null;
    final told = <String>[];
    for (final p in parts) {
      if (HaleyStandardCommands.radio(p) case final flip?) {
        // Without her shell only Android's own switch can do it, and that needs the unlock.
        told.add(await everyday.flipSwitch(flip) ?? 'Unlock your phone and ask again: my shell is not connected, so only Android can switch that.');
        continue;
      }
      final done = _lockedMedia.wants(p) ? await _lockedMedia.answer(p) : await everyday.answer(p);
      if (done != null) told.add(done.spoken);
    }
    return told.isEmpty ? null : {'handled': true, 'spoken': told.join(' ')};
  }

  /// What stays shut on a locked phone, and what another person's voice does not get by asking.
  static bool private(String said) => HaleyAppControl.wantsLocalMemorySearch(HaleyHeard.normalize(said)) ||
      HaleyMemory.wantsDayHistory(HaleyHeard.normalize(said)) ||
      HaleyAccountRoute.instance.touches(said) ||
      _lockedAsk(said) || (_savedTopic != null && _keepsSavedTopic(said));

  // One immediate, unlocked correction can refer to the previous recall.
  // Keep only the question locally, never the protected answer or a model prompt.
  static ({String question, DateTime until, int epoch, int session})? _savedTopic;
  static bool _keepsSavedTopic(String said) {
    final words = said.toLowerCase().replaceAll('’', "'").replaceAll(RegExp(r'[.!?]+$'), '').trim();
    return words == "that's not what i'm asking you" || words == "that's not what i'm asking" ||
        words == "that's not what i asked" || words == "what else do you remember";
  }

  static Future<Map<String, Object?>?> _answerSavedTopic(
    ({String question, DateTime until, int epoch, int session}) topic,
  ) async {
    bool active() => cardUnlocked && topic.epoch == _lockEpoch &&
        topic.session == HaleyDocumentTools.sessionGeneration && turnClock().isBefore(topic.until);
    if (!active()) return null;
    try {
      final fact = await HaleyMemory.instance.factFor(topic.question);
      if (!active()) return _private('That conversation ended.');
      if (fact != null) {
        return _private('${HaleyMemory.sayFact(fact)} I don’t have anything else saved about that.');
      }
    } on Object {
      // An unavailable saved topic is not sent to another route or provider.
    }
    return null;
  }

  static bool _lockedAsk(String t) {
    if (privateWords(t) || FileRequest.parse(t) != null) return true;
    final wanted = HaleySkillBook.match(t);
    return (wanted != null && _lockedPrivate.hasMatch(wanted.id)) || _someonesNumber.hasMatch(t) || _readsPrivateRoute(t);
  }

  /// What the lock screen's "is this private?" answers for [t].
  @visibleForTesting
  static bool lockedPrivateForTest(String t) => _lockedAsk(t);

  /// The words go to a route that reads the owner's own things (the calendar, notes, to-dos): the
  /// same readers the unlocked card uses, so the lock screen cannot miss what they take (phone
  /// check, Dec 30: "when is my next payday" went to the chat model while locked).
  static bool _readsPrivateRoute(String t) {
    if (HaleyCalendar.whenAsked(t) != null || HaleyCalendar.asksAboutDay(t)) return true;
    final type = JarvisIntent.fallback(t).type;
    return type == JarvisIntentType.calendar || type == JarvisIntentType.routine || HaleyRouter.personalListTypes.contains(type);
  }

  ({String request, DateTime until, bool screen, HaleySkill? skill, bool asked})? _routerAsk;

  /// A reminder she said on the card ends in a question; a yes asks for [request] as the owner would.
  void offer(String words, String request) {
    final it = _routerAsk = (request: request, until: DateTime.now().add(const Duration(seconds: 90)), screen: false, skill: null, asked: true);
    HaleyQuestions.instance.ask('router', words,
        waiting: () => _routerAsk == it && DateTime.now().isBefore(it.until), drop: () => _routerAsk = null);
  }

  /// The words the owner has just said yes to, while they run (independent review, Dec 30: a yes
  /// to "Did you mean" must not bring the same question back).
  String? _yesTo;

  /// Asks before [request] is done: by [skill], or on her own screen without one.
  Map<String, Object?> _askRouted(String request, String words, {HaleySkill? skill}) {
    final it = _routerAsk = (request: request, until: DateTime.now().add(const Duration(seconds: 60)), screen: skill == null, skill: skill, asked: false);
    return _done(HaleyQuestions.instance.ask('router', words,
        waiting: () => _routerAsk == it && DateTime.now().isBefore(it.until), drop: () => _routerAsk = null, verbs: const {'open it'}));
  }

  /// A task in other apps, done from the card in the app under it ([HaleyScreenGoal]).
  Future<Map<String, Object?>> _screenGoal(String goal) async {
    final epoch = _lockEpoch, session = HaleyDocumentTools.sessionGeneration;
    bool active() => cardUnlocked && epoch == _lockEpoch && session == HaleyDocumentTools.sessionGeneration;
    if (!active()) return _private('Unlock your phone and ask me again.');
    return _done(await HaleyScreenGoal.run(goal, active: active));
  }

  /// The same, with the owner's "ask before sensitive actions" question first where it applies.
  Future<Map<String, Object?>> _askScreenGoal(String goal) async {
    final ask = await HaleyScreenGoal.question(goal);
    if (ask == null) return _screenGoal(goal);
    // A queue cannot hold the question: asked for by itself it can.
    if (Zone.current[HaleyDocumentTools.turnKey] != null) return _done('That one needs your yes first, so ask for it on its own.');
    final it = _routerAsk = (request: goal, until: DateTime.now().add(const Duration(seconds: 90)), screen: false, skill: null, asked: false);
    return _done(HaleyQuestions.instance.ask('router', ask.words,
        waiting: () => _routerAsk == it && DateTime.now().isBefore(it.until), drop: () => _routerAsk = null,
        always: ask.always, quiet: ''));
  }

  /// What a skill picked from the buttons brought with it (a card, an app to open).
  Map<String, Object?>? _pickedDid;

  /// A request no route took, although the skill book knows a built skill for it: the on-phone
  /// model says it again in that skill's own wording, keeping the owner's details, and the
  /// routes get one more try. The owner's way of asking is never a reason to do nothing.
  Future<Map<String, Object?>> _answer(String t, {bool direct = true, bool allowFallback = true}) async {
    final first = await _try(t, direct: direct);
    if (first['handled'] == true || first['understood'] == true) return first;
    // Unclaimed conversation can answer directly or request one registered tool.
    // Restricted turns keep their own gates and never enter the normal conversation.
    // A greeting while a picture or song has the graphics chip: answered as it is, the chat model
    // cannot be loaded beside it (owner's phone, Dec 12: "how are you doing today", 27 seconds).
    if (_hello.hasMatch(t.toLowerCase().replaceAll(RegExp(r'[.!?,]+'), '').trim()) && await _chipTaken()) {
      return _done("I'm doing well, thanks. I'm in the middle of making something for you, so I'll keep this short.");
    }
    final screen = routerScreen();
    // Locked and private: said so before any model is asked (the router and the chat model
    // both got "what is Brenda's number" on the lock screen, Dec 11 7:10 AM).
    if (!cardUnlocked && restateForTest == null && _lockedAsk(t)) {
      return {..._private('Unlock your phone and I will get that.'), 'needsUnlock': true};
    }
    // "What is the gate code?": no route took it, so a fact saved by exactly that name answers it,
    // with no model (Motorola, Dec 27). Anything else carries on below as before.
    // Only the owner's own direct turn (not a queued or reworded step), private like every memory
    // read, and nothing once the phone locked while it was looked up.
    if (cardUnlocked && direct && allowFallback && restateForTest == null && Zone.current[HaleyDocumentTools.turnKey] == null) {
      final epoch = _lockEpoch;
      final named = await HaleyMemory.instance.answerNamedFact(t);
      // Checked whatever the answer: a lock while it looked must not let the turn go on afresh.
      if (!cardUnlocked || epoch != _lockEpoch) return _private('Unlock your phone and ask me again.');
      if (named != null) return _private(named);
    }
    // Plain talk needs no skill picked for it: the model was asked twice, 12 seconds (Dec 14).
    if (restateForTest == null && HaleyMemory.smallTalk(t)) return {...first, 'talk': true};
    final clock = Stopwatch()..start();
    final epoch = _lockEpoch, wasOpen = cardUnlocked;
    if (restateForTest == null) await _settingsFresh();
    final session = HaleyDocumentTools.sessionGeneration;
    bool active() => cardUnlocked && epoch == _lockEpoch && session == HaleyDocumentTools.sessionGeneration;
    final consult = allowFallback && wasOpen && direct && !private(t) && restateForTest == null &&
        Zone.current[HaleyDocumentTools.turnKey] == null ? HaleyConsult(recentTurns(), active,
        canOffer: (skill) => offersConversationTool(skill, _quick),
        onWriteStarted: _beginConsultWrite,
        onWriteEnded: () => _writing--,
        onWords: _consultPreview,
        prepare: () async {
          try {
            await HaleyMemory.instance.prepare(t).timeout(const Duration(milliseconds:900));
          } on Object {
            // A locked or busy memory store is optional.
          }
        }) : null;
    final routed = await pickSkill(t, conversation:consult, screen: screen.label, onScreen: screen.skills,
      apps: () => launcherNamesMentioned(t), talkFirst: true, mayOnline: mayRouteOnline(t, unlocked: wasOpen,
        inStep: Zone.current[HaleyDocumentTools.turnKey] != null || !allowFallback || !direct),
      mayLoad: () => cardUnlocked, ask: restateForTest);
    // Keep native app opening/closing on the panel. For other unclaimed
    // actions offer the owner's original words to the foreground planner.
    Map<String,Object?> fallback() {
      if (!allowFallback || !direct || !wasOpen || !cardUnlocked || epoch != _lockEpoch ||
          Zone.current[HaleyDocumentTools.turnKey] != null ||
          first['spoken'] != null || first['launch'] != null ||
          RegExp(r'^(?:open|launch|close|exit) ',caseSensitive:false).hasMatch(t) ||
          JarvisIntent.fallback(t).type != JarvisIntentType.action) return first;
      return _askRouted(t,'I can try that on my screen. Want me to open it? Say yes.');
    }
    if (consult != null && !active()) return _private('That conversation ended.');
    if (consult?.answer case final String words) {
      return {..._done(words), 'conversationReply':true};
    }
    if (consult?.rejected == true) return _private(HaleyConsult.unavailable);
    if (routed == null) return fallback();
    // The phone was locked while the model was thinking: nothing is run or offered for it.
    if (wasOpen && (!cardUnlocked || epoch != _lockEpoch)) return _private('Unlock your phone and ask me again.');
    // No model answered: the nearest skills as buttons, never a wait that ends in nothing. Only for
    // an order or a look-up, with the phone open, and not in the middle of a queue.
    if (routed.noModel && cardUnlocked && (routed.cued != null || isJob(t)) && Zone.current[HaleyDocumentTools.turnKey] == null) {
      final which = askWhichSkill(t, routed, _quick, notOn: OpPlace.screenOnly, onDone: (ran) => _pickedDid = ran.asResult);
      if (which != null) return _done(which);
    }
    final pick = routed.pick, why = routed.why;
    var out = first;
    var how = pick == null ? 'no pick ($why)' : pick.skill == null ? 'chat' : 'still not taken';
    final again = pick?.skill == null ? null : pick!.request;
    // Her screen never gets a skill's title in place of the owner's words ("List installed models
    // files" went there for "pull up my models page" and failed, Dec 12).
    final own = again != null && HaleySkillRouter.onlyTitle(again, pick!.skill!) ? t : again;
    // Opening a page of hers is never asked about.
    if (cardUnlocked && pick?.skill?.id == 'app.open_page') {
      final page = AppPage.named(own ?? t) ?? AppPage.named(t);
      if (page != null) return _toScreen('open ${page.title}');
    }
    // The owner's own words first: the router says which skill, and its wording is only for when the
    // skill cannot read them.
    if (again != null && cardUnlocked) {
      final ran = await runSkillById(pick!.skill!, t, _quick);
      if (!ran.mayTryNext) {
        how = 'done by ${ran.op}';
        final spoken = await consult?.finish(t, ran) ?? ran.spoken;
        if (consult != null && !active()) return _private('That conversation ended.');
        out = {...ran.asResult, ...(ran.op == 'dictionary' ? _done(spoken) : _private(spoken))};
      }
    }
    // Something to do in another app, step by step: done in the app under the card, in the owner's
    // own words, as on her own screen. A skill with a quicker way of its own gets that first.
    Future<void> onScreen({required bool only}) async {
      final s = pick?.skill;
      if (out['handled'] == true || s == null || !cardUnlocked || s.route != SkillRoute.screen || s.status == SkillStatus.notBuilt) return;
      final ops = {for (final o in HaleyOps.serving(s)) o.id};
      if (!ops.contains('screen_goal') || only && ops.length > 1 || !HaleyScreenGoal.can) return;
      how = 'done on the screen';
      out = await _askScreenGoal(t);
    }

    await onScreen(only: true);
    if (out['handled'] != true && pick?.skill != null && again != null &&
        routedRepairSkill(pick!.skill!) && direct && allowFallback && cardUnlocked &&
        Zone.current[HaleyDocumentTools.turnKey] == null) {
      final repaired = await repairRoutedAction(pick.skill!, t, again, _quick, active: active);
      if (!active()) return _private('That conversation ended.');
      if (repaired != null) return _done(repaired); // declined: the reworded route below still runs, with its confirm-first check
    }
    if (out['handled'] != true && again != null && again.toLowerCase() != t.toLowerCase()) {
      // Asked first when the skill the model named, or the skill its rewording would actually
      // run, sends, deletes or spends: the two can differ.
      final runs = HaleySkillBook.match(again);
      final saidYes = _yesTo != null && _yesTo!.toLowerCase() == own?.toLowerCase();
      final named = pick!.skill!;
      if (!saidYes && (HaleySkillRouter.confirmFirst(named, again) || (runs != null && HaleySkillRouter.confirmFirst(runs, again)))) {
        how = 'asked first';
        out = _askRouted(own!, 'Did you mean: $again? Say yes.', skill: named);
      } else {
        // The skill that was picked, by its id; only words it does not take go round the routes.
        // Locked, the old way keeps its own say on what may be told.
        final ran = cardUnlocked ? await runSkillById(named, again, _quick) : HaleyOutcome.notMine;
        if (ran.mayTryNext) {
          if (routed.why == 'conversation') return _private(HaleyConsult.unavailable);
          out = await _try(again, direct:false);
        } else {
          final spoken = await consult?.finish(t, ran) ?? ran.spoken;
          if (consult != null && !active()) return _private('That conversation ended.');
          out = {...ran.asResult, ...(ran.op == 'dictionary' ? _done(spoken) : _private(spoken))};
        }
        if (out['handled'] == true) how = ran.mayTryNext ? 'done' : 'done by ${ran.op}';
      }
    }
    // The model named a skill Haley has, but nothing on the card could run it (Drive, slides,
    // anything only her own screen does): her screen is opened with the request, instead of
    // the question going to chat as if it were talk ("my google drive" became a web search).
    // Locked, and the words are for something private (contacts, messages, mail, calendar,
    // notes, files, photos): no tool will read it, and the model must not answer in its place.
    // It said "I do not know Brenda's phone number, shall I look it up?" (phone, Dec 11).
    if (out['handled'] != true && !cardUnlocked) {
      if (_lockedAsk(t)) {
        return {..._private('Unlock your phone and I will get that.'), 'needsUnlock': true};
      }
    }
    if (routed.why == 'conversation' && pick?.skill != null && out['handled'] != true) {
      return _private(HaleyConsult.unavailable);
    }
    final picked = pick?.skill;
    await onScreen(only: false);
    // A question her quick answers did not take (a sum said an odd way): her own screen has the same
    // quick answers, so it is answered as talk and never "only on my own screen" (phone, Dec 12).
    if (out['handled'] != true && const {'plan.math', 'talk.dictionary'}.contains(picked?.id)) {
      how = 'answered as talk';
      out = {...first, 'talk': true};
    } else if (out['handled'] != true && picked != null && again != null && picked.status != SkillStatus.notBuilt && picked.route != SkillRoute.tool) {
      final does = HaleyOps.effectsOf(picked.id, t);
      final looks = does.every((e) => e == OpEffect.read || e == OpEffect.open);
      if (looks && !HaleyOps.serving(picked).any((o) => _quick.any((a) => a.op == o.id)) && Zone.current[HaleyDocumentTools.turnKey] == null && cardUnlocked) {
        // Only looking or opening, and only her screen has it: it opens with the request.
        // A yes is for what changes something.
        how = 'opened the screen';
        out = _toScreen(again);
      } else if (looks) {
        // The card has it too and could not read these words. Only reading was asked, so it is
        // answered as conversation, with the earlier turns and what she remembers, never a lesson in
        // how to ask (owner, Dec 14: "what can you tell me about my dog" got "ask me like this" three times).
        // Private data (messages, mail, calendar, contacts, notes, files, photos) is never answered
        // by the model, which cannot see it and would make it up (review, Dec 15).
        if (RegExp(r'^(?:messages?|sms|mail|email|calendar|contacts?|notes?|files?|photos?|gallery|call)\b').hasMatch(picked.id)) {
          how = 'said how to ask';
          out = _done('I could not read that request. Try: "${picked.say.first}".');
        } else {
          how = 'answered as talk';
          out = {...first, 'talk': true};
        }
      } else {
      // Asked first: the owner is never sent to Haley's screen unasked (owner, Dec 6).
      how = 'offered the screen';
      out = _askRouted(own!, 'I can only do that one on my own screen for now. Want me to open it? Say yes.');
      }
    }
    // Breadcrumb without the words: which skill, and whether routing got it done.
    unawaited(const MethodChannel('haley/hearing')
        .invokeMethod<void>('note', 'card routed to ${pick?.skill?.id ?? (pick == null ? 'none' : 'chat')} of ${routed.of.length} -> $how ms=${clock.elapsedMilliseconds}')
        .catchError((Object _) {}));
    if (out['handled'] == true) return out;
    // Read by the model and found to be talk: answered as talk, whatever word it holds.
    if (out['talk'] == true) return out;
    if (pick != null && pick.skill == null && !isJob(t)) return {...first,'talk':true};
    return fallback();
  }

  /// Observes successful legacy card dispatch during host parity tests.
  @visibleForTesting
  static void Function(String block)? parityBlockForTest;

  static Map<String, Object?> _traceParity(String block, Map<String, Object?> result) {
    assert(() {
      parityBlockForTest?.call(block);
      return true;
    }());
    return result;
  }

  Future<Map<String, Object?>> _try(String t, {bool direct = true}) async {
    try {
      // These private tools must be requested in the owner's original words.
      if (HaleyCompanionCommands.readsClipboard(t) ||
          HaleyCompanionCommands.readsCaller(t) || HaleyPlaceReminders.wants(t)) return _notHandled;
      if (direct) {
        final epoch = _lockEpoch;
        final notes = await NotesKnowledgeService.instance.answerSearch(t,
            unlocked: () => cardUnlocked && epoch == _lockEpoch);
        if (notes != null) return _traceParity('notes-search', _done(notes));
      }
      // Long jobs first: "make a song about what time it is" is a song, not the time.
      final long = await _longJob(t, ownerWords: direct);
      if (long != null) {
        // Asked for by itself (not a step of a run): the job gets a run of one step, so
        // the queue card rule (30 s, overlap) applies to it too (#1005 item 1).
        final job = lastJob;
        if (long['working'] == true && job != null && Zone.current[HaleyDocumentTools.turnKey] == null) {
          unawaited(HaleySingleRun.track(t, job, push: _push));
        }
        return _traceParity('long-job', long);
      }
      // Only the phone's own clock: "what time is it in London" or "what time does Walmart
      // close" are not this, and go on to the panel's usual routes.
      if (HaleyCalendar.wantsPermissionSettings(t)) {
        if (!direct || Zone.current[HaleyDocumentTools.turnKey] != null) return _notHandled;
        if (!cardUnlocked) return _private('Unlock your phone to open Calendar permissions.');
        return {..._private(HaleyCalendar.permissionOpening), 'launch': 'calendar-permissions'};
      }
      if (plainClock(t)) return _traceParity('clock', _done(HaleyLocalClock.reply(t, _now)));
      if (HaleyFactFallback.asksLocalIp(t)) {
        if (!direct || Zone.current[HaleyDocumentTools.turnKey] != null) return _notHandled;
        final epoch = _lockEpoch;
        final reply = await HaleyFactFallback.localIpReply(t, () => _facts('answer', t),
            allowed: () => cardUnlocked && epoch == _lockEpoch);
        return _traceParity('fact', _private(reply));
      }
      final fact = await HaleyFactFallback.answer(t, () => _facts('answer', t));
      if (fact != null) return _traceParity('fact', _done(fact));
      // A personal question that a saved fact answers ("where is my locker code"), as on her screen.
      if (direct && cardUnlocked && Zone.current[HaleyDocumentTools.turnKey] == null && HaleyMemory.mayRecall(t)) {
        try {
          final saved = await HaleyMemory.instance.factFor(t);
          if (saved != null && cardUnlocked) {
            _savedTopic = (question:t, until:turnClock().add(const Duration(seconds:90)),
                epoch:_lockEpoch, session:HaleyDocumentTools.sessionGeneration);
            return _traceParity('saved-fact', _private(HaleyMemory.sayFact(saved)));
          }
        } on Object {
          // Her memory cannot be opened now: the other routes answer as before.
        }
      }
      // Something about the owner, told to the card: noticed here as it is after a turn on her screen.
      if (direct && cardUnlocked && Zone.current[HaleyDocumentTools.turnKey] == null) {
        try {
          final told = await HaleyMemory.instance.told(t);
          if (told != null && cardUnlocked) return _traceParity('told', _private(told));
        } on Object {
          // Her memory cannot be opened now: the words go on as ordinary talk.
        }
      }
      HaleySkillPhone.namedApp = null;
      for (final q in _quick) {
        if (!q.wants(t)) continue;
        final epoch = _lockEpoch;
        final r = await q.answer(t);
        if (r == null || r.spoken.isEmpty) continue;
        if (r.result?['privateRead'] == true) {
          if (!cardUnlocked || epoch != _lockEpoch) {
            return _traceParity('quick:${q.op}', _private('Unlock your phone and ask again.'));
          }
          return _traceParity('quick:${q.op}', {..._private(r.spoken), ...?r.result});
        }
        return _traceParity('quick:${q.op}', {..._done(r.spoken), ...?r.result});
      }
      // A route understood the words and left them to the panel's own action (closing an app
      // it cannot see from here): no lookup and no rewording, the panel acts at once.
      if (HaleySkillPhone.namedApp != null) return _traceParity('named-app-handoff', const {'handled': false, 'understood': true});
      final calendarApp = await answerCalendarLaunch(t, withoutScreen: true);
      if (calendarApp != null) {
        return _traceParity('calendar-app', {..._done(calendarApp.spoken), 'launch': calendarApp.result?['launch']});
      }
      final localIntent = JarvisIntent.fallback(t);
      if (localIntent.type == JarvisIntentType.calendar) {
        if (RegExp(r'\b(?:remind|reminder|add|create|cancel|delete|move|reschedule)\b|\bschedule (?:a|an|me)\b', caseSensitive: false).hasMatch(t)) {
          return _done(HaleyCalendar.unclear);
        }
        if (Zone.current[HaleyDocumentTools.turnKey] != null) {
          return _private('Calendar details are not shown in the queue. Ask for them on their own.');
        }
        if (!cardUnlocked) return _private('Unlock your phone before asking about your calendar.');
        return _traceParity('calendar-answer', _private(await HaleyRouter.day(t, askPermission: false)));
      }
      final personal = localIntent.type == JarvisIntentType.routine;
      final queued = Zone.current[HaleyDocumentTools.turnKey] != null;
      if (HaleyRouter.personalListTypes.contains(localIntent.type)) {
        if (cardUnlocked) await HaleyRouter.refreshStores();
        final result = await HaleyRouter.answerPersonalList(localIntent, t,
            direct: direct, locked: !cardUnlocked, queued: queued);
        if (result != null) {
          return _traceParity('personal-list', result.result?['privateRead'] == true ? _private(result.spoken) : _done(result.spoken));
        }
        return _notHandled;
      }
      if (personal && !cardUnlocked) return _private('Unlock your phone to use your notes or to-do list.');
      final routed = await _routed(t, localIntent,
          allowNoteUndo: direct && cardUnlocked && !queued,
          allowPrivateListRead: !queued,
          shortPersonalAck: queued);
      if (personal && !queued && routed != null && routed.isNotEmpty) return _traceParity('private-routed', _private(routed));
      if (routed != null && routed.isNotEmpty) return _traceParity('routed', _done(routed));
      // What only her own screen can do, and her own pages ("open voice check"): her screen opens with
      // the request in hand. The owner is never told to go there and ask again (owner, Dec 12).
      if (HaleyScreenOnly.wantsScreenSummary(t) && direct && !queued) {
        final epoch = _lockEpoch;
        final session = HaleyDocumentTools.sessionGeneration;
        bool active() => cardUnlocked && epoch == _lockEpoch &&
            session == HaleyDocumentTools.sessionGeneration;
        if (!active()) return _private('Unlock your phone to summarize the screen.');
        final summary = await JarvisToolsService.instance
            .summarizeForegroundScreen(
                active: active, visibleOnly: HaleyScreenOnly.wantsVisibleScreenSummary(t));
        if (summary == null || !active()) {
          return _private('Ask again when your phone is unlocked.');
        }
        return _traceParity('screen-summary', _private(summary));
      }
      final acoustic = AcousticRequest.fromWords(t);
      if (acoustic != null && direct && !queued) {
        if (!cardUnlocked) return _private('Unlock your phone to check audio.');
        final report = await acoustic.report();
        if (!cardUnlocked) return _private('Unlock your phone to check audio.');
        return _traceParity('audio-report', _private(report));
      }
      // "Pairing code 123456" while Android's pairing screen is open: her own shell takes it.
      if (direct && !queued && HaleyShell.wantsCode(t)) {
        return _private(cardUnlocked ? await HaleyShell.pairWith(t) : 'Unlock your phone to pair my shell.');
      }
      final screenOnly = HaleyScreenOnly.find(t);
      if (screenOnly != null) {
        // A page has a destination, and so has what her screen carries out by itself. An unsupported action has only its
        // prerequisite, and may contain private input such as a pairing code.
        final page = HaleyAppControl.match(t);
        final opens = screenOnly.opens && !queued && (page is OpenPage || HaleyScreenOnly.carriesOn(t));
        if (opens && !cardUnlocked) return _private('Unlock your phone to open that screen.');
        return _traceParity('screen-only', opens
            ? _toScreen(t, spoken: '${screenOnly.say} Opening Haley.') : _done(screenOnly.say));
      }
      final page = HaleyAppControl.match(t);
      if (HaleyAppControl.wantsWakePhraseSetup(t)) {
        if (queued || !direct) return _done('Ask me directly to open Wake phrase settings. Nothing changed.');
        if (!cardUnlocked) return _private('Unlock your phone to set up a new wake phrase.');
        final setup = await HaleyAppControl.instance.answer(t, withoutScreen: true, launchAllowed: true);
        return _traceParity('wake-phrase-setup', {..._done(setup!.spoken), ...?setup.result});
      }
      if (page is OpenPage && page.page.isPrivateMemoryView) {
        if (queued || !direct) return _done('Ask to open ${page.page.title} separately.');
        final review = await HaleyAppControl.instance.answer(t, withoutScreen: true,
            launchAllowed: cardUnlocked);
        return _traceParity('app-page', {..._done(review!.spoken), ...?review.result});
      }
      if (page is SearchLocalMemory) {
        final search = await HaleyAppControl.instance.answer(t, withoutScreen: true,
            launchAllowed: direct && !queued && cardUnlocked);
        return _traceParity('memory-search', {..._private(search!.spoken), ...?search.result});
      }
      if (page is OpenPage) {
        if (page.page == AppPage.models && !cardUnlocked) {
          return _private('Unlock your phone to open Model selection.');
        }
        final reason = page.page.cardScreenReason;
        if (queued) return _traceParity('app-page', _done(reason ?? 'Open ${page.page.title} outside this queued step.'));
        if (reason != null && !cardUnlocked) return _private('Unlock your phone to open that screen.');
        return _traceParity('app-page', reason == null ? _toScreen(t)
            : _toScreen(t, spoken: '$reason Opening ${page.page.title}.'));
      }
      // Her model and her wake microphone, as her screen changes them.
      if (page != null) {
        return _traceParity('app-control', queued
            ? _done('Ask for that on its own, and I will do it.')
            : _done((await HaleyAppControl.instance.answer(t))!.spoken));
      }
      if (direct && !queued) {
        final bubble = await answerFloatingBubble(t);
        if (bubble != null) return _traceParity('bubble', _done(bubble.spoken));
        if (localIntent.type == JarvisIntentType.airGestures) {
          return _traceParity('air-gestures', _done(await AirGestureService.instance.answer(t)));
        }
        // "Scan this receipt", "look at this and tell me what's wrong": her camera, as on her screen.
        final look = HaleyLiveCamera.lookFor(localIntent.type, t);
        if (look != null) {
          if (!cardUnlocked) return _private('Unlock your phone to use the camera.');
          final seen = await haleyCardCamera().answer(look,
              stillActive: () => cardUnlocked && !HaleyExperience.locked);
          if (!cardUnlocked || HaleyExperience.locked) return _private('Unlock your phone to use the camera.');
          if (seen != null) return _traceParity('camera', _private(seen));
        }
      }
      final looked = await _lookUp(t, localIntent);
      if (looked != null && looked.isNotEmpty) return _traceParity('lookup', _done(looked));
      return _notHandled;
    } catch (_) {
      return _notHandled;
    }
  }

  static Map<String, Object?> _toScreen(String words, {String spoken = 'Opening that now.'}) =>
      {..._done(spoken), 'launch': 'haley-app', 'words': words};

  /// The routes the screen and the card share (HaleyRouter): to-do, notes, calendar, prices,
  /// scores. Read the same way as on the screen, answered by the same code.
  Future<String?> _routed(String t, JarvisIntent intent, {
    required bool allowNoteUndo, required bool allowPrivateListRead, required bool shortPersonalAck,
  }) async {
    if (!HaleyRouter.withoutScreen.contains(intent.type)) return null;
    await SettingsService.instance.refresh();
    if (HaleyRouter.needsInternet.contains(intent.type) && !SettingsService.instance.onlineAllowed) return _offline(t);
    await HaleyRouter.refreshStores();
    return HaleyRouter.answer(intent, t, allowNoteUndo: allowNoteUndo,
        allowPrivateListRead: allowPrivateListRead, shortPersonalAck: shortPersonalAck);
  }

  /// Injected in tests; the real ones use the map, the web tools and the on-phone model.
  static Future<String?> Function(String said)? lookUpForTest;

  /// A question answered from the map or the web (a place, its hours, a fact, the news, the
  /// weather), the same way Haley's own screen answers it: same intent reading, same tools,
  /// same online switch. Null when the request is none of these.
  Future<String?> _lookUp(String t, JarvisIntent intent) async {
    if (matchOpenDocumentFind(t) != null) return null;
    if (lookUpForTest != null) return lookUpForTest!(t);
    final follow = HaleyPlaceHours.instance.followUp(t);
    if (follow != null) return follow;
    final road = HaleyLookUp.commuteRequest(t);
    if (road != null || AirspaceRadarService.wants(t)) {
      await SettingsService.instance.refresh();
      if (!SettingsService.instance.onlineAllowed) return _offline(t);
      return road != null ? HaleyLookUp.answer(road, t) : AirspaceRadarService.instance.getSpokenAirspaceReport();
    }
    final place = HaleyPlaceHours.maybePlace(t);
    const online = HaleyLookUp.kinds;
    if (!place && !online.contains(intent.type)) return null;
    final settings = SettingsService.instance;
    await settings.refresh();
    if (place) {
      ({String place, String? town, String want})? asked;
      try {
        asked = HaleyPlaceHours.read(await AiService.instance
            .chat(message: HaleyPlaceHours.question(t), offlineVoice: true)
            .timeout(const Duration(seconds: 60)));
      } on Object {
        asked = null;
      }
      if (asked != null) {
        if (!settings.onlineAllowed) return _offline(t);
        final found = await HaleyPlaceHours.instance.answerFor(asked,
            homeTown: HaleyMemory.instance.homeTown(),
            locate: HaleyPlaceHours.phoneFix,
            metric: HaleyMemory.instance.preferredUnits() == 'metric');
        return found ??
            'I looked on the map for ${asked.place}${asked.town == null ? ' near you' : ' in ${asked.town}'} and found nothing. '
                'Try the full name, or add the town.';
      }
      if (!online.contains(intent.type)) return null;
    }
    if (!settings.onlineAllowed) return _offline(t);
    return HaleyLookUp.answer(intent, t);
  }

  /// Offered, not explained: a yes on the next turn turns online features on and asks again.
  static String _offline(String t) {
    const lead = 'I need the internet for that, and online features are off, so I will not guess.';
    return cardUnlocked && Zone.current[HaleyDocumentTools.turnKey] == null
        ? HaleyInternetOffer.instance.offer(t, lead: lead)
        : lead;
  }

  /// The owner's answer to that offer; null when [said] is something else.
  Future<Map<String, Object?>?> _onlineReply(String said) async {
    if (!cardUnlocked || Zone.current[HaleyDocumentTools.turnKey] != null) return null;
    final lock = _lockEpoch, session = HaleyDocumentTools.sessionGeneration;
    final ask = HaleyAsk.current;
    if (ask != null && !const {AskSource.ownerVoice, AskSource.ownerTyped, AskSource.ownerTap}.contains(ask.source)) return null;
    bool current() => cardUnlocked && _lockEpoch == lock &&
        HaleyDocumentTools.sessionGeneration == session && !HaleyExperience.locked;
    final net = await HaleyInternetOffer.instance.answer(said, active: current);
    if (net == null) return null;
    if (!current()) return _private('That Online request ended.');
    if (net.retry == null) return _done(net.spoken);
    final again = await _runTurn(net.retry!);
    return {...again, 'handled': true,
      'spoken': HaleyPermissionOffer.instance.offer(again['handled'] == true && '${again['spoken'] ?? ''}'.isNotEmpty
          ? '${net.spoken} ${again['spoken']}' : '${net.spoken} Ask me that again.'),
      ..._choices()};
  }

  /// A picture, sound or song asked for in words: starts it and returns what to say now, or
  /// null when the words ask for none of these. Used by typed requests in Haley's own screen,
  /// which must make the thing itself and never hand it to the screen agent.
  Future<Map<String, Object?>?> startLongJob(String said) => _longJob(said.trim());

  Future<void>? _resuming;

  /// Pictures, sounds and songs cut off because Haley was closed under them: started again once,
  /// and said. One cut off a second time is only told, so a phone that cannot finish it is not
  /// sent round again. Only these, and only on this phone: one that may have reached a connected
  /// service is told, never sent there again unasked (it may be made and charged already).
  Future<void> resumeCutOff({void Function(String request, HaleyLongJob job)? track}) =>
      _resuming ??= _resumeCutOff(track).whenComplete(() => _resuming = null);

  Future<void> _resumeCutOff(void Function(String request, HaleyLongJob job)? track) async {
    try {
      if (await const MethodChannel('com.local.haley/embedded_chat').invokeMethod<bool>('cutOff') ?? false) {
        _announce({'spoken': 'I was closed in the middle of my last answer. Ask me again and I will finish it.'});
      }
    } on Object {
      // No model on this phone: nothing was being answered.
    }
    final List<JobRecord> cut;
    try {
      cut = await (await _jobs())?.takeCutOff() ?? const [];
    } on Object {
      return; // Looked for again the next time she opens.
    }
    for (final j in cut) {
      if (j.again) {
        _announce({'spoken': 'I was closed again while making your ${j.title}, so I stopped trying. Ask me again when you want it.'});
        continue;
      }
      if (!j.onlyHere) {
        _announce({'spoken': 'I was closed while a connected service was making your ${j.title}. It may have been made there, so I did not send it again. Ask me again if you want another.'});
        continue;
      }
      lastJob = null;
      final out = await _longJob(j.request, again: true);
      final job = lastJob;
      if (out?['working'] != true || job == null) {
        _announce({'spoken': 'I was closed while making your ${j.title}, and I could not start it again. Ask me again when you want it.'});
        continue;
      }
      _announce({'spoken': 'I was closed while making your ${j.title}, so I started it again.'});
      track == null ? unawaited(HaleySingleRun.track(j.request, job, push: _push)) : track(j.request, job);
    }
  }

  Future<Map<String, Object?>?> _longJob(String t, {bool again = false, bool ownerWords = true}) async {
    final audio = HaleyAudioVoiceIntent.fromOwnerTranscript(t);
    final image = audio == null ? HaleyImageVoiceIntent.fromOwnerTranscript(t) : null;
    final String started;
    final Future<Map<String, Object?>> Function(String jobId) work;
    Future<void> Function() stop = _audioAdapter.cancel;
    var title = 'sound';
    final sound = audio is GenerateLocalAudio;
    final song = audio is GenerateLocalSong;
    final audioKind = sound ? 'sound' : 'song';
    final ask = HaleyAsk.current;
    final epoch = _lockEpoch;
    final session = HaleyDocumentTools.sessionGeneration;
    final approvedAudio = (sound || song) && !again && ownerWords &&
        HaleyOnlineAudio.ownerRequested(ask)
        ? await HaleyOnlineAudio.prepare(audioKind) : null;
    if (epoch != _lockEpoch || session != HaleyDocumentTools.sessionGeneration) {
      return _done('That request ended before generation started.');
    }
    final online = approvedAudio == null ? null : _onlineAudio();
    Future<void> beforePhone(String id) async { await (await _jobs())?.madeHere(id); }
    stop = () async { online?.stop(); await _audioAdapter.cancel(); };
    if (audio is GenerateLocalSong) {
      if (approvedAudio == null) {
        final blocked = await _audioAdapter.songLocalBlock();
        if (epoch != _lockEpoch || session != HaleyDocumentTools.sessionGeneration) {
          return _done('That request ended before generation started.');
        }
        if (blocked != null) return _done(blocked.spoken);
      }
      title = 'song';
      started = 'Making your ${audio.instrumental ? 'music' : 'song'} now. It takes a few minutes; I will tell you when it is ready.';
      work = (jobId) async {
        final out = await _audioAdapter.song(audio, keepCommitted: true, progressJobId: jobId,
            online: online, approved: approvedAudio,
            beforePhone: online == null ? null : () => beforePhone(jobId));
        return out is PresentAudioReview
            ? {
                'spoken': out.spoken.replaceFirst(' Opening it for your review.', ' Tap to listen.'),
                'kind': 'audio', 'id': out.id, 'version': out.version,
              }
            : {'spoken': out.spoken};
      };
    } else if (audio is GenerateLocalAudio) {
      if (approvedAudio == null) {
        final blocked = await _audioAdapter.soundLocalBlock();
        if (epoch != _lockEpoch || session != HaleyDocumentTools.sessionGeneration) {
          return _done('That request ended before generation started.');
        }
        if (blocked != null) return _done(blocked.spoken);
      }
      started = 'Making that sound now. I will tell you when it is ready.';
      work = (jobId) async {
        final out = await _audioAdapter.generate(audio, keepCommitted: true, progressJobId: jobId,
            online: online, approved: approvedAudio,
            beforePhone: online == null ? null : () => beforePhone(jobId));
        return out is PresentAudioReview
            ? {'spoken': out.maker == null ? 'Your sound is ready. Tap to listen.' :
                out.spoken.replaceFirst(' Opening it for your review.', ' Tap to listen.'), 'kind': 'audio', 'id': out.id, 'version': out.version}
            : {'spoken': out.spoken};
      };
    } else if (image is GenerateLocalImage) {
      title = 'picture';
      // Its own maker: stopping this one never stops another waiting or being made.
      // Started again by itself, it stays on this phone.
      late final String mine;
      final pictures = HaleyPictures(onlyHere: again, beforeHere: () async {
        try {
          await (await _jobs())?.madeHere(mine);
        } on Object {
          // Then a cut-off is only told, not started again.
        }
      });
      final local = _imagesGiven;
      final blocked = await pictures.prepareQueued(local: local,
          allowOnline: !again && ownerWords && HaleyOnlineAudio.ownerRequested(ask));
      if (epoch != _lockEpoch || session != HaleyDocumentTools.sessionGeneration || ask?.locked == true) {
        return _done('That request ended before generation started.');
      }
      if (blocked != null) return _done(blocked);
      Future<Object?> make(String method, Object? args) => local == null
          ? pictures.plain(method, args)
          : pictures.through(local, method, args);
      stop = () async {
        try {
          await make('cancel', null);
        } on PlatformException {
          // The maker says for itself how it ended.
        } on MissingPluginException {
          // Not this phone.
        }
      };
      started = 'Making your picture now. I will tell you when it is ready.';
      work = (jobId) async {
        mine = jobId;
        Object? item;
        try {
          item = await make('generate', HaleyPictureOptions.read(image.description).args(jobId: jobId));
        } on PlatformException {
          item = null;
        } on MissingPluginException {
          item = null;
        }
        final id = item is Map ? item['id'] : null;
        return id is String
            ? {'spoken': 'Your picture is ready${switch ((item as Map)['by']) { final String by => ', made by $by', _ => '' }}. Tap to see it.${HaleyPictureOptions.note(item)}', 'kind': 'picture', 'id': id, 'version': item['version']}
            : {'spoken': pictures.why.isEmpty ? 'The picture could not be made.' : pictures.why};
      };
    } else {
      return null;
    }
    // One is made at a time; another asked for meanwhile waits its turn in line (it is never
    // dropped), and each one's own news says when that one is ready.

    final handle = HaleyLongJob._(this, title, stop, HaleyJobQueue.newId('j'));
    // Reserve the headless engine before accepting work, including while writing the row.
    _reservations++;
    Future<void> release() async {
      _reservations--;
      try { await _pendingJobs?.call(_reservations); } on Object { /* Keep engine rather than dropping work. */ }
    }
    late final HaleyJobQueue q;
    late final JobRecord submitted;
    try {
      await _pendingJobs?.call(_reservations);
      final shared = await _jobs();
      if (shared == null) throw StateError('Shared job queue unavailable.');
      q = shared;
      submitted = await q.submit(id: handle.id, kind: title, title: title, request: t, again: again,
          here: title != 'picture' && approvedAudio == null);
      if (submitted.owner != q.owner || submitted.state != JobState.queued) {
        throw StateError('Shared job queue did not accept this request.');
      }
    } on Object {
      await release();
      return _done('I could not add that to the queue. Nothing was started.');
    }
    final ahead = submitted.ahead;

    final before = job ?? Future<void>.value();
    _line.add(handle);
    lastJob = handle;
    handle._queue = Future.value(q);
    final mine = job = before.then((_) async {
      Map<String, Object?> news;
      JobRecord? turn;
      if (!handle.cancelled) {
        try {
          turn = await q.waitTurn(handle.id, cancelled: () => handle.cancelled, onWait: (j) {
            if (j.ahead != handle._shared) {
              handle._shared = j.ahead;
              handle.onChange?.call();
            }
          });
        } on Object {
          turn = null;
        }
      }
      if (handle.cancelled || turn?.state == JobState.cancelled) {
        // Cancelled while it waited in line, here or on the other screen: it is never started.
        news = {'spoken': 'Cancelled before it started.', 'cancelled': true};
      } else if (turn == null || turn.state != JobState.running || turn.owner != q.owner) {
        news = {'spoken': 'The queue could not start this job.'};
      } else {
        handle._shared = 0;
        handle._begin();
        // The other screen may ask this one to stop; the maker's own ending says how it ended.
        final beat = Timer.periodic(const Duration(seconds: 2), (_) async {
                try {
                  if ((await q.heartbeat()).contains(handle.id) && !handle.stopping) await handle.stop();
                } on Object {
                  // Tried again at the next beat.
                }
              });
        try {
          news = await work(handle.id);
        } catch (_) {
          news = {'spoken': 'That did not finish.'};
        }
        handle._makerReturned = true;
        beat.cancel();
        // An already-committed artifact wins over a late stop request.
        await handle._stopPending;
        if (handle.stopping && news['kind'] is! String) {
          news = {'spoken': 'Stopped. No result was confirmed.', 'stopped': true};
        }
      }
      news = {...news, 'job': handle.id};
      {
        try {
          await q.finish(handle.id, _ending(news),
              result: news['kind'] is String ? {'kind': news['kind'], 'id': news['id'], 'version': news['version']} : null,
              note: '${news['spoken'] ?? ''}');
        } on Object {
          // The news still goes out; the queue settles it when this engine is gone.
        }
      }

      _line.remove(handle);
      handle._end();
      if (news['cancelled'] != true && news['stopped'] != true && news['spoken'] != const AudioTurnSuperseded().spoken) {
        _announce(news);
      }
      handle._news.complete(news);
      _moved();
    }).whenComplete(() async {
      try { await q.releaseMaker(handle.id); } finally { await release(); }
    });
    unawaited(mine.whenComplete(() {
      if (identical(job, mine)) job = null;
    }));
    return _done(
        ahead == 0
            ? started
            : 'That is number ${ahead + 1} in line. I will tell you when it is ready.',
        working: true);
  }
}

/// How a long job ended, for the shared queue.
JobState _ending(Map<String, Object?> news) {
  if (news['cancelled'] == true) return JobState.cancelled;
  if (news['stopped'] == true) return JobState.stopped;
  if (news['kind'] is String) return JobState.done;
  return switch (stepOutcome('${news['spoken'] ?? ''}')) {
    RunState.done => JobState.done,
    RunState.failed => JobState.failed,
    _ => JobState.uncertain,
  };
}

/// One picture, sound or song being made or waiting to be made: the queue row's own handle
/// on it (where it is in line, how far along the maker says it is, cancel and stop).
class HaleyLongJob {
  HaleyLongJob._(this._owner, this.title, this._stop, this.id);
  final HaleyHeadlessTurn _owner;
  final String title;
  final Future<void> Function() _stop;

  /// The job's id in the shared queue, the same from the request to its result.
  final String id;
  Future<HaleyJobQueue?> _queue = Future.value();

  /// Jobs ahead of this one in the shared line (the other screen's included).
  int _shared = 0;
  final Completer<Map<String, Object?>> _news = Completer<Map<String, Object?>>();
  Timer? _poll;
  bool _makerReturned = false;
  Future<void>? _stopPending;

  /// Completes when this very job is ready, failed, cancelled or stopped.
  Future<Map<String, Object?>> get news => _news.future;

  bool began = false, cancelled = false, stopping = false;

  /// What the maker itself reports: steps done of a total (0: it cannot say), and its stage.
  int done = 0, total = 0;
  String stage = '';
  bool hasProgress = false;
  bool _readingProgress = false;

  /// Called when this job starts, moves up the line, or reports progress.
  void Function()? onChange;

  /// 0 while it is being made, otherwise how many are ahead of it.
  int get ahead {
    if (began) return 0;
    final here = _owner._line.indexOf(this).clamp(0, 1 << 20);
    return here > _shared ? here : _shared;
  }

  /// Takes a job that has not started out of the line. False once it has started.
  bool cancel() {
    if (began || _news.isCompleted) return false;
    cancelled = true;
    // Out of the shared line too, so nothing on the other screen waits behind it.
    unawaited(_queue.then((q) => q?.cancel(id)).then<void>((_) {}, onError: (_) {}));
    return true;
  }

  /// Asks the maker to stop a job in progress. Its news then says it was stopped.
  Future<void> stop() async {
    if (!began || _news.isCompleted || _makerReturned) return;
    stopping = true;
    await (_stopPending ??= Future<void>.sync(_stop).then<void>((_) {}, onError: (_) {}));
  }

  void _begin() {
    began = true;
    onChange?.call();
    _poll = Timer.periodic(const Duration(seconds: 1), (_) async {
      if (_readingProgress || _makerReturned || stopping) return;
      _readingProgress = true;
      try {
        final now = await HaleyWork.current(jobId: id);
        if (_makerReturned || stopping || now.isEmpty) return;
        final d = now['done'], t = now['total'], text = now['text'];
        if (d is! int || t is! int || text is! String) return;
        final sample = JobProgress(d, t, text);
        if (!sample.isValid || (hasProgress && d == done && t == total && text == stage)) return;
        final queue = await _queue;
        if (_makerReturned || stopping || queue == null || !await queue.reportProgress(id, sample)) return;
        if (_makerReturned || stopping) return;
        hasProgress = true;
        done = d;
        total = t;
        stage = text;
        onChange?.call();
      } on Object {
        // A progress-read failure must not interrupt the job or its terminal receipt.
      } finally {
        _readingProgress = false;
      }
    });
  }

  void _end() => _poll?.cancel();

  /// Ties one queue row to this job until it ends: its place in line while it waits, the
  /// maker's own progress while it runs, and the row's Cancel and Stop. The run goes on to
  /// its next step meanwhile (a long job never holds the queue). Returns the job's news.
  Future<Map<String, Object?>> follow(HaleyRun run, RunStep step) async {
    // The row keeps the shared job's id, so the other screen can cancel or stop this one.
    step.job = id;
    void show() {
      if (step.state.over) return;
      if (!began) {
        step
          ..state = RunState.queued
          ..line = ahead;
      } else {
        step
          ..state = RunState.running
          ..line = 0
          ..hasProgress = hasProgress
          ..done = done
          ..total = total
          ..stage = stopping ? 'Stopping' : stage;
      }
      run.touch();
    }

    var started = false;
    onChange = () {
      if (began && !started) {
        started = true;
        step.startedAt = DateTime.now();
      }
      show();
    };
    step
      ..onCancel = cancel
      ..onStop = stop;
    if (began) {
      started = true;
      step.startedAt = DateTime.now();
    }
    show();
    if (!step.paused.isCompleted) step.paused.complete();
    final out = await news;
    onChange = null;
    step
      ..onCancel = null
      ..onStop = null
      ..line = 0
      ..hasProgress = false
      ..stage = '';
    return out;
  }
}
