import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_app_control.dart';

import 'support/haley_both_ways.dart';
import 'support/haley_register_permission_fixture.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  const request = samplePermissionRequest;
  test('permission requests open review without absorbing other commands', () {
    expect(HaleyAppControl.match('set up permissions'), isA<OpenPage>());
    for (final other in [
      "don't allow the camera permission",
      'why would you allow the camera permission',
      'allow the camera permission and take a photo',
      'open the camera',
    ]) {
      expect(HaleyAppControl.match(other), isNull, reason: other);
    }
  });
  test(
    'typed and wake requests hand off to the same permissions page',
    () async {
      final h = await HaleyBothWays.start(binding, standIn: false);
      final fixture = RegisterPermissionFixture();
      await h.screen(request, before: () => fixture.seed(h));
      fixture.verify(h, wake: false);
      await h.card(request, before: () => fixture.seed(h));
      fixture.verify(h, wake: true);
      final handoff = h.result['words'] as String;
      await h.screen(handoff, before: () => fixture.seed(h));
      fixture.verify(h, wake: false);
    },
  );
}
