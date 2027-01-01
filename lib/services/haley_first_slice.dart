import '../pipeline_studio/studio_voice.dart';
import 'haley_files_view.dart';
import 'haley_local_clock.dart';
import 'haley_multi_request.dart';
import 'haley_name_match.dart';
import 'app_launcher_service.dart';
import 'haley_open_then.dart';
import 'app_usage_service.dart';
import 'system_diagnostics_service.dart';
import 'jarvis_tools_service.dart';
// The first one-APK slice's voice features beyond the built-ins:
// only features with no new permission, exported component or
// privileged route. Staged and out of this slice: SMS, notifications,
// sensors/location, device admin, screen control, ADB/Shizuku, installs,
// share target, QS tile, vault, audio, knowledge-folder answers, the pilot,
// and new radios. Also out of the preflight: coding tool, model vault,
// Online switch (memory, translation, saved workflows only).
import 'dart:async';

import 'form_filling_service.dart';
import 'haley_bubble.dart';
import 'haley_ask.dart';
import 'haley_skill_phone.dart';
import 'macro_recorder_service.dart';
import 'haley_account_route.dart';
import 'haley_permission_offer.dart';
import 'haley_app_control.dart';
import 'haley_dictionary.dart';
import 'haley_document_tools.dart';
import 'haley_document_intent.dart';
import 'haley_document_workspace.dart' show DocDone, DocFailed, HaleyDocumentWorkspace;
import 'haley_document_voice.dart' show matchDocumentPage, matchOpenDocumentFind, openDocumentFindQueueNote;
import 'haley_email_route.dart';
import 'haley_file_actions.dart';
import 'haley_files.dart';
import 'haley_library.dart' show LibraryKind;
import 'haley_code.dart';
import 'haley_code_voice.dart';
import 'haley_intercepts.dart';
import 'haley_experience.dart' show HaleyExperience;
import 'haley_calendar.dart';
import 'haley_captures.dart';
import 'haley_card_modes.dart';
import 'haley_studio_bridge.dart';
import 'haley_media_control.dart';
import 'haley_media_studio.dart';
import 'haley_media_studio_engine.dart' show haleyStudio;
import 'haley_recording_notes.dart';
import 'haley_photo_search.dart';
import 'haley_photo_trash.dart';
import 'haley_questions.dart';
import 'haley_sensor_record.dart';
import 'haley_companion_commands.dart';
import 'personality_service.dart';
import 'haley_personality_growth.dart';
import 'haley_continuation.dart';
import 'haley_headless_turn.dart' show HaleyHeadlessTurn;
import 'package:flutter/foundation.dart' show visibleForTesting;

import 'haley_home_voice.dart';
import 'haley_circle.dart';
import 'haley_code_reader.dart';
import 'haley_code_scratchpad.dart' show matchOpenScratchpad;
import '../widgets/haley_picture_viewer.dart';
import 'haley_live_camera.dart';
import 'haley_message_route.dart';
import 'haley_nearby_voice.dart';
import 'haley_online_context.dart';
import 'haley_personal_export.dart';
import 'haley_output_history.dart';
import 'haley_pictures.dart';
import 'haley_picture_board.dart' show HaleyPictureBoard;
import 'haley_picture_text.dart';
import 'haley_standard_commands.dart';
import 'haley_owner_actions.dart';
import 'haley_memory.dart';
import 'haley_exports.dart';
import 'haley_skill_book.dart';
import 'haley_shared_files.dart';
import 'haley_otp.dart';
import 'haley_own_settings.dart';
import 'haley_pc_link.dart';
import 'haley_notification_digest.dart';
import 'haley_storage.dart';
import 'haley_learning_index.dart';
import 'haley_app_install.dart';
import 'haley_dictation.dart';
import 'haley_redmagic.dart';
import 'haley_file_drop.dart';
import 'haley_web_download.dart';
import 'haley_learned_meaning.dart';
import 'haley_read_aloud.dart';
import 'haley_screen_move.dart';
import 'haley_screenshot.dart';
import 'haley_translation.dart';
import 'haley_undo.dart';

/// Stands in for every shared answerer, on the screen and the card alike: the real routing runs and
/// nothing is done (the parity record, test/haley_parity_test.dart).
@visibleForTesting
Future<HaleyTurnResult?> Function(String op, String said)? answererForTest;

/// A complete direct message can enter before public continuation and planning. A loose
/// “text …” can still be a display setting, and attachments keep their feature precedence.
bool isDirectMessageTurn(String said) {
  final parsed = HaleyMessageRoute.read(said);
  return parsed != null && !parsed.loose;
}

/// The shared messaging operation; the caller owns surface delivery and question origin.
Future<MessageAnswer?> _answerSharedMessage(String said) {
  haleyPictureBoard; // Attach the active picture before resolving attachments.
  return HaleyMessageRoute.answer(said);
}

/// The operation reports a private reply and the exact composer URI if one was prepared.
/// Card and screen translate it into presentation; neither retries the operation to show it.
Future<HaleyTurnResult?> answerSharedMessageTurn(String said) async {
  final source = HaleyAsk.current?.source;
  if (source == AskSource.ownerRemote || source == AskSource.proactive || source == AskSource.external ||
      Zone.current[HaleyDocumentTools.turnKey] != null) {
    return const HaleyTurnResult('Ask for that message directly in Haley.', result: {'privateRead': true});
  }
  final answer = await _answerSharedMessage(said);
  if (answer == null) return null;
  return HaleyTurnResult(answer.spoken, result: {
    'privateRead': true,
    'privateDraftPending': HaleyMessageRoute.waiting,
    if (answer.launch != null) 'messageLaunch': answer.launch.toString(),
  });
}

/// An explicit old "run/replay macro X" uses the taught-skill picker, not the
/// planner cache; a demonstration must finish before another skill can start.
bool wantsSharedMacroReplay(String said) =>
    RegExp(r'^(?:run|replay)\s+macro\s+\S', caseSensitive: false).hasMatch(said.trim());

Future<HaleyTurnResult?> answerSharedMacroReplay(String said, {required bool withoutScreen}) async {
  if (!wantsSharedMacroReplay(said)) return null;
  if (HaleyExperience.locked) return const HaleyTurnResult('Unlock your phone before running that macro.');
  if (MacroRecorderService.instance.isRecording) {
    return const HaleyTurnResult('Finish the demonstration you are recording first, then run the macro.');
  }
  final words = await HaleySkillPhone.answer(said, inApp: !withoutScreen);
  return HaleyTurnResult(words ?? 'I do not have a skill by that name. Say "record macro" and its name to teach me.');
}

/// One contact-selection and dial planner. The selected surface still owns launch.
Future<HaleyTurnResult?> answerSharedCall(String said, {
  required bool withoutScreen, bool Function()? active,
}) {
  final commands = withoutScreen ? HaleyCompanionCommands.instance : HaleyCompanionCommands.onScreen;
  return commands.call(said, stillActive: () => !HaleyExperience.locked && (active?.call() ?? true));
}

/// Presentation for the screen route stays private, and the screen owns
/// permission and the expiry guard. The wake card keeps using the same call
/// operation with its presented dialer and no ability to request permission.
final class ForegroundCall {
  const ForegroundCall._(this.words, this.name, this.video);
  final String words;
  final String name;
  final bool video;

  static ForegroundCall? forOrder(String said) {
    final lower = said.toLowerCase();
    final video = lower.startsWith('video') && HaleyCompanionCommands.wantsCall(said);
    if ((!lower.startsWith('call ') && !video) || lower.contains('screen')) return null;
    final name = video ? 'them' : said.substring(5).trim();
    if (name.isEmpty) return null;
    return ForegroundCall._(video ? said : 'call $name', name, video);
  }

  String get acknowledgment =>
      video ? 'Looking in your contacts.' : 'Looking for $name in your contacts.';

  TurnAnswerer answerer({required bool Function() active}) =>
      TurnAnswerer('foreground_call', (_) async {
        final call = await answerSharedCall(words, withoutScreen: false, active: active);
        return HaleyTurnResult(
          call?.spoken ??
              'I did not find ${video ? 'that name' : name} in your contacts, so I did not dial anything.',
          result: {'privateRead': true},
        );
      });
}
/// Draft-only email on either surface uses the existing composer and never sends.
HaleyTurnResult? answerSharedEmail(String said) {
  final ask = HaleyEmailRoute.read(said);
  if (ask == null) return null;
  HaleyMessageRoute.clear();
  if (HaleyExperience.locked) return const HaleyTurnResult('Unlock your phone before asking about messages.',
      result: {'privateRead': true});
  final draft = HaleyEmailRoute.answer(said)!;
  final link = draft.launch;
  return HaleyTurnResult(
    link != null ? 'Review the draft in your mail app. Nothing was sent.'
        : ask.address == null ? draft.spoken : 'What should the email say? Ask again with the address and message.',
    result: {'privateRead': true, if (link != null) 'messageLaunch': link.toString()},
  );
}

