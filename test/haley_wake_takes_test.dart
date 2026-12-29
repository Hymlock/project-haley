import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/screens/settings/haley_wake_takes_panel.dart';
import 'package:private_agent/screens/settings/haley_wake_training_section.dart';
import 'package:private_agent/services/haley_wake_takes.dart';

/// The owner-takes panel (#1007 item 6) against a fake native side.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  late List<bool> slots;
  late List<String> calls;
  late Map<int, String> problems;
  late String saveReply;
  late Map<String, Object?> learning;

  setUp(() {
    slots = List.filled(5, false);
    calls = [];
    problems = {};
    saveReply = 'saved';
    learning = {'haley': false, 'mode': 'on', 'state': 'watching'};
    messenger.setMockMethodCallHandler(HaleyWakeTakes.channel, (call) async {
      calls.add(call.arguments == null ? call.method : '${call.method} ${call.arguments}');
      switch (call.method) {
        case 'wakeTakes':
          return slots;
        case 'wakeTakeRecord':
          final slot = call.arguments as int;
          final problem = problems.remove(slot);
          if (problem != null) return problem;
          slots[slot] = true;
          return 'ok';
        case 'wakeTakesSave':
          if (saveReply == 'saved') slots = List.filled(5, false);
          return saveReply;
        case 'wakeLearning':
          return learning;
        case 'wakeTakesClear':
          slots = List.filled(5, false);
          return null;
      }
      return null;
    });
  });
  tearDown(() => messenger.setMockMethodCallHandler(HaleyWakeTakes.channel, null));

  Future<void> pump(WidgetTester tester) async {
    await tester.pumpWidget(const MaterialApp(home: Scaffold(body: SingleChildScrollView(child: HaleyWakeTakesPanel()))));
    await tester.pumpAndSettle();
  }

  FilledButton save(WidgetTester tester) => tester.widget<FilledButton>(find.byKey(const Key('wakeTakesSave')));

  testWidgets('a clear prompt, five take slots, and save only from 3 takes', (tester) async {
    await pump(tester);
    expect(find.textContaining('say your wake word once'), findsOneWidget);
    expect(find.text('Record'), findsNWidgets(5));
    expect(find.text('Take 4 (optional)'), findsOneWidget);
    expect(save(tester).onPressed, isNull);
    for (var i = 0; i < 3; i++) {
      await tester.tap(find.byKey(Key('wakeTakeRecord$i')));
      await tester.pumpAndSettle();
    }
    expect(find.text('Re-record'), findsNWidgets(3));
    expect(find.text('Take 3: Got it.'), findsOneWidget);
    expect(save(tester).onPressed, isNotNull);
    expect(find.text('Save 3 takes'), findsOneWidget);
    await tester.tap(find.byKey(const Key('wakeTakesSave')));
    await tester.pumpAndSettle();
    expect(calls, contains('wakeTakesSave'));
    expect(find.textContaining('Saved.'), findsOneWidget);
    expect(find.text('Record'), findsNWidgets(5), reason: 'saved takes are features now; the slots are empty');
  });

  testWidgets('a bad take says why and keeps the slot empty; re-record replaces a take', (tester) async {
    await pump(tester);
    problems[0] = 'too quiet';
    await tester.tap(find.byKey(const Key('wakeTakeRecord0')));
    await tester.pumpAndSettle();
    expect(find.textContaining('too quiet'), findsOneWidget);
    expect(find.text('Record'), findsNWidgets(5));
    await tester.tap(find.byKey(const Key('wakeTakeRecord0')));
    await tester.pumpAndSettle();
    expect(find.text('Re-record'), findsOneWidget);
    await tester.tap(find.text('Re-record'));
    await tester.pumpAndSettle();
    expect(calls.where((c) => c == 'wakeTakeRecord 0'), hasLength(3));
    expect(find.text('Re-record'), findsOneWidget);
  });

  testWidgets('no extractor yet: says so honestly; leaving the screen drops the takes', (tester) async {
    await pump(tester);
    for (var i = 0; i < 3; i++) {
      await tester.tap(find.byKey(Key('wakeTakeRecord$i')));
      await tester.pumpAndSettle();
    }
    saveReply = 'waiting for the feature extractor';
    await tester.tap(find.byKey(const Key('wakeTakesSave')));
    await tester.pumpAndSettle();
    expect(find.textContaining('not saved yet'), findsOneWidget);
    expect(find.text('Re-record'), findsNWidgets(3));
    await tester.pumpWidget(const MaterialApp(home: SizedBox()));
    await tester.pumpAndSettle();
    expect(calls.last, 'wakeTakesClear');
  });

  testWidgets('the Training subsection shows the takes for a custom word only, while learning is on', (tester) async {
    Future<void> open() async {
      await tester.pumpWidget(MaterialApp(
          home: Scaffold(body: SingleChildScrollView(child: HaleyWakeTrainingSection(key: UniqueKey(), label: 'x')))));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Training'));
      await tester.pumpAndSettle();
    }

    await open();
    expect(find.byKey(const Key('wakeTakes')), findsOneWidget);
    learning = {'haley': true, 'mode': 'on', 'state': 'watching'};
    await open();
    expect(find.byKey(const Key('wakeTakes')), findsNothing, reason: '"Haley" keeps her own model');
    learning = {'haley': false, 'mode': 'paused', 'state': 'paused'};
    await open();
    expect(find.byKey(const Key('wakeTakes')), findsNothing, reason: 'paused keeps everything and saves nothing');
  });

  test('every native answer has words for the owner', () {
    for (final code in ['ok', 'nothing heard', 'too quiet', 'too loud', 'too short', 'too long', 'cut off', 'mic busy',
        'not allowed', 'microphone failed', 'busy', 'need 3 takes', 'saved', 'waiting for the feature extractor',
        'not a custom word', 'unavailable']) {
      expect(HaleyWakeTakes.explain(code), isNot(HaleyWakeTakes.explain('???')), reason: code);
    }
  });
}
