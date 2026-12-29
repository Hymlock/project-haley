import 'package:flutter_test/flutter_test.dart';

import 'support/haley_both_ways.dart';
import 'support/haley_register_gmail_fixture.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  for (final wake in [false, true]) {
    for (final missing in [false, true]) {
      final side = wake ? 'wake' : 'screen';
      test(
        '$side keeps Gmail separate with another mailbox connected (Gmail missing: $missing)',
        () async {
          final h = await HaleyBothWays.start(binding, standIn: false);
          final fixture = RegisterGmailFixture(gmailConnected: !missing);
          final go = wake ? h.card : h.screen;
          await go(sampleGmailRequest, before: () => fixture.seed(h));
          fixture.verify(h, wake: wake, missing: missing);
        },
      );
    }
  }
}
