import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_headless_turn.dart';
import 'package:private_agent/services/haley_screen_goal.dart';
import 'package:private_agent/services/haley_document_tools.dart';
import 'package:private_agent/services/settings_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final did = <String>[];
  late bool Function() still;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await SettingsService.instance.refresh();
    did.clear();
    HaleyHeadlessTurn.cardUnlocked = true;
    HaleyScreenGoal.canForTest = true;
    HaleyScreenGoal.runForTest = (goal, active) async {
      did.add(goal);
      still = active;
      return 'Done.';
    };
    HaleyHeadlessTurn.restateForTest = (system, prompt) async => 'SKILL: phone.do_on_screen\nREQUEST: search the settings for font size';
  });
  tearDown(() {
    HaleyScreenGoal.canForTest = null;
    HaleyScreenGoal.runForTest = null;
    HaleyHeadlessTurn.restateForTest = null;
  });

  late final card = HaleyHeadlessTurn(now: () => '9:00 AM', jobs: () async => null,
      deviceFacts: (m, [a]) async => null, images: (m, [a]) async => null, audio: (m, [a]) async => null, announce: (_) {});
  Future<Map<String, Object?>> say(String words) => card.run(words);

  test('unclaimed action needs consent before foreground handoff', () async {
    HaleyHeadlessTurn.restateForTest = (system, prompt) async => '';
    HaleyScreenGoal.canForTest = false;
    const goal = 'make a wallpaper';
    final offer = await say(goal);
    expect(offer['spoken'], contains('Want me to open it'));
    expect(offer['launch'], isNull);
    expect((await say('yes'))['launch'], 'haley-app');
    expect(did, isEmpty);
  });

  test('a task in another app is done from the card, in the words that were said', () async {
    final out = await say('tap the third tab in the paint app');
    expect(did, ['tap the third tab in the paint app']);
    expect(out['spoken'], 'Done.');
    expect(out['launch'], isNull);
    expect(still(), isTrue);
    HaleyDocumentTools.endSession();
    expect(still(), isFalse, reason: 'the card was closed: nothing more is tapped');
  });

  test('something sensitive is asked first, and only a yes does it', () async {
    final ask = await say('click the blue shirt and purchase it');
    expect(did, isEmpty);
    expect(ask['spoken'], contains('Shall I do this'));
    expect(ask['choices'], isNot(contains("Yes, don't ask again")), reason: 'never for money');
    expect((await say('no'))['spoken'], 'Okay.');
    expect(did, isEmpty);
    await say('click the blue shirt and purchase it');
    await say('yes');
    expect(did, ['click the blue shirt and purchase it']);
  });

  test('locked, or with no planner that can work behind another app, nothing is tapped', () async {
    HaleyHeadlessTurn.cardUnlocked = false;
    await say('tap the third tab in the paint app');
    HaleyHeadlessTurn.cardUnlocked = true;
    HaleyScreenGoal.canForTest = false;
    await say('tap the third tab in the paint app');
    expect(did, isEmpty);
  });
}
