import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/charging_telemetry_service.dart';
import 'package:private_agent/services/haley_fact_fallback.dart';
import 'package:private_agent/services/network_audit_service.dart';

void main() {
  test(
    'fresh platform readings win, and missing information is not guessed',
    () async {
      expect(
        await HaleyFactFallback.answer(
          'What is my media volume?',
          () async => 'Media volume is at 0 percent.',
        ),
        'Media volume is at 0 percent.',
      );
      for (final question in [
        'What is my media volume?',
        'Is my phone online?',
        'What is my battery temperature?',
        'How much storage do I have left?',
        'Compass heading',
        'Show charging telemetry',
        'What is battery voltage?',
        'What are my phone specs?',
        'How many watts is my phone charging at?',
      ]) {
        final refusal = question == 'Compass heading'
            ? contains('could not get a reliable magnetic compass reading')
            : contains('could not read');
        expect(
          await HaleyFactFallback.answer(
            question,
            () async => throw MissingPluginException(),
          ),
          refusal,
          reason: question,
        );
        expect(
          await HaleyFactFallback.answer(question, () async => null),
          refusal,
          reason: question,
        );
      }
      for (final question in [
        'Change the media volume to 30 percent',
        'Open Wi-Fi settings',
        'Search for battery repair',
        'Make a report about phone specs',
        'Recall my memory',
        'Memory',
      ]) {
        expect(
          await HaleyFactFallback.answer(question, () async => null),
          isNull,
          reason: question,
        );
      }
    },
  );

  test(
    'charging telemetry never substitutes demo numbers for an absent reading',
    () {
      final missing = ChargingTelemetryService.describe({});
      expect(missing, contains('could not read the battery level'));
      expect(missing, contains('could not read the battery temperature'));
      expect(missing, contains('could not read battery power'));
      expect(missing, isNot(contains('85')));
      final actual = ChargingTelemetryService.describe({
        'isCharging': false,
        'batteryLevel': 0,
        'wattage': 0,
        'temperatureC': -1,
      });
      expect(actual, contains('not charging'));
      expect(actual, contains('at 0 percent'));
      expect(actual, contains('0.0 watts'));
      expect(actual, contains('-1.0 degrees'));
    },
  );

  test('failed network check does not report invented devices or latency', () {
    expect(
      NetworkAuditService.describeReadings(null),
      'I could not read the local network just now.',
    );
  });
}
