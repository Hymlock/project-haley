import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/screens/settings/haley_wake_training_section.dart';
import 'package:private_agent/services/haley_wake_training.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  late Map<Object?, Object?> state;
  late List<String> actions;
  late List<Object?> labels;

  setUp(() {
    actions = [];
    labels = [];
    state = {
      'haley': true,
      'stage': 'spotter only',
      'mode': 'on',
      'state': 'watching',
      'version': 'spotter',
      'lastChange': '',
      'canUndo': false,
      'bytes': 0,
      'wakes': 3,
      'repeats': 0,
      'falseWakes': 0,
      'eligibleHours': 0.2,
    };
    messenger.setMockMethodCallHandler(HaleyWakeTraining.channel, (
      call,
    ) async {
      switch (call.method) {
        case 'wakeLearning':
          labels.add(call.arguments);
          return state;
        case 'wakeLearningAction':
          final action = call.arguments as String;
          actions.add(action);
          if (action == 'pause') state = {...state, 'mode': 'paused', 'state': 'paused'};
          if (action == 'resume' || action == 'on') {
            state = {...state, 'mode': 'on', 'state': 'watching'};
          }
          if (action == 'off') {
            state = {...state, 'mode': 'off', 'state': 'off', 'wakes': 0};
          }
          if (action == 'reset') state = {...state, 'wakes': 0};
          return true;
      }
      return null;
    });
  });

  tearDown(
    () => messenger.setMockMethodCallHandler(HaleyWakeTraining.channel, null),
  );

  Future<void> open(WidgetTester tester, {String label = 'Haley'}) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: HaleyWakeTrainingSection(label: label),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Training'));
    await tester.pumpAndSettle();
  }

  group('status', () {
    test('never shows a perfect score on no data', () {
      final s = HaleyWakeTrainingStatus.fromMap(const {'wakes': 2});
      expect(s.successText, contains('not enough'));
      expect(s.falseWakeText, contains('not enough'));
      expect(s.on, isTrue, reason: 'on by default');
    });

    test('marks wake success as estimated and bounds false wakes', () {
      final s = HaleyWakeTrainingStatus.fromMap(const {
        'success': 0.8,
        'rate': 0.5,
        'rateUpper': 1.25,
      });
      expect(s.successText, 'Wake success: 80% (estimated).');
      expect(s.falseWakeText, contains('0.5 per hour'));
      expect(s.falseWakeText, contains('at most 1.3'));
      expect(s.falseWakeText, contains('nothing playing'));
    });
  });

  group('word change', () {
    test('only a custom word\'s learning is erased by a change', () {
      expect(HaleyWakeTraining.changeErasesLearning('Haley', 'Hey Jarvis'), isFalse);
      expect(HaleyWakeTraining.changeErasesLearning('Hey Jarvis', 'Computer'), isTrue);
      expect(HaleyWakeTraining.changeErasesLearning('Hey Jarvis', 'Haley'), isTrue);
      expect(HaleyWakeTraining.changeErasesLearning('Hey Jarvis', 'hey  jarvis'), isFalse);
      expect(
        HaleyWakeTrainingStatus.fromMap(const {'state': 'waiting for word change'}).stateText,
        contains('Nothing is noted or erased'),
      );
    });

    testWidgets('shows the serious warning with Cancel and a labelled confirm', (
      tester,
    ) async {
      late BuildContext ctx;
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) {
              ctx = context;
              return const SizedBox();
            },
          ),
        ),
      );
      var answer = HaleyWakeTraining.confirmWordChange(ctx, 'Hey Jarvis', 'Computer');
      await tester.pumpAndSettle();
      expect(find.text(HaleyWakeTraining.wordChangeWarning), findsOneWidget);
      expect(HaleyWakeTraining.wordChangeWarning, contains('erases all the training'));
      expect(HaleyWakeTraining.wordChangeWarning, contains('cannot be undone'));
      expect(HaleyWakeTraining.wordChangeWarning, contains('"Haley" is kept'));
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(await answer, isFalse);

      answer = HaleyWakeTraining.confirmWordChange(ctx, 'Hey Jarvis', 'Computer');
      await tester.pumpAndSettle();
      await tester.tap(find.text('Erase and change word'));
      await tester.pumpAndSettle();
      expect(await answer, isTrue);

      expect(
        await HaleyWakeTraining.confirmWordChange(ctx, 'Haley', 'Computer'),
        isTrue,
      );
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsNothing, reason: 'Haley is kept, no warning');
    });
  });

  group('word change, every direction', () {
    test('the warning says truthfully what is lost and what is kept', () {
      expect(HaleyWakeTraining.warningFor('Haley', 'Juniper'), isEmpty,
          reason: 'leaving Haley loses nothing, so there is no warning');
      expect(HaleyWakeTraining.warningFor('Juniper', 'Computer'),
          HaleyWakeTraining.wordChangeWarning);
      final back = HaleyWakeTraining.warningFor('Juniper', 'Haley');
      expect(back, HaleyWakeTraining.backToHaleyWarning);
      expect(back, contains('erases all the training for the wake word you have now'));
      expect(back, contains('carries on from where it was'));
      expect(HaleyWakeTraining.warningFor('Juniper', ' juniper '), isEmpty);
    });

    testWidgets('going back to Haley warns about the custom word only', (tester) async {
      late BuildContext ctx;
      await tester.pumpWidget(
        MaterialApp(home: Builder(builder: (context) { ctx = context; return const SizedBox(); })),
      );
      final answer = HaleyWakeTraining.confirmWordChange(ctx, 'Juniper', 'Haley');
      await tester.pumpAndSettle();
      expect(find.text(HaleyWakeTraining.backToHaleyWarning), findsOneWidget);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(await answer, isFalse, reason: 'Cancel changes nothing');
    });
  });

  group('statistics for both', () {
    Map<Object?, Object?> both({required bool custom}) => {
      ...state,
      'haley': !custom,
      'hour': 500000,
      'stores': [
        {
          'haley': true, 'active': !custom, 'present': true, 'mode': 'on',
          'state': custom ? 'resting' : 'learning',
          'allWakes': 41, 'real': 30, 'falseWakes': 2, 'repeats': 4, 'unknown': 9,
          'wakes': 40, 'success': 0.9, 'rate': 0.1, 'rateUpper': 0.4, 'eligibleHours': 20.0,
          'samples': 32, 'trainedCode': 4, 'trainedCount': 32, 'trainedHour': 499997,
          'clipsReal': 30, 'clipsFalse': 2, 'clipBytes': 1363149,
          'lastCode': 2, 'lastHour': 499900,
        },
        {
          'haley': false, 'active': custom, 'present': custom, 'mode': 'on',
          'state': custom ? 'watching' : 'resting',
          'allWakes': custom ? 3 : 0, 'wakes': custom ? 3 : 0, 'unknown': custom ? 3 : 0,
          'samples': 0, 'trainedCount': -1,
          'clipsReal': custom ? 3 : 0, 'clipsFalse': 0, 'clipBytes': custom ? 120000 : 0,
        },
      ],
    };

    test('reads both stores and words every outcome plainly', () {
      final s = HaleyWakeTrainingStatus.fromMap(both(custom: true));
      expect(s.stores, hasLength(2));
      final haley = s.stores[0], word = s.stores[1];
      expect(haley.title, contains('"Haley" (kept for good)'));
      expect(haley.standingText, contains('Resting while your own wake word is in use'));
      expect(haley.standingText, contains('Nothing is lost'));
      expect(haley.wakesText, 'Wakes: 41. Real: 30. False: 2. Repeated: 4. Not known: 9.');
      expect(haley.successText, 'Wake success: 90% (estimated).');
      expect(haley.falseWakeText, contains('0.1 per hour'));
      expect(haley.samplesText, 'Wakes saved to learn from: 32.');
      expect(haley.clipsText, contains('30 of real wakes, 2 of false wakes'));
      expect(haley.clipsText, contains('at most 200 of each, the oldest replaced'));
      expect(haley.clipsText, contains('Space used: 1.3 MB.'));
      expect(word.clipsText, contains('Space used: 118 KB.'));
      expect(haley.trainingText, contains('3 hours ago'));
      expect(haley.trainingText, contains('from 32 examples'));
      expect(haley.trainingText, contains('Refused: it let more false wakes through'));
      expect(haley.decisionText, contains('Kept: it was better on the saved wakes and no worse in the silent trial'));
      expect(word.standingText, 'In use now.');
      expect(word.successText, contains('not enough'), reason: 'three wakes are no score');
      expect(word.falseWakeText, contains('not enough'));
      expect(word.samplesText, contains('none yet. Learning starts at about 24.'));
      expect(word.trainingText, contains('none yet'));
      expect(word.decisionText, isEmpty);
    });

    test('every refusal says why', () {
      String told(int code) => HaleyWakeTrainingStatus.fromMap({'trainedCode': code, 'trainedCount': 20}).trainingText;
      expect(told(3), contains('caught fewer real wakes'));
      expect(told(4), contains('more false wakes'));
      expect(told(5), contains('was not better'));
      expect(told(1), contains('tried silently'));
      expect(told(1), contains('for about a day'), reason: 'short steps: no 30 hour run');
      expect(told(3), contains('saved wakes it had not trained on'));
      String decided(int code) => HaleyWakeTrainingStatus.fromMap({'lastCode': code}).decisionText;
      expect(decided(6), contains('missed real wakes'));
      expect(decided(7), contains('woken when it should not'));
      expect(decided(8), contains('could not be finished'));
      expect(decided(9), contains('Taken back by itself'));
      expect(decided(10), contains('undid'));
      expect(decided(0), isEmpty);
    });

    testWidgets('the drop-down shows Haley and says when there is no custom word', (tester) async {
      state = both(custom: false);
      await open(tester);
      await tester.tap(find.text('Statistics'));
      await tester.pumpAndSettle();
      expect(find.text('What she learned for "Haley" (kept for good)'), findsOneWidget);
      expect(find.text('What she learned for your own wake word'), findsOneWidget);
      expect(find.text('Wakes: 41. Real: 30. False: 2. Repeated: 4. Not known: 9.'), findsOneWidget);
      expect(find.textContaining('You have no wake word of your own now'), findsOneWidget);
    });

    testWidgets('Haley stays visible while a custom word is active', (tester) async {
      state = both(custom: true);
      await open(tester, label: 'Juniper');
      await tester.tap(find.text('Statistics'));
      await tester.pumpAndSettle();
      expect(find.textContaining('Resting while your own wake word is in use'), findsOneWidget);
      expect(find.text('Wakes: 41. Real: 30. False: 2. Repeated: 4. Not known: 9.'), findsOneWidget);
      expect(find.text('Wakes: 3. Real: 0. False: 0. Repeated: 0. Not known: 3.'), findsOneWidget);
      expect(find.text('In use now.'), findsOneWidget);
      expect(actions, isEmpty, reason: 'looking at the numbers changes nothing');
    });
  });

  group('recorded wake clips', () {
    Map<Object?, Object?> withClips({required bool custom}) => {
      ...state,
      'haley': !custom,
      'stores': [
        {
          'haley': true, 'active': !custom, 'present': true, 'mode': 'on',
          'state': custom ? 'resting' : 'learning', 'samples': 32, 'trainedCount': -1,
          'clipsReal': 30, 'clipsFalse': 2, 'clipBytes': 1363149,
        },
        {
          'haley': false, 'active': custom, 'present': custom, 'mode': 'on',
          'state': custom ? 'watching' : 'resting', 'samples': custom ? 3 : 0, 'trainedCount': -1,
          'clipsReal': custom ? 3 : 0, 'clipsFalse': 0, 'clipBytes': custom ? 120000 : 0,
        },
      ],
    };

    test('nothing tells the owner that only numbers are kept', () {
      final s = HaleyWakeTrainingStatus.fromMap(withClips(custom: false)).stores[0];
      for (final text in [s.samplesText, s.clipsText, HaleyWakeTraining.keptText]) {
        expect(text.toLowerCase(), isNot(contains('numbers only')));
        expect(text.toLowerCase(), isNot(contains('never audio')));
        expect(text.toLowerCase(), isNot(contains('no sound')));
      }
    });

    test('what is kept is said in full', () {
      const kept = HaleyWakeTraining.keptText;
      expect(kept, contains('short recording'));
      expect(kept, contains('200 real wakes and 200 false wakes'));
      expect(kept, contains("other people's voices or the television"));
      expect(kept, contains('never backed up, shared or sent anywhere'));
      expect(kept, contains('delete them under Statistics'));
    });

    testWidgets('the switch says recordings are kept, and whose voices they can hold', (tester) async {
      state = withClips(custom: false);
      await open(tester);
      expect(find.textContaining("other people's voices or the television"), findsOneWidget);
      expect(find.textContaining('never audio'), findsNothing);
    });

    testWidgets('space used shows for both, each with its own delete button', (tester) async {
      state = withClips(custom: true);
      await open(tester, label: 'Juniper');
      await tester.tap(find.text('Statistics'));
      await tester.pumpAndSettle();
      expect(find.textContaining('30 of real wakes, 2 of false wakes'), findsOneWidget);
      expect(find.textContaining('Space used: 1.3 MB.'), findsOneWidget);
      expect(find.textContaining('Space used: 118 KB.'), findsOneWidget);
      expect(find.byKey(const Key('clearHaleyClips')), findsOneWidget);
      expect(find.byKey(const Key('clearCustomClips')), findsOneWidget);
    });

    testWidgets('deleting Haley\'s clips has its own warning; Cancel deletes nothing', (tester) async {
      state = withClips(custom: false);
      await open(tester);
      await tester.tap(find.text('Statistics'));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('clearCustomClips')), findsNothing, reason: 'no wake word of your own, so nothing to delete');
      await tester.ensureVisible(find.byKey(const Key('clearHaleyClips')));
      await tester.tap(find.byKey(const Key('clearHaleyClips')));
      await tester.pumpAndSettle();
      expect(find.text('Delete the recorded clips for "Haley"?'), findsOneWidget);
      expect(find.textContaining('carry her learning over'), findsOneWidget);
      expect(find.textContaining('What she has learned so far stays in use'), findsOneWidget);
      expect(find.textContaining('This cannot be undone'), findsOneWidget);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(actions, isEmpty);
      await tester.ensureVisible(find.byKey(const Key('clearHaleyClips')));
      await tester.tap(find.byKey(const Key('clearHaleyClips')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Delete the clips'));
      await tester.pumpAndSettle();
      expect(actions, ['clearHaleyClips'], reason: 'only the clips: not off, not reset');
    });

    testWidgets('deleting the custom word\'s clips never touches Haley\'s', (tester) async {
      state = withClips(custom: true);
      await open(tester, label: 'Juniper');
      await tester.tap(find.text('Statistics'));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.byKey(const Key('clearCustomClips')));
      await tester.tap(find.byKey(const Key('clearCustomClips')));
      await tester.pumpAndSettle();
      expect(find.text('Delete the recorded clips for your wake word?'), findsOneWidget);
      expect(find.textContaining('carry her learning over'), findsNothing);
      await tester.tap(find.text('Delete the clips'));
      await tester.pumpAndSettle();
      expect(actions, ['clearCustomClips']);
    });
  });

  group('Training subsection', () {
    testWidgets('shows the active word, stage and numbers', (tester) async {
      await open(tester);
      expect(labels.last, isNull, reason: 'status never names a word');
      expect(find.textContaining('Watching how wakes go'), findsOneWidget);
      expect(find.textContaining('not enough wakes'), findsOneWidget);
      expect(find.textContaining('Wakes she took: 3'), findsOneWidget);
      expect(find.textContaining('spotter only'), findsOneWidget);
      final undo = tester.widget<TextButton>(
        find.widgetWithText(TextButton, 'Undo last change'),
      );
      expect(undo.onPressed, isNull, reason: 'nothing to undo in Step A');
    });

    testWidgets('pause keeps everything and resumes', (tester) async {
      await open(tester);
      await tester.tap(find.text('Pause learning'));
      await tester.pumpAndSettle();
      expect(actions, ['pause']);
      expect(find.textContaining('Everything she learned is kept'), findsOneWidget);
      await tester.tap(find.text('Resume learning'));
      await tester.pumpAndSettle();
      expect(actions, ['pause', 'resume']);
    });

    testWidgets('reset asks first; Cancel erases nothing', (tester) async {
      await open(tester);
      await tester.ensureVisible(find.text('Reset what she learned'));
      await tester.tap(find.text('Reset what she learned'));
      await tester.pumpAndSettle();
      expect(find.textContaining('how you say "Haley"'), findsWidgets);
      expect(find.textContaining('She goes back to the model she shipped with'), findsOneWidget);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(actions, isEmpty);
      await tester.ensureVisible(find.text('Reset what she learned'));
      await tester.tap(find.text('Reset what she learned'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Reset'));
      await tester.pumpAndSettle();
      expect(actions, ['reset']);
    });

    testWidgets('off warns, then stops and erases', (tester) async {
      await open(tester, label: 'Hey Jarvis');
      state = {...state, 'haley': false};
      await tester.tap(find.byType(Switch));
      await tester.pumpAndSettle();
      expect(find.textContaining('erases everything'), findsOneWidget);
      await tester.tap(find.text('Turn off and erase'));
      await tester.pumpAndSettle();
      expect(actions, ['off']);
      expect(find.textContaining('Off. Nothing is noted.'), findsOneWidget);
      expect(find.text('Wakes she took: 0. Wakes you had to repeat: 0.'), findsNothing);
    });

    testWidgets('a failed erase says so and keeps the screen usable', (
      tester,
    ) async {
      messenger.setMockMethodCallHandler(HaleyWakeTraining.channel, (call) async {
        if (call.method == 'wakeLearning') return {...state, 'state': 'erasing'};
        return false;
      });
      await open(tester);
      expect(find.textContaining('Erasing what she learned'), findsOneWidget);
      final reset = tester.widget<TextButton>(
        find.widgetWithText(TextButton, 'Reset what she learned'),
      );
      expect(reset.onPressed, isNull);
    });

    testWidgets('older builds show it as unavailable', (tester) async {
      messenger.setMockMethodCallHandler(HaleyWakeTraining.channel, null);
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(body: HaleyWakeTrainingSection(label: 'Haley')),
        ),
      );
      // A missing channel answers outside the test clock: let that real answer arrive.
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
      await tester.pumpAndSettle();
      expect(find.textContaining('not available'), findsOneWidget);
    });
  });
}
