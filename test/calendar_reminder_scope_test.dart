import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/calendar_reminder_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  final messenger = TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;

  test("Haley's old list moves to the phone's calendar, and nothing is lost when one fails", () async {
    const key = 'jarvis_calendar_items_v1';
    SharedPreferences.setMockInitialValues({
      key: jsonEncode([
        for (final t in ['Dentist', 'Lunch']) {'id': t, 'title': t, 'dateTime': '2026-12-20T12:00:00.000', 'durationMinutes': 45},
      ]),
    });
    final added = <String>[];
    const calendar = MethodChannel('haley/calendar');
    var works = true;
    messenger.setMockMethodCallHandler(calendar, (c) async {
      if (c.method == 'mayWrite' || c.method == 'granted') return true;
      if (c.method == 'calendars') return [{'id': 1, 'name': 'Mine', 'primary': true}];
      if (c.method != 'add') return null;
      if (!works) throw PlatformException(code: 'FAILED');
      works = false;
      added.add('${(c.arguments as Map)['title']}');
      return 7;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(calendar, null));
    final service = CalendarReminderService.instance;
    await service.load();
    expect(service.waiting, 2);
    expect(await service.moveOld(), startsWith('I moved 1 to your calendar. The rest are still here.'));
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString(key), allOf(contains('Lunch'), isNot(contains('Dentist'))));
    works = true;
    expect(await service.moveOld(), 'I moved 1 to your calendar.');
    expect(added, ['Dentist', 'Lunch']);
    expect((service.waiting, prefs.getString(key)), (0, null));
  });
}
