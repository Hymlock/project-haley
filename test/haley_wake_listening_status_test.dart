import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_app_control.dart';
import 'support/haley_both_ways.dart';
import 'support/haley_register_phone_fixture.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();

  test('wake status is a narrow read, not a start command or general chat topic', () {
    expect(HaleyAppControl.match('Are you listening?'), isA<WakeListeningStatus>());
    expect(HaleyAppControl.match('start listening'), isNot(isA<WakeListeningStatus>()));
    expect(HaleyAppControl.match('are you listening to music'), isNull);
  });

  test('only owner wake requests change the manual background pause', () {
    expect(HaleyAppControl.match('Haley, could you pause the microphone please?'),
        isA<SetMic>().having((it) => it.pause, 'pause', true));
    expect(HaleyAppControl.match('resume the wake phrase now'),
        isA<SetMic>().having((it) => it.pause, 'pause', false));
    for (final words in [
      'stop listening',
      'write a note saying pause the microphone',
      'send "resume the microphone" to a teammate',
      'pause the microphone and change my music',
    ]) {
      expect(HaleyAppControl.match(words), isNot(isA<SetMic>()), reason: words);
    }
  });

  test('native background wake pause reaches the protected mic action before conversation stop', () {
    final native = File('android/app/src/main/java/com/local/haley/agent/'
        'HaleyAssistantSessionService.java').readAsStringSync();
    final match = RegExp(
      r'if \(BACKGROUND_WAKE_PAUSE\.matcher\(words\)\.matches\(\)\) \{'
      r'\s*[^}]*HaleyAppControlBridge\.mic\(getContext\(\), true\)',
    ).firstMatch(native);
    final stop = native.indexOf('if (STOP_LISTENING.matcher(words).find() && !stopsVideo && !recordingWords) { stopListening(); return; }');
    expect(match, isNotNull);
    expect(match!.start, lessThan(stop));
    final pause = panelPattern('BACKGROUND_WAKE_PAUSE');
    expect(pause.hasMatch('turn off the wake word'), isTrue);
    expect(pause.hasMatch('stop listening for the wake word'), isTrue);
    expect(pause.hasMatch('pause background listening'), isTrue);
    expect(pause.hasMatch('stop listening'), isFalse);
    expect(pause.hasMatch('turn off the wake word and turn on wi fi'), isFalse);
  });

  test('while the camera films, the card keeps "stop recording" for the video, and does not learn it as a goodbye', () {
    final native = File('android/app/src/main/java/com/local/haley/agent/'
        'HaleyAssistantSessionService.java').readAsStringSync();
    final body = RegExp(r'static boolean stopsVideo\(String words\) \{\s*return HaleyCardCover\.filming && words\.matches\("(.*)"\);').firstMatch(native)!;
    final words = RegExp(body[1]!.replaceAll(r'\\', '\\').replaceFirst('(?i)', ''), caseSensitive: false);
    for (final said in ['stop recording', 'please stop the recording', 'stop recording now']) {
      expect(words.hasMatch(said), isTrue, reason: said);
    }
    for (final said in ['stop recording audio', 'stop recording my voice', 'stop listening', 'stop']) {
      expect(words.hasMatch(said), isFalse, reason: said);
    }
    // Checked before the conversation ends, and in what the follow-up window learns.
    expect(native.indexOf('boolean stopsVideo = stopsVideo(words);'), lessThan(native.indexOf('if (STOP_LISTENING.matcher(words).find() && !stopsVideo && !recordingWords)')));
    expect(native, contains('!BACKGROUND_WAKE_PAUSE.matcher(words).matches() && !stopsVideo(words) &&'));
  });

  test('app and wake use the same pause and do not claim success unless known', () async {
    final h = await HaleyBothWays.start(binding, standIn: false);
    var writes = 0;
    for (final status in ['PAUSED', 'PAUSED_NOW', 'LOCKED']) {
      h.answers['haley/app_control.mic'] = (args) {
        writes++;
        expect(args, {'pause': true});
        return status;
      };
      final expected = switch (status) {
        'PAUSED' => 'background microphone is paused',
        'PAUSED_NOW' => 'could not save',
        _ => 'Unlock',
      };
      await h.screen('turn off the wake word');
      expect(h.spoken, contains(expected));
      await h.card('stop listening for the wake word');
      expect(h.spoken, contains(expected));
    }
    expect(writes, 6);
  });

  test('native start cannot enable wake while locked or claim audio from a start request', () {
    final native = File('android/app/src/main/java/com/local/haley/agent/'
        'HaleyAssistantSessionService.java').readAsStringSync();
    final start = native.split('if (START_LISTENING.matcher(words).matches()) {').last
        .split('// What is open over the cards').first;
    final unlock = start.indexOf('if (!unlocked())');
    final ask = start.indexOf('HaleyBackgroundWakeService.listenAgain(getContext())');
    final checkedPhase = start.indexOf('HaleyBackgroundWakeService.listeningPhase(getContext())');
    expect(unlock, greaterThanOrEqualTo(0));
    expect(ask, greaterThan(unlock));
    expect(checkedPhase, greaterThan(ask));
    expect(start, contains('HaleyWakeListeningProof.startReply('));
    expect(start, isNot(contains("I'll hear my name from anywhere again")));
  });

  test('the Quick Settings wake tap checks unlock again before changing the reviewed state', () {
    final tile = File('android/app/src/main/java/com/local/haley/agent/'
        'HaleyListenTile.java').readAsStringSync();
    final click = tile.split('public void onClick()').last.split('private void applyChoice').first;
    expect(click, contains('final boolean pause = HaleyBackgroundWakeService.listening()'));
    expect(click, contains('unlockAndRun(() -> applyChoice(pause))'));
    expect(click, isNot(contains('HaleyBackgroundWakeService.listenAgain(')));
    final guarded = tile.split('private void applyChoice(boolean pause)').last.split('private void show').first;
    final lock = guarded.indexOf('if (HaleyAppControlBridge.locked(this)) return;');
    expect(lock, greaterThanOrEqualTo(0));
    expect(guarded.indexOf('HaleyBackgroundWakeService.pause('), greaterThan(lock));
    expect(guarded.indexOf('HaleyBackgroundWakeService.listenAgain('), greaterThan(lock));
    expect(guarded, contains('!HaleyBackgroundWakeService.listening()'));
    expect(guarded, contains('!HaleyBackgroundWakeService.paused(this)'));
    final bridge = File('android/app/src/main/java/com/local/haley/agent/'
        'HaleyAppControlBridge.java').readAsStringSync();
    expect(bridge, contains('lock == null || lock.isDeviceLocked() || lock.isKeyguardLocked()'));
  });

  test('a resume request is not reported as receiving audio', () async {
    final h = await HaleyBothWays.start(binding, standIn: false);
    var writes = 0;
    for (final status in ['RESUMING', 'NEEDS_WAKE_SCREEN', 'PAUSE_HELD', 'LOCKED']) {
      h.answers['haley/app_control.mic'] = (args) {
        writes++;
        expect(args, {'pause': false});
        return status;
      };
      await h.screen('resume the wake phrase');
      expect(h.spoken, isNot(contains('I am listening')), reason: status);
      await h.card('resume the wake phrase');
      expect(h.spoken, isNot(contains('I am listening')), reason: status);
    }
    expect(writes, 8);
  });

  test('the app and the wake card read state without changing the microphone', () async {
    final h = await HaleyBothWays.start(binding, standIn: false);
    final expected = {
      'LISTENING': 'listening for the wake phrase',
      'PAUSED': 'is paused',
      'OFF': 'is off',
      'BLOCKED': 'not listening for the wake phrase',
      'WAITING': 'not receiving audio',
      'NOT_RUNNING': 'not running',
      null: 'could not check',
    };
    var reads = 0;
    for (final entry in expected.entries) {
      h.answers['haley/app_control.wakeListening'] = (_) {
        reads++;
        return entry.key;
      };
      await h.screen('Are you listening?');
      expect(h.spoken, contains(entry.value));
      expect(h.trace, isNot(contains('haley/app_control.mic')));
      await h.card('are you listening');
      expect(h.spoken, contains(entry.value));
      expect(h.trace, isNot(contains('haley/app_control.mic')));
    }
    expect(reads, expected.length * 2);
  });
}
