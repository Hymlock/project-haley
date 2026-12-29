import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_legacy_lesson_inventory.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'maps only current static meanings and returns dynamic aliases as counts',
    () async {
      SharedPreferences.setMockInitialValues({
        'haley_name_alias_meaning':
            '''{"my photos":"the phone's gallery","my calendar":"outdated"}''',
        'haley_name_alias_contact': '{"synthetic sound":"synthetic identity"}',
        'haley_name_alias_shortcut': '{"synthetic thing":"synthetic shortcut"}',
        'haley_name_alias_unrelated': '{"unrelated":"not inspected"}',
      });
      final prefs = await SharedPreferences.getInstance();
      final keys = prefs.getKeys();
      final before = {for (final key in keys) key: prefs.get(key)};
      final result = await HaleyLegacyLessonInventory.inspectLocal();
      expect(result.available, isTrue);
      expect(result.meanings, [
        (phrase: 'my photos', request: 'open the gallery'),
      ]);
      expect(result.namesNeedingReview, {'contact': 1, 'shortcut': 1});
      expect(result.unrecognizedMeanings, 1);
      expect(result.unreadableKinds, isEmpty);
      expect({for (final key in prefs.getKeys()) key: prefs.get(key)}, before);
      expect(
        (await HaleyLegacyLessonInventory.inspectLocal()).meanings,
        result.meanings,
      );
    },
  );

  test(
    'malformed and unreadable kinds do not become candidates or empty success',
    () {
      final result = HaleyLegacyLessonInventory.inspect((key) {
        switch (key) {
          case 'haley_name_alias_meaning':
            return '{"my notes":4}';
          case 'haley_name_alias_shortcut':
            throw StateError('unavailable');
          case 'haley_name_alias_app':
            return '[]';
          default:
            return '{"sample":"Example"}';
        }
      });
      expect(result.meanings, isEmpty);
      expect(result.namesNeedingReview, {'contact': 1});
      expect(result.unreadableKinds, {'meaning', 'shortcut', 'app'});
    },
  );

  test('no entries is an available empty inventory', () {
    final result = HaleyLegacyLessonInventory.inspect((_) => null);
    expect(result.available, isTrue);
    expect(result.meanings, isEmpty);
    expect(result.namesNeedingReview, isEmpty);
    expect(result.unreadableKinds, isEmpty);
  });
}
