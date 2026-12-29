import 'dart:async';
import 'package:flutter/services.dart';
import 'package:private_agent/services/haley_experience.dart';
import 'package:private_agent/services/haley_headless_turn.dart';
import 'package:private_agent/services/haley_media_control.dart';
import 'package:private_agent/services/haley_intercepts.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_first_slice.dart';
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('play-anything leaves shortcuts alone', () {
    final all = firstSliceAnswerers(withoutScreen: true);
    final takers = all.where((a) => a.wants("play hemlock grove's shortcut")).map((a) => a.answerer.name).toList();
    expect(takers, isNot(contains('media_play_any')));
    expect(all.where((a) => a.wants('play some jazz')).map((a) => a.answerer.name), contains('media_play_any'));
  });

  for (final card in [false, true]) {
    test('named sound, music and Liked Songs use their existing player on ${card ? 'card' : 'screen'}', () async {
      final calls = <MethodCall>[];
      final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      const player = MethodChannel('test/voice-player');
      const generated = MethodChannel('com.local.haley/generated_audio');
      SharedPreferences.setMockInitialValues({});
      HaleyHeadlessTurn.cardUnlocked = true;
      addTearDown(() {
        messenger.setMockMethodCallHandler(player, null);
        messenger.setMockMethodCallHandler(generated, null);
      });
      var hasRain = true;
      var status = 'OK';
      messenger.setMockMethodCallHandler(generated, (call) async {
        calls.add(call);
        if (call.method == 'list') return [
          if (hasRain) {'id': 'rain', 'label': 'Rain on glass', 'createdAt': 2, 'version': 'rain-v1'},
          {'id': 'train', 'label': 'Train at station', 'createdAt': 3},
        ];
        if (call.method == 'play') return true;
        return null;
      });
      messenger.setMockMethodCallHandler(player, (call) async {
        calls.add(call);
        return call.method == 'playFromSearch'
            ? {'status': status, 'package': 'com.spotify.music'}
            : {'status': 'OK', 'sessions': []};
      });
      final routes = firstSliceAnswerers(withoutScreen: card, media: HaleyMediaControl(channel: player, settle: Duration.zero));
      Future<HaleyTurnResult?> speak(String said) async {
        for (final route in routes.where((r) => r.wants(said) &&
            ['output_history', 'media_control', 'media_play_any'].contains(r.answerer.name))) {
          final result = await route.answerer.answer(said);
          if (result != null) return result;
        }
        return null;
      }
      expect((await speak('play rain sounds'))?.spoken, 'Playing Rain on glass.');
      expect(calls.singleWhere((c) => c.method == 'play').arguments, {'id': 'rain', 'version': 'rain-v1'});
      expect(calls.where((c) => c.method == 'playFromSearch'), isEmpty);
      calls.clear();
      hasRain = false;
      await speak('play rain sounds');
      expect(calls.singleWhere((c) => c.method == 'playFromSearch').arguments['query'], 'rain sounds');
      calls.clear();
      await speak('play some jazz');
      expect(calls.singleWhere((c) => c.method == 'playFromSearch').arguments, containsPair('focus', 'genre'));
      expect(calls.singleWhere((c) => c.method == 'playFromSearch').arguments, containsPair('query', 'jazz'));
      calls.clear();
      status = 'UNSUPPORTED';
      expect((await speak('play my liked songs'))?.spoken, contains('did not offer to play Liked Songs'));
      expect(calls.singleWhere((c) => c.method == 'playFromSearch').arguments, containsPair('focus', 'playlist'));
      expect(calls.where((c) => c.method == 'list'), isEmpty);
      calls.clear();
      status = 'OK';
      await speak('play ringtone');
      expect(calls.singleWhere((c) => c.method == 'playFromSearch').arguments['query'], 'ringtone');
      calls.clear();
      final locked = await runZoned(() => speak('play my liked songs'),
          zoneValues: {HaleyExperience.lockedZoneKey: true});
      expect(locked?.spoken, contains('Unlock your phone'));
      expect(calls, isEmpty);
    });
  }
}
