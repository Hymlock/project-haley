import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/settings_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('haley/secrets');
  final sealed = <String, String>{};

  setUp(() {
    sealed.clear();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(channel, (call) async {
      final name = (call.arguments as Map)['name'] as String;
      if (call.method == 'get') return sealed[name];
      if (call.method == 'put') {
        final v = (call.arguments as Map)['value'] as String;
        v.isEmpty ? sealed.remove(name) : sealed[name] = v;
        return true;
      }
      return null;
    });
  });

  test('a plain key from an older build is sealed for its provider and removed from preferences', () async {
    SharedPreferences.setMockInitialValues({'ai_provider': 'openai', 'ai_api_key': 'old-plain-key'});
    final s = SettingsService.instance;
    await s.init();
    await s.refresh();
    expect(s.apiKey, 'old-plain-key');
    expect(sealed, {'model_key_openai': 'old-plain-key'});
    expect((await SharedPreferences.getInstance()).getString('ai_api_key'), isNull);
  });

  test('each provider has its own key, and nothing is written to plain preferences', () async {
    SharedPreferences.setMockInitialValues({'ai_provider': 'openai'});
    final s = SettingsService.instance;
    await s.init();
    await s.refresh();
    expect(await s.setProviderKey('openai', ' key-a '), isTrue);
    expect(await s.setProviderKey('xai', 'key-b'), isTrue);
    expect(s.apiKey, 'key-a');
    await s.setProvider('xai');
    expect(s.apiKey, 'key-b');
    expect(s.baseUrl, 'https://api.x.ai/v1');
    expect(s.connected('openai') && s.connected('xai'), isTrue);
    expect(s.connected('deepseek'), isFalse);
    final prefs = await SharedPreferences.getInstance();
    for (final k in prefs.getKeys()) {
      expect('${prefs.get(k)}', isNot(anyOf(contains('key-a'), contains('key-b'))), reason: k);
    }
  });

  test('a key connected in one engine is seen by the other after a refresh; an empty key disconnects', () async {
    SharedPreferences.setMockInitialValues({'ai_provider': 'xai'});
    final s = SettingsService.instance;
    await s.init();
    await s.refresh();
    expect(s.connected('xai'), isFalse);
    sealed['model_key_xai'] = 'entered-on-the-screen';
    await s.refresh();
    expect(s.apiKey, 'entered-on-the-screen');
    await s.setProviderKey('xai', '');
    expect(s.connected('xai'), isFalse);
    expect(sealed.containsKey('model_key_xai'), isFalse);
  });

  test('the Telegram token is sealed, and a plain one from an older build is moved (S-8)', () async {
    SharedPreferences.setMockInitialValues({'telegram_token': '123:old-plain'});
    final s = SettingsService.instance;
    await s.init();
    await s.refresh();
    expect(await s.loadTelegramToken(), '123:old-plain');
    expect(sealed['telegram_token'], '123:old-plain');
    expect((await SharedPreferences.getInstance()).getString('telegram_token'), isNull);
    expect(await s.setTelegramToken(' 456:new '), isTrue);
    expect(s.telegramToken, '456:new');
    expect(sealed['telegram_token'], '456:new');
    expect((await SharedPreferences.getInstance()).getString('telegram_token'), isNull);
  });
}
