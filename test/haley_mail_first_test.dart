// Owner's phone, Dec 10: "Read my first email" was not understood.
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_account_route.dart';

void main() {
  test('first, top, new and unread all mean the newest message', () {
    for (final said in ['Read my first email', 'read the top email', 'Read my new email', 'read me my unread mail', 'Read my last email']) {
      expect(HaleyAccountRoute.instance.wants(said), isTrue, reason: said);
    }
    expect(HaleyAccountRoute.instance.wants('read my first chapter'), isFalse);
  });
}
