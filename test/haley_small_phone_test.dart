// A phone too small for Haley's own chat model: what is offered, and what is said when the online
// model cannot be reached. The rule itself (which phone can run what) is in tool/HaleyFitTest.java.
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/screens/settings/haley_model_choices_screen.dart';
import 'package:private_agent/services/ai_service.dart';
import 'package:private_agent/services/haley_model_vault.dart';
import 'package:private_agent/services/haley_translation.dart';
import 'package:private_agent/services/settings_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _summary = 'This is a 32-bit phone with 3 GB of memory, so Haley runs online first here.';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  const models = MethodChannel('haley/models'), chat = MethodChannel('com.local.haley/embedded_chat');

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await SettingsService.instance.init();
    await SettingsService.instance.setOnlineAllowed(true);
  });
  tearDown(() {
    debugDefaultTargetPlatformOverride = null;
    AiService.instance.onlineForTest = null;

    for (final c in [models, chat]) {
      messenger.setMockMethodCallHandler(c, null);
    }
  });

  test('the vault offers only the small files that run, and never fetches one that cannot', () async {
    final s = ModelVaultStatus.fromMap({
      'summary': _summary, 'ramBytes': 2900000000, 'freeBytes': 15000000000, 'online': true,
      'items': [
        {'id': 'gemma', 'size': 4590807392, 'blocked': 'Needs a 64-bit phone.'},
        {'id': 'small-encoder', 'size': 70108816, 'blocked': ''},
        {'id': 'wake-encoder', 'size': 4807159, 'blocked': ''},
        {'id': 'search', 'size': 23026053, 'blocked': ''},
      ],
    });
    expect(s.recommended, ['small-encoder', 'wake-encoder', 'search']);
    expect(s.pendingDownloads(['gemma', 'search']).map((i) => i.id), ['search']);
    expect(s.bytesToFetch(['gemma']), 0);
  });

  test('online answers; when it cannot be reached she says so and what still works', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    // Select a provider on the production path; the transport remains a fake.
    final oldChat = AiService.instance.chatModelForTest;
    final oldAgent = AiService.instance.agentModelForTest;
    addTearDown(() {
      AiService.instance.chatModelForTest = oldChat;
      AiService.instance.agentModelForTest = oldAgent;
    });
    AiService.instance.chatModelForTest = () async => 'online';
    AiService.instance.agentModelForTest = () async => 'online';
    messenger.setMockMethodCallHandler(models, (c) async => 'online');
    messenger.setMockMethodCallHandler(chat, (c) async => throw PlatformException(code: 'NO_CHAT', message: 'Connect an online model.'));
    AiService.instance.onlineForTest = (_) async => 'Hello from online.';
    expect(await AiService.instance.chat(message: 'hello'), 'Hello from online.');
    AiService.instance.onlineForTest = (_) async => throw Exception('no network');
    await expectLater(AiService.instance.chat(message: 'hello'),
        throwsA(isA<AiException>().having((e) => e.message, 'message', contains('online model did not answer'))));
    await expectLater(
        AiService.instance.completeTools(lease: 1, goal: 'open settings', state: 's', compactState: 's', tools: const []),
        throwsA(isA<AiException>().having((e) => e.message, 'message', contains('online model did not answer'))));
    // With no provider in the order, the phone's own words are kept.
    AiService.instance.chatModelForTest = () async => '';
    messenger.setMockMethodCallHandler(models, (c) async => '');
    await expectLater(AiService.instance.chat(message: 'hello'),
        throwsA(isA<AiException>().having((e) => e.message, 'message', 'Connect an online model.')));
  });

  test('translation goes online only when the phone\'s order says so', () async {
    messenger.setMockMethodCallHandler(models, (c) async {
      expect(c.method, 'line');
      expect(c.arguments, 'translate');
      return ['online'];
    });
    AiService.instance.onlineForTest = (m) async {
      expect(m.first['content'], contains('from English to Spanish'));
      return ' Buenos dias ';
    };
    expect(await HaleyTranslation().answer('translate good morning to Spanish'), 'Buenos dias');
  });

  testWidgets('a model that cannot run is shown with its reason and takes no pick', (tester) async {
    Map<String, Object?> m(String id, String blocked, {bool rec = false}) => {
          'job': 'chat', 'id': id, 'name': id, 'note': 'n', 'present': false, 'wired': true, 'bytes': 5,
          'folder': 'f', 'slot': '', 'online': id == 'online', 'blocked': blocked, 'recommended': rec,
          'downloads': id == 'online' ? <String>[] : [id],
        };
    messenger.setMockMethodCallHandler(models, (c) async => c.method == 'list'
        ? [m('gemma', 'Needs a 64-bit phone.'), m('online', '', rec: true), {'job': '', 'root': '/x', 'summary': _summary}]
        : null);
    tester.view.physicalSize = const Size(1000, 6000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(const MaterialApp(home: HaleyModelChoicesScreen()));
    await tester.pump(const Duration(milliseconds: 200));
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.text(_summary), findsOneWidget);
    expect(find.textContaining('Needs a 64-bit phone.'), findsOneWidget);
    expect(find.byKey(const ValueKey('slot-chat-gemma')), findsNothing);
    // A model this phone cannot run is never offered for download here
    // (closure gate: do not imply it works on a lean phone).
    expect(find.byKey(const ValueKey('download-chat-gemma')), findsNothing);
    final provider = find.byKey(const ValueKey('model-chat-online'));
    expect(find.descendant(of: provider, matching: find.text('Connect')), findsOneWidget);
    expect(find.descendant(of: provider, matching: find.textContaining('Suggested for this phone.')), findsOneWidget);
    final blocked = find.byKey(const ValueKey('model-chat-gemma'));
    expect(find.descendant(of: blocked, matching: find.text('Use')), findsNothing);
    await tester.pump(const Duration(seconds: 4)); // the wait for the sealed keys
  });
}
