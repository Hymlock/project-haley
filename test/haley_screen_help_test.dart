import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_headless_turn.dart';
import 'package:private_agent/services/haley_read_aloud.dart';
import 'package:private_agent/services/haley_screen_help.dart';
import 'package:private_agent/services/haley_standard_commands.dart';
import 'package:private_agent/widgets/haley_screen_help_card.dart';

Map<String, dynamic> snapshot(
  List<String> flags,
  List<String> buttons, {
  bool own = false,
}) => {
  'status': 'ok',
  'own': own,
  'flags': flags,
  'controls': [
    for (final b in buttons)
      {
        'name': b.split('/').last,
        'role': b.contains('/') ? b.split('/').first : 'button',
      },
  ],
};

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  late HaleyStandardCommands std;
  setUp(() {
    std = HaleyStandardCommands();
  });
  tearDown(() {
    messenger.setMockMethodCallHandler(HaleyScreenHelp.channel, null);
    HaleyHeadlessTurn.cardUnlocked = false;
    HaleyScreenHelp.close();
  });
  test('contextual help vs reading, unrelated advice and general help', () {
    for (final s in [
      'What commands can I do on this screen?',
      'what can I do here',
      'Haley, what can I say on this page',
      'what else can I do in this app',
      'what are my options here',
      "what’s available on this screen",
      'what buttons are there on this screen',
      'how do I use this app',
      'help me with this screen',
      'can you tell me what I can do here',
      'what can you do on this screen',
      'what voice commands work here',
      'what things can I ask you to do in this app',
      'show me how to use this page',
      'what can I tap on this screen right now',
      'what are the commands for this screen',
      'what are my options',
      'what can you do on this page',
    ]) {
      expect(HaleyScreenHelp.wants(s), isTrue, reason: s);
      expect(std.wants(s), isTrue, reason: s);
    }
    for (final s in [
      'more',
      'what else',
      'what can I do',
      'what can I do in Paris',
      'what can I do about my back pain',
      'what is on this screen',
      'read this screen',
      'what can you do',
      'what is this app',
      'help me with this letter',
      'what should I do here in Boston this weekend',
      'what do I have on my calendar',
    ]) {
      expect(HaleyScreenHelp.wants(s), isFalse, reason: s);
    }
    for (final s in [
      'read my screen',
      'read this screen',
      'read the screen to me',
    ]) {
      expect(HaleyReadAloud.instance.parse(s)?.source, ReadSource.screen);
    }
  });

  // Protocol fixtures contain only the sanitized facts Android may send.
  for (final row in [
    (
      snapshot(['down'], ['off/Wi-Fi', 'on/Bluetooth']),
      'Turn off\ntap Bluetooth',
      'page up',
    ),
    (
      snapshot(['photo'], ['Albums']),
      'tap the first photo',
      'tap the first one',
    ),
    (
      snapshot(['typing', 'smsDenied'], ['Reply']),
      'tap Reply',
      'read my new messages',
    ),
    (
      snapshot(['down', 'readable'], ['field/Search', 'Menu']),
      'tap Search',
      'next song',
    ),
    (
      snapshot(['pause', 'volume', 'next'], ['Queue']),
      'pause the music',
      'resume the music',
    ),
    (
      snapshot([], ['on/edge glow'], own: true),
      'turn off your edge glow',
      'tap edge glow',
    ),
    (
      snapshot(['readable', 'up'], ['Hidden'], own: true),
      'read the screen to me',
      'tap Hidden',
    ),
  ]) {
    test('screen facts for ${row.$2}', () {
      final r = HaleyScreenHelp.describe(row.$1);
      expect(r.display, contains(row.$2));
      expect(r.display, isNot(contains(row.$3)));
      expect(r.spoken, isNot(contains(row.$3)));
    });
  }
  test(
    'permission, locked, password and stale windows do not expose controls',
    () {
      for (final s in [
        'off',
        'locked',
        'permission',
        'secure',
        'version',
        'changed',
      ]) {
        final r = HaleyScreenHelp.describe({
          ...snapshot([], ['Secret']),
          'status': s,
        });
        expect(r.display, isNull);
        expect(r.spoken, isNot(contains('Secret')));
      }
    },
  );
  test('wake and in-app use fresh facts, including follow-ups', () async {
    HaleyHeadlessTurn.cardUnlocked = true;
    final turn = HaleyHeadlessTurn();
    int n = 0;
    messenger.setMockMethodCallHandler(HaleyScreenHelp.channel, (call) async {
      expect(call.method, 'screenHelp');
      return snapshot([], ['View ${++n}']);
    });
    expect(
      (await std.answer('what are my options'))!.spoken,
      contains('View 1'),
    );
    for (final s in ['what can I do on this screen', 'more', 'what else']) {
      final before = n;
      final out = await turn.run(s);
      expect(out.toString(), contains('View ${before + 1}'), reason: s);
    }
  });
  testWidgets('small card, large text, full list, close', (tester) async {
    final data = snapshot(
      ['down', 'typing'],
      ['Search', 'Albums', 'Share', 'Menu', 'Play', 'Queue', 'Sort', 'Filter', 'Edit', 'Print', 'Cast', 'Info', 'Details'],
    );
    messenger.setMockMethodCallHandler(
      HaleyScreenHelp.channel,
      (call) async => data,
    );
    await tester.binding.setSurfaceSize(const Size(320, 540));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      MaterialApp(
        home: MediaQuery(
          data: const MediaQueryData(
            size: Size(320, 540),
            textScaler: TextScaler.linear(1.6),
          ),
          child: const HaleyScreenHelpCard(),
        ),
      ),
    );
    final r = await std.answer('help me with this screen');
    await tester.pump();
    expect(find.text(r!.display!), findsOneWidget);
    expect(r.spoken, contains('Say more'));
    expect(r.spoken, isNot(contains('Details')));
    expect((await std.answer('more'))!.spoken, contains('Details'));
    await tester.tap(find.byTooltip('Close'));
    await tester.pump();
    expect(HaleyScreenHelp.wants('more'), isFalse);
    expect(tester.takeException(), isNull);
  });
}
