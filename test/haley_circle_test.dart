import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_circle.dart';
import 'package:private_agent/services/haley_knowledge.dart';
import 'package:private_agent/services/haley_questions.dart';
import 'package:private_agent/services/haley_live_camera.dart';
import 'package:private_agent/services/haley_screenshot.dart';

import 'support/haley_both_ways.dart';

final class _Screen implements LiveCameraEngine {
  bool circled = false;
  String words = 'Hola, buenos dias para todos los que vienen con una sonrisa';
  final did = <String>[];
  Future<Map<String, Object?>> Function()? readGate, frameGate, openGate;
  @override
  Future<Map<String, Object?>> call(String method, [Map<String, Object?> args = const {}]) async {
    did.add(method);
    if (method == 'open' && openGate != null) return openGate!();
    if (method == 'readText' && readGate != null) return readGate!();
    if (method == 'frame' && frameGate != null) return frameGate!();
    return switch (method) {
      'held' => {'ok': circled, 'status': circled ? 'OK' : 'NO'},
      'frame' => {'ok': true, 'status': 'OK', 'image': Uint8List(9)},
      'readText' || 'copy' => {'ok': true, 'status': 'OK', 'text': words},
      _ => {'ok': true, 'status': 'OK'},
    };
  }
}

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  late _Screen screen;
  late List<String> said, searched, saved, lookedUpLocally;
  late List<KnowledgeHit> localHits;
  var online = false;
  HaleyCircle circle() => HaleyCircle(
        engine: screen = _Screen(),
        vision: (_, q) async => q.startsWith('Name') ? 'Red panda.' : 'A red panda on a branch.',
        translate: (t, from, to) async => '$from>$to ${t.length}',
        shots: HaleyScreenshot(keep: (b, l) async { saved.add(l); return true; }),
        web: (q) async { searched.add(q); return 'Found $q'; },
        local: (q) async { lookedUpLocally.add(q); return localHits; },
        online: () => online,
        say: (s) => said.add(s),
      );
  setUp(() {
    said = [];
    searched = [];
    saved = [];
    lookedUpLocally = [];
    localHits = [];
    online = false;
  });
  tearDown(HaleyQuestions.instance.clear);

  test('one thing on the screen is circled, the whole screen and other requests are not', () {
    final c = circle();
    for (final t in ['what is this','search this','circle to search', "what's this on my screen?", 'What is that thing on my screen', 'translate this part of my screen', 'let me circle something',
        'what am I circling', 'look this up on my screen', 'Haley, read this on my screen', 'take a screenshot and let me circle something']) {
      expect(c.wants(t), isTrue, reason: t);
    }
    for (final t in ["what's on my screen", 'read my screen', 'translate this', 'close', 'copy that', 'take a screenshot', 'what can I do on this screen',
        'look up the weather', 'search for red pandas', 'stop']) {
      expect(c.wants(t), isFalse, reason: t);
    }
  });

  test('asked with words first, the part circled next gets that; after it, more can be asked', () async {
    final c = circle();
    expect(await c.answer('translate this part of my screen'), 'Circle or tap what you mean, and I will translate it.');
    screen.circled = true;
    expect(await c.tapped('asked'), startsWith('From Spanish: es>en'));
    expect(said, hasLength(1));
    expect(await c.tapped('asked'), 'A red panda on a branch.', reason: 'circled again without words');
    expect(await c.answer('copy it'), 'Copied the words.');
    expect(await c.answer('save it'), 'Saved it in your Haley pictures.');
    expect(saved, ['Part of my screen']);
    expect(c.wants('what time is it'), isFalse);
    expect(await c.answer('close'), 'Closed.');
    expect(c.wants('copy it'), isFalse);
  });

  test('looks up local evidence first even with Online enabled', () async {
    final c = circle();
    online = true;
    await c.answer('circle to search');
    screen..circled = true..words = 'copper nimbus invoice';
    localHits = const [
      KnowledgeHit('Legacy private turn', 'Past conversations', 'conversation', 'copper nimbus invoice', null),
      KnowledgeHit('Unrelated invoice', 'Haley inbox', 'document', 'only the word copper', null),
      KnowledgeHit('Copper Nimbus invoice', 'Haley notes', 'note', 'Synthetic invoice details', null),
    ];
    final reply = await c.tapped('lookup');
    expect(lookedUpLocally, ['copper nimbus invoice']);
    expect(reply, contains('"Copper Nimbus invoice" in Haley notes'));
    expect(reply, isNot(contains('Legacy private turn')));
    expect(reply, isNot(contains('Unrelated invoice')));
    expect(searched, isEmpty);
  });

  test('explicit web search previews the exact query and respects Online and no', () async {
    final c = circle();
    await c.answer('circle to search');
    screen..circled = true..words = '';
    expect(await c.tapped('lookup'), contains('from the phone alone'));
    expect(searched, isEmpty);
    expect(await c.answer('look this up online'), contains('Online features are off'));
    online = true;
    expect(await c.answer('look this up online'), contains('"Red panda"'));
    expect(searched, isEmpty);
    expect(await c.answer('no'), 'Okay, nothing was sent.');
    expect(searched, isEmpty);
    expect(await c.answer('look this up online'), contains('"Red panda"'));
    expect(await c.answer('yes'), 'Found Red panda');
    expect(searched, ['Red panda']);
    expect(c.wants('yes'), isFalse);
  });

  test('close cancels a circle whose capture has not opened yet', () async {
    final c = circle();
    final entered = Completer<void>();
    final lateOpen = Completer<Map<String, Object?>>();
    screen.openGate = () {
      entered.complete();
      return lateOpen.future;
    };
    final opening = c.answer('circle to search');
    await entered.future;
    expect(c.wants('close circle to search'), isTrue);
    expect(await c.answer('close circle to search'), 'Closed.');
    lateOpen.complete({'status': 'OK', 'ok': true});
    expect(await opening, contains('request ended'));
    expect(c.open, isFalse);
    expect(screen.did, ['open', 'close']);
  });

  test('ordinary look up does not transmit selected screen words merely because Online is on', () async {
    final c = circle();
    online = true;
    await c.answer('circle to search');
    screen..circled = true..words = 'Private fictional invoice line';
    await c.tapped('lookup');
    expect(searched, isEmpty);
  });

  test('closing the circle cancels a web search that is still preparing its selected words', () async {
    final c = circle();
    online = true;
    await c.answer('circle to search');
    screen.circled = true;
    final admitted = Completer<void>();
    final text = Completer<Map<String, Object?>>();
    screen.readGate = () {
      admitted.complete();
      return text.future;
    };
    final pending = c.answer('look this up online');
    await admitted.future.timeout(const Duration(seconds: 2));
    await c.answer('close');
    text.complete({'ok': true, 'text': 'Fictional selected text'});
    await pending;
    expect(searched, isEmpty);
  });

  test('closing the circle cannot dispatch a late share or speak its result', () async {
    final engine = _Screen();
    final admitted = Completer<void>();
    final frame = Completer<Map<String, Object?>>();
    engine.frameGate = () {
      admitted.complete();
      return frame.future;
    };
    var shares = 0;
    final c = HaleyCircle(engine: engine,
      shots: HaleyScreenshot(share: (_, __) async { shares++; return true; }),
      say: said.add);
    await c.answer('circle to search');
    engine.circled = true;
    final pending = c.tapped('share');
    await admitted.future.timeout(const Duration(seconds: 2));
    await c.answer('close');
    frame.complete({'ok': true, 'image': Uint8List(9)});
    await pending;
    expect(shares, 0);
    expect(said, isEmpty);
  });

  test('a newer selection makes an already reviewed web query unusable', () async {
    final c = circle()..follow();
    addTearDown(() => const MethodChannel('haley/circle').setMethodCallHandler(null));
    online = true;
    await c.answer('circle to search');
    screen..circled = true..words = 'First synthetic region';
    expect(await c.answer('look this up online'), contains('First synthetic region'));
    await binding.defaultBinaryMessenger.handlePlatformMessage('haley/circle',
        const StandardMethodCodec().encodeMethodCall(MethodCall('selectionChanged')), (_) {});
    screen.words = 'A later private selection';
    expect(c.wants('yes'), isFalse);
    expect(await c.answer('yes'), isNull);
    expect(searched, isEmpty);
  });

  test('a changed circle invalidates the previous selection before lookup', () async {
    final c = circle()..follow();
    addTearDown(() => const MethodChannel('haley/circle').setMethodCallHandler(null));
    online = true;
    await c.answer('circle to search');
    screen.circled = true;
    final admitted = Completer<void>();
    final text = Completer<Map<String, Object?>>();
    screen.readGate = () {
      admitted.complete();
      return text.future;
    };
    final pending = c.tapped('lookup');
    await admitted.future.timeout(const Duration(seconds: 2));
    await binding.defaultBinaryMessenger.handlePlatformMessage('haley/circle',
        const StandardMethodCodec().encodeMethodCall(MethodCall('selectionChanged')), (_) {});
    text.complete({'ok': true, 'text': 'First synthetic region'});
    expect(await pending, isNull);
    expect(searched, isEmpty);
    expect(said, isEmpty);
  });

  test('selected screen words stay private through the app and wake request paths', () async {
    final h = await HaleyBothWays.start(binding, standIn: false);
    final c = circle()
      ..open = true;
    screen.circled = true;
    screen.words = 'Fictional text from the selected window.';
    haleyCircleForTest = c;
    addTearDown(() => haleyCircleForTest = null);
    await h.screen('read this on my screen');
    expect(h.spoken, contains('Fictional text from the selected window'), reason: h.trace.toString());
    await h.card('read this on my screen');
    expect(h.spoken, contains('Fictional text from the selected window'), reason: h.trace.toString());
    expect(h.result['privateRead'], isTrue);
  });

  test('app and wake use the same local lookup and exact one-use web confirmation', () async {
    final h = await HaleyBothWays.start(binding, standIn: false);
    online = true;
    final c = circle()..open = true;
    screen..circled = true..words = 'Green lattice manual';
    localHits = const [KnowledgeHit('Green lattice manual', 'Test folder', 'document', 'Synthetic snippet.', null)];
    haleyCircleForTest = c;
    addTearDown(() => haleyCircleForTest = null);
    for (final run in [h.screen, h.card]) {
      final count = searched.length;
      await run('look this up');
      expect(h.spoken, contains('"Green lattice manual" in Test folder'), reason: h.trace.toString());
      expect(searched, hasLength(count));
      await run('look this up online');
      expect(h.spoken, contains('Send these words to web search: "Green lattice manual"?'), reason: h.trace.toString());
      expect(searched, hasLength(count));
      await run('yes');
      expect(h.spoken, 'Found Green lattice manual', reason: h.trace.toString());
      expect(searched, hasLength(count + 1));
    }
  });

  test('a long page is translated whole', () async {
    final c = circle();
    await c.answer('circle to search');
    screen..circled = true..words = 'el perro de la casa. ' * 60;
    final out = await c.tapped('translate');
    expect(RegExp('es>en').allMatches(out!).length, 3);
  });
}
