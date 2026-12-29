import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:private_agent/services/haley_headless_turn.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  SharedPreferences.setMockInitialValues({});
  test('opening and listing her own things from the home screen is answered on the card, never handed to the app', () async {
    final h = HaleyHeadlessTurn(deviceFacts: (m, [a]) async => null);
    for (final p in ['open files', 'open my files', 'open my pictures', 'show me my documents', 'open my code projects',
        'open my songs', 'list all the files we made', 'open the last two pictures we made', 'show my recordings', 'open the file manager']) {
      final r = await h.run(p);
      expect(r['handled'], isTrue, reason: p);
      expect('${r['spoken']}', isNot(contains('document open')), reason: p);
    }
  });
}
