import 'dart:io';
// "Did you mean …?" never sends the owner round in a circle (Motorola, Dec 29: "start recording"
// on the panel was asked about, and "Record audio" said to ask "start recording", which did nothing).
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_headless_turn.dart';
import 'package:private_agent/services/haley_ops.dart';
import 'package:private_agent/services/haley_skill_book.dart';
import 'package:private_agent/services/haley_skill_run.dart';

import 'support/haley_both_ways.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();

  test('every skill: a phrase she suggests on the panel is one the panel takes itself', () async {
    await HaleyBothWays.start(binding, standIn: false);
    final here = HaleyHeadlessTurn.quickForTest();
    final quoted = RegExp(r'ask me like this: "(.+)"\.$');
    var suggested = 0, plain = 0;
    for (final skill in HaleySkillBook.all) {
      final said = notRunHere(skill, here, notOn: OpPlace.screenOnly);
      final m = quoted.firstMatch(said);
      if (m == null) {
        plain++;
        expect(said, anyOf(contains("Haley's screen"), contains("can't do that from here")), reason: skill.id);
        continue;
      }
      suggested++;
      final phrase = m.group(1)!;
      expect(skill.say, contains(phrase), reason: skill.id);
      expect(here.any((a) => a.wants(phrase)), isTrue, reason: '${skill.id}: "$phrase" would come back to the same question');
    }
    expect(suggested + plain, HaleySkillBook.all.length);
    expect(suggested, greaterThan(0));
  });

  test('recording from the panel opens her screen with the words, and says so', () async {
    final h = await HaleyBothWays.start(binding, standIn: false);
    for (final words in ['start recording', 'record audio', 'stop recording', 'stop my recording', 'pause the recording', 'cancel the recording']) {
      await h.card(words, dispatchFromHome: true);
      expect(h.result['launch'], 'haley-app', reason: words);
      final recordingWords = words.contains('recording') && !words.startsWith('start');
      if (!recordingWords) {
        expect(h.spoken, contains("Recording happens on Haley's screen"), reason: [words, h.spoken, h.trace].join(' '));
        expect(h.result['words'], words);
        expect(h.result['lockedSay'], isNull, reason: words);
        continue;
      }
      // Her screen didn't answer the card (none here): her recordings open for the owner to check,
      // never the words again, and she says plainly what she can't tell (table rows 7-10, 15).
      expect(h.spoken, contains("Haley's screen didn't answer"), reason: [words, h.spoken, h.trace].join(' '));
      expect(h.result['words'], 'show my recordings', reason: words);
      expect(h.result['lockedSay'], contains('Unlock your phone'), reason: words);
      expect(h.result['notUpSay'], contains('tap Stop if it is still recording'), reason: words);
    }
    // Picked from "Did you mean …?": the phrase it names is one the panel takes, not a circle.
    final here = HaleyHeadlessTurn.quickForTest();
    final record = HaleySkillBook.all.firstWhere((s) => s.id == 'studio.record');
    final said = notRunHere(record, here, notOn: OpPlace.screenOnly);
    final phrase = RegExp(r'"(.+)"').firstMatch(said)!.group(1)!;
    String? first;
    for (final a in here.where((a) => a.wants(phrase))) {
      first = (await a.answer(phrase))?.spoken;
      if (first != null && first.isNotEmpty) break;
    }
    expect(first, contains("Recording happens on Haley's screen"));
  });

  test('a phone with a Recorder app: "start recording" is her recorder, "open Recorder" opens the app', () async {
    final h = await HaleyBothWays.start(binding, standIn: false);
    final opened = <Object?>[];
    h.answers['haley/voice_apps.apps'] = (_) => [
      {'label': 'Recorder', 'package': 'com.example.recorder'},
      {'label': 'Calculator', 'package': 'com.example.calc'},
    ];
    h.answers['haley/voice_apps.open'] = (a) { opened.add(a); return 'Opened Recorder'; };
    for (final words in ['start recording', 'record audio', 'stop recording']) {
      opened.clear();
      await h.screen(words);
      expect(opened, isEmpty, reason: '$words: ${h.spoken}');
      expect(h.spoken, isNot(contains("don't see an app")), reason: words);
      expect(h.spoken, isNot(contains('Recorder?')), reason: words);
      await h.card(words, dispatchFromHome: true);
      expect(opened, isEmpty, reason: 'card $words: ${h.spoken}');
      expect(h.spoken, words.startsWith('stop') ? contains("Haley's screen didn't answer") : contains("Recording happens on Haley's screen"), reason: words);
    }
    await h.screen('open Recorder');
    expect(opened, ['com.example.recorder']);
  });

  // The panel's own Java check runs before the turn: recording words never end the talk there
  // (Dec 29, final 64-bit: "stop recording" closed the panel and the app kept recording).
  test('the panel sends recording words on to the turn, never to stop listening', () {
    final java = File('android/app/src/main/java/com/local/haley/agent/HaleyAssistantSessionService.java').readAsStringSync();
    String pattern(String name) {
      final at = java.indexOf('static final Pattern $name = Pattern.compile(');
      final end = java.indexOf('Pattern.CASE_INSENSITIVE', at);
      final parts = RegExp(r'"((?:[^"\\]|\\.)*)"').allMatches(java.substring(at, end)).map((m) => m.group(1)!.replaceAll(r'\\', '\\'));
      return parts.join();
    }
    final recording = RegExp(pattern('RECORDING_WORDS'), caseSensitive: false);
    final stopListening = RegExp(pattern('STOP_LISTENING'), caseSensitive: false);
    for (final w in ['stop recording', 'please stop the recording', 'stop my recording', 'end the recording', 'finish recording',
        'pause recording', 'pause the recording', 'resume recording', 'cancel my recording', 'discard the recording']) {
      expect(recording.hasMatch(w), isTrue, reason: w);
    }
    for (final w in ['stop listening', 'pause listening', 'go to sleep', 'stop the microphone']) {
      expect(stopListening.hasMatch(w), isTrue, reason: w);
      expect(recording.hasMatch(w), isFalse, reason: w);
    }
    expect(stopListening.hasMatch('stop recording'), isFalse);
    expect(stopListening.hasMatch('pause recording'), isFalse);
    final heard = java.substring(java.indexOf('boolean recordingWords = RECORDING_WORDS'));
    expect(heard.indexOf('&& !recordingWords) { stopListening(); return; }'), greaterThan(0));
    final launch = java.substring(java.indexOf('if ("haley-app".equals(launch)) {'));
    final branch = launch.substring(0, launch.indexOf('if ("media-trash".equals(launch))'));
    expect(branch, contains('waitForUnlock(afterUnlock, lockedSay != null ? lockedSay'));
    expect(branch, contains('if (notUpSay != null) { setStatus(notUpSay); HaleySay.say(getContext(), notUpSay); }'));
    expect(branch, contains('if (!HaleyFront.ownScreenInFront()) HaleySay.say(app, notUpSay);'));
    final follow = java.substring(java.indexOf('private void followHeard('));
    expect(follow.substring(0, follow.indexOf('learn(')), contains('!RECORDING_WORDS.matcher(words).matches()'));
  });
}

