/// Local opt-ins. These do not grant Android permissions or start hardware.
enum HaleySensorGroup {
  // The sensor record's own groups (Stage 5): no Android permission, each still its own switch.
  environment('environment'),
  battery('battery'),
  motion('motion'),
  stepTracking('step_tracking'),
  nearbyRadios('nearby_radios'),
  soundEvents('sound_events'),
  healthConnect('health_connect'),
  uwbRanging('uwb_ranging'),
  preciseLocation('precise_location'),
  phoneState('phone_state'),
  biometricReview('biometric_review');

  const HaleySensorGroup(this.key);
  final String key;

  String get preferenceKey => 'haley_sensor_${key}_allowed';
}

enum HaleySensorDecision {
  allowed,
  off,
  unavailable,
  needsPermission,
  needsReview,
}

/// Shared Dart policy for an individual request. The native entry point must
/// independently enforce hardware, grants, device state and any owner prompt.
final class HaleySensorGate {
  const HaleySensorGate(this.enabled);
  final bool Function(HaleySensorGroup group) enabled;

  Future<HaleySensorDecision> check(
    HaleySensorGroup group, {
    required Future<bool> Function() supported,
    required Future<bool> Function() hasGrant,
  }) async {
    if (!enabled(group)) return HaleySensorDecision.off;
    try {
      final hasHardware = await supported();
      if (!enabled(group)) return HaleySensorDecision.off;
      if (!hasHardware) return HaleySensorDecision.unavailable;
      final granted = await hasGrant();
      if (!enabled(group)) return HaleySensorDecision.off;
      if (!granted) return HaleySensorDecision.needsPermission;
      if (group == HaleySensorGroup.biometricReview) {
        return HaleySensorDecision.needsReview;
      }
      return HaleySensorDecision.allowed;
    } on Exception {
      return enabled(group)
          ? HaleySensorDecision.unavailable
          : HaleySensorDecision.off;
    }
  }
}
