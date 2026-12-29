import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_headless_turn.dart';
import 'package:private_agent/services/haley_job_queue.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Haley closed (or was closed) in the middle of a picture: it is started again once and said,
/// never lost in silence (owner's phone, Dec 12: Android closed her during one).
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory dir;
  var clock = 1000000000;
  HaleyJobQueue engine(String owner) => HaleyJobQueue(dir, owner: owner, now: () => clock);
  const ask = 'make a picture of a red fox';

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    dir = Directory.systemTemp.createTempSync('haley-cut-');
    clock = 1000000000;
  });
  tearDown(() {
    try {
      dir.deleteSync(recursive: true);
    } on FileSystemException {
      // Left for the OS.
    }
  });

  /// A job of an engine that was running it and is gone.
  Future<void> cutOff(String id, {bool again = false, bool stopped = false, bool here = true}) async {
    final gone = engine('gone-$id');
    await gone.submit(id: id, kind: 'picture', title: 'picture', request: ask, again: again, here: here);
    await gone.claim(id);
    if (stopped) await gone.cancel(id);
    clock += 60000; // its lease is long over
  }

  test('closed in the middle of an answer: she says so, once', () async {
    var left = true;
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    const chat = MethodChannel('com.local.haley/embedded_chat');
    messenger.setMockMethodCallHandler(chat, (call) async {
      if (call.method != 'cutOff') return null;
      final was = left;
      left = false;
      return was;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(chat, null));
    final news = <String>[];
    final turn = HaleyHeadlessTurn(announce: (n) => news.add('${n['spoken']}'));
    await turn.resumeCutOff();
    await turn.resumeCutOff();
    expect(news, [startsWith('I was closed in the middle of my last answer.')]);
  });

  test('handed out once, to one engine, and the words are not kept after', () async {
    await cutOff('j1');
    final app = engine('app'), card = engine('card');
    expect([for (final j in await app.takeCutOff()) j.request], [ask]);
    expect(await card.takeCutOff(), isEmpty);
    expect(await app.takeCutOff(), isEmpty);
    expect(File('${dir.path}/jobs.json').readAsStringSync(), isNot(contains('red fox')));
  });

  test('one that ended, was cancelled, was asked to stop, or is old is not started again', () async {
    final app = engine('app');
    for (final id in ['done', 'cancelled']) {
      await app.submit(id: id, kind: 'picture', title: 'picture', request: ask);
    }
    await app.claim('done');
    await app.finish('done', JobState.done);
    await app.cancel('cancelled');
    expect(await app.takeCutOff(), isEmpty);
    expect(File('${dir.path}/jobs.json').readAsStringSync(), isNot(contains('red fox')));
    await cutOff('stopped', stopped: true);
    expect(await app.takeCutOff(), isEmpty);
    await cutOff('old');
    clock += const Duration(hours: 2).inMilliseconds;
    expect(await app.takeCutOff(), isEmpty);
  });

  test('one still being made by the other engine is left alone', () async {
    final card = engine('card');
    await card.submit(id: 'live', kind: 'picture', title: 'picture', request: ask);
    await card.claim('live');
    expect(await engine('app').takeCutOff(), isEmpty);
    expect((await card.view()).single.request, ask);
  });

  test('started again and said; a second time it is only told', () async {
    final q = engine('app');
    final news = <String>[], asked = <Object?>[], tracked = <String>[];
    final turn = HaleyHeadlessTurn(
      jobs: () async => q,
      announce: (n) => news.add('${n['spoken']}'),
      images: (m, [a]) async {
        if (m == 'available') return true;
        if (m != 'generate') return null;
        asked.add(a);
        return {'id': 'p1', 'version': 'v1'};
      },
    );
    await cutOff('j1');
    await turn.resumeCutOff(track: (request, job) => tracked.add(request));
    await turn.job;
    expect(news, ['I was closed while making your picture, so I started it again.', startsWith('Your picture is ready')]);
    expect(asked, hasLength(1));
    expect(tracked, [ask]);

    news.clear();
    await cutOff('j2', again: true);
    await turn.resumeCutOff(track: (request, job) => tracked.add(request));
    expect(news.single, contains('stopped trying'));
    expect(asked, hasLength(1));
  });

  test('one that may have reached a connected service is told, never sent again', () async {
    final q = engine('app');
    final news = <String>[];
    final turn = HaleyHeadlessTurn(
      jobs: () async => q,
      announce: (n) => news.add('${n['spoken']}'),
      images: (m, [a]) async => throw StateError('sent again'),
    );
    await cutOff('j1', here: false);
    await turn.resumeCutOff(track: (_, __) => throw StateError('started again'));
    expect(news.single, contains('did not send it again'));
    expect(await q.takeCutOff(), isEmpty);
  });

  test('one that never started, and one this phone said it was making, are safe', () async {
    final gone = engine('gone'), app = engine('app');
    await gone.submit(id: 'a', kind: 'picture', title: 'picture', request: ask);
    await gone.claim('a');
    await gone.madeHere('a');
    await gone.submit(id: 'b', kind: 'picture', title: 'picture', request: ask);
    await gone.submit(id: 'c', kind: 'picture', title: 'picture', request: ask);
    clock += 60000;
    expect([for (final j in await app.takeCutOff()) j.onlyHere], [true, true, true]);
  });
}
