
import 'package:flutter_test/flutter_test.dart';

import 'support/haley_both_ways.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  for (final wake in [false, true]) {
    test('${wake ? 'wake' : 'app'} does not dump a protected form', () async {
      final h = await HaleyBothWays.start(binding, standIn: false);
      var checks = 0, raw = 0, types = 0;
      h.answers['com.privateagent/accessibility.appInFront'] = (_) => 'synthetic.form';
      h.answers['com.privateagent/accessibility.isServiceEnabled'] = (_) => true;
      h.answers['com.privateagent/accessibility.screenHelp'] = (_) {
        checks++;
        return {'status': 'secure'};
      };
      h.answers['com.privateagent/accessibility.dumpScreen'] = (_) { raw++; return const []; };
      h.answers['com.privateagent/accessibility.typeText'] = (_) { types++; return false; };
      const words = 'fill in the form with my name and email';
      if (wake) { await h.card(words); } else { await h.screen(words); }
      expect((raw, types), (0, 0), reason: 'the secure answer must block any raw form dump or typing');
      expect(checks, 1);
      final heard = h.spoken.isEmpty ? h.spokenLocally : h.spoken;
      expect(heard.toLowerCase(), contains('private'));
      expect(h.asked, isEmpty);
    });
  }
}
