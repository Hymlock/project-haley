// Haley's own recorder and player run in her screen's engine; the wake card asks them through
// haley/studio_bridge (Dec 29, final builds: "stop recording" and "stop playing" from the card
// reached nothing of hers).
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_intercepts.dart';
import 'dart:async';

import 'package:private_agent/services/haley_media_studio.dart';
import 'package:private_agent/services/haley_studio_bridge.dart';

import 'haley_media_studio_test.dart' show FakeEngine, FakePlayer;


import 'support/haley_both_ways.dart';

/// A recorder whose stop gives no file, or waits until told (table rows 2 and 3).
class _SlowEngine extends FakeEngine {
  _SlowEngine(super.dir);
  bool fails = false;
  Completer<void>? hold;
  @override
  Future<String?> stopRecording() async {
    if (hold != null) await hold!.future;
    if (fails) return null;
    return super.stopRecording();
  }
}
void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();

  test("her screen's side: stop and save the recording, pause and resume her player", () async {
    final dir = Directory.systemTemp.createTempSync('haley_bridge');
    addTearDown(() => dir.deleteSync(recursive: true));
    final engine = FakeEngine(dir), player = FakePlayer();
    final studio = HaleyMediaStudio(engine: engine, player: player, clock: () => DateTime(2026, 12, 29, 11));
    var r = await HaleyStudioBridge.answer(studio, player, 'recording', 'stop recording');
    expect(r['spoken'], 'I am not recording.');
    await studio.answer('start recording');
    r = await HaleyStudioBridge.answer(studio, player, 'recording', 'pause the recording');
    expect(r['spoken'], contains('It is still recording'));
    expect(engine.recording, isNotNull);
    r = await HaleyStudioBridge.answer(studio, player, 'recording', 'stop my recording');
    expect(r, containsPair('recording', true));
    expect(r['spoken'], startsWith('Saved Recording 1'));
    expect(engine.recording, isNull);
    r = await HaleyStudioBridge.answer(studio, player, 'pause', 'stop playing');
    expect(r['spoken'], isNull, reason: 'nothing of hers plays: not hers to answer');
    await studio.answer('play my last recording');
    expect(player.playing, isTrue);
    r = await HaleyStudioBridge.answer(studio, player, 'pause', 'stop playing');
    expect(r['spoken'], 'Paused.');
    expect(player.playing, isFalse);
    r = await HaleyStudioBridge.answer(studio, player, 'resume', 'resume');
    expect(r['spoken'], 'Playing.');
  });

  test('table rows 2-3: a stop not confirmed keeps it recording; a second stop while saving is not sent', () async {
    final dir = Directory.systemTemp.createTempSync('haley_bridge2');
    addTearDown(() => dir.deleteSync(recursive: true));
    final engine = _SlowEngine(dir), player = FakePlayer();
    final studio = HaleyMediaStudio(engine: engine, player: player, clock: () => DateTime(2026, 12, 29, 11));
    await studio.answer('start recording');
    engine.fails = true;
    var r = await HaleyStudioBridge.answer(studio, player, 'recording', 'stop recording');
    expect(r['spoken'], contains("couldn't confirm the recording stopped"));
    expect(studio.recording, isTrue, reason: 'it may still be recording: the stop can be asked again');
    engine.fails = false;
    engine.hold = Completer<void>();
    final first = HaleyStudioBridge.answer(studio, player, 'recording', 'stop recording');
    r = await HaleyStudioBridge.answer(studio, player, 'recording', 'stop recording');
    expect(r['spoken'], "I'm stopping the recording now.");
    engine.hold!.complete();
    expect((await first)['spoken'], startsWith('Saved Recording 1'));
    // Row 3: the guard holds through the save, so no second stop slips in after the recorder returns.
    expect(studio.recording, isFalse);
    expect(studio.recording, isFalse);
  });

  test('table rows 11-13: pause or cancel never stops a recording, and is never told it will', () async {
    final dir = Directory.systemTemp.createTempSync('haley_bridge3');
    addTearDown(() => dir.deleteSync(recursive: true));
    final engine = FakeEngine(dir), player = FakePlayer();
    final studio = HaleyMediaStudio(engine: engine, player: player, clock: () => DateTime(2026, 12, 29, 11));
    var r = await HaleyStudioBridge.answer(studio, player, 'recording', 'cancel the recording');
    expect(r['spoken'], 'I am not recording.');
    await studio.answer('start recording');
    for (final w in ['pause the recording', 'cancel my recording', 'discard the recording', 'resume recording']) {
      r = await HaleyStudioBridge.answer(studio, player, 'recording', w);
      expect(r['spoken'], contains('It is still recording'), reason: w);
      expect(engine.recording, isNotNull, reason: w);
    }
  });

  test('rows 5 and 9: the panel sends words and its Stop button through one route, and speaks on its own voice', () {
    final java = File('android/app/src/main/java/com/local/haley/agent/HaleyAssistantSessionService.java').readAsStringSync();
    expect(java, isNot(contains('studioAction("stop recording")')), reason: 'no card shortcut that drops the app step');
    expect(java, contains('() -> askTools("stop recording", "stop recording")'));
    expect(java, contains('if (notUpSay != null) { setStatus(notUpSay); HaleySay.say(getContext(), notUpSay); }'));
    expect(java, contains('HaleySay.say(getContext(), openSay);'));
    final audio = File('android/app/src/main/java/com/local/haley/agent/HaleyGeneratedAudio.java').readAsStringSync();
    expect(audio, contains('try { p.pause(); quiet = !p.isPlaying(); }'), reason: 'row 16: stopped only once the player says so');
    final queue = File('lib/services/haley_job_queue.dart').readAsStringSync();
    expect(queue, contains('state = stopDone ? JobState.stopped : JobState.uncertain;'), reason: 'row 24: a cancel that threw is not a stop');
    final bridge = File('android/app/src/main/kotlin/com/privateagent/private_agent/HaleyStudioBridge.kt').readAsStringSync();
    expect(bridge, contains('if (hadScreen) "NO_ANSWER" else "NO_SCREEN"'), reason: 'row 6: "not recording" only if no screen engine ever ran');
  });

  group("the card's media words", () {
    Future<HaleyTurnResult?> nothing() async => const HaleyTurnResult('Nothing is playing right now.');
    void screen(HaleyBothWays h, Map<String, Object?> Function(Map args) reply) =>
        h.answers['haley/studio_bridge.ask'] = (a) => reply(a as Map);

    test('her player plays: stop, pause and resume reach it', () async {
      final h = await HaleyBothWays.start(binding, standIn: false);
      screen(h, (a) => {'status': 'OK', 'playing': a['kind'] == 'pause', 'spoken': a['kind'] == 'pause' ? 'Paused.' : a['kind'] == 'resume' ? 'Playing.' : null});
      expect((await HaleyStudioBridge.ownMedia('stop playing', nothing, card: true))?.spoken, 'Paused.');
      expect((await HaleyStudioBridge.ownMedia('pause', nothing, card: true))?.spoken, 'Paused.');
      expect((await HaleyStudioBridge.ownMedia('resume', nothing, card: true))?.spoken, 'Playing.');
    });

    test('"nothing is playing" only when neither plays; otherwise what could not be checked', () async {
      final h = await HaleyBothWays.start(binding, standIn: false);
      screen(h, (_) => {'status': 'NO_SCREEN'});
      expect((await HaleyStudioBridge.ownMedia('stop playing', nothing, card: true))?.spoken, 'Nothing is playing right now.');
      screen(h, (_) => {'status': 'OK', 'playing': false, 'spoken': null});
      expect((await HaleyStudioBridge.ownMedia('stop playing', nothing, card: true))?.spoken, 'Nothing is playing right now.');
      screen(h, (_) => {'status': 'NO_ANSWER'});
      expect((await HaleyStudioBridge.ownMedia('stop playing', nothing, card: true))?.spoken, contains("couldn't check Haley's own player"));
      expect((await HaleyStudioBridge.ownMedia("what's playing", nothing, card: true))?.spoken, contains("couldn't check Haley's own player"));
      screen(h, (a) => {'status': 'OK', 'playing': true});
      expect((await HaleyStudioBridge.ownMedia("what's playing", nothing, card: true))?.spoken, contains("Haley's studio is playing"));
      // Another app's answer stands when it did something.
      expect((await HaleyStudioBridge.ownMedia('resume', () async => const HaleyTurnResult('Playing Rain, in Spotify.'), card: true))?.spoken,
          'Playing Rain, in Spotify.');
      expect(await HaleyStudioBridge.ownMedia('pause on spotify', nothing, card: true), isNull, reason: 'a named app is that app');
    });

    test('a sound she made plays, in either engine: stop reaches it, and she says what happened', () async {
      final h = await HaleyBothWays.start(binding, standIn: false);
      screen(h, (_) => {'status': 'OK', 'playing': false, 'spoken': null});
      var stops = true;
      h.answers['haley/studio_bridge.sounds'] = (a) => {'status': 'OK', 'playing': true, 'stopped': (a as Map)['stop'] == true && stops};
      for (final card in [true, false]) {
        expect((await HaleyStudioBridge.ownMedia('stop playing', nothing, card: card))?.spoken, 'Stopped the sound Haley made.');
        expect((await HaleyStudioBridge.ownMedia("what's playing", nothing, card: card))?.spoken, contains('A sound Haley made is playing'));
      }
      stops = false;
      expect((await HaleyStudioBridge.ownMedia('stop playing', nothing, card: true))?.spoken, contains("may still be playing: I couldn't confirm it stopped"));
      h.answers['haley/studio_bridge.sounds'] = (_) => throw PlatformException(code: 'x');
      expect((await HaleyStudioBridge.ownMedia('stop playing', nothing, card: false))?.spoken,
          "Nothing is playing in other apps, and I couldn't check the sounds Haley made. If it is playing, open Haley and tap Pause.");
      // Rows 17-20: what was stopped and what couldn't be checked, even when another app answered.
      expect((await HaleyStudioBridge.ownMedia('stop playing', () async => const HaleyTurnResult('Paused Spotify.'), card: false))?.spoken,
          "Paused Spotify. I couldn't check the sounds Haley made.");
      screen(h, (_) => {'status': 'NO_ANSWER'});
      h.answers['haley/studio_bridge.sounds'] = (a) => {'status': 'OK', 'playing': true, 'stopped': true};
      expect((await HaleyStudioBridge.ownMedia('stop playing', nothing, card: true))?.spoken,
          "Stopped the sound Haley made. I couldn't check Haley's own player.");
      // Row 21: resume with her player unknown never says nothing of hers is there.
      expect((await HaleyStudioBridge.ownMedia('resume', nothing, card: true))?.spoken, contains("couldn't check Haley's own player"));
      // Row 22: unknown outranks a known recording.
      h.answers['haley/studio_bridge.sounds'] = (_) => throw PlatformException(code: 'x');
      screen(h, (_) => {'status': 'OK', 'playing': false, 'recording': true});
      expect((await HaleyStudioBridge.ownMedia("what's playing", nothing, card: true))?.spoken,
          "Haley is recording. Other apps aren't playing anything. I couldn't check the sounds Haley made.");
    });

    test('"stop recording" on the card stops it in her screen, locked or not, without opening it', () async {
      final h = await HaleyBothWays.start(binding, standIn: false);
      screen(h, (a) => {'status': 'OK', 'recording': true, 'spoken': 'Saved Recording 3, 2:24 long.'});
      await h.card('stop recording', dispatchFromHome: true);
      expect(h.spoken, 'Saved Recording 3, 2:24 long.');
      expect(h.result['launch'], isNull);
      screen(h, (_) => {'status': 'NO_SCREEN'});
      await h.card('stop recording', dispatchFromHome: true);
      expect(h.spoken, 'I am not recording.');
      var asks = 0;
      screen(h, (_) { asks++; return {'status': 'NO_ANSWER'}; });
      await h.card('stop recording', dispatchFromHome: true);
      // Rows 7-10: no second stop is sent; her recordings open for the owner to check.
      expect(asks, 1);
      expect(h.result['launch'], 'haley-app');
      expect(h.result['words'], 'show my recordings', reason: 'never the stop again: it may be saving now');
      expect(h.spoken, contains("can't tell whether the recording stopped"));
      expect(h.result['openSay'], h.spoken);
      expect(h.result['lockedSay'], allOf(contains('Unlock your phone'), contains("can't tell whether the recording stopped")));
      expect(h.result['notUpSay'], allOf(contains("can't tell whether the recording stopped"), contains('tap Stop')));
      // Row 15: pause or cancel never promises to stop it.
      await h.card('pause the recording', dispatchFromHome: true);
      expect(h.spoken, allOf(contains("can't tell whether it is recording"), contains('keeps recording')));
      expect('${h.result['lockedSay']}', isNot(contains("I'll stop")));
      expect(h.result['words'], 'show my recordings');
    });

    test('rows 8 and 15: after an unlock the panel opens her recordings to check, never the stop again', () async {
      final h = await HaleyBothWays.start(binding, standIn: false);
      screen(h, (_) => {'status': 'NO_ANSWER'});
      await h.card('stop recording', dispatchFromHome: true);
      final again = h.result['unlockWords'] as String;
      expect(again, isNot(contains('stop')));
      await h.card(again, dispatchFromHome: true);
      expect(h.result['launch'], 'haley-app');
      expect(h.result['words'], 'show my recordings');
      expect(h.result['notUpSay'], contains('tap Stop if it is still recording'));
      expect(h.spoken, 'Opening Haley so you can check your recording.');
    });

    test('row 17: her studio pauses, and a sound she made stops too', () async {
      final h = await HaleyBothWays.start(binding, standIn: false);
      h.answers['haley/studio_bridge.sounds'] = (a) => {'status': 'OK', 'playing': true, 'stopped': (a as Map)['stop'] == true};
      Future<HaleyTurnResult?> studio(String t) async => const HaleyTurnResult('Paused.');
      expect((await HaleyStudioBridge.studioPause('stop playing', studio))?.spoken, 'Paused. Stopped the sound Haley made.');
      h.answers['haley/studio_bridge.sounds'] = (_) => {'status': 'OK', 'playing': false, 'stopped': false};
      expect((await HaleyStudioBridge.studioPause('stop playing', studio))?.spoken, 'Paused.');
      expect((await HaleyStudioBridge.studioPause('play my last recording', studio))?.spoken, 'Paused.', reason: 'not a pause: untouched');
    });

    test('row 18: a studio item open on the panel: stop playing also pauses the app\'s player', () async {
      final h = await HaleyBothWays.start(binding, standIn: false);
      screen(h, (a) => {'status': 'OK', 'playing': true, 'spoken': a['kind'] == 'pause' ? 'Paused.' : null});
      Future<HaleyTurnResult?> panelStudio(String t) async => const HaleyTurnResult('Paused.');
      expect((await HaleyStudioBridge.studioPause('stop playing', panelStudio, card: true))?.spoken, "Paused. Haley's app: Paused.");
      screen(h, (_) => {'status': 'NO_ANSWER'});
      expect((await HaleyStudioBridge.studioPause('stop playing', panelStudio, card: true))?.spoken, "Paused. I couldn't check Haley's own player.");
    });

    test('row 16: a made-sound player that could not be asked is unknown, never all stopped', () async {
      final h = await HaleyBothWays.start(binding, standIn: false);
      h.answers['haley/studio_bridge.sounds'] = (_) => {'status': 'UNKNOWN', 'playing': true, 'stopped': true};
      expect((await HaleyStudioBridge.ownMedia('stop playing', nothing, card: false))?.spoken,
          "Stopped the sound Haley made. I couldn't check the sounds Haley made.");
    });

    test("row 22 on her screen: her own studio is read, so a playing studio is never 'nothing'", () async {
      final h = await HaleyBothWays.start(binding, standIn: false);
      final dir = Directory.systemTemp.createTempSync('haley_bridge4');
      addTearDown(() => dir.deleteSync(recursive: true));
      final player = FakePlayer();
      final studio = HaleyMediaStudio(engine: FakeEngine(dir), player: player, clock: () => DateTime(2026, 12, 29, 11));
      HaleyStudioBridge.serve(studio, player);
      addTearDown(HaleyStudioBridge.unserveForTest);
      player.playing = true;
      player.current = '${dir.path}/a.m4a';
      expect((await HaleyStudioBridge.ownMedia("what's playing", nothing, card: false))?.spoken, contains("Haley's studio is playing"));
      expect((await HaleyStudioBridge.ownMedia('stop playing', nothing, card: false))?.spoken, 'Paused.');
      expect(player.playing, isFalse);
      expect((await HaleyStudioBridge.ownMedia('resume', nothing, card: false))?.spoken, 'Playing.');
      h.answers.clear();
    });

    test('row 22: unknown never starts with "Nothing is playing"', () async {
      final h = await HaleyBothWays.start(binding, standIn: false);
      screen(h, (_) => {'status': 'NO_ANSWER'});
      expect((await HaleyStudioBridge.ownMedia("what's playing", nothing, card: true))?.spoken,
          "Other apps aren't playing anything. I couldn't check Haley's own player.");
      screen(h, (_) => {'status': 'OK', 'playing': false, 'recording': false});
      expect((await HaleyStudioBridge.ownMedia("what's playing", nothing, card: true))?.spoken, 'Nothing is playing right now.');
      screen(h, (_) => {'status': 'OK', 'playing': false, 'recording': true});
      expect((await HaleyStudioBridge.ownMedia("what's playing", nothing, card: true))?.spoken, 'Nothing is playing. Haley is recording.');
    });
  });
}
