import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/ai_service.dart';
import 'package:private_agent/services/settings_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('the service that can listen is written down for the phone side, never its key', () async {
    SharedPreferences.setMockInitialValues({'haley_online_allowed': true, 'ai_provider': 'deepseek'});
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(const MethodChannel('haley/secrets'), (call) async => call.method == 'get' ? null : true);
    final s = SettingsService.instance;
    await s.init();
    final prefs = await SharedPreferences.getInstance();
    await s.setProviderKey('deepseek', 'k1');
    expect(prefs.getString('haley_online_hearing') ?? '', '');
    await s.setProviderKey('xai', 'secret-key');
    expect(prefs.getString('haley_online_hearing'), 'xai|https://api.x.ai/v1|xAI (Grok)');
    await s.setProviderKey('xai', '');
    expect(prefs.getString('haley_online_hearing'), '');
  });

  test('choosing Grok for conversation brings the pictures of the same service with it, and no songs', () async {
    final prefs = await SharedPreferences.getInstance();
    final s = SettingsService.instance;
    await s.setProviderKey('deepseek', 'k1');
    await s.setProvider('deepseek');
    expect(prefs.getString('haley_online_pictures') ?? '', '', reason: 'this one makes none');
    await s.setProviderKey('xai', 'secret-key');
    await s.setChoice('xai', baseUrl: 'https://api.x.ai/v1', model: 'grok-4.3');
    await s.setProvider('xai');
    expect(prefs.getString('haley_online_label'), 'xAI (Grok), grok-4.3');
    expect(prefs.getString('haley_online_pictures'), 'xAI (Grok)');
    expect(prefs.getString('haley_online_songs') ?? '', '');
    await s.setProviderKey('xai', '');
    expect(prefs.getString('haley_online_pictures'), '');
  });

  test('after an update it is written down at the start, without opening any page', () async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(const MethodChannel('haley/secrets'),
        (call) async => call.method == 'get' ? ((call.arguments as Map)['name'] == 'model_key_xai' ? 'secret-key' : null) : true);
    final s = SettingsService.instance;
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove('haley_online_hearing');
    await s.loadProviderKeys();
    await s.init();
    for (var i = 0; i < 20 && prefs.getString('haley_online_hearing') == null; i++) {
      await Future<void>.delayed(Duration.zero);
    }
    expect(prefs.getString('haley_online_hearing'), startsWith('xai|'));
  });

  test('a short question is thought about briefly, a plan longer, only where the model takes the setting', () {
    expect(AiService.thinking('xai', 'grok-4.7', 'low'), {'reasoning_effort': 'low'});
    expect(AiService.thinking('openrouter', 'x-ai/grok-4.7', 'low'), {'reasoning': {'effort': 'low'}});
    for (final m in ['grok-4.20-multi-agent', 'grok-3', 'grok-code-fast-1']) {
      expect(AiService.thinking('xai', m, 'low'), isEmpty, reason: m);
    }
    expect(AiService.thinking('xai', 'grok-4.7', ''), isEmpty, reason: 'planning keeps its own setting');
    expect(AiService.effortFor('how old is the moon'), 'low');
    expect(AiService.effortFor('plan a week of dinners for four'), 'medium');
  });
}
