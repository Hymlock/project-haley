import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_calendar.dart';

/// The calendar's Dart side and the phone's side agree on what one read may ask. The tests that
/// mock the channel cannot see the phone's limits (Dec 30: a year-long read was refused on the
/// phone while every mocked test passed), so this one reads the Kotlin source and plays its rules.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final kotlin = File('android/app/src/main/kotlin/com/privateagent/private_agent/HaleyCalendarChannel.kt').readAsStringSync();
  final days = int.parse(RegExp(r'to - from > (\d+)L \* 24 \* 60 \* 60 \* 1000').firstMatch(kotlin)!.group(1)!);
  final most = int.parse(RegExp(r'"most"\)\?\.toInt\(\) \?: \d+\)\.coerceIn\(1, (\d+)\)').firstMatch(kotlin)!.group(1)!);

  test('every read stays inside the phone\'s range, and a year is read in stretches', () async {
    expect(HaleyCalendar.readDays, lessThanOrEqualTo(days));
    final asked = <(int, int, int?)>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(const MethodChannel('haley/calendar'), (c) async {
      if (c.method == 'granted') return true;
      if (c.method != 'events') return null;
      final a = c.arguments as Map;
      final from = a['from'] as int, to = a['to'] as int;
      asked.add((from, to, a['most'] as int?));
      // The phone's own rule, as HaleyCalendarChannel.kt states it.
      if (to - from > days * 24 * 60 * 60 * 1000) throw PlatformException(code: 'RANGE');
      return [if (asked.length == 3) {'title': 'Payday', 'begin': from + 3600000, 'allDay': true}];
    });
    for (final q in ['when is my next payday', 'when is my next payday on my calendar', 'tell me when my next payday is', 'Haley, tell me when my next payday is on my calendar', 'when will my next payday be', 'when is payday going to be', 'when does my next payday start']) {
      asked.clear();
      final said = await HaleyCalendar.instance.answer(q, askPermission: false);
      expect(said, startsWith('Your next Payday is'), reason: '$q: $said'); // the event itself, not "did not find"

      expect(asked.length, greaterThan(1), reason: q);
      for (final r in asked) {
        expect(r.$3 ?? 40, lessThanOrEqualTo(most));
      }
    }
    for (final q in ["what's on my calendar next month", 'what do I have in the next 90 days', 'whats on my calendar tomorrow']) {
      asked.clear();
      await HaleyCalendar.instance.answer(q, askPermission: false);
      expect(asked, isNotEmpty, reason: q);
      expect(asked.every((r) => r.$3 == 1000), isTrue, reason: '$q asks for every event, not the default 40');
    }
  });

  test('a refusal says why, never "could not read your calendar"', () {
    for (final code in ['LOCKED', 'DENIED', 'RANGE', 'UNREADABLE']) {
      expect(HaleyCalendar.refusal(code), isNot(contains('could not read your calendar')), reason: code);
    }
  });
}
