import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/screens/settings/permission_setup_screen.dart';

void main() {
  test('calendar and photos stay owner-managed; supported shell steps are scoped to Haley', () {
    const pkg = 'com.local.haley.jarvislocalarmqa7';
    for (final s in permissionSetupSteps) {
      final cmd = shellGrant(s.key, pkg);
      if (const {'shizuku', 'allFiles', 'developer', 'shell', 'lockedWake', 'calendar', 'photos', 'autoStart'}.contains(s.key)) {
        expect(cmd, isNull, reason: s.key);
        continue;
      }
      expect(cmd, isNotNull, reason: s.key);
      expect(cmd, contains(pkg), reason: s.key);
      expect(cmd, isNot(contains('uninstall')), reason: s.key);
    }
    // Screen control is added to the readers already on, never replacing them.
    expect(shellGrant('accessibility', pkg), contains(r'"$cur:'));
  });
}
