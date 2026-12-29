import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:private_agent/services/haley_files.dart';
import 'package:private_agent/services/haley_continuation.dart';
import 'package:private_agent/services/settings_service.dart';
import 'package:private_agent/services/haley_run.dart';
import 'package:private_agent/services/haley_job_queue.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/haley_both_ways.dart';

final class _RejectOnlineVoice extends PathProviderPlatform {
  int attempts = 0;
  @override
  Future<String?> getTemporaryPath() async {
    attempts++;
    throw StateError('Synthetic online voice blocked before cache or connection.');
  }
}

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  test('yesterday means the previous local date on both file lookup routes', () async {
    final h = await HaleyBothWays.start(binding, standIn: false);
    HaleyJobQueue.sharedForTest = h.queue;
    addTearDown(() => HaleyJobQueue.sharedForTest = null);
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final yesterday = DateTime(now.year, now.month, now.day - 1);
    Map<String, Object?> file(String name, DateTime modified) => {
      'name': name,
      'path': 'Download/$name',
      'directory': false,
      'modified': modified.millisecondsSinceEpoch,
    };
    var searches = 0;
    h.answers['haley/files.search'] = (args) {
      searches++;
      expect((args as Map)['contents'], isNot(true));
      return [
        file('synthetic-on-start.pdf', yesterday),
        file('synthetic-before-start.pdf', yesterday.subtract(const Duration(seconds: 1))),
        file('synthetic-next-day.pdf', today),
      ];
    };
    const words = 'find files from yesterday';
    await h.screen(words);
    expect(h.spoken, contains('synthetic-on-start.pdf'));
    expect(h.spoken, isNot(contains('synthetic-next-day.pdf')));
    expect(h.spoken, isNot(contains('synthetic-before-start.pdf')));
    expect(h.asked, isEmpty);
    await h.card(words, dispatchFromHome: true);
    expect(h.spoken, contains('synthetic-on-start.pdf'));
    expect(h.spoken, isNot(contains('synthetic-next-day.pdf')));
    expect(h.spoken, isNot(contains('synthetic-before-start.pdf')));
    expect(h.result['privateRead'], true);
    expect(h.asked, isEmpty);
    await h.card('find files since yesterday', dispatchFromHome: true);
    expect(h.spoken, contains('synthetic-on-start.pdf'));
    expect(h.spoken, contains('synthetic-next-day.pdf'));
    expect(h.spoken, isNot(contains('synthetic-before-start.pdf')));
    await h.screen('find files from today');
    expect(h.spoken, contains('synthetic-next-day.pdf'));
    expect(h.spoken, isNot(contains('synthetic-on-start.pdf')));
    expect(searches, 4);
  });

  test('dated download questions use the private Downloads metadata route', () async {
    final h = await HaleyBothWays.start(binding, standIn: false);
    HaleyJobQueue.sharedForTest = h.queue;
    addTearDown(() => HaleyJobQueue.sharedForTest = null);
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final yesterday = DateTime(now.year, now.month, now.day - 1);
    final queries = <Object?>[];
    Map<String, Object?> file(String name, DateTime day) => {
      'name': name, 'path': 'Download/$name', 'directory': false,
      'modified': day.millisecondsSinceEpoch,
    };
    h.answers['haley/files.list'] = (args) {
      queries.add(args);
      return [file('today-fixture', today), file('yesterday-fixture.pdf', yesterday), {...file('not-in-downloads.txt', today), 'path': 'Documents/not-in-downloads.txt'}];
    };

    await h.screen('what files did I download today');
    expect(h.spoken, contains('today-fixture'), reason: h.trace.toString());
    expect(h.spoken, isNot(contains('yesterday-fixture.pdf')));
    expect(h.spoken, isNot(contains('not-in-downloads.txt')));
    expect(h.spoken, contains('changed today'));
    expect(h.asked, isEmpty);

    await h.card('which files did I download yesterday', dispatchFromHome: true);
    expect(h.spoken, contains('yesterday-fixture.pdf'), reason: h.trace.toString());
    expect(h.spoken, isNot(contains('today-fixture')));
    expect(h.spoken, contains('changed yesterday'));
    expect(h.result['privateRead'], isTrue);
    expect(h.asked, isEmpty);

    await h.card('what files did I download today', unlocked: false, dispatchFromHome: true);
    expect(h.spoken, contains('Unlock'));
    expect(queries, hasLength(2));
    expect(queries, everyElement(allOf(containsPair('path', 'Download'),
        isNot(containsPair('contents', true)))));
  });
  test('listed gap files.archive asks for a name and lists only that archive locally', () async {
    final h = await HaleyBothWays.start(binding, standIn: false);
    HaleyJobQueue.sharedForTest = h.queue;
    addTearDown(() => HaleyJobQueue.sharedForTest = null);
    var listings = 0;
    const path = 'Download/haley-sample.zip';
    h.answers['haley/files.search'] = (args) {
      expect((args as Map)['path'], 'Download');
      expect(args['query'], 'haley-sample.zip');
      return [{'path': path, 'name': 'haley-sample.zip', 'directory': false}];
    };
    h.answers['haley/files.archive'] = (args) {
      expect((args as Map)['path'], path);
      expect(args['contents'], isNot(true));
      listings++;
      return ['test-notes.txt', 'images/sample.png'];
    };

    for (final onWake in [false, true]) {
      Future<void> say(String words) async {
        if (onWake) {
          await h.card(words, dispatchFromHome: true);
        } else {
          await h.screen(words);
        }
      }
      await say('list the contents of an archive');
      expect(h.spoken, contains('Which archive'));
      expect(h.asked, isEmpty);
      await say('list the contents of haley-sample.zip in Downloads');
      expect(h.spoken, contains('test-notes.txt'));
      expect(h.spoken, contains('images/sample.png'));
      expect(h.trace, isNot(contains('haley/files.unzip')));
      expect(h.asked, isEmpty);
      if (onWake) expect(h.result['privateRead'], true);
      expect(await HaleyOpenTurn.read(), isNull);
    }
    expect(listings, 2);
    await h.card('list the contents of haley-sample.zip in Downloads',
        unlocked: false, dispatchFromHome: true);
    expect(h.spoken, contains('Unlock'));
    expect(listings, 2);
  });

  test('listed gap files.open requests one chooser for the exact file on both routes', () async {
    final h = await HaleyBothWays.start(binding, standIn: false);
    HaleyJobQueue.sharedForTest = h.queue;
    addTearDown(() => HaleyJobQueue.sharedForTest = null);
    var chooserRequests = 0;
    h.answers['haley/files.search'] = (_) => [
      {'path': 'Download/report.pdf', 'name': 'report.pdf', 'directory': false},
      {'path': 'Download/old-report.pdf', 'name': 'old-report.pdf', 'directory': false},
    ];
    h.answers['haley/files.open'] = (args) {
      expect((args as Map)['path'], 'Download/report.pdf');
      chooserRequests++;
      return 'Requested Android chooser';
    };
    h.answers['haley/arrival.mark'] = (_) => 1;
    h.answers['haley/arrival.came'] = (_) => false;
    const words = 'open report.pdf with another app';
    await h.screen(words);
    expect(h.spoken, contains('I handed report.pdf to Android'));
    expect(h.spoken, isNot(startsWith('Opened')));
    expect(h.asked, isEmpty);
    expect(chooserRequests, 1);
    await h.card(words, dispatchFromHome: true);
    expect(h.spoken, contains('I handed report.pdf to Android'));
    expect(h.result['privateRead'], true);
    expect(h.asked, isEmpty);
    expect(chooserRequests, 2);
    expect(await HaleyOpenTurn.read(), isNull);
    await h.card(words, unlocked: false, dispatchFromHome: true);
    expect(h.spoken, contains('Unlock'));
    expect(chooserRequests, 2);
  });

  test('open a file no app on the phone takes: she says so, never "Opened", on both routes', () async {
    final h = await HaleyBothWays.start(binding, standIn: false);
    HaleyJobQueue.sharedForTest = h.queue;
    addTearDown(() => HaleyJobQueue.sharedForTest = null);
    var opens = 0;
    h.answers['haley/files.search'] = (_) => [
      {'path': 'Download/hello.py', 'name': 'hello.py', 'directory': false},
    ];
    h.answers['haley/files.open'] = (_) { opens++; return HaleyFiles.noApp; };
    h.answers['haley/arrival.mark'] = (_) => 1;
    h.answers['haley/arrival.came'] = (_) => true;
    for (final words in ['open hello.py', 'open hello.py with another app']) {
      await h.screen(words);
      expect(h.spoken, isNot(startsWith('Opened')), reason: words);
      expect(h.spoken, contains('No app on this phone can open hello.py'), reason: [words, h.spoken, h.trace].join(' '));
      await h.card(words, dispatchFromHome: true);
      expect(h.spoken, isNot(startsWith('Opened')), reason: words);
      expect(h.spoken, contains('No app on this phone can open hello.py'), reason: [words, h.spoken].join(' '));
    }
    expect(opens, greaterThan(0));
  });

  test('a file several apps take: Android\'s list shows, so she never says "Opened", and asks for it only once', () async {
    final h = await HaleyBothWays.start(binding, standIn: false);
    HaleyJobQueue.sharedForTest = h.queue;
    addTearDown(() => HaleyJobQueue.sharedForTest = null);
    var opens = 0;
    Object? chose;
    h.answers['haley/files.search'] = (_) => [
      {'path': 'Download/hello.py', 'name': 'hello.py', 'directory': false},
    ];
    h.answers['haley/files.open'] = (args) { opens++; chose = (args as Map)['choose']; return HaleyFiles.chooser; };
    h.answers['haley/arrival.mark'] = (_) => 1;
    h.answers['haley/arrival.came'] = (_) => false; // the list is the system's, not an app
    for (final card in [false, true]) {
      opens = 0;
      if (card) { await h.card('open hello.py', dispatchFromHome: true); } else { await h.screen('open hello.py'); }
      expect(h.spoken, isNot(startsWith('Opened')), reason: h.spoken);
      expect(h.spoken, contains("Choose one in Android's list"), reason: [h.spoken, h.trace].join(' '));
      expect(opens, 1, reason: 'one list, never a second');
      expect(chose, isNot(true));
    }
    // The one app (or the default) opened it: "Opened" is true then.
    h.answers['haley/files.open'] = (_) => HaleyFiles.openedInApp;
    h.answers['haley/arrival.came'] = (_) => true;
    await h.screen('open hello.py');
    expect(h.spoken, startsWith('Opened hello.py'));
    // "With another app" always asks Android for its list.
    h.answers['haley/files.open'] = (args) { chose = (args as Map)['choose']; return HaleyFiles.chooser; };
    await h.screen('open hello.py with another app');
    expect(chose, true);
    expect(h.spoken, contains('If more than one app can open it, choose the one you want'));
  });

  test('a direct named file search has a generic job title', () async {
    final h = await HaleyBothWays.start(binding, standIn: false);
    HaleyJobQueue.sharedForTest = h.queue;
    addTearDown(() => HaleyJobQueue.sharedForTest = null);
    const file = 'synthetic-amethyst-archive.pdf';
    var searches = 0;
    h.answers['haley/files.search'] = (args) {
      final fields = args as Map;
      expect(fields['path'], 'Documents');
      expect(fields['query'], file);
      expect(fields['contents'], isNot(true));
      searches++;
      return [{'name': file, 'path': 'Documents/$file', 'directory': false}];
    };
    const words = 'look in my Documents folder for files named $file';
    await h.screen(words);
    expect(h.spoken, contains(file));
    expect(searches, 1, reason: [h.spoken, h.trace].join(' '));
    expect(h.asked, isEmpty);
    expect(await HaleyOpenTurn.read(), isNull);
    final entry = (await h.queue.view()).single;
    expect(entry.title, 'Private file lookup');
    expect(entry.note, isNot(contains(file)));
  });

  for (final wake in [false, true]) {
    test('a compound file lookup omits its folder and leaves the other step alone (wake: $wake)', () async {
      final h = await HaleyBothWays.start(binding, standIn: false);
      final prefs = await SharedPreferences.getInstance();
      var reads = 0;
      const folder = 'SyntheticAmethystFolder';
      const file = 'synthetic-amethyst-archive.pdf';
      h.answers['haley/files.list'] = (_) {
        reads++;
        return [{'name': file, 'path': 'Documents/$folder/$file', 'directory': false}];
      };
      const words = 'brain dump: list my Documents/$folder; what time is it';
      HaleyRuns.instance.resetForTest();
      if (wake) {
        await h.card(words, fresh: false, dispatchFromHome: true);
      } else {
        await h.screen(words, fresh: false);
      }
      final run = HaleyRuns.instance.runs.firstWhere((row) => row.steps.length == 2);
      for (var i = 0; !run.over && i < 100; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      expect(run.steps.map((step) => step.state), [RunState.failed, RunState.done]);
      expect(run.steps.first.note, contains('Ask for file details separately'));
      expect(run.toJson().toString().toLowerCase(), isNot(contains(folder.toLowerCase())));
      expect(run.toJson().toString(), isNot(contains(file)));
      String? saved;
      for (var i = 0; i < 100; i++) {
        await prefs.reload();
        saved = prefs.getString('haley_runs_v1');
        if (saved?.contains('what time is it') == true) break;
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      expect(saved, contains('what time is it'));
      expect(saved?.toLowerCase(), isNot(contains(folder.toLowerCase())));
      expect(saved, isNot(contains(file)));
      expect(reads, 0);
    });
  }

  for (final wake in [false, true]) {
    test('private folder metadata uses only the owner reply (wake: $wake)', () async {
      final h = await HaleyBothWays.start(binding, standIn: false);
      final settings = SettingsService.instance;
      final oldPrivacy = settings.localFirstPrivacyMode;
      final oldVoice = settings.onlineVoiceSelected;
      await settings.setLocalFirstPrivacyMode(false);
      await settings.setOnlineVoiceSelected(true);
      final oldPaths = PathProviderPlatform.instance;
      final blocked = _RejectOnlineVoice();
      PathProviderPlatform.instance = blocked;
      addTearDown(() async {
        PathProviderPlatform.instance = oldPaths;
        await settings.setOnlineVoiceSelected(oldVoice);
        await settings.setLocalFirstPrivacyMode(oldPrivacy);
      });

      var reads = 0;
      var systemVoice = 0;
      const title = 'synthetic-amethyst-archive.pdf';
      h.answers['haley/files.list'] = (args) {
        expect((args as Map)['path'], 'Documents');
        reads++;
        return [
          {'path': 'Documents/$title', 'name': title, 'directory': false},
        ];
      };
      h.answers['flutter_tts.speak'] = (_) { systemVoice++; return 1; };
      Future<void> oldTopic() => HaleyOpenTurn.write(
          request: 'Earlier synthetic question', reply: 'A synthetic reply?',
          by: HaleyOpenTurn.card);
      const words = 'list my Documents folder';
      if (wake) {
        await h.card(words, before: oldTopic, dispatchFromHome: true);
      } else {
        await h.screen(words, before: oldTopic);
      }
      expect(reads, 1, reason: [h.spoken, h.trace].join(' '));
      expect(h.spoken, contains(title));
      expect(h.asked, isEmpty);
      if (wake) {
        expect(h.result['privateRead'], true);
      } else {
        expect(blocked.attempts, 0, reason: 'a file title may not reach optional online voice');
        expect(systemVoice, 0);
        expect(h.spokenLocally, contains(title));
      }
      expect(await HaleyOpenTurn.read(), isNull, reason: 'a private file reply is not a public follow-up');

      if (wake) {
        await h.card(words, unlocked: false, dispatchFromHome: true);
        expect(h.spoken, contains('Unlock'));
        expect(h.spoken, isNot(contains(title)));
        expect(reads, 1);
      }
    });
  }
}
