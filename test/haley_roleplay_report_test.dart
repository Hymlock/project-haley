// Runs the synthetic role-play corpus through the card's own turn (the home screen, no app)
// and writes what each got. HALEY_WRITE=1 writes build/roleplay-report.txt.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:private_agent/services/haley_headless_turn.dart';

import 'haley_roleplay_phrases.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  SharedPreferences.setMockInitialValues({});
  test('role-play phrases on the card', () async {
    HaleyHeadlessTurn.askForTest = (p) async => '';
    HaleyHeadlessTurn.restateForTest = (s, p) async => '';
    HaleyHeadlessTurn.lookUpForTest = (t) async => null;
    final out = StringBuffer();
    var unhandled = 0;
    for (final (phrase, area) in haleyRoleplayPhrases) {
      final h = HaleyHeadlessTurn(deviceFacts: (m, [a]) async => null);
      Map<String, Object?> r;
      try {
        r = await h.run(phrase).timeout(const Duration(seconds: 10));
      } on Object catch (e) {
        r = {'error': '$e'.split('\n').first};
      }
      if (r['handled'] != true) unhandled++;
      out.writeln('$area\t${r['handled'] == true ? 'OK ' : '-- '}\t$phrase\t=> ${r['spoken'] ?? r['error'] ?? ''}');
    }
    if (Platform.environment['HALEY_WRITE'] == '1') {
      File(Platform.environment['HALEY_REPORT_PATH'] ?? 'build/roleplay-report.txt')
        ..createSync(recursive: true)
        ..writeAsStringSync(out.toString());
    }
    // ignore: avoid_print
    print('unhandled on the card: $unhandled of ${haleyRoleplayPhrases.length}');
  });
}
