// Haley's own recorder and player run in her screen's engine. The wake card runs in another
// engine and cannot see them, so "stop recording" or "stop playing" said to the card reached
// nothing of hers (Dec 29, final builds: the microphone stayed on; "Nothing is playing" while her
// player played). The card asks her screen's engine here, through Android (haley/studio_bridge).
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:flutter/services.dart';

import 'haley_media_control.dart';
import 'haley_media_studio.dart';
import 'haley_intercepts.dart';

class HaleyStudioBridge {
  HaleyStudioBridge._();

  static const _channel = MethodChannel('haley/studio_bridge');
  static MethodChannel? channelForTest;
  static MethodChannel get _c => channelForTest ?? _channel;

  /// The card's side. kind: recording (the studio's recording words), pause, resume or state.
  /// status OK (with spoken when her screen did it, and what was recording or playing before),
  /// NO_SCREEN (her screen's engine is not running in this process: nothing of hers records or
  /// plays) or NO_ANSWER (it could not be asked; nothing is known).
  static Future<Map<Object?, Object?>> ask(String kind, String words) async {
    try {
      return await _c.invokeMapMethod<Object?, Object?>('ask', {'kind': kind, 'words': words}) ??
          const {'status': 'NO_ANSWER'};
    } on MissingPluginException {
      return const {'status': 'NO_ANSWER'};
    } on PlatformException {
      return const {'status': 'NO_ANSWER'};
    }
  }

  static const _nothing = {'Nothing is playing right now.', 'Nothing was playing.'};

  /// The sounds and songs she made: played natively, in either engine's copy. stop: stopped only
  /// when something was playing. status OK, or NO_ANSWER when it could not be asked.
  static Future<Map<Object?, Object?>> sounds({bool stop = false}) async {
    try {
      return await _c.invokeMapMethod<Object?, Object?>('sounds', {'stop': stop}) ?? const {'status': 'NO_ANSWER'};
    } on MissingPluginException {
      return const {'status': 'NO_ANSWER'};
    } on PlatformException {
      return const {'status': 'NO_ANSWER'};
    }
  }

  /// Pause, stop, resume and "what's playing" with no app named: Haley's own players as well as
  /// the phone's other players. card: said to the wake card, whose engine cannot see her studio
  /// player (her screen's is asked). Null when the words are not one of those (answered as before).
  /// "Nothing is playing" is said only when nothing of hers or another app's plays; when one of
  /// hers could not be asked, she says what she could not check.
  static Future<HaleyTurnResult?> ownMedia(String t, Future<HaleyTurnResult?> Function() others, {required bool card}) async {
    final ask = HaleyMediaControl.parse(t);
    if (ask == null || ask.app != null || !const {'pause', 'play', 'now'}.contains(ask.action)) return null;
    const studioUnknown = "I couldn't check Haley's own player.";
    if (ask.action == 'pause') {
      final studio = card ? await HaleyStudioBridge.ask('pause', t) : await _mine('pause', t);
      final sound = await sounds(stop: true);
      final unknown = [
        if (!_known(studio)) studioUnknown,
        if (sound['status'] != 'OK') "I couldn't check the sounds Haley made.",
      ];
      final done = [
        if (studio['status'] == 'OK' && studio['spoken'] is String) studio['spoken'] as String,
        if (sound['stopped'] == true) 'Stopped the sound Haley made.',
        if (sound['playing'] == true && sound['stopped'] != true) "A sound Haley made may still be playing: I couldn't confirm it stopped.",
      ];
      if (done.isNotEmpty) return HaleyTurnResult([...done, ...unknown].join(' '));
      final r = await others();
      if (unknown.isNotEmpty && (r == null || _nothing.contains(r.spoken))) {
        return HaleyTurnResult(['Nothing is playing in other apps, and ${unknown.join(' ')}',
            'If it is playing, open Haley and tap Pause.'].join(' '));
      }
      if (unknown.isNotEmpty) return HaleyTurnResult([r!.spoken, ...unknown].join(' '));
      return r;
    }
    final r = await others();
    final nothing = r == null || _nothing.contains(r.spoken) || r.spoken.startsWith('I pressed play, but nothing started');
    if (!nothing) return r;
    if (ask.action == 'play') {
      final own = card ? await HaleyStudioBridge.ask('resume', t) : await _mine('resume', t);
      if (own['status'] == 'OK' && own['spoken'] is String) return HaleyTurnResult(own['spoken'] as String);
      if (!_known(own)) return HaleyTurnResult("${r?.spoken ?? 'Nothing started in other apps.'} $studioUnknown");
      return r;
    }
    final studio = card ? await HaleyStudioBridge.ask('state', t) : await _mine('state', t);
    final sound = await sounds();
    final unknown = [
      if (!_known(studio)) studioUnknown,
      if (sound['status'] != 'OK') "I couldn't check the sounds Haley made.",
    ];
    final says = [
      if (sound['playing'] == true) 'A sound Haley made is playing.',
      if (studio['status'] == 'OK' && studio['playing'] == true) "Haley's studio is playing.",
      if (studio['status'] == 'OK' && studio['recording'] == true) 'Haley is recording.',
    ];
    final playing = sound['playing'] == true || studio['playing'] == true;
    if (says.isEmpty && unknown.isEmpty) return r;
    if (!playing && unknown.isEmpty) return HaleyTurnResult('Nothing is playing. ${says.join(' ')}');
    return HaleyTurnResult([...says, "Other apps aren't playing anything.", ...unknown].join(' '));
  }


