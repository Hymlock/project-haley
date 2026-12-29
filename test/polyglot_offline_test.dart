import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_screen_only.dart';
import 'package:private_agent/services/polyglot_diplomat_service.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();

  test('the existing interpreter uses the shared local translation bridge', () async {
    const channel = MethodChannel('haley/translate');
    final messenger = binding.defaultBinaryMessenger;
    final calls = <MethodCall>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return {'ok': true, 'result': 'Buenos días'};
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    final service = PolyglotDiplomatService.instance;
    service.isAutoSpeakEnabled = false;
    addTearDown(() {
      service.clearHistory();
      service.isAutoSpeakEnabled = true;
    });
    expect(await service.translate(text: 'Good morning'), 'Buenos días');
    expect(calls.map((c) => c.method), ['packs', 'translate']);
    expect(calls.where((c) => c.method == 'translate').single.arguments, {'text': 'Good morning', 'from': 'en', 'to': 'es', 'owner': 'interpreter'});
    expect(service.history.single.translatedText, 'Buenos días');
  });

  test('failure never plays or returns the original as a translation', () async {
    final spoken = <String>[];
    final service = PolyglotDiplomatService.forTest((_, _, _) async => null, (s, _) async { spoken.add(s); });
    expect(await service.translate(text: 'synthetic'), isEmpty);
    expect(service.translationProblem, contains('Your original text is unchanged'));
    expect(service.history, isEmpty);
    expect(spoken, isEmpty);
  });

  test('a late result after Close cannot become a spoken or saved turn', () async {
    final pending = Completer<String?>();
    final spoken = <String>[];
    final service = PolyglotDiplomatService.forTest((_, _, _) => pending.future, (s, _) async { spoken.add(s); });
    final result = service.translate(text: 'synthetic');
    expect(service.isTranslating, isTrue);
    service.cancelTranslation();
    pending.complete('would have replied');
    expect(await result, isEmpty);
    expect(service.history, isEmpty);
    expect(spoken, isEmpty);
    expect(service.isTranslating, isFalse);
  });

  test('ending interpreter during mic handoff never opens its recorder', () async {
    final service = PolyglotDiplomatService.forTest(
      (_, _, _) async => 'unused',
      (_, _) async {},
    );
    const ear = MethodChannel('haley/interpreter');
    const voice = MethodChannel('com.privateagent/speech');
    final messenger = binding.defaultBinaryMessenger;
    final reachedHandoff = Completer<void>();
    final releaseHandoff = Completer<void>();
    var listenCount = 0;

    messenger.setMockMethodCallHandler(voice, (call) async {
      if (call.method == 'stopListening' && !reachedHandoff.isCompleted) {
        reachedHandoff.complete();
        await releaseHandoff.future;
      }
      return null;
    });
    messenger.setMockMethodCallHandler(ear, (call) async {
      if (call.method == 'listen') {
        listenCount++;
        return {'problem': 'model'};
      }
      return null;
    });
    addTearDown(() {
      messenger.setMockMethodCallHandler(voice, null);
      messenger.setMockMethodCallHandler(ear, null);
      service.dispose();
    });

    final first = service.converse();
    await reachedHandoff.future.timeout(const Duration(seconds: 5));
    await service.endConversation(free: true);
    releaseHandoff.complete();
    await first.timeout(const Duration(seconds: 5));
    expect(listenCount, 0, reason: 'Stop must prevent even opening an old mic.');
    expect(service.history, isEmpty);

    await service.converse().timeout(const Duration(seconds: 5));
    expect(listenCount, 1, reason: 'A deliberate new request still opens the mic.');
  });

  test('a locked native recorder ends interpreting without retrying or speaking', () async {
    final spoken = <String>[];
    final service = PolyglotDiplomatService.forTest(
      (_, _, _) async => 'unused',
      (text, _) async { spoken.add(text); },
    );
    const channel = MethodChannel('haley/interpreter');
    final messenger = binding.defaultBinaryMessenger;
    var listens = 0;
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'listen') {
        listens++;
        return {'problem': listens == 1 ? 'locked' : 'model'};
      }
      return null;
    });
    addTearDown(() {
      messenger.setMockMethodCallHandler(channel, null);
      service.dispose();
    });

    await service.converse().timeout(const Duration(seconds: 5));
    expect(listens, 1);
    expect(service.conversing, isFalse);
    expect(service.translationProblem, contains('phone locked'));
    expect(service.history, isEmpty);
    expect(spoken, isEmpty);
  });

  test('wake card hands off live interpreter but not single translations', () {
    expect(HaleyScreenOnly.find('Start the live interpreter!')?.opens, isTrue);
    expect(HaleyScreenOnly.find('translate good morning to Spanish'), isNull);
    expect(HaleyScreenOnly.find('what is a live interpreter'), isNull);
  });

  test('Stop sends the phone translator a stop for the interpreter only, while a turn is running', () async {
    final binding = TestWidgetsFlutterBinding.ensureInitialized();
    const channel = MethodChannel('haley/translate');
    final messenger = binding.defaultBinaryMessenger;
    final calls = <MethodCall>[];
    final gate = Completer<Object?>();
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      if (call.method == 'translate') return gate.future;
      return true;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    final service = PolyglotDiplomatService.instance;
    service.isAutoSpeakEnabled = false;
    addTearDown(() {
      service.clearHistory();
      service.isAutoSpeakEnabled = true;
    });
    final turn = service.translate(text: 'Good morning');
    await Future<void>.delayed(Duration.zero);
    service.cancelTranslation();
    await Future<void>.delayed(Duration.zero);
    expect(calls.where((c) => c.method == 'cancel').single.arguments, {'owner': 'interpreter'});
    gate.complete({'ok': true, 'result': 'Buenos días'});
    expect(await turn, isEmpty);
    expect(service.history, isEmpty);
    service.cancelTranslation(); // nothing running: no stop is sent
    await Future<void>.delayed(Duration.zero);
    expect(calls.where((c) => c.method == 'cancel'), hasLength(1));
  });
}
