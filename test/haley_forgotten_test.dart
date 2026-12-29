import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_forgotten.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final key = List<int>.generate(32, (i) => i * 7 % 256);
  final other = List<int>.generate(32, (i) => i * 11 % 256);

  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('a forget is kept with nothing readable in it', () async {
    expect(await HaleyForgotten.note('sister name', 'Marigold Vance', withKey: key), isTrue);
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getStringList('haley_forgotten_v1')!.join().toLowerCase();
    expect(raw, isNot(contains('marigold')));
    expect(raw, isNot(contains('sister')));
    expect((await HaleyForgotten.records()).single.keys, containsAll(['rule', 'at', 'whole', 'words']));
    // The same forget twice is one record.
    await HaleyForgotten.note('sister name', 'Marigold Vance', withKey: key);
    expect((await HaleyForgotten.records()).length, 1);
  });

  test('the other device finds its own copy, also reworded, and nothing else', () async {
    await HaleyForgotten.note('sister name', 'Marigold Vance', withKey: key);
    final records = await HaleyForgotten.records();
    expect(HaleyForgotten.wasForgotten(key, records, 'Sister name', 'marigold  vance.'), isTrue);
    expect(HaleyForgotten.wasForgotten(key, records, 'name of my sister', 'Vance, Marigold'), isTrue, reason: 'same words, another order');
    expect(HaleyForgotten.wasForgotten(key, records, 'sister name', 'Marigold'), isFalse);
    expect(HaleyForgotten.wasForgotten(key, records, 'brother name', 'Marigold Vance'), isFalse);
    expect(HaleyForgotten.wasForgotten(other, records, 'sister name', 'Marigold Vance'), isFalse, reason: 'useless without the key');
  });

  test('without protected storage nothing is recorded rather than recorded weakly', () async {
    expect(await HaleyForgotten.note('pet', 'Biscuit'), isFalse);
    expect(await HaleyForgotten.records(), isEmpty);
  });
}
