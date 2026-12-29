// The last register rows about listening, sensors, model files and the trash, from the two real ways in.
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_file_actions.dart';
import 'package:private_agent/services/haley_own_settings.dart';
import 'package:private_agent/services/jarvis_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/haley_both_ways.dart';
import 'support/haley_register_phone_fixture.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();

  test('typing, stopping and starting: the panel knows the words and her screen does the same', () async {
    expect(panelPattern('TYPE_INSTEAD').hasMatch('let me type'), isTrue);
    expect(panelPattern('STOP_LISTENING').hasMatch('stop listening'), isTrue);
    expect(panelPattern('START_LISTENING').hasMatch('start listening'), isTrue);
    final h = await HaleyBothWays.start(binding);
    var typed = 0;
    JarvisService.instance.onTypeHere = () => typed++;
    addTearDown(() => JarvisService.instance.onTypeHere = null);
    await h.screen('let me type');
    expect(typed, 1);
    await h.screen('stop listening');
    expect(h.spoken, contains('only listen for my name'));
    expect(h.asked, isEmpty);
    await h.screen('start listening');
    expect(h.spoken, contains('Listening for Haley'));
  });

  test('"let me interrupt you" turns the real switch on, from both', () async {
    final h = await HaleyBothWays.start(binding, standIn: false);
    final set = <Object?>[];
    h.answers['com.local.haley/local_voice.setBargeIn'] = (a) { set.add(a); return true; };
    h.answers['com.local.haley/local_voice.bargeIn'] = (_) => false;
    await h.card('let me interrupt you');
    expect(set, hasLength(1), reason: h.spoken);
    await h.screen('let me interrupt you');
    expect(set, hasLength(2), reason: h.spoken);
    expect('${set.last}', contains('true'));
    expect(HaleyOwnSettings.parse('stop interrupting yourself')?.value, false);
  });

  test('native wake recognizes a courteous local clock request, not another place or topic', () {
    final time = panelPattern('TIME_ASKED');
    final date = panelPattern('DATE_ASKED');
    expect(time.hasMatch('thanks what time is it now'), isTrue);
    expect(date.hasMatch("thank you what's today's date"), isTrue);
    expect(time.hasMatch('thanks what time is it in london'), isFalse);
    expect(date.hasMatch('thanks what day is my appointment'), isFalse);
    expect(time.hasMatch('thank you what about birds'), isFalse);
  });

  test('native wake does not treat a polite continuation as a goodbye', () {
    final close = panelPattern('STOP');
    for (final words in [
      'thanks what about birds',
      'thank you now guess',
      'thanks tell me more',
      'never mind try another',
      "that's all i know",
      'stop the music',
      'cancel my alarm',
    ]) {
      expect(close.hasMatch(words), isFalse, reason: words);
      expect(JarvisService.isStopListening(words), isFalse, reason: words);
    }
    for (final words in [
      'thanks', 'thank you haley', 'thank you very much',
      'thanks for your help', 'goodbye for now', "that's all i needed",
      'stop please', 'no thanks haley', 'never mind',
    ]) {
      expect(close.hasMatch(words), isTrue, reason: words);
    }
  });

  test('explicit farewells are closures on Android, not title mentions or follow-ups', () {
    final close = panelPattern('STOP');
    for (final words in ['goodbye for now', 'good bye for today', 'bye for tonight, Haley']) {
      expect(close.hasMatch(words), isTrue, reason: words);
      expect(JarvisService.isStopListening(words), isTrue, reason: words);
    }
    const mention = 'goodbye for now would be a good title';
    expect(close.hasMatch(mention), isFalse);
    expect(JarvisService.isStopListening(mention), isFalse);
  });

  test('for good means only a file in her trash, named back before it goes', () async {
    SharedPreferences.setMockInitialValues({
      'files.trashed': jsonEncode([{'ticket': 'Documents/Haley/.trash/17-notes.txt', 'origin': 'Documents/notes.txt', 'at': 1}]),
      'files.lastTrash': 'Documents/Haley/.trash/17-notes.txt',
    });
    final ask = FileRequest.parse('permanently delete notes.txt from the trash')!;
    expect(ask.op, 'deleteForever');
    expect(FileRequest.parse('delete notes.txt')!.op, 'trash');
    expect(FileRequest.parse('delete notes.txt forever')!.op, 'deleteForever');
    final actions = HaleyFileActions.instance;
    final found = await actions.resolve(ask);
    expect(found.path, 'Documents/Haley/.trash/17-notes.txt');
    expect(HaleyFileActions.readBack(await actions.prepare(found)), 'Delete notes.txt for good? This cannot be undone.');
    await expectLater(actions.resolve(FileRequest.parse('permanently delete taxes.pdf')!), throwsStateError);
    await expectLater(actions.resolve(FileRequest.parse("permanently delete a file in Haley's trash")!), throwsStateError);
  });
}
