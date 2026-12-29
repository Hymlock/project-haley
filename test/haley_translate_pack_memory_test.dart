import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_translation.dart';
import 'package:shared_preferences/shared_preferences.dart';

// Review sweep, Dec 19: the Motorola (about 1.4 GB free) must run a language pack, which needs far
// less memory than the big small translator.
void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  final bus = binding.defaultBinaryMessenger;
  const memory = MethodChannel('haley/memory'), translate = MethodChannel('haley/translate'),
      models = MethodChannel('haley/models');
  tearDown(() {
    for (final c in [memory, translate, models]) {
      bus.setMockMethodCallHandler(c, null);
    }
  });

  Future<String?> turn(List<String> packs) async {
    SharedPreferences.setMockInitialValues({});
    bus.setMockMethodCallHandler(memory, (call) async => {'available': 1419 * 1024 * 1024, 'low': false});
    bus.setMockMethodCallHandler(models, (call) async => call.method == 'line' ? ['m2m100'] : null);
    bus.setMockMethodCallHandler(translate, (call) async => switch (call.method) {
          'packs' => packs,
          'translate' => {'ok': true, 'result': 'Buenos días'},
          _ => true,
        });
    return HaleyTranslation.translateConversationText('Good morning', 'en', 'es');
  }

  test('a pack runs where the big translator has no room', () async {
    expect(await turn(['en>es']), 'Buenos días');
  });

  test('without a pack the big translator still needs its own room', () async {
    await expectLater(turn(const []), throwsA(isA<Exception>()));
  });

  test('a pack gone at use never lets the big translator run on the pack\'s room', () async {
    SharedPreferences.setMockInitialValues({});
    final asked = <Map<Object?, Object?>>[];
    bus.setMockMethodCallHandler(memory, (call) async => {'available': 1419 * 1024 * 1024, 'low': false});
    bus.setMockMethodCallHandler(models, (call) async => call.method == 'line' ? ['m2m100'] : null);
    bus.setMockMethodCallHandler(translate, (call) async {
      if (call.method == 'packs') return ['en>es'];
      if (call.method != 'translate') return true;
      asked.add(call.arguments as Map<Object?, Object?>);
      return {'ok': false, 'result': 'The language pack is not on this phone.', 'code': 'UNAVAILABLE'};
    });
    await expectLater(HaleyTranslation.translateConversationText('Good morning', 'en', 'es'), throwsA(isA<Exception>()));
    expect(asked.single['packOnly'], isTrue); // the retry asked for its own room and was refused
  });
}
