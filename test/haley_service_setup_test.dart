import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart' hide ConnectionState;
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:private_agent/screens/settings/haley_connections_section.dart';
import 'package:private_agent/screens/settings/haley_model_choices_screen.dart';
import 'package:private_agent/services/haley_connections.dart';
import 'package:private_agent/services/haley_model_catalog.dart';
import 'package:private_agent/services/haley_service_setup.dart';
import 'package:private_agent/services/settings_service.dart';
import 'package:private_agent/theme/app_theme.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Every service set up in one place, over the same stored values as before.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const secrets = MethodChannel('haley/secrets');
  final s = SettingsService.instance, setup = HaleyServiceSetup.instance;
  final sealed = <String, String>{};
  final asked = <({Uri url, String? key})>[];
  // Which keys the pretend services accept, and whether their model list is open to anyone.
  var good = 'good', open = false, down = false;

  Future<void> start(Map<String, Object> prefs) async {
    SharedPreferences.setMockInitialValues({'haley_online_allowed': true, ...prefs});
    await s.init();
    await s.reloadFlags(); // the one settings object lives across the tests
    await s.loadProviderKeys();
  }

  setUp(() {
    sealed.clear();
    asked.clear();
    good = 'good';
    open = down = false;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(secrets, (c) async {
      final name = (c.arguments as Map)['name'] as String;
      if (c.method == 'get') return sealed[name];
      final v = (c.arguments as Map)['value'] as String;
      v.isEmpty ? sealed.remove(name) : sealed[name] = v;
      return true;
    });
    HaleyModelCatalog.clientForTest = () => MockClient((r) async {
          final key = r.headers['Authorization']?.replaceFirst('Bearer ', '');
          asked.add((url: r.url, key: key));
          if (down) throw const SocketException('down');
          if (!open && key != good) return http.Response('{}', 401);
          return http.Response('{"data":[{"id":"m1"},{"id":"m2"}]}', 200);
        });
    HaleyServiceSetup.clientForTest = () => MockClient((r) async =>
        r.url.path == '/botgood/getMe' ? http.Response('{"ok":true,"result":{"username":"haley_bot"}}', 200) : http.Response('{}', 401));
  });

  Future<ConnectionState> state(String id) async => (await _settings()).singleWhere((c) => c.id == 'service:$id').state;

  test('what was set up before is here unchanged, and a wrong new key cannot push out a working one', () async {
    sealed[_model('openai')] = 'good';
    await start({'ai_provider': 'openai', 'ai_base_url': 'https://proxy.example.com/v1', 'ai_model': 'my-model'});
    expect(await state('openai'), ConnectionState.saved);
    expect((s.baseUrl, s.model, s.apiKey), ('https://proxy.example.com/v1', 'my-model', 'good'));

    final wrong = await setup.connect('openai', key: 'typo');
    expect(wrong.kept, isFalse);
    expect(s.apiKey, 'good');
    expect(await state('openai'), ConnectionState.saved, reason: 'the saved key was not the one refused');

    final r = await setup.connect('openai');
    expect((r.kept, r.said), (true, 'OpenAI is connected.'));
    expect(r.models, ['m1', 'm2']);
    expect(asked.map((a) => a.url.host).toSet(), {'proxy.example.com'});
    expect(await state('openai'), ConnectionState.connected);
    expect((s.baseUrl, s.model, s.apiKey), ('https://proxy.example.com/v1', 'my-model', 'good'));

    HaleyServiceHealth.answered('openai', 'an older key', 401); // a late answer says nothing about this key
    await pumpEventQueue();
    expect(await state('openai'), ConnectionState.connected);
    HaleyServiceHealth.answered('openai', 'good', 401); // a real question, later
    await pumpEventQueue();
    expect(await state('openai'), ConnectionState.needsKey);
  });

  test('a second service keeps its own address and model, and only a choice makes it the main one', () async {
    sealed[_model('deepseek')] = 'good';
    await start({'ai_provider': 'deepseek', 'ai_base_url': 'https://api.deepseek.com/v1', 'ai_model': 'deepseek-reasoner'});
    final r = await setup.connect('custom', address: 'llm.example.com/v1', key: 'good');
    expect(r.said, startsWith('Another AI service is connected. I picked m2'));
    await s.setChoice('custom', baseUrl: s.choiceFor('custom').baseUrl, model: 'm2');
    expect((s.provider, s.baseUrl, s.model), ('deepseek', 'https://api.deepseek.com/v1', 'deepseek-reasoner'));
    await s.setProvider('custom');
    expect((s.baseUrl, s.model), ('https://llm.example.com/v1', 'm2'));
    await s.setProvider('deepseek');
    expect((s.baseUrl, s.model), ('https://api.deepseek.com/v1', 'deepseek-reasoner'));
    expect(s.choiceFor('custom'), (baseUrl: 'https://llm.example.com/v1', model: 'm2'));

    asked.clear(); // the saved key never goes along to another address
    expect((await setup.connect('custom', address: 'https://other.example.com/v1')).kept, isFalse);
    expect(asked, isEmpty);
  });

  test('an open model list proves no key; offline and down keep it unchecked; the first one becomes the main', () async {
    open = true;
    await start({});
    var r = await setup.connect('openrouter', key: 'anything');
    expect(r.said, startsWith('Saved. OpenRouter only checks the key when it is first used. It is your main online model.'));
    expect(await state('openrouter'), ConnectionState.saved);
    HaleyServiceHealth.answered('openrouter', 'anything', 200);
    await pumpEventQueue();
    expect(await state('openrouter'), ConnectionState.connected);
    down = true;
    r = await setup.connect('xai', key: 'k');
    expect((r.kept, s.provider), (true, 'openrouter'));
    expect(await state('xai'), ConnectionState.unreachable);
    await s.setOnlineAllowed(false);
    asked.clear();
    r = await setup.connect('gemini', key: 'k');
    expect((r.kept, asked.length), (true, 0));
    expect(await state('gemini'), ConnectionState.off);
  });

  test('the pick is the quick model of the current generation, never an old or odd one', () {
    String use(List<String> m, [String like = '']) => HaleyServiceSetup.usualModel(m, like: like);
    expect(use(['grok-4.7', 'grok-4.6', 'grok-4.3', 'grok-4-fast', 'grok-build-0.1', 'grok-imagine-image', 'grok-3-mini']), 'grok-4.7');
    expect(use(['gpt-5.6', 'gpt-5.6-pro', 'gpt-5.4-mini', 'gpt-5.4-mini-2026-03-17', 'gpt-5.4-nano', 'gpt-4o-mini', 'o3'], 'gpt-4o-mini'), 'gpt-5.4-mini');
    expect(use(['models/gemini-3.8-flash', 'models/gemini-3.5-flash-lite', 'models/gemini-3.8-pro', 'models/gemma-4-27b-it'], 'gemini-2.0-flash'), 'models/gemini-3.8-flash');
    expect(use(['deepseek-chat', 'deepseek-reasoner'], 'deepseek-chat'), 'deepseek-chat');
    expect(use(['other/zeta-9', 'openai/gpt-5.6', 'openai/gpt-5.4-mini'], 'openai/gpt-4o-mini'), 'openai/gpt-5.4-mini');
    expect(HaleyServiceSetup.usualModel(['m-4.7', 'm-4.6'], prices: {'m-4.7': 8, 'm-4.6': 4}), 'm-4.6');
    expect(use(['only-embedding', 'some-image-2']), '');
  });

  test('a connection left without a model gets one when Haley starts, and one that is set is kept', () async {
    sealed[_model('xai')] = 'good';
    await start({'ai_provider': 'xai', 'ai_base_url': 'https://api.x.ai/v1', 'ai_model': ''});
    await setup.finishModel();
    expect(s.model, isNotEmpty);
    await s.setModel('mine');
    await setup.finishModel();
    expect(s.model, 'mine');
  });

  test('disconnecting forgets the key and leaves the others', () async {
    sealed[_model('openai')] = 'good';
    sealed[_model('xai')] = 'good';
    await start({'ai_provider': 'openai'});
    expect(await setup.disconnect('openai'), isNull);
    expect(sealed.keys, [_model('xai')]);
    expect((s.provider, s.connected('openai'), s.connected('xai')), ('openai', false, true));
    expect((await SharedPreferences.getInstance()).getBool('haley_online_ready'), isFalse);
    expect(await state('openai'), ConnectionState.notConnected);
  });

  test('a try still on its way when the service is disconnected brings nothing back', () async {
    await start({});
    final hold = Completer<void>();
    final reached = Completer<void>();
    HaleyModelCatalog.clientForTest = () => MockClient((r) async {
          if (!reached.isCompleted) reached.complete();
          await hold.future;
          return http.Response('{"data":[{"id":"m1"}]}', 200);
        });
    HaleyServiceSetup.clientForTest = () => MockClient((r) async {
          await hold.future;
          return http.Response('{"ok":true,"result":{"username":"haley_bot"}}', 200);
        });
    final ai = setup.connect('openai', key: 'good'), bot = setup.connect(HaleyServiceSetup.telegram, key: 'good');
    await reached.future;
    await pumpEventQueue();
    await setup.disconnect('openai');
    await setup.disconnect(HaleyServiceSetup.telegram);
    hold.complete();
    for (final r in [await ai, await bot]) {
      expect(r.kept, isFalse);
      expect(r.said, contains('disconnected meanwhile'));
    }
    expect(sealed.values, isNot(contains('good')));
    expect(await state('openai'), ConnectionState.notConnected);
    expect(await state(HaleyServiceSetup.telegram), ConnectionState.notConnected);
    expect((await HaleyServiceHealth.of('openai'), await HaleyServiceHealth.of(HaleyServiceSetup.telegram)), (null, null));
  });

  test('the Telegram token is tried first and never shown', () async {
    await start({});
    final bad = await setup.connect('telegram', key: 'bad');
    expect((bad.kept, s.telegramToken, bad.said.contains('bad')), (false, '', false));
    expect((await setup.connect('telegram', key: 'good')).said, 'Telegram is connected as @haley_bot.');
    expect(await state('telegram'), ConnectionState.off); // connected, but not yet taking requests
    expect(await setup.disconnect('telegram'), isNull);
    expect(s.telegramToken, '');
  });

  testWidgets('the section holds every service, and its sheet connects one', (tester) async {
    tester.view.physicalSize = const Size(1080, 4200);
    tester.view.devicePixelRatio = 2.6;
    addTearDown(tester.view.reset);
    final key = GlobalKey();
    await tester.runAsync(() async {
      sealed[_model('deepseek')] = 'good';
      await start({});
      if (Platform.environment['HALEY_SHOT'] == null) return;
      for (final (family, file) in [('Roboto', 'roboto-regular.ttf'), ('MaterialIcons', 'materialicons-regular.otf')]) {
        final bytes = File('${Platform.environment['HALEY_FONTS']}/$file').readAsBytesSync();
        await (FontLoader(family)..addFont(Future.value(ByteData.sublistView(bytes)))).load();
      }
    });
    Future<void> shot(String name) async {
      if (Platform.environment['HALEY_SHOT'] case final dir?) {
        await tester.runAsync(() async {
          final image = await (key.currentContext!.findRenderObject()! as RenderRepaintBoundary).toImage(pixelRatio: 2);
          File('$dir/$name.png').writeAsBytesSync((await image.toByteData(format: ui.ImageByteFormat.png))!.buffer.asUint8List());
        });
      }
    }

    final dark = ValueNotifier(true);
    Future<void> show(Widget page) => tester.pumpWidget(RepaintBoundary(
        key: key,
        child: ValueListenableBuilder(valueListenable: dark, builder: (_, d, _) => MaterialApp(theme: d ? AppTheme.dark() : AppTheme.light(), home: page))));
    await show(Scaffold(body: SingleChildScrollView(padding: const EdgeInsets.all(16), child: HaleyConnectionsSection(connections: _ServicesOnly()))));
    await tester.pumpAndSettle();
    for (var i = 0; i < 8; i++) { // the defaults ask the phone, which answers outside the test's clock
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 30)));
      await tester.pumpAndSettle();
    }
    // Owner, Dec 12: AI providers and their keys are in the model screen, not here.
    expect(find.text('DeepSeek'), findsNothing);
    for (final name in ['Connect another service', 'Default services', 'AI models and keys', 'Home Assistant', 'Telegram remote', 'Online voices', 'Model downloads', 'DuckDuckGo', 'Weather (wttr.in)', 'Planes overhead (OpenSky)']) {
      expect(find.text(name), findsOneWidget, reason: name);
    }
    expect(tester.getTopLeft(find.text('Connect another service')).dy, lessThan(tester.getTopLeft(find.text('Default services')).dy));
    await shot('section');
    dark.value = false;
    await tester.pumpAndSettle();
    await shot('section-light');
    await tester.ensureVisible(find.text('Weather (wttr.in)'));
    await tester.tap(find.text('Weather (wttr.in)'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Haley may use it'));
    await tester.pumpAndSettle();
    expect(SettingsService.instance.servicesOff, ['weather']);
    await shot('section-open');

    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(const MethodChannel('haley/models'), (call) async => call.method != 'list' ? null : [
          {'job': '', 'root': '', 'compare': false},
          {'job': 'chat', 'id': 'online', 'name': 'DeepSeek, deepseek-chat', 'note': '', 'present': true, 'wired': true, 'bytes': 0, 'folder': '', 'slot': 'primary', 'inUse': true, 'online': true},
          {'job': 'chat', 'id': 'gemma', 'name': 'Gemma 4 E4B', 'note': '', 'present': true, 'wired': true, 'bytes': 0, 'folder': '', 'slot': 'secondary', 'inUse': false, 'online': false},
        ]);
    await show(const HaleyModelChoicesScreen());
    await tester.pumpAndSettle();
    expect(find.text('DeepSeek'), findsOneWidget);
    expect(find.text('Saved, not checked'), findsOneWidget);
    expect(find.text('OpenAI'), findsNothing);
    await tester.tap(find.text('Add a provider (7)'));
    await tester.pumpAndSettle();
    for (final name in ['OpenAI', 'Google Gemini']) {
      expect(find.text(name), findsOneWidget, reason: name);
    }
    await shot('models');
    await tester.tap(find.text('Change').first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Save and check'));
    await tester.pumpAndSettle();
    expect(find.textContaining('DeepSeek is connected.'), findsOneWidget);
    expect(find.text('Your main online model'), findsOneWidget);
    await shot('sheet');
  });
}

String _model(String p) => 'model_key_$p';
Future<List<Connection>> _settings() => HaleyConnections.servicesForTest();

/// The real services; the accounts and chat apps have their own test.
class _ServicesOnly extends HaleyConnections {
  @override
  Future<ConnectionList> load() async => (accountsOn: true, online: true, chatsOn: true, reader: true, control: true, all: await _settings());
}
