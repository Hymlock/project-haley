// Puts one request through both real ways in, her own screen (JarvisService.processCommand, typed)
// and the wake card (HaleyHeadlessTurn.run), with every shared answerer and every phone channel
// standing in, and says what took it: an answerer by name, the phone calls it made, or 'talk'.
import 'dart:async';
import 'dart:io';
import 'package:private_agent/services/haley_app_control.dart';
import 'package:private_agent/services/haley_pictures.dart';
import 'package:private_agent/widgets/haley_card_host.dart';
import 'package:private_agent/services/haley_companion_commands.dart';
import 'package:private_agent/services/haley_place_reminders.dart';
import 'package:private_agent/services/haley_code_voice.dart';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_continuation.dart';
import 'package:private_agent/services/haley_document_workspace.dart';
import 'package:private_agent/services/haley_first_slice.dart';
import 'package:private_agent/services/haley_headless_turn.dart';
import 'package:private_agent/services/haley_intercepts.dart';
import 'package:private_agent/services/haley_job_queue.dart';
import 'package:private_agent/services/haley_message_route.dart';
import 'package:private_agent/services/haley_model_manager.dart';
import 'package:private_agent/services/haley_name_match.dart';
import 'package:private_agent/services/haley_pipeline.dart';
import 'package:private_agent/services/haley_run.dart';
import 'package:private_agent/services/jarvis_memory_gate.dart';
import 'package:private_agent/services/jarvis_service.dart';
import 'package:private_agent/services/learned_workflows.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Calls that say nothing about what was decided: speech, logs, and the state every turn reads first.
final noise = RegExp(
  r'^(?:flutter/|haley/record|flutter_tts|plugins\.|dev\.flutter|shizuku_api|com\.local\.haley/(?:local_voice|headless_turn|device_facts)'
  r'|haley/bubble\.working|haley/(?:sound_removal|hearing|semantic|secrets|undo|reader|adb|arrival|owner_memory|chat)\.)'
  r'|voice_apps\.apps$|\.(?:diag|resident|warmed|isServiceEnabled|getBatteryStatus|stopAudio)$',
);

final apps = [
  for (final (label, package) in [
    ('YouTube', 'com.google.android.youtube'),
    ('Spotify', 'com.spotify.music'),
    ('Settings', 'com.android.settings'),
    ('Camera', 'com.android.camera2'),
    ('WhatsApp', 'com.whatsapp'),
    ('Maps', 'com.google.android.apps.maps'),
    ('Calculator', 'com.google.android.calculator'),
    ('Play Store', 'com.android.vending'),
    ('Clock', 'com.google.android.deskclock'),
    ('Chrome', 'com.android.chrome'),
    ('Gmail', 'com.google.android.gm'),
    ('Photos', 'com.google.android.apps.photos'),
  ])
    {'label': label, 'package': package},
];

class HaleyBothWays {
  HaleyBothWays._(this._queue);

  final HaleyJobQueue _queue;
  HaleyCodeVoice? coding;
  HaleyJobQueue get queue => _queue;
  List<String> _trace = [];

  /// What she said to the last request, on the screen and on the card.
  List<String> get trace => List.unmodifiable(_trace);
  Map<String, Object?> result = {};
  String spoken = '';
  String spokenLocally = '';

  /// Everything the model was asked in the last request.
  String asked = '';

  /// What a channel method answers, over the defaults: 'haley/media.volume' -> a value, or a thrown error.
  final Map<String, Object? Function(Object? arguments)> answers = {};

  /// The phone's own readings on the wake card, where a test stands in for them.
  Future<Object?> Function(String, [Object?])? facts;

