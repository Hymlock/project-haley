import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/ai_service.dart';
import 'package:private_agent/services/haley_model_manager.dart';
import 'package:private_agent/services/haley_translation.dart';
import 'package:private_agent/services/settings_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('voice phrasings map to M2M100 language codes', () {
    var r = HaleyTranslation.parse('Translate good morning to Spanish')!;
    expect([r.text, r.from, r.to], ['good morning', 'en', 'es']);
    r = HaleyTranslation.parse('how do you say "thank you" in Japanese?')!;
    expect([r.text, r.from, r.to], ['thank you', 'en', 'ja']);
    r = HaleyTranslation.parse('translate bonjour from French into English')!;
    expect([r.text, r.from, r.to], ['bonjour', 'fr', 'en']);
  });

  test('ordinary chat, unknown or same languages are not taken', () {
    for (final t in ['how are you', 'translate this to Klingon', 'translate hello to English', 'what is Spanish food like']) {
      expect(HaleyTranslation.parse(t), isNull, reason: t);
    }
  });

  test('the device result is spoken; failures are explained', () async {
    final ok = HaleyTranslation((t, f, to) async => {'ok': true, 'result': 'Buenos días'});
    expect(await ok.answer('translate good morning to Spanish'), 'Buenos días');
    final missing = HaleyTranslation((t, f, to) async => {'ok': false, 'result': 'The translator files are missing.'});
    expect(await missing.answer('translate good morning to Spanish'), contains('missing'));
    expect(await ok.answer('tell me a joke'), isNull);
  });

  test('the online model translates first; the phone does when it gives nothing', () async {
    SharedPreferences.setMockInitialValues({'haley_online_allowed': true, 'ai_provider': 'ollama'});
    await SettingsService.instance.reloadFlags();
    final bus = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    const models = MethodChannel('haley/models'), phone = MethodChannel('haley/translate');
    bus.setMockMethodCallHandler(models, (c) async => c.method == 'line' && c.arguments == 'translate' ? ['online', 'm2m100'] : null);
    bus.setMockMethodCallHandler(phone, (c) async => {'ok': true, 'result': 'from the phone'});
    addTearDown(() {
      bus.setMockMethodCallHandler(models, null);
      bus.setMockMethodCallHandler(phone, null);
      AiService.instance.onlineForTest = null;
    });
    AiService.instance.onlineForTest = (_) async => 'from online';
    expect(await HaleyTranslation().answer('translate good morning to Spanish'), 'from online');
    AiService.instance.onlineForTest = (_) async => throw const AiException('no network');
    expect(await HaleyTranslation().answer('translate good morning to Spanish'), 'from the phone');
  });

  test("the phone's conversation model translates before the small one, which takes over when it cannot", () async {
    final bus = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    const models = MethodChannel('haley/models'), phone = MethodChannel('haley/translate'), chat = MethodChannel('com.local.haley/embedded_chat');
    Object? answer = '"Buenos días"';
    var tries = 0;
    bus.setMockMethodCallHandler(models, (c) async => c.method == 'line' ? ['gemma', 'nemotron', 'm2m100'] : null);
    bus.setMockMethodCallHandler(phone, (c) async => {'ok': true, 'result': 'Buen mañana'});
    bus.setMockMethodCallHandler(chat, (c) async => c.method == 'chatFull' && ++tries > 0 ? (answer ?? (throw PlatformException(code: 'LOCKED'))) : null);
    addTearDown(() {
      for (final c in [models, phone, chat]) {
        bus.setMockMethodCallHandler(c, null);
      }
    });
    expect(await HaleyTranslation().answer('translate good morning to Spanish'), 'Buenos días');
    answer = null; // locked or busy
    expect(await HaleyTranslation().answer('translate good morning to Spanish'), 'Buen mañana');
    expect(tries, 2, reason: 'the one conversation model is asked once for each request');
    for (final wrong in ['Good morning!', '', 'Das ist ein Test', '日本語']) {
      answer = wrong;
      expect(await HaleyTranslation().answer('translate good morning to Spanish'), 'Buen mañana');
    }
    answer = 'There are several ways to say this in Spanish. ' * 5; // an explanation is not a translation
    expect(await HaleyTranslation().answer('translate good morning to Spanish'), 'Buen mañana');
  });

  test('a full phone still translates online, and says why only when a model on the phone had to load', () async {
    SharedPreferences.setMockInitialValues({'haley_online_allowed': true, 'ai_provider': 'ollama'});
    await SettingsService.instance.reloadFlags();
    final bus = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    const models = MethodChannel('haley/models'), memory = MethodChannel('haley/memory'), phone = MethodChannel('haley/translate');
    var line = ['online'];
    bus.setMockMethodCallHandler(models, (c) async => c.method == 'line' ? line : null);
    bus.setMockMethodCallHandler(memory, (c) async => {'available': 1342 << 20, 'low': false});
    bus.setMockMethodCallHandler(phone, (c) async => {'ok': true, 'result': 'from the phone'});
    addTearDown(() {
      for (final c in [models, memory, phone]) {
        bus.setMockMethodCallHandler(c, null);
      }
      AiService.instance.onlineForTest = null;
    });
    AiService.instance.onlineForTest = (_) async => 'Buenos días';
    expect(await HaleyTranslation().answer('translate good morning to Spanish'), 'Buenos días');
    line = ['gemma'];
    const chat = MethodChannel('com.local.haley/embedded_chat');
    bus.setMockMethodCallHandler(chat, (c) async => c.method == 'resident' ? true : c.method == 'chatFull' ? 'Buen día' : null);
    addTearDown(() => bus.setMockMethodCallHandler(chat, null));
    expect(await HaleyTranslation().answer('translate good morning to Spanish'), 'Buen día', reason: 'it is in memory already');
    line = ['m2m100'];
    expect(await HaleyTranslation().answer('translate good morning to Spanish'), contains('Not enough free memory'));
    expect(HaleyTranslation().translateRaw('good morning', 'en', 'es'), throwsA(isA<ModelBusy>()));
  });
}
