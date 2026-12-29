import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:private_agent/services/haley_headless_turn.dart';
import 'package:private_agent/services/personality_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('the card speaks as the Haley saved on her screen, and follows later edits', () async {
    SharedPreferences.setMockInitialValues({'hermes_soul_md_v2': '# SOUL.md\n- Haley loves astronomy and dry jokes.'});
    await HaleyHeadlessTurn.refreshPersona();
    expect(PersonalityService.instance.buildOfflinePersona(), contains('loves astronomy'));
    // The owner edits SOUL.md on the screen (another engine): the next card turn sees it.
    SharedPreferences.setMockInitialValues({'hermes_soul_md_v2': '# SOUL.md\n- Haley is calm and brief.'});
    await HaleyHeadlessTurn.refreshPersona();
    final persona = PersonalityService.instance.buildOfflinePersona();
    expect(persona, contains('calm and brief'));
    expect(persona, isNot(contains('astronomy')));
  });
}