  /// Her screen answered, or no screen engine ever ran here (so nothing of hers plays there).
  static bool _known(Map<Object?, Object?> r) => r['status'] == 'OK' || r['status'] == 'NO_SCREEN';

  /// The studio's own pause (an item open on her screen): a sound she made stops too (table row 17).
  /// card: on the panel, whose studio is not the app's: the app's player is asked too (Dot, Dec 29).
  static Future<HaleyTurnResult?> studioPause(String t, Future<HaleyTurnResult?> Function(String) studio, {bool card = false}) async {
    final r = await studio(t);
    final ask = HaleyMediaControl.parse(t);
    if (r == null || ask == null || ask.app != null || ask.action != 'pause') return r;
    final parts = [r.spoken];
    if (card) {
      final app = await HaleyStudioBridge.ask('pause', t);
      if (app['status'] == 'OK' && app['spoken'] is String) parts.add("Haley's app: ${app['spoken']}");
      if (!_known(app)) parts.add("I couldn't check Haley's own player.");
    }
    final sound = await sounds(stop: true);
    if (sound['stopped'] == true) parts.add('Stopped the sound Haley made.');
    if (sound['playing'] == true && sound['stopped'] != true) parts.add("A sound Haley made may still be playing: I couldn't confirm it stopped.");
    if (sound['status'] != 'OK') parts.add("I couldn't check the sounds Haley made.");
    return parts.length == 1 ? r : HaleyTurnResult(parts.join(' '), result: r.result);
  }

  /// Her screen's own studio and player, once served: read directly on her screen (Dec 29).
  static (HaleyMediaStudio, StudioPlayer)? _local;
  static Future<Map<Object?, Object?>> _mine(String kind, String t) async {
    final l = _local;
    if (l == null) return const {'status': 'NO_SCREEN'};
    try {
      return await answer(l.$1, l.$2, kind, t);
    } on Object {
      return const {'status': 'NO_ANSWER'};
    }
  }

  /// Her screen's side: answers the card with the screen's own studio.
  @visibleForTesting
  static void unserveForTest() => _local = null;

  static void serve(HaleyMediaStudio studio, StudioPlayer player) {
    _local = (studio, player);
    _c.setMethodCallHandler((call) async {
      if (call.method != 'ask' || call.arguments is! Map) return null;
      final a = call.arguments as Map;
      return answer(studio, player, '${a['kind']}', '${a['words']}');
    });
  }

  static Future<Map<String, Object?>> answer(HaleyMediaStudio studio, StudioPlayer player, String kind, String words) async {
    final recording = studio.recording, playing = player.playing;
    String? spoken;
    switch (kind) {
      case 'recording':
        final ask = HaleyMediaStudio.parse(words);
        if (ask != null && (ask.action == 'stop_recording' || ask.action == 'recording_hold')) spoken = await studio.run(ask);
      case 'pause':
        if (playing) spoken = await studio.run(const StudioAsk('pause'));
      case 'resume':
        if (!playing && player.current != null) spoken = await studio.run(const StudioAsk('resume'));
    }
    return {'status': 'OK', 'spoken': spoken, 'recording': recording, 'playing': playing};
  }
}
