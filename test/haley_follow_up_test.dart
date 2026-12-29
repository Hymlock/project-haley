import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_card_talk.dart';
import 'package:private_agent/services/haley_heard.dart';
import 'package:private_agent/widgets/haley_follow_up_section.dart';

void main() {
  test('a command whose first word came out wrong is read as the one it must be', () {
    for (final (said, meant) in [
      ('organized pictures', 'organize pictures'),
      ('closing the first two', 'close the first two'),
      ('docked the chart', 'dock the chart'),
      ('opens card three', 'open card three'),
      ('screen picture one', 'fullscreen picture one'),
      ('Screen the second sound', 'fullscreen the second sound'),
    ]) {
      expect(CardTalk.likely(said), meant, reason: said);
    }
    for (final fine in ['close pictures', 'what time is it', 'yes', 'i like these pictures', 'screen recording', 'screen time', 'screen shot', 'text mom the pictures']) {
      expect(CardTalk.likely(fine), isNull, reason: fine);
    }
  });

  test('a misheard "open" is put right and ordinary words are not touched', () {
    expect(HaleyHeard.normalize('up in the last four pictures').toLowerCase(), startsWith('open the last four'));
    expect(HaleyHeard.normalize('up and the calculator').toLowerCase(), startsWith('open the calculator'));
    for (final said in ['Exitable screen', 'exited screen', 'exit the screen']) {
      expect(HaleyHeard.normalize(said).toLowerCase(), 'exit full screen', reason: said);
    }
    for (final said in ['exit the screen share', 'lock the screen', 'exit the app']) {
      expect(HaleyHeard.normalize(said).toLowerCase(), isNot(contains('full')), reason: said);
    }
    expect(HaleyHeard.normalize("what's up in Canada").toLowerCase(), isNot(contains('open')));
  });

  testWidgets('the settings show and change the follow-up time', (tester) async {
    const channel = MethodChannel('test/follow');
    final state = <String, Object>{
      'mode': 'OFF', 'seconds': 8, 'unlocked': true, 'quiet': true, 'working': true, 'plainLearned': 5.0, 'workingLearned': 8.0,
    };
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'setFollowUp') state.addAll((call.arguments as Map).cast<String, Object>());
      return Map<String, Object>.of(state);
    });
    await tester.pumpWidget(const MaterialApp(home: Scaffold(body: SingleChildScrollView(child: HaleyFollowUpSection(channel: channel)))));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('follow-unlocked')), findsNothing);
    await tester.tap(find.byKey(const ValueKey('follow-mode-AUTOMATIC')));
    await tester.pumpAndSettle();
    expect(state['mode'], 'AUTOMATIC');
    expect(find.textContaining('Learned: 5 seconds after a reply, 8 seconds with a card open'), findsOneWidget);
    expect(find.byKey(const ValueKey('follow-seconds')), findsNothing);
    await tester.tap(find.byKey(const ValueKey('follow-mode-AT_LEAST')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('follow-seconds')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('follow-quiet')));
    await tester.pumpAndSettle();
    expect(state['quiet'], false);
  });
}