  static Future<HaleyBothWays> start(
    TestWidgetsFlutterBinding binding, {
    bool standIn = true,
  }) async {
    SharedPreferences.setMockInitialValues({});
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    final dir = await Directory.systemTemp.createTemp('haley-both-ways');
    final h = HaleyBothWays._(HaleyJobQueue(dir));
    HaleyRuns.jobs = () async => null;
    const codec = StandardMethodCodec();
    if (standIn) {
      final real = firstSliceAnswerers();
      answererForTest = (op, said) async {
        // The wake engine can reach these handlers before the shared stand-in.
        // Exercise the screen handler too, so both traces include the phone call.
        final command = op == 'app control'
            ? HaleyAppControl.match(said)
            : null;
        if ((op == 'code_reader' && said == 'make a QR code for my wifi name') ||
            (op == 'given' && said == 'what is in this picture') ||
            (op == 'read_aloud' && (said == 'read this web page to me' ||
                said == 'read the book Dune')) ||
            op == 'shared_files' || op == 'multitask_help' ||
            op == 'output_history' ||
            (op == 'standard_commands' &&
                (said == 'turn on the flash lite' || HaleyPlaceReminders.wants(said))) ||
            (op == 'picture_board' && haleyPictureBoard.showing) ||
            (op == 'companion' &&
                (HaleyCompanionCommands.readsClipboard(said) ||
                    HaleyCompanionCommands.readsCaller(said))) ||
            command is ChatModelStatus ||
            command is WakeListeningStatus ||
            command is SetVoicePace ||
            command is SetMic) {
          final handler = real.firstWhere(
            (a) => a.answerer.name == op && a.wants(said),
          );
          final before = h._trace.length;
          final reply = await handler.answerer.answer(said);
          if (h._trace.length == before) h._trace.add('op:$op');
          return reply;
        }
        h._trace.add('op:$op');
        return const HaleyTurnResult('Stand-in.');
      };
    }
    binding
        .defaultBinaryMessenger
        .allMessagesHandler = (channel, handler, message) async {
      MethodCall? call;
      try {
        call = codec.decodeMethodCall(message);
        final name = '$channel.${call.method}';
        if (!noise.hasMatch(name)) h._trace.add(name);
      } on Object {
        // Not a method call.
      }
      final own = call == null ? null : h.answers['$channel.${call.method}'];
      if (own != null) {
        try {
          return codec.encodeSuccessEnvelope(own(call!.arguments));
        } on PlatformException catch (e) {
          return codec.encodeErrorEnvelope(code: e.code, message: e.message);
        }
      }
      // No sound of hers plays in a test unless the test says so.
      if (channel == 'haley/studio_bridge' && call?.method == 'sounds') {
        return codec.encodeSuccessEnvelope({'status': 'OK', 'playing': false, 'stopped': false});
      }
      if (channel == 'com.privateagent/accessibility' && call?.method == 'screenHelp') {
        return codec.encodeSuccessEnvelope({'status': 'off'});
      }
      if (channel == 'com.local.haley/embedded_chat') {
        h.asked += '${call?.arguments}';
        return codec.encodeSuccessEnvelope(
          const {'resident', 'warmed'}.contains(call?.method)
              ? true
              : 'Stand-in words.',
        );
      }
      if (channel == 'haley/voice_apps') {
        return codec.encodeSuccessEnvelope(
          call?.method == 'apps'
              ? apps
              : call?.method == 'open'
              ? 'I asked Android to open it.'
              : null,
        );
      }
      if (channel == 'flutter_tts') return codec.encodeSuccessEnvelope(1);
      if (channel == 'com.local.haley/local_voice') {
        if (call?.method == 'speakOutputOnly' && call?.arguments is String) {
          h.spokenLocally = call!.arguments as String;
        }
        return codec.encodeSuccessEnvelope(true);
      }
      return handler?.call(message);
    };
    h.installHandlers();
    addTearDown(() => HaleyRuns.jobs = HaleyJobQueue.shared);
    addTearDown(() async {
      debugDefaultTargetPlatformOverride = null;
      answererForTest = null;
      binding.defaultBinaryMessenger.allMessagesHandler = null;
      HaleyIntercepts.instance = null;
      try {
        await dir.delete(recursive: true);
      } on FileSystemException {
        // Windows can still hold a file of the synthetic queue.
      }
    });
    return h;
  }

  void installHandlers() {
    HaleyIntercepts.instance = HaleyIntercepts(
      models: HaleyModelManager(
        memory: () async =>
            const MemoryInfo(availableBytes: 8 << 30, lowMemory: false),
      ),
      workflows: LearnedWorkflows(approvedNames: () => const []),
      pipeline: HaleyPipelineVoice(
        saved: () => {},
        modelAction: (o, t, p) async => '',
      ),
      runWorkflow: (_) async => '',
      extra: firstSliceAnswerers(coding: coding),
    );
  }

