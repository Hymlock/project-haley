import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_headless_turn.dart';
import 'package:private_agent/services/haley_phrasing.dart';
import 'package:private_agent/services/haley_run.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    HaleyRuns.instance.resetForTest();
    HaleyPhrasing.instance.resetForTest();
  });

  test('both Home entry paths handle an explicit queue query with no jobs', () async {
    final turn = HaleyHeadlessTurn(deviceFacts: (_, [arg]) async => null);
    expect(await turn.steps('what is in the queue'), {
      'handled': true,
      'spoken': 'There is nothing in the queue.',
    });
    expect(await turn.run('what is in the queue'), {
      'handled': true,
      'spoken': 'There is nothing in the queue.',
    });
  });

  test('Home details are handled honestly without a recent summary', () async {
    final turn = HaleyHeadlessTurn(deviceFacts: (_, [arg]) async => null);
    final prior = HaleyHeadlessTurn.cardUnlocked;
    addTearDown(() => HaleyHeadlessTurn.cardUnlocked = prior);
    HaleyHeadlessTurn.cardUnlocked = false;
    expect((await turn.run('give me the details'))['needsUnlock'], isTrue);
    HaleyHeadlessTurn.cardUnlocked = true;
    final result = await turn.run('give me the details');
    expect(result['handled'], isTrue);
    expect(result['spoken'], contains('do not have a recent reply'));
  });
}