/// Runs the existing account operation once. Presentation and question settlement
/// stay with the caller, but neither surface may display a result from an ended turn.
Future<HaleyTurnResult?> answerSharedAccount(String said, {
  required bool withoutScreen,
  bool Function()? active,
}) async {
  final account = HaleyAccountRoute.instance;
  bool ready() => !HaleyExperience.locked && (active?.call() ?? true);
  if (!ready()) return const HaleyTurnResult('Ask for that account with the phone unlocked.',
      result: {'privateRead': true});
  final answer = await account.answer(said, withoutScreen: withoutScreen);
  if (answer != null && !ready()) {
    account.clearContext();
    return const HaleyTurnResult('That account request ended.',
        result: {'privateRead': true});
  }
  // The flag denotes a known switch refusal, not email or account content.
  if (answer != null && answer.result?['accountSettingsReview'] == true) {
    return HaleyTurnResult(HaleyPermissionOffer.instance.offer(answer.spoken),
        display: answer.display, result: {'privateRead': true});
  }
  return answer;
}

/// Both surfaces use the real media trash operation with the same lock check. The panel
/// may also supply a session predicate; an interrupted result is never retried.
Future<HaleyTurnResult?> answerSharedPhotoTrash(String said, {bool Function()? active}) async {
  bool ready() => !HaleyExperience.locked && (active?.call() ?? true);
  if (!ready()) return const HaleyTurnResult('Unlock your phone first. Nothing was deleted.',
      result: {'privateRead': true});
  haleyPictureBoard; // attach this engine's actual picture table
  final result = await HaleyPhotoTrash.instance.answer(said);
  if (!ready()) {
    HaleyPhotoTrash.instance.drop();
    return const HaleyTurnResult('That request ended. Check Android Photos to see whether anything changed.',
        result: {'privateRead': true});
  }
  return result;
}

/// Once a document or folder write is shown, both voice surfaces settle the same
/// read-back. Keep the exact spelling for a Save As and never settle one while locked.
Future<HaleyTurnResult?> answerSharedDocumentOwner(String said) async {
  final docs = HaleyDocumentTools.instance;
  // "Discard Shed List": asked here, where the document is, with a yes first (Dec 29).
  // A discard already waiting takes "discard it" as its yes (answered below), never as a new ask.
  if ((!docs.hasPendingReply || (docs.holding && !docs.holdingDiscard)) && docs.discardWords(said)) {
    if (HaleyExperience.locked) {
      return const HaleyTurnResult('Unlock your phone first. Nothing was discarded.', result: {'privateRead': true});
    }
    return HaleyTurnResult(docs.discardAsk());
  }
  if (!docs.hasPendingReply && !(docs.canSaveAs && HaleyDocumentTools.saveAsName(said) != null)) return null;
  if (HaleyExperience.locked) {
    final waiting = HaleyQuestions.instance.current;
    final verbs = waiting?.owner == 'documents' ? waiting!.verbs : const <String>{};
    if (!HaleyReply.isYes(said, verbs: verbs) && HaleyDocumentTools.saveAsName(said) == null) return null;
    // A discard question ends with the lock: after unlocking it is asked again (Dec 29).
    if (docs.holdingDiscard) {
      docs.dropPending();
      return const HaleyTurnResult('Nothing was changed: the phone is locked. Unlock it and ask again.', result: {'privateRead': true});
    }
    return const HaleyTurnResult('Unlock your phone to confirm that document change.',
        result: {'privateRead': true});
  }
  final outcome = await docs.ownerReply(said.toLowerCase(), said: said);
  if (outcome == null) return null;
  return HaleyTurnResult(outcome.spoken,
      result: outcome is DocDone ? outcome.result : outcome is DocFailed && outcome.outcome == 'unknown' ? const {'outcome': 'unknown'} : null);
}