  String _taken(Object? end) {
    for (final t in _trace) {
      if (t.startsWith('op:')) return t.substring(3);
    }
    final calls = [
      for (final t in {..._trace})
        if (!t.startsWith('com.local.haley/embedded_chat')) t,
    ];
    if (calls.isNotEmpty) return calls.take(2).join(' + ');
    return _trace.isNotEmpty ? 'talk' : '$end';
  }

  // Each request is on its own: what the one before asked, or said, is not part of it.
  Future<void> _fresh() async {
    HaleyRuns.instance.resetForTest();
    HaleyNameMatch.instance.clear();
    HaleyMessageRoute.clear();
    HaleyHeadlessTurn.lastSpoken = '';
    await HaleyOpenTurn.clear();
    // A fresh request starts with no document, as after the owner's Discard: an unsaved draft
    // from the request before is otherwise held by the unsaved-work guard (Dec 29).
    await HaleyDocumentWorkspace.instance.close(discard: true);
    _trace = [];
    asked = '';
    result = {};
    spoken = '';
    spokenLocally = '';
  }

  Future<String> card(
    String said, {
    bool unlocked = true,
    bool fresh = true,
    bool dispatchFromHome = false,
    FutureOr<void> Function()? before,
    List<Map<String, Object?>>? panelCards,
  }) async {
    if (fresh) { await _fresh(); } else { _trace = []; asked = ""; result = {}; spoken = ""; spokenLocally = ""; }
    if (before != null) await before();
    HaleyHeadlessTurn.cardUnlocked = unlocked;
    if (unlocked && panelCards != null) {
      final hosted = await HaleyCardHost.handle(
        MethodCall('talk', {
          'words': said,
          'cards': panelCards,
          'order': [for (final c in panelCards) c['key']],
        }),
      );
      if (hosted is Map && hosted['say'] is String) {
        result = {'handled': true, ...hosted.cast<String, Object?>()};
        spoken = hosted['say'] as String;
        _trace.add('op:picture_board');
        return _taken('said');
      }
    }
    Object? end;
    try {
      final settled = Completer<void>();
      final turn = HaleyHeadlessTurn(
        now: () => '9:00 AM',
        coding: coding,
        jobs: () async => _queue,
        deviceFacts: facts ?? (m, [a]) async => null,
        images: (m, [a]) async => m == 'available'
            ? const MethodChannel('com.local.haley/generated_images')
                .invokeMethod<Object?>(m, a)
            : null,
        // Song readiness is synchronous in both real entry points. Send it
        // through the same recorded platform stub as the screen; keep actual
        // generation isolated from this correspondence harness.
        audio: (m, [a]) async => m == 'songAvailable' || m == 'available'
            ? const MethodChannel('com.local.haley/generated_audio')
                .invokeMethod<Object?>(m, a)
            : null,
        announce: (event) {
          if (dispatchFromHome && event['kind'] == 'run' && event['over'] == true &&
              !settled.isCompleted) {
            settled.complete();
          }
        },
      );
      final r = await (dispatchFromHome ? turn.dispatchFromHome(said) : turn.run(said))
          .timeout(const Duration(seconds: 5));
      if (dispatchFromHome && r['working'] == true) {
        // The queue card returns before the steps finish. Comparing before
        // this terminal event would hide (or interrupt) the actual actions.
        await settled.future.timeout(const Duration(seconds: 5));
      }
      result = r;
      end = r['handled'] == true ? 'said' : 'talk';
    } on Object catch (e) {
      end = e.runtimeType;
    }
    spoken = result['spoken']?.toString() ?? HaleyHeadlessTurn.lastSpoken;
    return _taken(end);
  }

  Future<String> screen(
    String said, {
    bool fresh = true,
    FutureOr<void> Function()? before,
  }) async {
    if (fresh) { await _fresh(); } else { _trace = []; asked = ""; result = {}; spoken = ""; spokenLocally = ""; }
    if (before != null) await before();
    Object? end;
    try {
      await JarvisService.instance
          .processCommand(said, origin: JarvisTurnOrigin.ownerTyped)
          .timeout(const Duration(seconds: 5));
      end = 'said';
    } on Object catch (e) {
      end = e.runtimeType;
    }
    spoken = JarvisService.instance.lastJarvisSpeech;
    return _taken(end);
  }
}
