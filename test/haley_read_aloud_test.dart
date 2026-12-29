import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/chart_data.dart';
import 'package:private_agent/services/haley_artifact_store.dart';
import 'package:private_agent/services/haley_document_workspace.dart';
import 'package:private_agent/services/haley_read_aloud.dart';
import 'package:private_agent/services/haley_experience.dart';
import 'package:private_agent/services/haley_skill_book.dart';

import 'support/haley_both_ways.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  final doc = HaleyDocumentWorkspace.instance;
  const channel = MethodChannel('haley/document');
  final hash = 'a' * 64;

  void openedPdf(Future<Object?> Function(MethodCall) answer) {
    final before = (doc.capture, doc.source, doc.text);
    doc.capture = CaptureRef('synthetic-capture', hash);
    doc.source = const ArtifactSource(kind: 'pdf', name: 'Fixture.pdf', page: 1, pages: 3);
    doc.text = 'Only the currently displayed page.';
    binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, answer);
    addTearDown(() {
      binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, null);
      doc.capture = before.$1;
      doc.source = before.$2;
      doc.text = before.$3;
    });
  }
  test('splits into readable parts', () {
    final parts = HaleyReadAloud.split('One. Two! See https://x.y/z three?\n\nFour');
    expect(parts.single, 'One. Two! See a link three? Four');
    final long = HaleyReadAloud.split(List.filled(60, 'This is a sentence.').join(' '));
    expect(long.length, greaterThan(2));
    expect(long.every((p) => p.length <= 400), isTrue);
  });

  test('reads, pauses, keeps reading, stops; controls only while reading', () async {
    final spoken = <String>[];
    var now = DateTime(2026, 12, 6, 23);
    Completer<void>? gate;
    final r = HaleyReadAloud(
      screenText: () async => List.generate(30, (i) => 'Sentence number $i is here and has some words in it.').join(' '),
      documentText: () async => null,
      clipboardText: () async => 'Copied words.',
      speak: (t) async {
        spoken.add(t);
        gate = Completer<void>();
        await gate!.future;
      },
      stopSpeaking: () async => gate?.complete(),
      waitForQuiet: () async {},
      clock: () => now,
    );
    expect(r.parse('pause'), isNull, reason: 'nothing is being read');
    expect(r.parse('skip'), isNull);
    expect((await r.answer('read this out loud'))!.spoken, startsWith('Reading the screen.'));
    await Future<void>.delayed(Duration.zero);
    expect(spoken.length, 1);
    gate!.complete();
    await Future<void>.delayed(Duration.zero);
    expect(spoken.length, 2);
    expect((await r.answer('pause reading'))!.spoken, startsWith('Paused'));
    expect(r.position, 1, reason: 'the interrupted part is read again');
    expect((await r.answer('keep reading'))!.spoken, 'Going on.');
    await Future<void>.delayed(Duration.zero);
    expect(spoken.last, spoken[1]);
    expect((await r.answer('stop reading'))!.spoken, 'Stopped reading.');
    expect(r.parse('keep reading'), isNull);
    expect((await r.answer('read the document to me'))!.spoken, contains('Open a document first'));
    expect((await r.answer('read my clipboard'))!.spoken, startsWith('Reading your clipboard'));
    await Future<void>.delayed(Duration.zero);
    gate!.complete();
    await Future<void>.delayed(Duration.zero);
    expect(r.reading, isFalse);
    now = now.add(const Duration(minutes: 6));
    expect(r.parse('skip'), isNull, reason: 'later, "skip" is the music again');
    expect(HaleySkillBook.match('read the screen to me')?.id, 'media.read_aloud');
    expect(HaleySkillBook.match('what is on my screen')?.id, 'media.screen_look');
  });

  test('on the phone the book reader answers first and reads what was asked', () async {
    final calls = <String>[];
    final spoken = <String>[];
    final r = HaleyReadAloud(
      screenText: () async => 'Words on the screen. More words.',
      documentText: () async => null,
      clipboardText: () async => null,
      speak: (t) async => spoken.add(t),
      stopSpeaking: () async {},
      waitForQuiet: () async {},
      reader: (method, [args]) async {
        calls.add(method);
        if (method == 'handle') return args == 'continue my book' ? 'Picking up The Hobbit where you left off.' : null;
        if (method == 'readText') return 'Reading the screen.';
        if (method == 'status') return {'active': true};
        if (method == 'books') return [{'title': 'The Hobbit'}];
        return null;
      },
    );
    expect(r.wants('continue my book'), isTrue);
    expect((await r.answer('continue my book'))!.spoken, 'Picking up The Hobbit where you left off.');
    final screen = await r.answer('read this out loud');
    expect(screen!.spoken, startsWith('Reading the screen.'));
    expect(calls, containsAll(['handle', 'readText']));
    expect(spoken, isEmpty, reason: 'the phone reader speaks, not the fallback loop');
    await r.refresh();
    expect(r.wants('go back'), isTrue, reason: 'controls go to the reader while a book is open');
  });

  test('a named missing book stays with the local reader on app and wake', () async {
    final h = await HaleyBothWays.start(binding, standIn: false);
    final lookups = <Object?>[];
    h.answers['haley/reader.status'] = (_) => {'active': false};
    h.answers['haley/reader.books'] = (_) => const [];
    h.answers['haley/reader.handle'] = (words) { lookups.add(words); return null; };
    const words = 'read the book Synthetic Missing Book';
    for (final run in [h.screen, h.card]) {
      await run(words);
      expect(h.spoken, contains('book folder in Documents'));
      expect(h.asked, isEmpty, reason: 'do not pass the private title to a model');
    }
    expect(lookups, [words, words]);
    await h.card(words, unlocked: false);
    expect(h.spoken, contains('Unlock'));
    expect(lookups, [words, words], reason: 'locked requests never search the folder');
    h.answers.remove('haley/reader.status');
    h.answers.remove('haley/reader.books');
    h.answers.remove('haley/reader.handle');
    await HaleyReadAloud.instance.refresh();
    addTearDown(() async {
      h.answers['haley/reader.status'] = (_) => {'active': false};
      await HaleyReadAloud.instance.refresh();
    });
    await h.screen(words);
    expect(h.spoken, contains('offline voice'));
    expect(h.asked, isEmpty, reason: 'missing native reader does not authorize a model');
  });

  test('an explicit current source is not searched for as a saved book', () async {
    final bookLookups = <Object?>[];
    final passedText = <Object?>[];
    final r = HaleyReadAloud(
      screenText: () async => 'Selected screen words right now.',
      documentText: () async => 'Selected PDF words right now.',
      clipboardText: () async => 'Selected clipboard words right now.',
      waitForQuiet: () async {},
      stopSpeaking: () async {},
      reader: (method, [args]) async {
        if (method == 'handle') {
          bookLookups.add(args);
          return 'Reading an unrelated saved book.';
        }
        if (method == 'readText') {
          passedText.add((args as Map)['text']);
          return 'Reading selected material.';
        }
        return null;
      },
    );
    expect((await r.answer('read this screen to me'))?.spoken, startsWith('Reading selected'));
    expect((await r.answer('read my PDF aloud'))?.spoken, startsWith('Reading selected'));
    expect((await r.answer('read my clipboard'))?.spoken, startsWith('Reading selected'));
    expect(passedText, [
      'Selected screen words right now.', 'Selected PDF words right now.', 'Selected clipboard words right now.',
    ]);
    expect(bookLookups, isEmpty);
    expect((await r.answer('read The Hobbit to me'))?.spoken, 'Reading an unrelated saved book.');
    expect((await r.answer('read my book'))?.spoken, 'Reading an unrelated saved book.');
    expect(bookLookups, ['read The Hobbit to me', 'read my book']);
  });

  test('read this open PDF uses the actual selected document pages, not the cached current page', () async {
    final requests = <Object?>[];
    final handed = <Object?>[];
    openedPdf((c) async {
      expect(c.method, 'readForNarration');
      requests.add(c.arguments);
      return {'status': 'OK', 'captureId': 'synthetic-capture', 'sha256': hash,
        'first': 1, 'last': 3, 'total': 3, 'text': 'First page.\nSecond page.\nThird page.'};
    });
    final r = HaleyReadAloud(reader: (method, [args]) async {
      if (method == 'beginTextRead') return 73;
      if (method == 'readText') {
        handed.add(args);
        return 'Reading the verified PDF.';
      }
      return null;
    });
    expect((await r.answer('read this document aloud'))?.spoken, startsWith('Reading'));
    expect(requests, [{'captureId': 'synthetic-capture', 'sha256': hash, 'request': 73, 'first': 1, 'last': 3}]);
    expect(handed, [containsPair('text', 'First page.\nSecond page.\nThird page.')]);
    expect(doc.source?.page, 1, reason: 'reading must not change the page the owner was viewing');
    expect(doc.text, 'Only the currently displayed page.');
  });

  test('an explicit PDF page range labels the actual prefix and offers the remaining pages', () async {
    openedPdf((c) async {
      expect(c.arguments, containsPair('first', 2));
      expect(c.arguments, containsPair('last', 3));
      return {'status': 'OK', 'captureId': 'synthetic-capture', 'sha256': hash,
        'first': 2, 'last': 2, 'total': 3, 'text': 'Second page.'};
    });
    final r = HaleyReadAloud(reader: (method, [args]) async {
      if (method == 'beginTextRead') return 73;
      if (method == 'readText') {
        expect(args, containsPair('title', 'page 2 of the selected PDF'));
        return 'Reading page 2 of the selected PDF.';
      }
      return null;
    });
    expect((await r.answer('read pages 2 through 3 aloud'))?.spoken,
      allOf(contains('page 2'), contains('read page 3 aloud')));
  });

  test('stopping or replacing the exact PDF prevents a late narration handoff', () async {
    for (final stop in [true, false]) {
      final waiting = Completer<void>();
      final release = Completer<Map<String, Object?>>();
      final handed = <Object?>[];
      openedPdf((_) {
        waiting.complete();
        return release.future;
      });
      final r = HaleyReadAloud(reader: (method, [args]) async {
        if (method == 'beginTextRead') return 73;
        if (method == 'cancelTextRead') return true;
        if (method == 'readText') handed.add(args);
        return null;
      });
      final pending = r.answer('read this document aloud');
      await waiting.future.timeout(const Duration(seconds: 3));
      if (stop) {
        expect((await r.answer('stop reading'))?.spoken, contains('Stopped'));
      } else {
        doc.capture = CaptureRef('different-open-document', 'b' * 64);
      }
      release.complete({'status': 'OK', 'captureId': 'synthetic-capture', 'sha256': hash,
        'first': 1, 'last': 3, 'total': 3, 'text': 'Old document words.'});
      await pending;
      expect(handed, isEmpty);
    }
  });

  test('explicit pause or stop reaches native reader even before status refresh', () async {
    final handled = <Object?>[];
    var reading = true;
    final r = HaleyReadAloud(reader: (method, [args]) async {
      if (method != 'handle') return null;
      handled.add(args);
      if (args == 'pause reading' && reading) return 'Paused.';
      if (args == 'stop reading' && reading) {
        reading = false;
        return 'Stopped.';
      }
      return null;
    });
    expect(r.wants('pause reading'), isTrue);
    expect(r.wants('stop reading'), isTrue);
    expect(r.wants('pause music'), isFalse);
    expect((await r.answer('pause reading'))?.spoken, 'Paused.');
    expect((await r.answer('stop reading'))?.spoken, 'Stopped.');
    expect((await r.answer('stop reading'))?.spoken, contains('not reading'));
    expect(handled, ['pause reading', 'stop reading', 'stop reading']);
  });
  test('an active lock prevents collecting screen and book data', () async {
    var reads = 0;
    final r = HaleyReadAloud(
      screenText: () async { reads++; return 'Private screen text.'; },
      reader: (_, [args]) async { reads++; return 'Private title.'; },
    );
    await runZoned(() async {
      expect((await r.answer('read the screen to me'))?.spoken, contains('Unlock'));
      expect((await r.answer('list my books'))?.spoken, contains('Unlock'));
    }, zoneValues: {HaleyExperience.lockedZoneKey: true});
    expect(reads, 0);
  });

  test('the ordinary whole-page request uses its offline native reader, not a browser fetch or book', () async {
    final calls = <(String, Object?)>[];
    final r = HaleyReadAloud(
      screenText: () async => throw StateError('native scroll did not need the generic screen reader'),
      page: (_) async => throw StateError('reading a page offline must not call the web route'),
      reader: (method, [args]) async {
        calls.add((method, args));
        return switch (method) {
          'beginTextRead' => 123,
          'readScreenPage' => {'status': 'started', 'reply': 'Reading the readable text on the page from here.'},
          _ => null,
        };
      },
    );
    expect((await r.answer('read this entire article aloud'))?.spoken, startsWith('Reading the readable text'));
    expect(calls, contains(('readScreenPage', 123)));
    expect(calls.any((e) => ['handle', 'readText'].contains(e.$1)), isFalse);
  });

  test('an explicit web page request has a native continuous read with Online off', () async {
    final r = HaleyReadAloud(
      screenText: () async => throw StateError('the native page should not collect a second screen'),
      page: (_) async => throw StateError('nothing should enter the public web reader'),
      reader: (method, [args]) async => switch (method) {
        'beginTextRead' => 357,
        'readScreenPage' => {'status': 'started', 'reply': 'Reading the readable text on the page from here.'},
        _ => null,
      },
    );
    expect((await r.answer('read this whole web page aloud'))?.spoken,
      startsWith('Reading the readable text on the page from here.'));
  });

  test('the page reader cannot silently restart on a new or private page', () async {
    for (final status in ['changed', 'secure', 'stopped']) {
      final r = HaleyReadAloud(
        screenText: () async => throw StateError('failure must not read a different screen'),
        page: (_) async => throw StateError('failure must not fetch a page'),
        reader: (method, [args]) async => switch (method) {
          'beginTextRead' => 7,
          'readScreenPage' => {'status': status},
          'releaseTextRead' => null,
          _ => throw StateError('Unexpected reader method $method'),
        },
      );
      expect((await r.answer('read this page aloud'))?.spoken, isNot(startsWith('Reading')));
    }
  });

  test('on an unsupported screen, a page request reads only the part on the screen, offline', () async {
    final handed = <Object?>[];
    final r = HaleyReadAloud(
      screenText: () async => 'A visible paragraph.',
      page: (_) async => throw StateError('no network fallback'),
      reader: (method, [args]) async => switch (method) {
        'beginTextRead' => 17,
        'readScreenPage' => {'status': 'unavailable'},
        'readText' => (handed..add(args)).isNotEmpty ? 'Reading the part of the page on the screen.' : null,
        _ => null,
      },
    );
    expect((await r.answer('read this page aloud'))?.spoken, startsWith('Reading the part of the page on the screen.'));
    expect(handed.single, {'text': 'A visible paragraph.', 'title': 'the part of the page on the screen', 'request': 17});
  });

  test('stop cancels a still-loading page before any narration starts', () async {
    final collecting = Completer<void>();
    final late = Completer<({bool browser, String host, String text})>();
    final read = <Object?>[];
    final r = HaleyReadAloud(
      screenText: () async => 'Visible words.',
      online: () => true,
      page: (_) {
        collecting.complete();
        return late.future;
      },
      reader: (method, [args]) async {
        if (method == 'readText') {
          read.add((args as Map)['text']);
          return 'Reading.';
        }
        return null;
      },
    );
    final pending = r.answer('read this web page aloud');
    await collecting.future;
    await r.answer('stop reading');
    late.complete((browser: true, host: 'example.test', text: 'Words from the stopped request.'));
    await pending;
    expect(read, isEmpty);
  });

  test('the older source cannot replace a newer explicit reading selection', () async {
    final collecting = Completer<void>();
    final late = Completer<String?>();
    final read = <Object?>[];
    final r = HaleyReadAloud(
      documentText: () {
        collecting.complete();
        return late.future;
      },
      clipboardText: () async => 'Newly selected text.',
      reader: (method, [args]) async {
        if (method == 'readText') {
          read.add((args as Map)['text']);
          return 'Reading.';
        }
        return null;
      },
    );
    final pending = r.answer('read this PDF aloud');
    await collecting.future;
    await r.answer('read my clipboard');
    late.complete('Words from the first document.');
    await pending;
    expect(read, ['Newly selected text.']);
  });

  test('the wake reader can cancel text the app reader is still preparing', () async {
    int next = 0;
    int? active;
    var played = 0;
    final collecting = Completer<void>();
    final text = Completer<String?>();
    Future<Object?> bridge(String method, [Object? args]) async {
      switch (method) {
        case 'beginTextRead':
          return active = ++next;
        case 'cancelTextRead':
          final hadRequest = active != null;
          active = null;
          return hadRequest;
        case 'readText':
          if (active == null || (args as Map)['request'] != active) return 'HALEY_TEXT_REQUEST_ENDED';
          active = null;
          played++;
          return 'Reading.';
        case 'releaseTextRead':
          if (args == active) active = null;
          return null;
      }
      return null;
    }

    final app = HaleyReadAloud(reader: bridge, clipboardText: () {
      collecting.complete();
      return text.future;
    }, speak: (_) async => played++);
    final wake = HaleyReadAloud(reader: bridge);
    final pending = app.answer('read my clipboard');
    await collecting.future;
    expect((await wake.answer('stop reading'))?.spoken, contains('Stopped'));
    text.complete('No speech from the cancelled request.');
    expect((await pending)?.spoken, contains('ended'));
    expect(played, 0, reason: 'a denied native ticket cannot use fallback TTS');
  });

  test('a lock while reading the clipboard drops the result before native narration', () async {
    bool locked = false;
    var native = 0;
    final r = HaleyReadAloud(
      clipboardText: () async { locked = true; return 'Private clipboard text.'; },
      reader: (method, [args]) async {
        if (method == 'readText') native++;
        return null;
      },
      stopSpeaking: () async {},
    );
    final reply = await runZoned(() => r.answer('read my clipboard'),
        zoneValues: {HaleyExperience.lockedZoneKey: () => locked});
    expect(reply?.spoken, contains('Unlock'));
    expect(native, 0);
  });

}
