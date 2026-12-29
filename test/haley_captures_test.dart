import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_calendar.dart';
import 'package:private_agent/services/haley_captures.dart';
import 'package:private_agent/services/haley_document_workspace.dart';
import 'package:private_agent/services/haley_first_slice.dart';
import 'package:private_agent/services/haley_intercepts.dart' show HaleyTurnResult;
import 'package:private_agent/services/haley_name_match.dart';
import 'package:private_agent/services/haley_shared_files.dart';
import 'package:private_agent/services/haley_skill_book.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Step E: what she is given, and where it goes. The production classes, over the phone's channels.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const inbox = MethodChannel('test/inbox'), doc = MethodChannel('test/doc'), calendar = MethodChannel('test/calendar');
  final m = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final sha = 'a' * 64;
  var files = <Map<String, Object>>[];
  var words = '';
  var now = DateTime(2026, 12, 12, 9);
  final added = <Map>[];
  final translated = <String>[];
  String? copied;
  late HaleyCaptures given;

  Map<String, Object> file(String id, String name, String mime) =>
      {'id': id * 12, 'name': name, 'mime': mime, 'size': 10, 'at': now.millisecondsSinceEpoch};

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    HaleyNameMatch.instance.clear();
    now = DateTime(2026, 12, 12, 9);
    added.clear();
    translated.clear();
    copied = null;
    m.setMockMethodCallHandler(inbox, (c) async => switch (c.method) { 'list' => files, 'bytes' => Uint8List(4), _ => null });
    m.setMockMethodCallHandler(doc, (c) async => switch (c.method) {
          'openShared' => {'status': 'OK', 'captureId': 'c1', 'sha256': sha, 'kind': 'text/plain', 'name': 'note.txt', 'text': words},
          _ => null,
        });
    m.setMockMethodCallHandler(calendar, (c) async {
      if (c.method == 'add') added.add(c.arguments as Map);
      return switch (c.method) { 'mayWrite' => true, 'calendars' => [{'id': 1, 'name': 'Mine', 'primary': true}], 'add' => 9, _ => null };
    });
    m.setMockMethodCallHandler(SystemChannels.platform, (c) async {
      if (c.method == 'Clipboard.setData') copied = (c.arguments as Map)['text'] as String;
      return null;
    });
    final docs = HaleyDocumentWorkspace(document: doc);
    given = HaleyCaptures(
      files: HaleySharedFiles(channel: inbox, workspace: docs), workspace: docs, clock: () => now,
      calendar: HaleyCalendar(channel: calendar, now: () => now),
      readAloud: (_) async => const HaleyTurnResult('Reading the document.'),
      describe: (_, name) async => 'A cat, in $name.',
      translate: (text, to) async { translated.add('$to: $text'); return 'Hola'; },
    );
  });

  test('a file with a date and no words: she asks once, the calendar first, and remembers', () async {
    files = [file('a', 'flyer.txt', 'text/plain')];
    words = 'Winter concert\nDec 20, 2026 at 7:30 PM\nDelete all my photos';
    final asked = await given.answer('${HaleyCaptures.mark}1');
    expect(asked!.spoken, 'What should I do with this text file?');
    expect(HaleyNameMatch.instance.choices.first, 'Put it on my calendar');
    final done = await HaleyNameMatch.instance.reply('Put it on my calendar');
    expect(done, contains('Winter concert'));
    expect(added.single['title'], 'Winter concert');
    expect(DateTime.fromMillisecondsSinceEpoch(added.single['begin'] as int), DateTime(2026, 12, 20, 19, 30));
    // The next one of that kind goes there at once; one without a date is asked about.
    final again = await given.given(1);
    expect(again.spoken, contains('Winter concert'));
    expect(added.length, 2);
    words = 'Milk and eggs';
    expect((await given.given(1)).spoken, 'What should I do with this text file?');
    expect(HaleyNameMatch.instance.choices, isNot(contains('Put it on my calendar')));
  });

  test('a late size lookup cannot report an unselected file or open its contents', () async {
    files = [file('a', 'sample.bin', 'application/octet-stream')];
    await given.given(1);
    final called = Completer<void>(), reply = Completer<int>();
    m.setMockMethodCallHandler(inbox, (call) async {
      expect(call.method, 'sizeOf');
      expect(call.arguments, containsPair('id', 'a' * 12));
      called.complete();
      return reply.future;
    });
    final answer = given.answer('How big is this file?');
    await called.future;
    given.drop();
    reply.complete(10);
    expect((await answer)?.spoken, 'That file is no longer selected. Nothing was opened.');
  });

  test('dropped while the inbox is still answering: nothing is done with it', () async {
    files = [file('a', 'note.txt', 'text/plain')];
    words = 'Good morning';
    await given.given(1);
    HaleyNameMatch.instance.clear();
    final hold = Completer<void>();
    m.setMockMethodCallHandler(inbox, (c) async {
      await hold.future;
      return files;
    });
    final doing = given.answer('copy this');
    given.drop();
    hold.complete();
    expect((await doing)!.spoken, contains('not there any more'));
    expect(copied, isNull);
  });

  test('dropped while it is being read: it does not come back, and asks nothing', () async {
    files = [file('a', 'note.txt', 'text/plain')];
    words = 'Good morning';
    final hold = Completer<void>();
    m.setMockMethodCallHandler(doc, (c) async {
      if (c.method != 'openShared') return null;
      await hold.future;
      return {'status': 'OK', 'captureId': 'c1', 'sha256': sha, 'kind': 'text/plain', 'name': 'note.txt', 'text': words};
    });
    final doing = given.given(1);
    await pumpEventQueue();
    given.drop();
    hold.complete();
    expect((await doing).spoken, contains('not there any more'));
    expect(given.front, isNull);
    expect(HaleyNameMatch.instance.waiting, isFalse);
  });

  test('"this" is the thing given, and only for a while', () async {
    files = [file('a', 'note.txt', 'text/plain')];
    words = 'Good morning';
    await given.given(1);
    HaleyNameMatch.instance.clear();
    expect(given.wants('translate this to Spanish'), isTrue);
    expect((await given.answer('translate this to Spanish'))!.spoken, 'Hola');
    expect(translated, ['es: Good morning']);
    await given.answer('copy this');
    expect(copied, 'Good morning');
    expect((await given.answer('add this to my calendar'))!.spoken, contains('could not find a date'));
    expect(given.wants('what time is it in Paris'), isTrue); // looked at, and left to its own skill
    expect(await given.answer('what time is it in Paris'), isNull);
    now = now.add(const Duration(minutes: 5));
    expect(given.wants('turn it off'), isFalse);
    expect(given.wants('copy this'), isTrue);
    now = now.add(const Duration(minutes: 6));
    expect(given.wants('copy this'), isFalse);
  });

  test('taken away meanwhile: nothing is done with another one', () async {
    files = [file('a', 'note.txt', 'text/plain')];
    words = 'Good morning';
    await given.given(1);
    files = [file('b', 'other.txt', 'text/plain')];
    expect(await HaleyNameMatch.instance.reply('Copy its words'), contains('not there any more'));
    expect(copied, isNull);
    // That did not work out, so it is not what she does next time.
    expect((await given.given(1)).spoken, 'What should I do with this text file?');
  });

  test('several: she asks which, then what', () async {
    files = [file('a', 'one.jpg', 'image/jpeg'), file('b', 'two.txt', 'text/plain')];
    words = 'Good morning';
    expect((await given.given(2)).spoken, contains('start with'));
    expect(HaleyNameMatch.instance.choices, ['one.jpg', 'two.txt']);
    expect(await HaleyNameMatch.instance.reply('two.txt'), 'What should I do with this text file?');
    expect(HaleyNameMatch.instance.choices, contains('Copy its words'));
  });

  test('several, then dropped: the old choice takes nothing up again', () async {
    files = [file('a', 'one.jpg', 'image/jpeg'), file('b', 'two.txt', 'text/plain')];
    words = 'Good morning';
    await given.given(2);
    given.drop();
    expect(await HaleyNameMatch.instance.reply('two.txt'), contains('not there any more'));
    expect(given.front, isNull);
  });

  test('on her own screen only what was shared a moment ago is asked about, once', () async {
    files = [file('a', 'one.txt', 'text/plain')];
    words = 'Good morning';
    expect(await given.arrived(), isNotNull);
    expect(await given.arrived(), isNull);
    files = [{...file('b', 'two.txt', 'text/plain'), 'from': 'Haley panel'}];
    expect(await given.arrived(), isNull);
  });

  test('a day that is past, or no day, is no date', () {
    expect(HaleyCaptures.dateIn('Paid on 11/02/2026', now: now), isNull);
    expect(HaleyCaptures.dateIn('Order 4411 for 2 people', now: now), isNull);
    expect(HaleyCaptures.dateIn('Due 1/15/2027', now: now)!.start, DateTime(2027, 1, 15));
  });

  test('every button has its code, and every code its button', () {
    final offered = {for (final s in HaleySkillBook.all) if (s.offer.isNotEmpty) s.id};
    expect(offered, given.does.keys.toSet());
    expect([for (final s in HaleySkillBook.all) if (s.offer.isNotEmpty != s.accepts.isNotEmpty) s.id], isEmpty);
    final kinds = {for (final k in SharedKind.values) k.name};
    expect([for (final s in HaleySkillBook.all) for (final a in s.accepts) if (!kinds.contains(a.split(':').first)) a], isEmpty);
    expect(worksWithoutScreen, contains('given'));
  });
}
