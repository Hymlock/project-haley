import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_translation.dart';
import 'package:shared_preferences/shared_preferences.dart';

// Once the interpreter says stop, no translator starts for that turn.
void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  final bus = binding.defaultBinaryMessenger;
  const models = MethodChannel('haley/models'), translate = MethodChannel('haley/translate');
  late List<MethodCall> calls;
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    calls = [];
  });
  tearDown(() {
    bus.setMockMethodCallHandler(models, null);
    bus.setMockMethodCallHandler(translate, null);
  });

  test('a stop while the model line is still being read starts nothing', () async {
    final line = Completer<Object?>();
    bus.setMockMethodCallHandler(models, (call) async => call.method == 'line' ? line.future : null);
    bus.setMockMethodCallHandler(translate, (call) async {
      calls.add(call);
      return call.method == 'translate' ? {'ok': true, 'result': 'Hola'} : true;
    });
    final turn = HaleyTranslation.translateConversationText('Hello', 'en', 'es');
    await Future<void>.delayed(Duration.zero);
    await HaleyTranslation.stop('interpreter');
    line.complete(['m2m100']);
    expect(await turn, isNull);
    expect(calls.where((c) => c.method == 'translate'), isEmpty);
  });

  test('a stopped native turn is the end, not a reason to try the next model', () async {
    bus.setMockMethodCallHandler(models, (call) async => call.method == 'line' ? ['m2m100', 'gemma'] : null);
    bus.setMockMethodCallHandler(translate, (call) async {
      calls.add(call);
      return call.method == 'translate' ? {'ok': false, 'result': 'Translation stopped.', 'cancelled': true} : true;
    });
    final raw = await HaleyTranslation.run('Hello', 'en', 'es'); // no owner: the native stop alone ends it
    expect(raw['cancelled'], isTrue);
    expect(calls.where((c) => c.method == 'translate'), hasLength(1));
  });

  test('a stop while asking whether the conversation model is loaded starts nothing', () async {
    const chat = MethodChannel('com.local.haley/embedded_chat');
    final resident = Completer<Object?>();
    final chatCalls = <MethodCall>[];
    bus.setMockMethodCallHandler(models, (call) async => call.method == 'line' ? ['gemma'] : null);
    bus.setMockMethodCallHandler(translate, (call) async => true);
    bus.setMockMethodCallHandler(chat, (call) async {
      chatCalls.add(call);
      return call.method == 'resident' ? resident.future : null;
    });
    addTearDown(() => bus.setMockMethodCallHandler(chat, null));
    final turn = HaleyTranslation.translateConversationText('Hello', 'en', 'es');
    for (var i = 0; i < 5 && chatCalls.isEmpty; i++) {
      await Future<void>.delayed(Duration.zero);
    }
    expect(chatCalls.map((c) => c.method), ['resident']);
    await HaleyTranslation.stop('interpreter');
    resident.complete(true);
    expect(await turn, isNull);
    expect(chatCalls.map((c) => c.method), ['resident']); // no answer was asked for
  });
}
