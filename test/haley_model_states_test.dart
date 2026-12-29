// Every state of Model selection, light and dark, at a small phone's width and with large text.
// HALEY_SHOT=<folder> and HALEY_FONTS=<folder> also save pictures of them.
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/screens/settings/haley_model_choices_screen.dart';
import 'package:private_agent/screens/settings/haley_model_vault_screen.dart';
import 'package:private_agent/services/settings_service.dart';
import 'package:private_agent/theme/app_theme.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _weak = 'Needs a 64-bit phone. This one is 32-bit.';

Map<String, Object?> _m(String job, String id, String name,
        {bool here = true, bool use = false, String blocked = '', String slot = '', bool auto = false, bool rec = false, bool own = false, int gb = 5, String note = 'General conversation.'}) =>
    {
      'job': job, 'id': id, 'name': name, 'note': note, 'present': here, 'wired': true, 'bytes': id == 'online' ? 0 : gb << 30, 'folder': 'models/$id',
      'slot': slot, 'slotAuto': auto, 'inUse': use, 'online': id == 'online', 'blocked': blocked, 'recommended': rec, 'own': own,
      'ownBytes': here && id != 'online' ? gb << 30 : 0, 'downloads': id == 'online' ? <String>[] : [id],
    };

Map<String, Object?> _file(String id, String title, {bool here = false, String phase = 'missing', int done = 0, String message = ''}) =>
    {'id': id, 'title': title, 'file': id, 'size': 5 << 30, 'present': here, 'phase': phase, 'done': done << 30, 'message': message, 'urls': <String>[]};

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final shots = Platform.environment['HALEY_SHOT'], key = GlobalKey();

  final strong = [
    _m('speech', 'nemotron', 'Nemotron Speech 0.6B', use: true, slot: 'primary', auto: true, gb: 1, note: 'Writes while you speak.'),
    _m('speech', 'small', 'Small recogniser', slot: 'secondary', auto: true, gb: 1, note: 'Small and fast, but mishears names.'),
    _m('chat', 'online', 'Online: Grok 4', use: true, slot: 'primary', note: 'What you say is sent to that provider.'),
    _m('chat', 'gemma', 'Gemma 4 E4B', slot: 'secondary', rec: true),
    _m('chat', 'nemo', 'Nemotron 3.5 Bolt E4B', here: false, note: 'Tuned for tools and steps.'),
    _m('chat', 'failed', 'Qwen3 4B', here: false, own: true, note: 'You added this one.'),
    _m('agent', 'bolt', 'Nemotron 3.5 Bolt E4B', here: false, note: 'Tuned for tools and steps.'),
    _m('agent', 'online', 'Online model', here: false, note: 'Plans each step.'),
  ];
  final small = [
    _m('speech', 'online', 'Online: Grok speech', use: true, slot: 'primary', auto: true, note: 'Your connected service writes down what you say.'),
    _m('speech', 'small', 'Small recogniser', slot: 'secondary', auto: true, gb: 1, note: 'Small and fast.'),
    _m('chat', 'online', 'Online: Grok 4', use: true, slot: 'primary', auto: true, note: 'What you say is sent to that provider.'),
    _m('chat', 'gemma', 'Gemma 4 E4B', here: false, blocked: _weak),
    _m('song', 'ace', 'ACE-Step 1.5, large planner (4B)', here: false, blocked: _weak, note: 'Songs with sung words.'),
  ];
  final status = {
    'available': true, 'online': true, 'freeBytes': 90 << 30, 'ramBytes': 12 << 30,
    'items': [
      _file('nemo', 'Nemotron 3.5 Bolt', phase: 'downloading', done: 2),
      _file('failed', 'Qwen3 4B', phase: 'failed', message: 'The file did not match the published one, so it was removed.'),
      _file('bolt', 'Nemotron'), _file('gemma', 'Gemma 4 E4B', here: true, phase: 'ready'), _file('lost', 'Kokoro v1.0'),
    ],
  };

  Future<void> open(WidgetTester tester, List<Map<String, Object?>> models, {bool dark = true, double text = 1, String summary = '', bool broken = false, bool online = true, Widget page = const HaleyModelChoicesScreen()}) async {
    tester.view.physicalSize = const Size(360, 3000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    SharedPreferences.setMockInitialValues({'haley_online_allowed': online, if (broken) 'haley_model_links': ['${DateTime.now().millisecondsSinceEpoch}', 'lost']});
    await tester.runAsync(() async {
      await SettingsService.instance.reloadFlags();
      await (await SharedPreferences.getInstance()).reload();
      if (shots == null) return;
      for (final (family, file) in [('Roboto', 'roboto-regular.ttf'), ('MaterialIcons', 'materialicons-regular.otf')]) {
        final bytes = File('${Platform.environment['HALEY_FONTS']}/$file').readAsBytesSync();
        await (FontLoader(family)..addFont(Future.value(ByteData.sublistView(bytes)))).load();
      }
    });
    final m = tester.binding.defaultBinaryMessenger;
    m.setMockMethodCallHandler(const MethodChannel('haley/models'), (c) async =>
        c.method == 'list' ? [{'job': '', 'root': '/storage/emulated/0/x', 'compare': false, 'summary': summary}, ...models] : true);
    m.setMockMethodCallHandler(const MethodChannel('com.local.haley/model_vault'), (c) async => c.method == 'status' ? status : null);
    await tester.pumpWidget(RepaintBoundary(
      key: key,
      child: MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: dark ? AppTheme.dark() : AppTheme.light(),
        builder: (c, child) => MediaQuery(data: MediaQuery.of(c).copyWith(textScaler: TextScaler.linear(text)), child: child!),
        home: page,
      ),
    ));
    for (var i = 0; i < 6; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await tester.pump(const Duration(milliseconds: 300));
    }
  }

  Future<void> shot(WidgetTester tester, String name) async {
    if (shots == null) return;
    // Words with no font of their own take the phone's; here that is the test font's blocks.
    void roboto(RenderObject o) {
      if (o is RenderParagraph && o.text is TextSpan && o.text.style?.fontFamily == null) {
        o.text = TextSpan(style: const TextStyle(fontFamily: 'Roboto'), children: [
          TextSpan(text: (o.text as TextSpan).text, style: o.text.style?.copyWith(fontFamily: 'Roboto'), children: [
            for (final c in (o.text as TextSpan).children ?? const <InlineSpan>[])
              c is TextSpan ? TextSpan(text: c.text, style: (c.style ?? const TextStyle()).copyWith(fontFamily: 'Roboto')) : c,
          ]),
        ]);
      }
      o.visitChildren(roboto);
    }

    roboto(key.currentContext!.findRenderObject()!);
    await tester.pump();
    await tester.runAsync(() async {
      final image = await (key.currentContext!.findRenderObject()! as RenderRepaintBoundary).toImage(pixelRatio: 2);
      File('$shots/$name.png').writeAsBytesSync((await image.toByteData(format: ui.ImageByteFormat.png))!.buffer.asUint8List());
    });
  }

  Future<void> close(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 5));
  }

  for (final dark in [true, false]) {
    final look = dark ? 'dark' : 'light';
    testWidgets('a strong phone, $look: in use, ready, downloading, failed, missing, broken address', (tester) async {
      await open(tester, strong, dark: dark, broken: true);
      await shot(tester, 'strong-$look');
      expect(find.text('In use'), findsNWidgets(2));
      expect(find.text('Downloading 40%'), findsOneWidget);
      expect(find.text('The download stopped'), findsOneWidget);
      expect(find.text('Nothing does this yet'), findsOneWidget);
      expect(find.byKey(const ValueKey('broken-lost')), findsOneWidget);
      for (final k in ['change-chat', 'change-chat-secondary', 'stop-chat-nemo', 'download-chat-failed', 'download-agent-bolt', 'add-model', 'rerun-picker']) {
        expect(find.byKey(ValueKey(k)), findsOneWidget, reason: k);
      }
      expect(find.textContaining('models/'), findsNothing, reason: 'no file paths');
      expect(find.textContaining('http'), findsNothing, reason: 'no links');
      await tester.tap(find.byKey(const ValueKey('change-chat')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));
      await tester.pump(const Duration(milliseconds: 600));
      await shot(tester, 'change-$look');
      expect(find.byKey(const ValueKey('change-chat-automatic')), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('change-chat-automatic')));
      for (var i = 0; i < 4; i++) {
        await tester.pump(const Duration(milliseconds: 400));
      }
      await tester.tap(find.byKey(const ValueKey('broken-lost')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));
      await shot(tester, 'fix-$look');
      expect(find.text('Find it for me'), findsOneWidget);
      await close(tester);
    });

    testWidgets('a small phone, $look: online only, and what cannot run says why', (tester) async {
      await open(tester, small, dark: dark, summary: 'This phone hears you and controls the phone by itself. Chat, planning and translation go online.');
      await shot(tester, 'small-$look');
      expect(find.text('Does not run on this phone'), findsNWidgets(2));
      expect(find.textContaining(_weak), findsWidgets);
      await tester.tap(find.byKey(const ValueKey('add-model')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));
      await tester.pump(const Duration(milliseconds: 600));
      await shot(tester, 'add-$look');
      expect(find.text('An online model'), findsOneWidget);
      await close(tester);
    });
  }

  testWidgets('large text on a small phone does not run off the page', (tester) async {
    for (final text in [1.6, 2.0]) {
      await open(tester, strong, text: text);
      await shot(tester, 'strong-large-text-$text');
      expect(tester.takeException(), isNull);
      // The button stands under the words, and still works.
      final use = find.byKey(const ValueKey('change-speech')), words = find.text('Nemotron Speech 0.6B');
      expect(tester.getTopLeft(use).dy, greaterThan(tester.getBottomLeft(words).dy));
      expect(tester.getSize(words).width, greaterThan(180));
      await tester.tap(use);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));
      expect(find.byKey(const ValueKey('change-speech-small')), findsOneWidget);
      await close(tester);
    }
    await open(tester, strong);
    expect(tester.getTopLeft(find.byKey(const ValueKey('change-speech'))).dy, lessThan(tester.getBottomLeft(find.text('Nemotron Speech 0.6B')).dy));
    await close(tester);
  });

  for (final (dark, text) in [(true, 1.0), (false, 1.0), (true, 1.6)]) {
    testWidgets('Model Vault, dark $dark, text $text: the same rows, and a row ticks its box', (tester) async {
      await open(tester, strong, dark: dark, text: text, broken: true, page: const HaleyModelVaultScreen());
      final file = find.bySemanticsLabel('Choose Qwen3 4B');
      await tester.scrollUntilVisible(file, 400, scrollable: find.byType(Scrollable).first);
      await shot(tester, 'vault-$dark-$text');
      expect(tester.takeException(), isNull);
      final box = find.byWidgetPredicate((w) => w is Checkbox && w.semanticLabel == 'Choose Qwen3 4B'), was = tester.widget<Checkbox>(box).value!;
      await tester.ensureVisible(box);
      await tester.pump();
      await tester.tap(box);
      await tester.pump();
      expect(tester.widget<Checkbox>(box).value, !was);
      await close(tester);
    });
  }

  testWidgets('offline: Download offers to turn Online features on', (tester) async {
    await open(tester, strong, online: false);
    await tester.tap(find.byKey(const ValueKey('download-agent-bolt')));
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('Turn on Online features?'), findsOneWidget);
    await close(tester);
  });
}