/// Both structured Files entry points share the original operation and give it the
/// surface lifetime before it can advertise a file or register a confirmation.
Future<HaleyTurnResult> answerSharedFile(FileRequest ask, {required bool withoutScreen, bool Function()? stillActive}) async {
  final generation = HaleyDocumentTools.sessionGeneration;
  bool active() => !HaleyExperience.locked && stillActive?.call() != false &&
      (!withoutScreen || HaleyHeadlessTurn.cardUnlocked && generation == HaleyDocumentTools.sessionGeneration);
  if (!active()) return const HaleyTurnResult('Unlock your phone before asking about files.',
      result: {'privateRead': true});
  if (ask.privateLookup && (Zone.current[HaleyDocumentTools.turnKey] != null ||
      Zone.current[#haleyScreenSeveralSteps] == true)) {
    return const HaleyTurnResult(FileRequest.privateQueueNote, result: {'privateRead': true});
  }
  if (ask.op=='exportAll') return HaleyTurnResult(await HaleyExports.instance.export());
  if (withoutScreen && ask.op == 'browse') return folderFromCard(ask.path);
  final reply = await HaleyDocumentTools.instance.fileRequest(ask, stillActive: active);
  // What the showing Files list says names the owner's files: kept out of history like a lookup.
  final private = ask.privateLookup || ask.op == 'view';
  final kind = reply.files?.kind;
  final typed = switch (kind) {
    FileOutcomeKind.done => 'done',
    FileOutcomeKind.waiting => 'waiting',
    FileOutcomeKind.uncertain => 'unknown',
    FileOutcomeKind.cancelled => 'notSent',
    null => reply.shown ? 'done' : null,
    _ => 'failed',
  };
  return HaleyTurnResult(reply.note, result: typed == null && !private ? null : {
    if (typed != null) 'outcome': typed,
    if (private) 'privateRead': true,
  });
}


/// Keep the older screen listener's exact switch words in one operation.
/// The screen controls the listener; the classifier does not open a mic.
bool? foregroundHandsFreeToggle(String said) => switch (said.trim().toLowerCase()) {
  'always on' || 'activate always on' || 'hands free' ||
  'continuous listening' || 'turn on always on' || 'enable always on' => true,
  'turn off always on' || 'disable always on' || 'deactivate always on' ||
  'stop always on' => false,
  _ => null,
};

bool wantsForegroundGrowth(String said) {
  final lower = said.toLowerCase();
  return HaleyPersonalityGrowth.isEvolvePhrase(lower) ||
      HaleyPersonalityGrowth.isUndoPhrase(lower) ||
      HaleyPersonalityGrowth.isVersionPhrase(lower);
}

/// Start the existing review or invoke its own undo/version operations. The
/// review still waits for the owner; this adapter cannot approve it.
Future<HaleyTurnResult?> answerForegroundGrowth(String said) async {
  if (!wantsForegroundGrowth(said)) return null;
  final lower = said.toLowerCase();
  final growth = HaleyPersonalityGrowth.instance;
  final reply = HaleyPersonalityGrowth.isUndoPhrase(lower)
      ? await growth.undo()
      : HaleyPersonalityGrowth.isVersionPhrase(lower)
      ? await growth.handleVersionVoice(lower)
      : await growth.ask();
  return reply == null ? null : HaleyTurnResult(reply);
}
/// Phase matters for these legacy foreground-only reports. An exact status
/// request used to run after a named workflow match; the other reports follow
/// active tasks and screen controls instead. The wake card does not gain the
/// screen-only app inventory or app-usage permission launcher.
enum ForegroundReport {
  hardware('HARDWARE TELEMETRY // DIRECT', 'TELEMETRY NOMINAL'),
  installed('INDEXING // INSTALLED APPS', 'APPS INDEXED'),
  usage('USAGE TELEMETRY // STATS', 'USAGE STATS COMPLETE'),
  status('COMPUTING // RUNNING DIAGNOSTICS', 'SYSTEMS NOMINAL');

  const ForegroundReport(this.starting, this.finished);
  final String starting;
  final String finished;

  static ForegroundReport? beforeApps(String lower) {
    if (_has(lower, const [
      'system specs', 'phone specs', 'hardware specs', 'device specs',
      'how much ram', 'ram info', 'storage space', 'rom space',
      'how much free space', 'how much space is free', 'phone specifications',
      'android version',
    ])) {
      return hardware;
    }
    if (_has(lower, const [
      'installed apps', 'list apps', 'what apps are installed', 'list my apps',
      'top installed apps', 'top 10 apps',
    ])) {
      return installed;
    }
    if (_has(lower, const [
      'most used apps', 'apps i used the most', 'apps i use the most',
      'which apps i used', 'screen time', 'app usage', 'top used apps',
    ])) {
      return usage;
    }
    return null;
  }

  static ForegroundReport? afterWorkflows(String lower) =>
      const {'status', 'system status', 'diagnostics', 'systems check'}
          .contains(lower)
      ? status
      : null;

  static bool _has(String lower, List<String> cues) =>
      cues.any((cue) => lower.contains(cue));

  TurnAnswerer get answerer => TurnAnswerer('foreground_report_$name', (_) async {
    final reply = switch (this) {
      hardware => await SystemDiagnosticsService.instance.getDiagnosticsSpoken(),
      installed => await AppUsageService.instance.getInstalledAppsSpoken(),
      usage => await AppUsageService.instance.getTopUsedAppsSpoken(),
      status => '${await JarvisToolsService.instance.getSystemDiagnostics()} How else may I assist you today?',
    };
    return HaleyTurnResult(reply);
  });
}
/// The floating bubble, from her screen and from her card. By voice it checks the permission and
/// does not ask for it.
Future<HaleyTurnResult?> answerFloatingBubble(String said, {void Function()? onMatched}) async {
  final desired = HaleyBubble.voiceAction(said);
  if (desired == null) return null;
  onMatched?.call();
  final reply = await HaleyBubble.instance.change(desired);
  return HaleyTurnResult(reply);
}
/// The foreground fallback when no shared, more specific app or document
/// route owned the request. Installation, playback and sending compound goals
/// are not silently shortened into a single open.
String? foregroundAppName(String said, {required bool hasTool}) {
  final lower = said.toLowerCase();
  if (hasTool || wantsResumeDocument(said) || HaleyPcLink.wantsRemoteOpen(said) || !lower.startsWith('open ') ||
      lower.contains('play store and') || lower.contains(' and install') ||
      lower.contains(' and play') || lower.contains(' and send')) return null;
  final query = said.replaceFirst(RegExp(r'^open\s+', caseSensitive: false), '').trim();
  final name = query
      .replaceAll(RegExp(r'\s+app$', caseSensitive: false), '')
      .replaceFirst(RegExp(r'^(?:my|the)\s+', caseSensitive: false), '')
      .trim();
  return name.isNotEmpty && name.length <= 100 ? name : null;
}

/// Preserve spoken app-install aliases without turning a file download or
/// a question about an app into a store search. No effect before goal dispatch.
String? requestedStoreApp(String said) {
  final words = said.trim().replaceFirst(RegExp(r'[.?!]+$'), '').trim();
  final m = RegExp(
    r'^(?:(?:hey )?(?:haley|jarvis)[, ]+)?(?:(?:can|could|would) you )?(?:please )?'
    r'(install|download|get)\s+(.+?)(?: please)?$',
    caseSensitive: false,
  ).firstMatch(words);
  if (m == null) return null;
  final verb = m[1]!.toLowerCase();
  final label = m[2]!.trim();
  final explicit = RegExp(r' (?:app|application|from (?:the )?(?:google )?play store)$', caseSensitive: false);
  final app = label.replaceFirst(explicit, '').trim();
  if (app.isEmpty || app.length > 80 ||
      RegExp(r'^(?:a|an|the|this|that|my|your)\b|\b(?:files?|models?|updates?|pdf|apk|firmware|driver|from)\b',
        caseSensitive: false).hasMatch(app) ||
      !RegExp(r"^[\p{L}\p{N}][\p{L}\p{N} &'+_-]*$", unicode: true).hasMatch(app)) {
    return null;
  }
  if (verb == 'get' && !explicit.hasMatch(label)) return null;
  if (verb == 'download' && !explicit.hasMatch(label) && app.contains(' ')) return null;
  return app;
}

/// Retains the native catalog fallback and a package-bound disambiguation
/// choice, both shared with the existing Android app launcher and name store.
Future<HaleyTurnResult?> answerForegroundApp(String said, {required bool hasTool}) async {
  final name = foregroundAppName(said, hasTool: hasTool);
  if (name == null) return null;
  final launcher = AppLauncherService.instance;
  // "Open the clock app and show me the timer" is a job in an app, not the name of one: never
  // "Did you mean Clock?" (RedMagic, Dec 30). An app whose own name holds "and" still opens.
  if (HaleyOpenThen.shape(said) != null &&
      !(await HaleySkillPhone.launcherLabels()).any((l) => HaleyOpenThen.name(l) == HaleyOpenThen.name(name))) {
    return null;
  }
  final opened = await launcher.launch(name);
  if (opened != null) {
    final ack = PersonalityService.instance.getAppAck(name);
    return HaleyTurnResult(ack, result: {'openedApp': name});
  }
  // Found and asked for, and it did not come up: said as it is, never "no such app".
  final missed = launcher.notUp;
  if (missed != null) return HaleyTurnResult(AppLauncherService.notUpWords(missed));
  final which = await launcher.askShared(name);
  if (which != null) return HaleyTurnResult(which);
  final close = await launcher.closeApps(name);
  if (close.isEmpty) return null;
  final question = HaleyNameMatch.instance.ask('app', name, close, (pick) async {
    final offered = await launcher.launch(pick);
    // Found and not up: said as it is. A name several apps share: which one, asked once and remembered.
    final missed = launcher.notUp;
    if (offered == null && missed != null) return AppLauncherService.notUpWords(missed);
    return offered != null ? 'Opening $offered.' : await launcher.askShared(pick) ?? 'I could not open $pick.';
  });
  return HaleyTurnResult(question);
}
/// Same app target for the screen, the native card presenter and remembered
/// choices. The screen asks Android to launch it; the card emits a handoff.
Future<HaleyTurnResult?> answerCalendarLaunch(String said, {required bool withoutScreen}) async {
  final target = HaleyCalendarTarget.fromOrder(said);
  if (target == null) return null;
  if (withoutScreen) {
    return HaleyTurnResult(target.opening, result: {'launch': target.launchKind, 'outcome': 'done'});
  }
  final opened = await AppLauncherService.instance.openCalendar(target);
  if (opened) return HaleyTurnResult(target.opening);
  final missed = target == HaleyCalendarTarget.phone ? AppLauncherService.instance.notUp : null;
  return HaleyTurnResult(missed != null ? AppLauncherService.notUpWords(missed) : target.unavailable);
}
/// The retired Multitask screen's command aliases still need an honest answer.
/// This only explains the queue; it does not open a page or modify a run.
const _retiredMultitaskAliases = {
  'open brain dump', 'show brain dump', 'open multitask', 'show multitask',
  'multitask dialog', 'decoupler dialog',
};

bool _ambiguousQueueRequest(String said) =>
    HaleyMultiRequest.explicitList(said) && HaleyMultiRequest.split(said) == null;

bool _wantsRetiredMultitask(String said) =>
    _retiredMultitaskAliases.contains(said.trim().toLowerCase()) ||
    HaleyMultiRequest.helpOnly(said) ||
    _ambiguousQueueRequest(said);

Future<HaleyTurnResult?> answerRetiredMultitaskHelp(String said) async {
  if (HaleyMultiRequest.helpOnly(said)) {
    return const HaleyTurnResult('Tell me what you want to do, with and then between separate requests. Each goes on the queue card.');
  }
  if (_ambiguousQueueRequest(said)) {
    return const HaleyTurnResult(
      'I could not separate those into distinct requests. Say each request on its own, or put and then between them. Nothing ran.',
    );
  }
  return _retiredMultitaskAliases.contains(said.trim().toLowerCase())
      ? const HaleyTurnResult('There is no separate multitask screen any more. Just tell me everything at once, and each part goes on the queue card.')
      : null;
}

final _wakeCompanion = HaleyCompanionCommands(
  lastReply: () => HaleyOpenTurn.lastReply(by: HaleyOpenTurn.card, own: HaleyHeadlessTurn.lastSpoken),
);

Future<HaleyTurnResult?> _answerCamera(String text, {required bool withoutScreen}) async {
  final camera = withoutScreen ? haleyCardCamera() : haleyLiveCamera;
  final ask = camera.parse(text)?.single.ask;
  final private = const {CameraAsk.describe, CameraAsk.read, CameraAsk.solve, CameraAsk.translate}.contains(ask);
  final sign = HaleyLiveCamera.requestsSignTranslation(text);
  final namedLens = HaleyLiveCamera.requestsNamedLens(text);
  bool unlocked() => !HaleyExperience.locked && (!withoutScreen || HaleyHeadlessTurn.cardUnlocked);
  if (!unlocked() && (private || namedLens)) {
    return HaleyTurnResult(sign ? 'Unlock your phone to translate the sign with the camera.'
        : 'Unlock your phone to use the camera.');
  }
  final said = await camera.answer(text, stillActive: private || namedLens ? unlocked : null);
  return said == null ? null : HaleyTurnResult(said, result: private ? const {'privateRead': true} : null);
}

List<({bool Function(String text) wants, TurnAnswerer answerer})> firstSliceAnswerers({
  HaleyTranslation? translation,
  HaleyAppControl? appControl,
  HaleyStandardCommands? standard,
  HaleyDictionary? dictionary,
  HaleyMediaControl? media,
  HaleyMediaStudio? studio,
  HaleyCodeVoice? coding,
  bool withoutScreen = false,
}) {
  final tr = translation ?? HaleyTranslation();
  // Made on first use: the engine without a screen never touches the screen-only ones.
  late final app = appControl ?? HaleyAppControl.instance;
  late final std = standard ?? HaleyStandardCommands();
  final dict = dictionary ?? HaleyDictionary();
  final md = media ?? HaleyMediaControl();
  final st = studio ?? haleyStudio;
  // The actual fullscreen viewer owns zoom, rather than the picture table
  // behind it. This route is for display-only controls, never save or share.
  bool viewerZoom(String text) => !withoutScreen && HaleyPictureViewer.isOpen &&
      !HaleyCodeReader.instance.claims(text) &&
      const {ViewerAct.zoomIn, ViewerAct.zoomOut, ViewerAct.reset}.contains(viewerAsk(text)?.act);
  if (!withoutScreen) HaleyHomeVoice.instance.attach();
  HaleyNearbyVoice.instance.attach();
  // "Copy that" copies what this engine said last: the card's own reply outside Haley's screen.
  final companion = withoutScreen ? _wakeCompanion : HaleyCompanionCommands.instance;
  late final List<({bool Function(String text) wants, TurnAnswerer answerer})> routed;
  // "Open my photos": asks once whether the phone's gallery or Haley's pictures, then the pick
  // runs as that full request through this same list (owner, Dec 9: learned meaning).
  HaleyTurnResult openHaley(String request, {String spoken = 'Opening Haley for that.'}) =>
      HaleyTurnResult(spoken, result: {'launch': 'haley-app', 'words': request, 'outcome': 'done'});
  Future<HaleyTurnResult?> reroute(String request) async {
    for (final a in routed) {
      if (a.answerer.name == 'learned_meaning' || !a.wants(request)) continue;
      final r = await a.answerer.answer(request);
      if (r != null) return r;
    }
    final calendar = await answerCalendarLaunch(request, withoutScreen: withoutScreen);
    if (calendar != null) return calendar;
    if (!withoutScreen) return null;
    // Her own notes or calendar, picked by name, which only her screen shows: she opens on it.
    return request.startsWith('open the ') ? null : openHaley(request);
  }
  bool wantsStarterFiles(String words) => RegExp(
    r'^(?:please )?(?:open|show(?: me)?|view) (?:my |your |the )?starter files[.!?]*$',
    caseSensitive: false,
  ).hasMatch(words.trim());
  final all = <({bool Function(String text) wants, TurnAnswerer answerer})>[
    // "Undo", "go back": what Haley did last, whatever it was.
    (wants: HaleyUndo.wants, answerer: TurnAnswerer('undo', (t) => HaleyUndo.instance.answer(t))),
    // The Files list in front: "go up", "file 3", "open the second one" mean that list, ahead of
    // the routes that read a bare ordinal as a card or attachment (B25; card words stay cards).
    (wants: (t) => HaleyFilesView.showing && HaleyFilesView.words(FileRequest.plainAsk(t)) != null,
        answerer: TurnAnswerer('files',
            (s) async {
          // Files left the front between hearing and answering: nothing of the list is done, and
          // a folder phrase never falls through to an ordinary browse.
          final ask = HaleyFilesView.showing ? FileRequest.parse(s) : null;
          if (ask == null || ask.op != 'view') return const HaleyTurnResult('Files is closed now. Open it and ask again.');
          return answerSharedFile(ask, withoutScreen: withoutScreen);
        })),
    (wants: wantsStarterFiles, answerer: TurnAnswerer('starter_files', (t) async {
      if (HaleyExperience.locked || (withoutScreen && !HaleyHeadlessTurn.cardUnlocked)) {
        return const HaleyTurnResult('Unlock your phone to view your starter files.',
            result: {'privateRead': true});
      }
      final ask = HaleyAsk.current;
      if (Zone.current[HaleyDocumentTools.turnKey] != null ||
          (ask != null &&
           (!(ask.source == AskSource.ownerVoice || ask.source == AskSource.ownerTyped) ||
            !wantsStarterFiles(ask.words)))) {
        return const HaleyTurnResult('Ask for your starter files directly in Haley.');
      }
      return withoutScreen ? openHaley(t) : app.openStarterFiles();
    })),
    // "Put this on my calendar": the thing the owner just gave her.
    (wants: HaleyCaptures.instance.wants, answerer: TurnAnswerer('given', HaleyCaptures.instance.answer)),
    (wants: (t) => !HaleyPhotoSearch.namesDate(t) && HaleyLearnedMeaning.instance.wants(t), answerer: TurnAnswerer('learned_meaning',
        (t) => HaleyLearnedMeaning.instance.answer(t, route: reroute))),
    // Haley's own settings, every one of them, by any of their names.
    (wants: (t) => HaleyPcLink.wantsRemoteOpen(t) || HaleyPcLink.wants(t),
      answerer: TurnAnswerer('pc_link', (t) async {
      if (HaleyPcLink.wantsRemoteOpen(t)) {
        return const HaleyTurnResult(
          'I can’t open items on your PC from here. Nothing was sent or opened.',
        );
      }
      if (HaleyExperience.locked || withoutScreen && !HaleyHeadlessTurn.cardUnlocked) {
        return const HaleyTurnResult('Unlock your phone to manage sync.');
      }
      if (t.toLowerCase().startsWith('undo')) return const HaleyTurnResult('Confirm Undo first merge in Sync with my PC in Settings.');
      return HaleyTurnResult(await HaleyPcLink.instance.run(t));
    })),
    (wants: HaleyOwnSettings.wants, answerer: TurnAnswerer('own_settings', HaleyOwnSettings.instance.answer)),
    // "Start dictating": into whatever app's box the cursor is in.
    (wants: HaleyDictation.wants, answerer: TurnAnswerer('dictation',
        (t) => const HaleyDictation().answer(t, withoutScreen: withoutScreen))),
    // "Cast this photo to the TV", "print report.pdf", "wake up my PC": before messages and Files take "send ... to".
    (wants: HaleyNearbyVoice.instance.wants, answerer: TurnAnswerer('nearby', (t) {
      haleyPictureBoard; // made on first use: "this photo" is the one on it
      return HaleyNearbyVoice.instance.answer(t);
    })),
    // "Send this photo to Sam on Messenger", before Files takes "send report.pdf"; and "that went to the wrong chat".
    (wants: HaleyMessageRoute.wantsMore, answerer: const TurnAnswerer('message_files', answerSharedMessageTurn)),
    // "Fill out this form": the app in front's boxes with the owner's own details, on both.
    (wants: FormFillingService.wants, answerer: TurnAnswerer('form_fill',
        (t) async => HaleyTurnResult(await FormFillingService.instance.answer(t), result: const {'privateRead': true}))),
    // "Show the Sentry photos", "delete them all": Haley's own pictures, before the phone's photos.
    (wants: HaleyOutputHistory.wantsSentry, answerer: TurnAnswerer('output_history', (t) {
      haleyPictureBoard; // made on first use: the photos go on it
      return HaleyOutputHistory.instance.sentryAnswer(t, stillActive: withoutScreen ? () => HaleyHeadlessTurn.cardUnlocked : null);
    })),
    // "Delete these four photos": the phone's own, before anything that edits or closes a picture.
    (wants: (t) => HaleyPhotoTrash.instance.wants(t), answerer: TurnAnswerer('photo_trash',
        (t) => answerSharedPhotoTrash(t,
            active: withoutScreen ? () => HaleyHeadlessTurn.cardUnlocked : null))),
    // "Find the photo of the red car": the phone's photos by what is in them (Photo search switch).
    (wants: HaleyPhotoSearch.instance.wants, answerer: TurnAnswerer('photo_search', (t) {
      haleyPictureBoard; // made on first use: the photos come up on it
      return HaleyPhotoSearch.instance.answer(t, stillActive: withoutScreen ? () => HaleyHeadlessTurn.cardUnlocked : null);
    })),
    // The sensor record (Stage 5): charts, comparisons and patterns over what the phone logged,
    // each group behind its own switch. Ahead of the standard commands' single readings.
    (wants: HaleySensorRecord.instance.wants, answerer: TurnAnswerer('sensor_record', (t) {
      haleyPictureBoard; // made on first use: charts come up on it
      return HaleySensorRecord.instance.answer(t,
          stillActive: withoutScreen ? () => HaleyHeadlessTurn.cardUnlocked : null);
    })),
    // "Scan the QR code", "what does the code on my screen say", "open it" after a link.
    (wants: (t) => (withoutScreen ? HaleyCodeReader.onCard : HaleyCodeReader.instance).wants(t),
        answerer: TurnAnswerer('code_reader', (t) => (withoutScreen ? HaleyCodeReader.onCard : HaleyCodeReader.instance).answer(t))),
    // The one question before earlier turns go to the online chat model, and its on and off words.
    // B26: the confirmed export of Haley's sealed data, by voice as by the Files button.
    (wants: HaleyPersonalExport.instance.wants, answerer: TurnAnswerer('personal_export', (t) async {
      final r = await HaleyPersonalExport.instance.answer(t,
          active: withoutScreen ? () => HaleyHeadlessTurn.cardUnlocked : null);
      return r == null ? null : HaleyTurnResult(r, result: const {'privateRead': true});
    })),
    (wants: HaleyOnlineContext.instance.wants, answerer: TurnAnswerer('online_context', (t) async {
      final r = await HaleyOnlineContext.instance.answer(t,
          active: withoutScreen ? () => HaleyHeadlessTurn.cardUnlocked : null);
      return r == null ? null : HaleyTurnResult(r);
    })),
    // Circle to search: ahead of the camera, whose words ("translate this") mean the part of the screen while it stands still.
    (
      wants: (t) => (withoutScreen ? haleyCardCircle() : haleyCircle).wants(t),
      answerer: TurnAnswerer('circle', (t) async {
        if (HaleyExperience.locked || (withoutScreen && !HaleyHeadlessTurn.cardUnlocked)) {
          return const HaleyTurnResult('Unlock your phone to select part of the screen.');
        }
        if (Zone.current[HaleyDocumentTools.turnKey] != null ||
            Zone.current[#haleyScreenSeveralSteps] == true) {
          return const HaleyTurnResult(
            'I cannot read a screen selection in the queue. Ask for this step on its own.',
            result: {'privateRead': true},
          );
        }
        final r = await (withoutScreen ? haleyCardCircle() : haleyCircle).answer(t,
            stillActive: () => !HaleyExperience.locked && (!withoutScreen || HaleyHeadlessTurn.cardUnlocked));
        return r == null ? null : HaleyTurnResult(r, result: const {'privateRead': true});
      }),
    ),
    // Ahead of what Haley made: "open my camera and take a picture" looked for a picture to open.
    (
      wants: (t) => (withoutScreen ? haleyCardCamera() : haleyLiveCamera).takes(t),
      answerer: TurnAnswerer('live_camera', (t) => _answerCamera(t, withoutScreen: withoutScreen)),
    ),
    (wants: HaleyMemory.wantsDayHistory, answerer: TurnAnswerer('memory_day_recall', (t) async {
      bool active() => !HaleyExperience.locked && (!withoutScreen || HaleyHeadlessTurn.cardUnlocked) &&
          Zone.current[HaleyDocumentTools.turnKey] == null && Zone.current[#haleyScreenSeveralSteps] != true;
      final reply = await HaleyMemory.instance.answerDayHistory(t, active: active);
      return reply == null ? null : HaleyTurnResult(reply, result: const {'privateRead': true});
    })),
    (wants: (t) => matchOpenDocumentFind(t) != null,
      answerer: TurnAnswerer('document_find', (t) async {
        if (HaleyExperience.locked || (withoutScreen && !HaleyHeadlessTurn.cardUnlocked)) {
          return const HaleyTurnResult('Unlock your phone to search the open document.');
        }
        final ask = HaleyAsk.current;
        if (Zone.current[HaleyDocumentTools.turnKey] != null ||
            Zone.current[#haleyScreenSeveralSteps] == true) {
          return const HaleyTurnResult(openDocumentFindQueueNote, result: {'privateRead': true});
        }
        if (ask != null && ask.source != AskSource.ownerTyped && ask.source != AskSource.ownerVoice) return null;
        final find = matchOpenDocumentFind(t);
        if (find == null) return null;
        final r = await HaleyDocumentWorkspace.instance.findInOpenDocument(find.query,
            pageOnly: find.pageOnly, first: find.first, last: find.last);
        return HaleyTurnResult(r.spoken, result: const {'privateRead': true});
      })),
    (wants: HaleyDocumentTools.wantsTranslationReview,
      answerer: TurnAnswerer('document_translation', (words) async {
        final ask = HaleyAsk.current;
        final session = HaleyDocumentTools.sessionGeneration;
        if (ask != null && !const {AskSource.ownerTyped, AskSource.ownerVoice}.contains(ask.source)) return null;
        if (Zone.current[HaleyDocumentTools.turnKey] != null ||
            Zone.current[#haleyScreenSeveralSteps] == true) {
          return const HaleyTurnResult('Ask to translate the open document separately so you can review it.');
        }
        final result = await HaleyDocumentTools.instance.translationReview(words,
            active: () => session == HaleyDocumentTools.sessionGeneration &&
                !HaleyExperience.locked && (!withoutScreen || HaleyHeadlessTurn.cardUnlocked));
        final note = result?.note;
        if (note == null) return null;
        final speak = DocToolResult.noFolderNotes.contains(note)
            ? HaleyPermissionOffer.instance.offer(note) : note;
        return HaleyTurnResult(speak);
      })),
    (wants: HaleyDocumentTools.wantsCopyReview,
      answerer: TurnAnswerer('document_copy', (words) async {
        final ask = HaleyAsk.current;
        final session = HaleyDocumentTools.sessionGeneration;
        if (ask != null && !const {AskSource.ownerTyped, AskSource.ownerVoice}.contains(ask.source)) return null;
        if (Zone.current[HaleyDocumentTools.turnKey] != null ||
            Zone.current[#haleyScreenSeveralSteps] == true) {
          return const HaleyTurnResult('Ask to save the document copy separately so I can show you what will be saved.');
        }
        final result = await HaleyDocumentTools.instance.copyReview(words,
            active: () => session == HaleyDocumentTools.sessionGeneration &&
                !HaleyExperience.locked && (!withoutScreen || HaleyHeadlessTurn.cardUnlocked));
        final note = result?.note;
        if (note == null) return null;
        final speak = DocToolResult.noFolderNotes.contains(note)
            ? HaleyPermissionOffer.instance.offer(note) : note;
        return HaleyTurnResult(speak);
      })),
    (wants: (s) => FileRequest.parse(s) != null, answerer: TurnAnswerer('files',
        (s) => answerSharedFile(FileRequest.parse(s)!, withoutScreen: withoutScreen))),
    (
      // Output history: what Haley made, by kind and day. Ahead of the studio (which opened its card for "what recordings do I have") and the standard commands, whose to-do list took "list my soundbites" (Dec 8); its words need a kind and made, or list/name + a kind.
      wants: (t) => !HaleyPictureBoard.requestsTable(t) && HaleyOutputHistory.instance.wants(t),
      answerer: TurnAnswerer('output_history', (said) {
        final session = HaleyDocumentTools.sessionGeneration;
        return HaleyOutputHistory.instance.answer(said, stillActive: () =>
            session == HaleyDocumentTools.sessionGeneration && (!withoutScreen || HaleyHeadlessTurn.cardUnlocked));
      }),
    ),
    // Screenshots first: "take a screenshot and read it to me" is one request.
    (wants: HaleyScreenshot.wants, answerer: TurnAnswerer('screenshot', (t) => (withoutScreen ? HaleyScreenshot.onCard : HaleyScreenshot.instance).answer(t))),
    (wants: HaleySharedFiles.wants, answerer: TurnAnswerer('shared_files',
        (t) => HaleySharedFiles.instance.answer(t, withoutScreen: withoutScreen))),
    // Reading aloud, and its pause / keep reading / skip while it reads (before media control's "pause").
    (wants: HaleyReadAloud.instance.wants, answerer: TurnAnswerer('read_aloud', HaleyReadAloud.instance.answer)),
    // Haley's own app: pages, model choice, background mic, memory read-back answers.
    (wants: HaleyCalendar.wantsPermissionSettings, answerer: TurnAnswerer(
      'calendar permissions',
      (_) async => HaleyTurnResult(await HaleyCalendar.instance.openPermissionSettings()),
    )),
    (wants: HaleyOwnerActions.wants, answerer: TurnAnswerer('owner_actions', (t) async {
      final ask = HaleyAsk.current;
      if (Zone.current[HaleyDocumentTools.turnKey] != null ||
          (ask != null && (!const {AskSource.ownerVoice, AskSource.ownerTyped, AskSource.ownerTap}.contains(ask.source) ||
          !const {AskSurface.screen, AskSurface.card}.contains(ask.surface) ||
          HaleyOwnerActions.clean(ask.words) != HaleyOwnerActions.clean(t)))) return null;
      bool unlocked() => !HaleyExperience.locked && (!withoutScreen || HaleyHeadlessTurn.cardUnlocked);
      if (!unlocked()) return const HaleyTurnResult('Unlock your phone first.');
      if (withoutScreen && HaleyOwnerActions.sound(t)) return openHaley(t);
      return HaleyTurnResult(await HaleyOwnerActions.answer(t, unlocked));
    })),
    // A page name can be the object of a more specific action (record audio,
    // open Android's quick settings). The wake engine already tries those first.
    (wants: (t) {
      if (HaleyOwnerActions.wants(t) || !app.wants(t)) return false;
      final command = HaleyAppControl.match(t);
      if (command is OpenPage) {
        if (command.page == AppPage.audio && st.wants(t)) return false;
        if (command.page == AppPage.settings && std.wants(t)) return false;
      }
      return true;
    }, answerer: TurnAnswerer('app control', (t) async {
      if (HaleyAppControl.wantsWakePhraseSetup(t)) {
        final ask = HaleyAsk.current;
        if (ask != null && (!const {AskSource.ownerVoice, AskSource.ownerTyped, AskSource.ownerTap}.contains(ask.source) ||
            !HaleyAppControl.wantsWakePhraseSetup(ask.words))) return null;
        return app.answer(t, withoutScreen: withoutScreen,
            launchAllowed: !HaleyExperience.locked && (!withoutScreen || HaleyHeadlessTurn.cardUnlocked) &&
                Zone.current[HaleyDocumentTools.turnKey] == null && Zone.current[#haleyScreenSeveralSteps] != true);
      }
      final appCommand = HaleyAppControl.match(t);
      if (appCommand is SearchLocalMemory ||
          (appCommand is OpenPage && appCommand.page.isPrivateMemoryView)) {
        return app.answer(t, withoutScreen: withoutScreen,
            launchAllowed: !HaleyExperience.locked && (!withoutScreen || HaleyHeadlessTurn.cardUnlocked) &&
                Zone.current[HaleyDocumentTools.turnKey] == null && Zone.current[#haleyScreenSeveralSteps] != true);
      }
      if (HaleyAppControl.match(t) is SetVoicePace &&
          (HaleyExperience.locked || (withoutScreen && !HaleyHeadlessTurn.cardUnlocked) ||
              Zone.current[HaleyDocumentTools.turnKey] != null)) {
        return const HaleyTurnResult('Ask me directly while the phone is unlocked to change my reply speed.');
      }
      return app.answer(t, withoutScreen: withoutScreen,
          // cardUnlocked is the card engine's own: on her screen it is never set (Dec 30, "start over
          // with a fresh chat" on her screen was told to unlock an unlocked phone).
          launchAllowed: !HaleyExperience.locked && (!withoutScreen || HaleyHeadlessTurn.cardUnlocked) &&
              Zone.current[HaleyDocumentTools.turnKey] == null);
    })),
    // Before the studio: "transcribe my last recording" is about the words in it.
    (wants: HaleyRecordingNotes.instance.wants, answerer: TurnAnswerer('recording_notes', HaleyRecordingNotes.instance.answer)),
    (wants: st.wants, answerer: TurnAnswerer('media_studio', (t) => HaleyStudioBridge.studioPause(t, st.answer, card: withoutScreen))),
    // On the wake card there is no screen for the goal loop to drive a player, so a play request
    // no player could take is said plainly; the chat model never answers it (emulator sweep, Dec 9).
    (wants: md.wants, answerer: TurnAnswerer('media_control', (t) async {
      final session = HaleyDocumentTools.sessionGeneration;
      Future<HaleyTurnResult?> others() => md.answer(t, stillActive: () => session == HaleyDocumentTools.sessionGeneration &&
          !HaleyExperience.locked && (!withoutScreen || HaleyHeadlessTurn.cardUnlocked));
      // Haley's own players are asked too: the sounds she made (either engine) and, on the card,
      // her studio's player in her screen's engine (Dec 29).
      final own = await HaleyStudioBridge.ownMedia(t, others, card: withoutScreen);
      if (own != null) return own;
      final r = await others();
      if (r != null || !withoutScreen) return r;
      return const HaleyTurnResult('I could not start that: no music app offered to play it. '
          'Open your music app and say play, or say which app, like "play it on Spotify".');
    })),
    (wants: (t) => std.wants(t), answerer: TurnAnswerer('standard_commands', (t) => std.answer(t))),
    // "Page down", "go to the end of the page", "next page": her own page, or the app in front.
    (wants: HaleyScreenMove.wants, answerer: TurnAnswerer('screen_move', (withoutScreen ? HaleyScreenMove.card : HaleyScreenMove.instance).answer)),
    (wants: dict.wants, answerer: TurnAnswerer('dictionary', dict.answer)),

    (wants: HaleyOtp.wants, answerer: TurnAnswerer('otp_type', HaleyOtp.instance.answer)),
    (
      wants: (t) => HaleyCodeVoice.runWords(t) || HaleyCodeVoice.stopRunWords(t) ||
          (coding ?? haleyCodeVoice).wantsRun(t),
      answerer: TurnAnswerer('code_run', (t) async {
        final ask = HaleyAsk.current;
        bool own(String words) => HaleyCodeVoice.runWords(words) ||
            HaleyCodeVoice.stopRunWords(words) || (HaleyCodeVoice.awaitingRun &&
                HaleyReply.read(words, verbs: const {'run'}) != null);
        if (Zone.current[HaleyDocumentTools.turnKey] != null ||
            (ask != null && (!(ask.source == AskSource.ownerVoice ||
                ask.source == AskSource.ownerTyped || ask.source == AskSource.ownerTap) ||
                (ask.surface != AskSurface.screen && ask.surface != AskSurface.card) ||
                !own(ask.words)))) return null;
        if (HaleyExperience.locked || (withoutScreen && !HaleyHeadlessTurn.cardUnlocked)) {
          return const HaleyTurnResult('Unlock your phone to run code.');
        }
        // Only the foreground has the exact open editor and its in-memory question.
        if (withoutScreen) return openHaley(t);
        final code = coding ?? haleyCodeVoice;
        final said = await code.answerRun(t, allowed: () => !HaleyExperience.locked);
        return said == null ? null :
            HaleyTurnResult(said, result: const {'privateRead': true});
      }),
    ),
    (
      // The coding workspace: web projects by voice, changes as an approved diff.
      wants: (t) => (coding ?? haleyCodeVoice).wants(t),
      answerer: TurnAnswerer('coding', (t) async {
        bool locked() => HaleyCodeVoice.readsSource(t) && (HaleyExperience.locked || (withoutScreen && !HaleyHeadlessTurn.cardUnlocked));
        if (locked()) return const HaleyTurnResult('Unlock your phone to work with code.');
        if (HaleyCodeVoice.saves(t)) {
          final ask = HaleyAsk.current;
          if (Zone.current[HaleyDocumentTools.turnKey] != null ||
              (ask != null && (!const {AskSource.ownerVoice, AskSource.ownerTyped, AskSource.ownerTap}.contains(ask.source) || !HaleyCodeVoice.saves(ask.words)))) return null;
        }
        final code = coding ?? await haleyCodeReady();
        if (locked()) return const HaleyTurnResult('Unlock your phone to work with code.');
        String? id;
        final r = await code.answer(t, onResult: (project) => id = project, inCard: withoutScreen, previous: std.previousReply, locked: locked);
        if (locked()) return const HaleyTurnResult('Unlock your phone to work with code.');
        final location = haleyCodeResultLocation(code.ws);
        return r == null ? null : HaleyTurnResult(r, result: id == null ? null : {
          'kind': 'code', 'id': id, 'title': id,
          if (location != null) 'version': location,
        });
      }),
    ),
    (wants: (t) => companion.wantsClearReply(t) || HaleyCompanionCommands.wants(t),
      answerer: TurnAnswerer('companion', (t) async {
        if (!HaleyCompanionCommands.clearsNotifications(t) && !companion.wantsClearReply(t)) {
          return companion.answer(t);
        }
        final ask = HaleyAsk.current;
        if (ask != null && (!const {AskSource.ownerVoice, AskSource.ownerTyped, AskSource.ownerTap}.contains(ask.source) ||
            !(HaleyCompanionCommands.clearsNotifications(ask.words) ||
                HaleyReply.read(ask.words, verbs: const {'clear', 'dismiss'}) != null))) return null;
        final session = HaleyDocumentTools.sessionGeneration;
        return companion.answer(t, active: () => !HaleyExperience.locked &&
            (!withoutScreen || HaleyHeadlessTurn.cardUnlocked) &&
            session == HaleyDocumentTools.sessionGeneration &&
            Zone.current[HaleyDocumentTools.turnKey] == null);
      })),
    if (withoutScreen) (wants: HaleyCompanionCommands.wantsCall, answerer: TurnAnswerer('call', (s) => answerSharedCall(s, withoutScreen: true))),
    // The RedMagic's own fan and performance mode; a fan in the house goes on to the line below.
    (wants: HaleyRedMagicRoute().wants, answerer: TurnAnswerer('redmagic', (t) async {
      final said = await HaleyRedMagicRoute().answer(t);
      return said == null ? null : HaleyTurnResult(said);
    })),
    (wants: HaleyHomeVoice.instance.wants, answerer: TurnAnswerer('smart_home', (t) =>
      HaleyHomeVoice.instance.answer(t, stillActive: withoutScreen ? () => HaleyHeadlessTurn.cardUnlocked : null))),
    (
      wants: (t) => StudioVoice.triggerRequest(t) != null ||
          (StudioVoice.triggerVoiceForTest ?? StudioVoice.instance).wantsTriggeredRequest(t),
      answerer: TurnAnswerer('studio_trigger_request', (t) async {
        final ask = HaleyAsk.current;
        if (Zone.current[HaleyDocumentTools.turnKey] != null ||
            (ask != null &&
             (!(ask.source == AskSource.ownerVoice || ask.source == AskSource.ownerTyped ||
                    ask.source == AskSource.ownerTap) ||
              (ask.surface != AskSurface.screen && ask.surface != AskSurface.card) ||
              (StudioVoice.triggerRequest(ask.words) == null && !(StudioVoice.waitingForTrigger &&
                  HaleyReply.read(ask.words, verbs: const {'save'}) != null))))) {
          return null;
        }
        if (HaleyExperience.locked || (withoutScreen && !HaleyHeadlessTurn.cardUnlocked)) {
          return const HaleyTurnResult('Unlock your phone to set up the workflow.');
        }
        final reply = await (StudioVoice.triggerVoiceForTest ?? StudioVoice.instance)
            .answerTriggeredRequest(t, active: () => !HaleyExperience.locked && (!withoutScreen || HaleyHeadlessTurn.cardUnlocked));
        return reply == null ? null : HaleyTurnResult(reply);
      }),
    ),
    (
      wants: (t) => !RegExp(r'^run (?:the |my )?.+ workflow$',caseSensitive:false).hasMatch(t) && (StudioVoice.wakeEditVoiceForTest ?? StudioVoice.instance).wants(t),
      answerer: TurnAnswerer('studio_canvas_edit', (t) async {
        final ask = HaleyAsk.current;
        if (Zone.current[HaleyDocumentTools.turnKey] != null ||
            (ask != null && (!const {AskSource.ownerVoice, AskSource.ownerTyped, AskSource.ownerTap}.contains(ask.source) ||
                ask.words.trim().toLowerCase() != t.trim().toLowerCase()))) return null;
        final session = HaleyDocumentTools.sessionGeneration;
        bool active() => !HaleyExperience.locked && (!withoutScreen ||
            (HaleyHeadlessTurn.cardUnlocked && session == HaleyDocumentTools.sessionGeneration));
        if (!active()) return const HaleyTurnResult('Unlock your phone to change the workflow.');
        if (withoutScreen && RegExp(r'^(open|show|launch|start) (the )?(pipeline )?studio$', caseSensitive: false).hasMatch(t)) {
          return openHaley(t, spoken: 'The full Studio canvas needs Haley’s screen. Opening Studio.');
        }
        final reply = await (StudioVoice.wakeEditVoiceForTest ?? StudioVoice.instance)
            .handle(t, headless: withoutScreen, active: active);
        if (reply == null) return null;
        // The card's canvas lives only while the card does: an edit there is kept by saving it.
        final keep = withoutScreen && !RegExp(r'^(?:save|run|queue|list|show|open)\b', caseSensitive: false).hasMatch(t.trim())
            ? ' To keep it, say "save the workflow as" and a name.' : '';
        return HaleyTurnResult('$reply$keep', result: const {'privateRead': true});
      }),
    ),
    // Opening the scratchpad needs a foreground Activity; the wake engine
    // never sends scripts or invokes Android's open channel in the background.
    if (withoutScreen) (
      wants: (t) => matchOpenScratchpad(t) != null,
      answerer: TurnAnswerer('scratchpad_open', (t) async {
        if (!HaleyHeadlessTurn.cardUnlocked || HaleyExperience.locked) {
          return const HaleyTurnResult('Unlock your phone to open the scratchpad.');
        }
        final ask = HaleyAsk.current;
        if (Zone.current[HaleyDocumentTools.turnKey] != null ||
            (ask != null && (ask.source != AskSource.ownerVoice ||
                matchOpenScratchpad(ask.words) == null))) {
          return null;
        }
        return openHaley(t, spoken: 'The scratchpad needs the Code screen. Opening Haley.');
      }),
    ),
    // Keep personality details and the existing save review in the foreground.
    if (withoutScreen) (
      wants: (t) => HaleyPersonalityGrowth.isEvolvePhrase(t.toLowerCase()),
      answerer: TurnAnswerer('personality_review', (t) async {
        final ask = HaleyAsk.current;
        if (ask != null &&
            (ask.source != AskSource.ownerVoice ||
             !HaleyPersonalityGrowth.isEvolvePhrase(ask.words.toLowerCase()))) {
          return null;
        }
        if (!HaleyHeadlessTurn.cardUnlocked || HaleyExperience.locked) {
          return const HaleyTurnResult('Unlock your phone to review your personality notes.',
              result: {'privateRead': true});
        }
        if (Zone.current[HaleyDocumentTools.turnKey] != null) {
          return const HaleyTurnResult('Ask me to review my personality notes on their own.');
        }
        return openHaley(t);
      }),
    ),
    // "What have you learned", "forget what you learned about Spotify": every learning store.
    (wants: HaleyLearningRoute.instance.wants, answerer: TurnAnswerer('learning_index',
        (t) async => HaleyTurnResult(await HaleyLearningRoute.instance.answer(t), result: const {'privateRead': true}))),
    // "Who made you": the one true line, never the chat model's.
    (wants: PersonalityService.asksWhoMadeMe, answerer: TurnAnswerer('who_made_me',
        (t) async => HaleyTurnResult(PersonalityService.instance.getCreatorAnswer()))),
    // "Install this apk": one clear yes naming app, version and origin.
    (wants: HaleyAppInstallRoute.instance.wants, answerer: TurnAnswerer('app_install',
        (t) async => HaleyTurnResult(await HaleyAppInstallRoute.instance.answer(t)))),
    // "Send a file from my computer": a page the computer opens, code and all.
    (wants: HaleyFileDropRoute().wants, answerer: TurnAnswerer('file_drop',
        (t) async => HaleyTurnResult(await HaleyFileDropRoute().answer(t)))),
    // "Download the pdf from this page": named, sized and asked about first.
    (wants: HaleyWebDownload.instance.wants, answerer: TurnAnswerer('web_download', (t) async =>
        HaleyExperience.locked || (withoutScreen && !HaleyHeadlessTurn.cardUnlocked)
            ? const HaleyTurnResult('Unlock your phone and I can download it.', result: {'privateRead': true})
            : await HaleyWebDownload.instance.answer(t))),
    (wants: (t) => matchDocumentPage(t) != null,
      answerer: TurnAnswerer('pdf_page', (t) async {
        if (HaleyExperience.locked || (withoutScreen && !HaleyHeadlessTurn.cardUnlocked)) {
          return const HaleyTurnResult('Unlock your phone to turn the PDF page.');
        }
        final ask = HaleyAsk.current;
        if (Zone.current[HaleyDocumentTools.turnKey] != null ||
            (ask != null && ask.source != AskSource.ownerTyped && ask.source != AskSource.ownerVoice)) return null;
        final page = matchDocumentPage(t);
        if (page == null) return null;
        return HaleyTurnResult((await HaleyDocumentWorkspace.instance.goToPdfPage(page)).spoken,
            result: const {'privateRead': true});
      })),
    (wants: HaleyNotificationDigest.wants, answerer: TurnAnswerer('notification_digest', HaleyNotificationDigest.instance.answer)),
    (
      // Haley's own live camera: "open my camera and tell me what this is".
      wants: (t) => (withoutScreen ? haleyCardCamera() : haleyLiveCamera).wants(t),
      answerer: TurnAnswerer('live_camera', (t) => _answerCamera(t, withoutScreen: withoutScreen)),
    ),
    (
      // Haley's library: space overview, find by topic, cleanup to Haley's trash after yes.
      wants: (t) => haleyLibraryVoice.wants(t),
      answerer: TurnAnswerer('library', (t) async {
        final r = await haleyLibraryVoice.answer(t);
        return r == null ? null : HaleyTurnResult(r);
      }),
    ),
    (
      wants: (t) => !HaleyDocumentTools.wantsTranslationReview(t) && HaleyTranslation.parse(t) != null,
      answerer: TurnAnswerer('translation', (t) async {
        final r = await tr.answer(t);
        return r == null ? null : HaleyTurnResult(r);
      }),
    ),
    (
      wants: (t) => HaleyPictureText.wants(t) || RegExp(r'\b(?:picture|photo|image|sign|label|receipt)s?\b', caseSensitive: false).hasMatch(t)
          && !RegExp(r'\b(?:first|second|third|last|number|\d+)\b', caseSensitive: false).hasMatch(t)
          && const {'media.ask_picture', 'media.describe'}.contains(HaleySkillBook.match(t)?.id),
      answerer: TurnAnswerer('picture_question', (t) async {
        bool locked() => HaleyExperience.locked || (withoutScreen && !HaleyHeadlessTurn.cardUnlocked);
        if (locked()) return const HaleyTurnResult('Unlock your phone to read a picture.');
        final card = haleyPictureBoard.front;
        if (card == null || card.filesPath != null || card.minimized) {
          return const HaleyTurnResult('Choose a picture first, then ask me about it.');
        }
        if (HaleyPictureText.wants(t)) {
          return HaleyPictureText.read(card, stillActive: () => !locked() && haleyPictureBoard.front == card);
        }
        final reply = await haleyPictureBoard.lookAt(card, t,
          stillActive: () => !locked() && identical(haleyPictureBoard.front, card),
          allowOnlineReview: !withoutScreen,
        );
        if (locked() || haleyPictureBoard.front != card) {
          return const HaleyTurnResult('The picture is no longer in front. Choose it again.');
        }
        return HaleyTurnResult(reply, result: const {'privateRead': true});
      }),
    ),
    (
      wants: (t) => viewerZoom(t) || haleyPictureBoard.wants(t),
      answerer: TurnAnswerer('picture_board', (t) async {
        if (viewerZoom(t)) {
          if (HaleyExperience.locked) return const HaleyTurnResult('Unlock your phone to zoom in the picture viewer.');
          final reply = HaleyPictureViewer.handleVoice(t);
          if (reply != null) return HaleyTurnResult(reply);
        }
        final r = await haleyPictureBoard.answer(t);
        return r == null ? null : HaleyTurnResult(r);
      }),
    ),
    (
      wants: haleyPictureEditor.wants,
      answerer: TurnAnswerer('picture_edit', (t) async {
        if (HaleyExperience.locked || (withoutScreen && !HaleyHeadlessTurn.cardUnlocked)) {
          return const HaleyTurnResult('Unlock your phone before editing a picture.');
        }
        final r = await haleyPictureEditor.answer(t);
        return r == null ? null : HaleyTurnResult(r);
      }),
    ),
    // Last: "play some jazz", "play white noise" that nothing above took goes to
    // the player's own search (Android's play-from-search), never to the chat model.
    (
        wants: (t) => _playAny.hasMatch(t.toLowerCase().trim()),
        answerer: TurnAnswerer('media_play_any', (t) async {
          // The owner's own things come before any catch-all: a pending "Did you mean" answer,
          // a taught skill or a home-screen shortcut by that name (found by sound) wins over the
          // music app's search (owner, Dec 9: "play Hymlock Groves" went to search).
          final session = HaleyDocumentTools.sessionGeneration;
          bool active() => session == HaleyDocumentTools.sessionGeneration &&
              !HaleyExperience.locked && (!withoutScreen || HaleyHeadlessTurn.cardUnlocked);
          if (!active()) return const HaleyTurnResult('Unlock your phone before starting a different sound or song.');
          final own = await HaleySkillPhone.answer(t, inApp: !withoutScreen);
          if (own != null) return HaleyTurnResult(own);
          final q = _playAny.firstMatch(t.toLowerCase().trim())!.group(1)!;
          final r = await md.run(HaleyMediaControl.naturalSearch(q), stillActive: active);
          // Her own screen can still look it up on YouTube.
          if (r == null && !withoutScreen) return null;
          return HaleyTurnResult(r ?? 'I could not start $q: no music app offered to play it. '
              'Open your music app and say play, or say which app, like "play it on Spotify".');
        }),
      ),
  ];
  // "Start cinema mode", a saved workflow by its trigger; for "start my workout routine", what she knows instead.
  all.add((wants: HaleyCardModes.wants, answerer: TurnAnswerer('modes', (t) async {
    final r = await HaleyCardModes.answer(t);
    return r == null ? null : HaleyTurnResult(r);
  })));
  // "Reply saying sounds good" with nothing read yet, "email Bob" with no address: what is missing.
  all.add((wants: (t) => HaleyMessageRoute.missing(t) != null,
      answerer: TurnAnswerer('message_missing', (t) async => HaleyTurnResult(HaleyMessageRoute.missing(t)!))));
  all.add((wants: _wantsRetiredMultitask,
      answerer: const TurnAnswerer('multitask_help', answerRetiredMultitaskHelp)));
  // The immediate clock checks on both surfaces use this same parser and reply.
  // Keeping it here also answers clocks that were submitted as a step of a run.
  all.add((wants: HaleyLocalClock.wants,
      answerer: TurnAnswerer('local_clock', (t) async =>
          HaleyTurnResult(HaleyLocalClock.reply(t, JarvisToolsService.instance.clockFor)))));
  all.add((wants: HaleyUndo.nothingWants, answerer: const TurnAnswerer('undo_nothing', HaleyUndo.nothing)));
  final standIn = answererForTest;
  if (standIn != null) {
    return routed = [
      for (final a in all)
        if (!withoutScreen || worksWithoutScreen.contains(a.answerer.name))
          (wants: a.wants, answerer: TurnAnswerer(a.answerer.name, (t) => standIn(a.answerer.name, t))),
    ];
  }
  for (var i = 0; i < all.length; i++) {
    final a = all[i];
    if (!_acting.contains(a.answerer.name)) continue;
    all[i] = (wants: a.wants, answerer: TurnAnswerer(a.answerer.name, (t) => _leavingWord(t, a.answerer.answer)));
  }
  routed = withoutScreen ? [for (final a in all) if (worksWithoutScreen.contains(a.answerer.name)) a] : all;
  return routed;
}

/// Both engines render the same Files widget on the card layer.
HaleyTurnResult folderFromCard(String path) {
  if (path == haleyLibraryVoice.lib.placeNow(LibraryKind.pictures)) {
    return const HaleyTurnResult('Here are the newest pictures I made.', result: {'launch': 'last-pictures', 'outcome': 'done'});
  }
  haleyPictureBoard.showFiles(path);
  final name = path == HaleyFilesView.resume ? 'Files' : path == HaleyFiles.privatePlace ? "Haley's private files"
      : path == HaleyFiles.trash ? 'the trash' : path.split('/').last;
  return HaleyTurnResult('Opened $name.', result: const {'outcome': 'done'});
}

/// The answerers that need no window: their native side is registered on the engine without a
/// screen (HaleyHeadlessChannels.kt) or they need none. The card outside Haley's screen answers
/// with exactly these, from the same list and in the same order as the screen, so a request
/// means the same thing in both places. A feature is added here when its native side works
/// from the application Context; until then the card hands the request to the screen.
// A home-screen shortcut is never a song title: "play Hymlock Groves shortcut" went to the music
// app's search on the owner's phone (Dec 9 22:42) before shortcuts were looked at.
final _playAny = RegExp(r"^(?!.*\bshort ?cuts?\b)(?:play|put on)(?: me)? (?!it$|that$|this$|again$|(?:the |my )?(?:news|briefing|headlines))(?:some |a |an |the )?(.{2,60}?)[.!]?$");

/// What these do for an order always leaves an entry for "undo": their own way back, or that there is
/// none. Otherwise "undo" would take back the thing before it.
const _acting = {'owner_actions', 'shared_files', 'app control', 'standard_commands', 'companion', 'call', 'smart_home', 'otp_type', 'recording_notes', 'media_studio', 'live_camera'};
final _order = RegExp(r'^(?:(?:hey |ok |okay )?(?:haley|hailey|hayley)[, ]+)?(?:(?:please|can you|could you|will you|would you|and|then|now|also) )*(open|launch|go to|show)?(?:send|text|call|ring|dial|turn|switch|set|put|add|create|make|schedule|delete|remove|cancel|rename|move|enable|disable|lock|unlock|start|stop|type|reply|answer|hang up|save|book|snooze|clear|copy|paste|block|end|increase|decrease|raise|lower|dim|brighten|record|trim|cut|take|snap|shoot)?\b', caseSensitive: false);

Future<HaleyTurnResult?> _leavingWord(String said, Future<HaleyTurnResult?> Function(String) answer) async {
  final undo = HaleyUndo.instance, marks = undo.marks;
  final r = await answer(said);
  if (r == null || undo.marks != marks) return r;
  final m = _order.firstMatch(said.trim());
  if (m?[1] != null) {
    undo.moved();
  } else if (m != null && m[0]!.trim().isNotEmpty && !_notDone.hasMatch(r.spoken)) {
    undo.cannot('I have no way to undo the last thing I did for you.');
  }
  return r;
}

/// Nothing happened: there is nothing to take back, and nothing to say about it.
final _notDone = RegExp(r"\b(?:can(?:no|')t|could(?: not|n't)|did(?: not|n't)|nothing|need|needs|unlock your|which one|there is no|not sure)\b|\?$", caseSensitive: false);

const worksWithoutScreen = {
  'online_context',
  'personal_export',
  'memory_day_recall',
  'personality_review',
  'scratchpad_open',
  'code_run',
  'studio_canvas_edit',
  'studio_trigger_request',
  'starter_files',
  // The form is in the app under the card; com.privateagent/accessibility reads and types there.
  'form_fill',
  // Her camera, the picture on the card or the screen, and haley/picture, all on the card's engine.
  'code_reader',
  // The phone's photos (haley/media_library), the sensor record, a screenshot of what is under the
  // card, and transcripts: each one's native side is on the card's engine. Private: unlocked only.
  'photo_search',
  'sensor_record',
  'screenshot',
  'recording_notes',
  // Haley's camera opens over whatever is in front, and the answer is said on the card and on the preview.
  'live_camera',
  'circle', // the screen under the card stands still; the card steps out of sight and goes on hearing
  // Her own settings: both engines read and set them with the same code (HaleyVoiceSettings.java).
  'pc_link',
  'own_settings',
  'who_made_me',
  'learning_index',
  'multitask_help',
  'local_clock',
  'app_install',
  'redmagic',
  'dictation',
  'file_drop',
  'web_download',
  // haley/document, the share inbox and the pictures are on the card's engine.
  'given',
  'modes',
  'message_missing',
  'undo',
  'undo_nothing',
  'photo_trash',
  // haley/nearby is on the card's engine, and the rest is plain sockets.
  'nearby',
  'learned_meaning',
  'media_play_any',
  'read_aloud',
  'document_copy',
  'document_translation',
  'call',
  'media_studio',
  'media_control',
  // Timers, alarms, sums, conversions, spelling, directions. Its volume, brightness and call
  // answering still need the screen's channels: the card passes stand-ins that fail, so
  // those requests go to the screen as before.
  'standard_commands',
  'owner_actions',
  'dictionary',
  // com.privateagent/accessibility `move`, on the app under the card.
  'screen_move',
  'pdf_page',
  'notification_digest',
  'library',
  // The catalogs (generated_images, generated_audio) are on the engine without a screen.
  'output_history',
  // Home Assistant over plain HTTP (the token is sealed on haley/secrets, which the engine
  // without a screen has). Unlock and open doors stay on the screen (HaleyHomeVoice.cardOnly).
  'smart_home',
  'document_find',
  'files',
  'translation',
  // Spoken edits to the front picture card (rotate, crop, brighter, black and white, undo,
  // a change to what is in it): haley/picture_edit and the picture model are on the engine
  // without a screen, and the wake card's layer is the same picture board.
  'picture_edit',
  'picture_question',
  // Who is calling, clear notifications, copy and read the clipboard, paste, contacts: the
  // haley/companion channel is on the engine without a screen (HaleyHeadlessChannels.kt), the
  // contacts plugin needs no window, and a new contact opens Android's own form.
  'companion',
  // Web projects and code: files under Documents/Haley/Code, the offline chat model and git are
  // all registered on the engine without a screen (embedded_chat, haley/code_git).
  'coding',
};
