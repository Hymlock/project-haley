// Model selection: the router has its own row, and each row lists its Primary first.
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:private_agent/services/haley_model_catalog.dart';
import 'package:private_agent/services/haley_vision_provider.dart';
import 'package:private_agent/screens/settings/haley_model_choices_screen.dart';
import 'package:private_agent/services/haley_model_choices.dart';
import 'package:private_agent/services/settings_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const models = MethodChannel('haley/models');
  // Keys are looked up once for the whole run, so the first page opened must get its answer.
  setUpAll(() => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(const MethodChannel('haley/secrets'), (c) async => c.method == 'get' ? null : true));

  Map<String, Object?> m(String job, String id, String name, String slot, {bool online = false}) => {
        'job': job, 'id': id, 'name': name, 'note': '', 'present': true, 'wired': true, 'bytes': 0,
        'folder': '', 'slot': slot, 'inUse': slot == 'primary', 'online': online,
      };

  testWidgets('photo understanding is a separate job and cannot offer a blocked reader', (tester) async {
    SharedPreferences.setMockInitialValues({});
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(models, (call) async {
      if (call.method != 'list') return null;
      return [
        {'job': '', 'root': '', 'compare': false},
        m('picture', 'sdxs', 'Small picture generator', 'primary'),
        {
          ...m('vision', 'gemma-vision', 'Gemma 4 picture reader', ''),
          'present': false,
          'blocked': 'The local picture reader needs a 64-bit Haley build.',
        },
      ];
    });
    await tester.pumpWidget(const MaterialApp(home: HaleyModelChoicesScreen()));
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(find.byKey(const ValueKey('model-vision-gemma-vision')), 160);
    expect(find.text('Photo and camera understanding'), findsOneWidget);
    expect(find.text('This phone cannot run a model for it.'), findsOneWidget);
    expect(find.byKey(const ValueKey('download-vision-gemma-vision')), findsNothing);
    expect(find.byKey(const ValueKey('use-vision-gemma-vision')), findsNothing);
    await tester.pump(const Duration(seconds: 4));
  });

  testWidgets('online photo model choice lists supported readers without uploading or changing chat', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final settings = SettingsService.instance;
    await settings.init();
    await settings.setProvider('openrouter');
    await settings.setBaseUrl('https://fixture.example/v1');
    await settings.setModel('chat-model-stays');
    await settings.setApiKey('fixture-key');
    await settings.setOnlineAllowed(true);
    await settings.setLocalFirstPrivacyMode(false);
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(models, (call) async {
      if (call.method != 'list') return null;
      return [m('vision', 'gemma-vision', 'Gemma picture reader', 'primary')];
    });
    var catalogReads = 0;
    HaleyModelCatalog.clientForTest = () => MockClient((request) async {
      catalogReads++;
      expect(request.method, 'GET');
      expect(request.url.toString(), 'https://fixture.example/v1/models');
      expect(request.body, isEmpty);
      return http.Response('{"data":['
          '{"id":"text-only"},'
          '{"id":"picture-reader","architecture":{"input_modalities":["image"],"output_modalities":["text"]}}]}', 200);
    });
    addTearDown(() => HaleyModelCatalog.clientForTest = http.Client.new);
    await tester.pumpWidget(const MaterialApp(home: HaleyModelChoicesScreen()));
    await tester.pumpAndSettle();
    final browse = find.byKey(const ValueKey('discover-online-vision'));
    await tester.scrollUntilVisible(browse, 160);
    await tester.ensureVisible(browse);
    await tester.pumpAndSettle();
    expect(catalogReads, 0);
    await tester.tap(browse);
    await tester.pumpAndSettle();
    expect(find.text('text-only'), findsNothing);
    final choose = find.byKey(const ValueKey('online-vision-model-picture-reader'));
    expect(choose, findsOneWidget);
    expect((await SharedPreferences.getInstance()).getStringList(HaleyVisionProvider.choiceKey), isNull);
    await tester.tap(choose);
    await tester.pumpAndSettle();
    final selection = (await SharedPreferences.getInstance()).getStringList(HaleyVisionProvider.choiceKey)!;
    expect(selection.take(3), ['openrouter', 'https://fixture.example/v1', 'picture-reader']);
    expect(selection[3], hasLength(24));
    expect(settings.model, 'chat-model-stays');
    expect(catalogReads, 1);
    await tester.tap(browse);
    await tester.pumpAndSettle();
    final preferences = await SharedPreferences.getInstance();
    await preferences.remove(HaleyVisionProvider.choiceKey);
    await settings.setLocalFirstPrivacyMode(true);
    await tester.tap(choose);
    await tester.pumpAndSettle();
    expect(preferences.getStringList(HaleyVisionProvider.choiceKey), isNull);
    // Turning privacy on also prevents another catalog lookup.
    await tester.tap(browse);
    await tester.pumpAndSettle();
    expect(catalogReads, 2);
    await settings.setLocalFirstPrivacyMode(false);
    await tester.pump(const Duration(seconds: 4));
  });

  testWidgets('router row, Primary first in every row', (tester) async {
    SharedPreferences.setMockInitialValues({});
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(models, (call) async {
      if (call.method != 'list') return null;
      return [
        {'job': '', 'root': '', 'compare': false},
        m('chat', 'gemma', 'Gemma 4 E4B', 'secondary'),
        m('chat', 'online', 'Online model', 'primary', online: true),
        m('route', 'gemma', 'Gemma 4 E4B', ''),
        m('route', 'nemotron', 'Nemotron 3.5 Bolt E4B', 'secondary'),
        m('route', 'online', 'Online model', 'primary', online: true),
      ];
    });
    await tester.pumpWidget(const MaterialApp(home: HaleyModelChoicesScreen()));
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(find.text('Understanding requests (router)'), 200);
    expect(find.text('Understanding requests (router)'), findsOneWidget);
    double y(String key) => tester.getTopLeft(find.byKey(ValueKey(key))).dy;
    expect(y('model-route-online'), lessThan(y('model-route-nemotron')));
    expect(y('model-route-nemotron'), lessThan(y('model-route-gemma')));
    expect(y('model-chat-online'), lessThan(y('model-chat-gemma')));
    await tester.pump(const Duration(seconds: 4)); // the wait for the sealed keys
  });

  testWidgets('Change swaps one job, keeps the old one next in line, and can put only that job back on automatic', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final slots = <String, String>{}; // as the phone keeps them
    const of = {'speech': ['online', 'small', 'nemotron'], 'translate': ['online', 'm2m100']};
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(models, (call) async {
      if (call.method == 'pick') {
        final a = call.arguments as Map;
        slots.removeWhere((k, v) => k.startsWith('${a['job']}.') && v == a['id']);
        a['id'] == '' ? slots.remove('${a['job']}.${a['slot']}') : slots['${a['job']}.${a['slot']}'] = '${a['id']}';
        return true;
      }
      if (call.method != 'list') return null;
      String slot(String job, String id) =>
          slots.entries.where((e) => e.key.startsWith('$job.') && e.value == id).map((e) => e.key.split('.').last).firstOrNull ?? '';
      // Places the owner left alone are filled by the phone, in its own order.
      String filled(String job, String id) {
        final left = [for (final i in of[job]!) if (i != 'nemotron' && slot(job, i).isEmpty) i];
        final free = [for (final s in HaleyModelChoices.slots) if (!slots.containsKey('$job.$s')) s];
        final at = left.indexOf(id);
        return at < 0 || at >= free.length ? '' : free[at];
      }

      return [
        {'job': '', 'root': '', 'compare': false},
        for (final MapEntry(key: job, value: ids) in of.entries)
          for (final id in ids)
            {
              ...m(job, id, '$job $id', slot(job, id).isEmpty ? filled(job, id) : slot(job, id), online: id == 'online'),
              'slotAuto': slot(job, id).isEmpty,
              'inUse': (slots['$job.primary'] ?? 'online') == id,
              'blocked': id == 'nemotron' ? 'This phone has too little memory.' : '',
            },
      ];
    });
    await tester.pumpWidget(const MaterialApp(home: HaleyModelChoicesScreen()));
    await tester.pumpAndSettle();
    Future<void> change(String what) async {
      await tester.scrollUntilVisible(find.byKey(const ValueKey('change-speech')), 200, scrollable: find.byType(Scrollable).first);
      await tester.ensureVisible(find.byKey(const ValueKey('change-speech')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('change-speech')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('change-speech-nemotron')), findsNothing, reason: 'this phone cannot run it');
      await tester.tap(find.byKey(ValueKey('change-speech-$what')));
      await tester.pumpAndSettle();
    }

    await change('small');
    expect(slots, {'speech.primary': 'small', 'speech.secondary': 'online'});
    expect(find.descendant(of: find.byKey(const ValueKey('model-speech-small')), matching: find.text('In use')), findsOneWidget);
    await change('online');
    expect(slots, {'speech.primary': 'online', 'speech.secondary': 'small'});
    await change('automatic');
    expect(slots, isEmpty);
    await tester.pump(const Duration(seconds: 4));
  });

  ModelChoice c(String job, String id, {bool inUse = false, String slot = '', bool auto = false, String folder = ''}) => ModelChoice(
      job: job, id: id, name: '$job $id', note: '', present: true, wired: true, bytes: 0, folder: folder, slot: slot, inUse: inUse, auto: auto, online: id == 'online');
  List<String> picks() {
    final out = <String>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(models, (call) async {
      if (call.arguments case {'job': final job, 'slot': final slot, 'id': final id}) out.add('$job.$slot=$id');
      return call.method == 'pick' ? true : null;
    });
    return out;
  }

  test('one place is set alone; two models change places; a Primary never leaves its place empty', () async {
    final did = picks();
    final all = [
      c('chat', 'online', inUse: true, slot: 'primary', auto: true), c('chat', 'gemma', slot: 'secondary', auto: true),
      c('chat', 'nemotron', slot: 'fallback'), c('chat', 'extra'),
    ];
    Future<List<String>> place(String slot, String id) async {
      did.clear();
      expect(await HaleyModelChoices.instance.place('chat', slot, id, all), isTrue);
      return [...did];
    }

    expect(await place('fallback', 'extra'), ['chat.fallback=extra']);
    expect(await place('secondary', 'nemotron'), ['chat.secondary=nemotron'], reason: 'an automatic model is not pinned by it');
    expect(await place('fallback', 'online'), ['chat.fallback=online', 'chat.primary=nemotron']);
    expect(await place('primary', 'gemma'), ['chat.primary=gemma', 'chat.secondary=online', 'chat.fallback=nemotron']);
    expect(await place('secondary', ''), ['chat.secondary=']);
  });

  test('what else a model does: every online entry, or the same model file, never just the same id', () {
    final online = c('chat', 'online'), gemma = c('chat', 'gemma', folder: 'models/gemma-4-e4b'), bolt = c('chat', 'nemotron', folder: 'models/bolt');
    final all = [
      online, gemma, bolt, c('speech', 'gemma', folder: 'models/gemma-4-e4b'), c('speech', 'nemotron', folder: 'models/speech'),
      c('picture', 'online'), c('picture', 'flux', slot: 'primary'), c('agent', 'online', slot: 'primary'),
    ];
    expect([for (final m in HaleyModelChoices.alsoDoes(online, all)) m.job], ['picture']);
    expect([for (final m in HaleyModelChoices.alsoDoes(gemma, all)) m.job], ['speech']);
    expect(HaleyModelChoices.alsoDoes(bolt, all), isEmpty);
    expect(HaleyModelChoices.replaced(HaleyModelChoices.alsoDoes(online, all), all), ['Pictures']);
  });

  testWidgets('another online model while a stored choice holds Pictures: offered by name, and undone', (tester) async {
    SharedPreferences.setMockInitialValues({'haley_online_allowed': true, 'ai_provider': 'ollama', 'ai_model': 'a', 'ai_base_url': 'http://localhost'});
    final bus = tester.binding.defaultBinaryMessenger;
    bus.setMockMethodCallHandler(const MethodChannel('haley/secrets'), (c) async => c.method == 'get' ? ((c.arguments as Map)['name'] == 'model_key_xai' ? 'k' : null) : true);
    await tester.runAsync(() async {
      await (await SharedPreferences.getInstance()).reload();
      await SettingsService.instance.init();
      await SettingsService.instance.setProviderKey('xai', 'k');
    });
    var kept = {'picture.primary': 'flux'}; // the stored choice
    Map<Object?, Object?>? back;
    bus.setMockMethodCallHandler(models, (call) async {
      final a = call.arguments;
      switch (call.method) {
        case 'pick':
          kept['${(a as Map)['job']}.${a['slot']}'] = '${a['id']}';
          return true;
        case 'picks':
          return kept;
        case 'putBack':
          back = a as Map;
          return true;
        case 'list':
          return [
            {'job': '', 'root': '', 'compare': false},
            {...m('chat', 'online', 'Online: ${SettingsService.instance.provider}', 'primary', online: true), 'slotAuto': true, 'inUse': true},
            m('picture', 'flux', 'FLUX', 'primary')..['inUse'] = true,
            m('picture', 'online', 'Online pictures', '', online: true),
          ];
      }
      return null;
    });
    await tester.pumpWidget(const MaterialApp(home: HaleyModelChoicesScreen()));
    await tester.pumpAndSettle();
    final name = find.text('Online: ollama');
    await tester.scrollUntilVisible(name, 200, scrollable: find.byType(Scrollable).first);
    await tester.tap(name);
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('Use another online model'));
    await tester.tap(find.text('Use another online model'));
    for (var i = 0; i < 5; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await tester.pump(const Duration(milliseconds: 300));
    }
    await tester.tap(find.byWidgetPredicate((w) => w is RadioListTile<String> && w.value == 'xai'));
    for (var i = 0; i < 5; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await tester.pump(const Duration(milliseconds: 300));
    }
    expect(find.textContaining('That replaces your own choice for: Pictures.'), findsOneWidget);
    expect(kept, {'picture.primary': 'flux'}, reason: 'nothing changes before the answer');
    await tester.tap(find.text('Yes, use it for all'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 800));
    expect(kept, {'picture.primary': 'online', 'picture.secondary': 'flux'});
    kept = {...kept};
    await tester.tap(find.text('Undo'));
    await tester.pump();
    expect(back, isNotNull);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 6));
  });

  test('a re-run names every job it would change', () async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(models, (call) async => call.method == 'rerunPlan'
        ? [{'job': 'chat', 'from': 'Gemma', 'to': 'Online: Grok'}, {'job': 'picture', 'from': 'FLUX', 'to': 'FLUX'}]
        : null);
    expect(await HaleyModelChoices.instance.rerunWords(),
        'Conversation goes from Gemma to Online: Grok. Pictures stays FLUX. All your places become automatic. You can undo it.');
  });
}
