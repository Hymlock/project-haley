import 'package:flutter_test/flutter_test.dart';

import 'support/haley_both_ways.dart';
import 'support/haley_register_online_chat_fixture.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  for (final wake in [false, true]) {
    test(
      '${wake ? 'wake' : 'screen'} uses the configured online conversation route and falls back',
      () async {
        final h = await HaleyBothWays.start(binding, standIn: false);
        await verifyOnlineConversation(h, wake: wake);
      },
    );
  }
}
