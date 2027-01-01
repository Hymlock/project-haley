import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_app_control.dart';
import 'package:private_agent/services/haley_headless_turn.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// A model change with no model named is the owner's pick: Model selection opens, nothing is
/// guessed (Dec 30: the planner flipped the chat model back and forth three times; on the card
/// "change my chat model" then went to the chat model and asked about unrelated skills).
const _unnamed = ['change my chat model', 'switch the model', 'use a different model', 'change the chat model please',
    'pick another model', 'swap your model', 'try a different chat model'];

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('no model named opens Model selection, on her screen', () {
    for (final said in _unnamed) {
      final c = HaleyAppControl.match(said);
      expect(c is OpenPage && c.page == AppPage.models, isTrue, reason: '$said: $c');
    }
    expect(HaleyAppControl.match('switch to gemma'), isA<ChooseModel>());
  });

  test('and from the card, unlocked: her screen opens on Model selection', () async {
    SharedPreferences.setMockInitialValues({});
    HaleyHeadlessTurn.cardUnlocked = true;
    for (final said in _unnamed) {
      final r = await HaleyHeadlessTurn().run(said);
      expect(r['launch'], 'haley-app', reason: '$said: ${r['spoken']}');
    }
  });
}
