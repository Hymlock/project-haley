import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_sensor_gate.dart';
import 'package:private_agent/services/settings_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'all five switches default off and an opt-in stays with its group',
    () async {
      SharedPreferences.setMockInitialValues({});
      final settings = SettingsService.instance;
      await settings.init();
      expect(
        HaleySensorGroup.values.every((g) => !settings.sensorAllowed(g)),
        isTrue,
      );
      expect(
        await settings.setSensorAllowed(HaleySensorGroup.stepTracking, true),
        isTrue,
      );
      for (final group in HaleySensorGroup.values) {
        expect(
          settings.sensorAllowed(group),
          group == HaleySensorGroup.stepTracking,
        );
      }
      expect(
        await settings.setSensorAllowed(HaleySensorGroup.stepTracking, false),
        isTrue,
      );
      expect(settings.sensorAllowed(HaleySensorGroup.stepTracking), isFalse);
    },
  );

  test('off does not query hardware or grants', () async {
    final gate = HaleySensorGate((_) => false);
    for (final group in HaleySensorGroup.values) {
      expect(
        await gate.check(
          group,
          supported: () async => fail('Querying hardware while switched off'),
          hasGrant: () async => fail('Querying grants while switched off'),
        ),
        HaleySensorDecision.off,
      );
    }
  });

  test('unsupported hardware and denied grants are separate', () async {
    final gate = HaleySensorGate((_) => true);
    expect(
      await gate.check(
        HaleySensorGroup.uwbRanging,
        supported: () async => false,
        hasGrant: () async => fail('No grant needed for unavailable hardware'),
      ),
      HaleySensorDecision.unavailable,
    );
    expect(
      await gate.check(
        HaleySensorGroup.preciseLocation,
        supported: () async => true,
        hasGrant: () async => false,
      ),
      HaleySensorDecision.needsPermission,
    );
  });

  test('revocation during native check wins over a late success', () async {
    var enabled = true;
    final gate = HaleySensorGate((_) => enabled);
    expect(
      await gate.check(
        HaleySensorGroup.nearbyRadios,
        supported: () async => true,
        hasGrant: () async {
          enabled = false;
          return true;
        },
      ),
      HaleySensorDecision.off,
    );
  });

  test('biometrics always need visible native review', () async {
    final gate = HaleySensorGate((_) => true);
    expect(
      await gate.check(
        HaleySensorGroup.biometricReview,
        supported: () async => true,
        hasGrant: () async => true,
      ),
      HaleySensorDecision.needsReview,
    );
  });
}
