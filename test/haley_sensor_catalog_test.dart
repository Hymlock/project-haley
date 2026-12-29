import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_own_settings.dart';
import 'package:private_agent/services/haley_sensor_catalog.dart';
import 'package:private_agent/services/haley_sensor_record.dart';

void main() {
  final java = File('android/app/src/main/java/com/local/haley/agent/HaleySensorRecord.java').readAsStringSync();

  test('the phone side records exactly the catalog: same streams, same groups', () {
    final phone = <String, String>{};
    for (final m in RegExp(r'STREAMS\.put\("(\w+)", new String\[\]\{([^}]*)\}\)').allMatches(java)) {
      for (final s in RegExp(r'"(\w+)"').allMatches(m[2]!)) {
        expect(phone.containsKey(s[1]), isFalse, reason: '${s[1]} is in two groups');
        phone[s[1]!] = m[1]!;
      }
    }
    expect(phone, isNotEmpty);
    expect(phone, {for (final e in SensorCatalog.entries) e.key: e.group.key});
  });

  test('keep times, counters and directions are the catalog\'s', () {
    final usual = int.parse(RegExp(r'KEEP\.put\("\*", (\d+)\)').firstMatch(java)![1]!);
    final short = RegExp(r'for \(String s : new String\[\]\{([^}]*)\}\) KEEP\.put\(s, (\d+)\)').firstMatch(java)!;
    final shortKeys = {for (final s in RegExp(r'"(\w+)"').allMatches(short[1]!)) s[1]!};
    for (final e in SensorCatalog.entries) {
      expect(e.keepDays, shortKeys.contains(e.key) ? int.parse(short[2]!) : usual, reason: e.key);
    }
    Set<String> added(String to) => {for (final m in RegExp('kinds\\.$to\\.add\\("(\\w+)"\\)').allMatches(java)) m[1]!};
    expect(added('counters'), {for (final e in SensorCatalog.entries) if (e.roll == SensorRoll.counter) e.key});
    expect(added('directions'), {for (final e in SensorCatalog.entries) if (e.roll == SensorRoll.direction) e.key});
  });

  test('every stream she talks about is a catalog entry with the same name, unit and switch', () {
    for (final s in HaleySensorRecord.streams) {
      final e = SensorCatalog.of(s.key == 'steps' ? 'steps_total' : s.key);
      expect(e, isNotNull, reason: s.key);
      expect((e!.label, e.unit, e.group, e.shown), (s.label, s.unit, s.group, true), reason: s.key);
    }
  });

  test('every stream shown has its own switch by voice, and the pause is one too', () {
    final ids = {for (final s in HaleyOwnSettings.all) s.id};
    for (final e in SensorCatalog.entries) {
      expect(ids.contains(e.offKey), e.shown, reason: e.key);
    }
    expect(ids, contains(SensorCatalog.pausedKey));
    final names = [for (final s in HaleyOwnSettings.all) ...s.names];
    expect(names.toSet().length, names.length, reason: 'two settings answer to the same words');
  });

  test('what this phone has: every part needed must be there, and a caveat makes it limited', () {
    final facts = {
      'sensor:6': {'has': false, 'note': 'This phone has no such sensor.'},
      'sensor:5': {'has': true},
      'feature:android.hardware.wifi.rtt': {'has': true},
      'api:28': {'has': false, 'note': 'This needs a newer Android than this phone has.'},
      'battery_current': {'has': true, 'note': 'zero'},
    };
    expect(SensorCatalog.judge('sensor:5', facts).has, SensorHas.yes);
    expect(SensorCatalog.judge('sensor:6', facts), (has: SensorHas.no, note: 'This phone has no such sensor.'));
    expect(SensorCatalog.judge('feature:android.hardware.wifi.rtt+api:28', facts).has, SensorHas.no);
    expect(SensorCatalog.judge('battery_current', facts), (has: SensorHas.limited, note: 'zero'));
    expect(SensorCatalog.judge('sensor:19', facts).has, SensorHas.unknown, reason: 'not asked is not "no"');
  });
}
