import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_experience.dart';
import 'package:private_agent/services/haley_companion_commands.dart';
import 'package:private_agent/services/haley_place_reminder_words.dart';
import 'package:private_agent/services/haley_place_reminders.dart';
import 'package:private_agent/services/haley_standard_commands.dart';
import 'package:private_agent/services/jarvis_service.dart';

import 'support/haley_both_ways.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();

  test('named-place wording retains the task rather than interpreting its time', () {
    expect(HaleyPlaceReminderWords.parse('remind me when I get home to check the news at 7 PM')?.task,
        'check the news at 7 PM');
    expect(HaleyPlaceReminderWords.parse('remind me to feed Nova when I arrive at Home')?.place, 'Home');
    expect(HaleyPlaceReminderWords.containsPlaceCondition('set a reminder when I reach Home'), isTrue);
    expect(HaleyPlaceReminderWords.containsPlaceCondition('remind me to feed Nova at 7 PM'), isFalse);
  });

  test('app and wake send only the local named-place action once', () async {
    final h = await HaleyBothWays.start(binding, standIn: false);
    final armed = <Map<String, Object?>>[];
    var receipt = 'armed';
    HaleyStandardCommands.placeRemindersForTest = HaleyPlaceReminders(
      places: () async => [{'name': 'Home', 'lat': 1.5, 'lon': 2.5}],
      arm: (request) async { armed.add(request); return receipt; },
    );
    addTearDown(() => HaleyStandardCommands.placeRemindersForTest = null);
    const request = 'remind me when I get home to check the news at 7 PM';
    await h.card(request, unlocked: false);
    expect(h.spoken, contains('Unlock'));
    expect(armed, isEmpty);
    await h.screen(request);
    expect(h.spoken, contains('Reminder set for your next arrival at Home'));
    expect(armed, [{'name': 'Home', 'lat': 1.5, 'lon': 2.5, 'task': 'check the news at 7 PM'}]);
    armed.clear();
    await h.card(request);
    expect(h.spoken, contains('Reminder set for your next arrival at Home'));
    expect(armed, hasLength(1));
    receipt = 'needs_notifications';
    await h.card(request);
    expect(h.spoken, contains('No reminder was set'));
    await h.screen('remind me when I get to Absent to feed Nova');
    expect(h.spoken, contains('No reminder was set'));
    expect(armed, hasLength(2));
  });

  test('private reminder text never becomes a reusable app or wake reply', () async {
    final h = await HaleyBothWays.start(binding, standIn: false);
    HaleyStandardCommands.placeRemindersForTest = HaleyPlaceReminders(
      call: (method, [args]) async {
        expect(method, 'list');
        return [{'id': 'example', 'task': 'Synthetic confidential errand', 'name': 'Test place', 'phase': 'armed'}];
      },
    );
    addTearDown(() => HaleyStandardCommands.placeRemindersForTest = null);
    final copied = <Object?>[];
    h.answers['haley/companion.copy'] = (value) {
      copied.add(value);
      return {'status': 'OK'};
    };
    await h.screen('list my location reminders');
    expect(h.spoken, contains('Synthetic confidential errand'));
    await HaleyCompanionCommands.instance.answer('copy that');
    expect(copied, isEmpty, reason: 'Private reminder text must not reach the clipboard route.');
    expect(JarvisService.instance.lastReplyPrivate, isTrue);
    await h.card('list my location reminders');
    expect(h.spoken, contains('Synthetic confidential errand'));
    expect(h.result['privateRead'], isTrue);
    await h.card('say that again', fresh: false);
    expect(h.spoken, isNot(contains('Synthetic confidential errand')));
  });

  test('location condition cannot silently launch Clock, even on a refusal', () async {
    final launches = <IntentSpec>[];
    final c = HaleyStandardCommands(
      launch: (spec) async { launches.add(spec); return true; },
      clock: () => DateTime(2026, 12, 16),
    );
    HaleyStandardCommands.placeRemindersForTest = HaleyPlaceReminders(
      places: () async => [{'name': 'Home', 'lat': 1.5, 'lon': 2.5}],
      arm: (_) async => null,
    );
    addTearDown(() => HaleyStandardCommands.placeRemindersForTest = null);
    final result = await c.answer('remind me when I get home to check the news at 7 pm');
    expect(result?.spoken, contains('couldn’t verify'));
    expect(launches, isEmpty);
    await c.answer('remind me to check the news at 7 pm');
    expect(launches.single.action, 'android.intent.action.SET_ALARM');
  });

  test('locking while looking up the place sends no reminder action', () async {
    var locked = false, sent = false;
    final reminders = HaleyPlaceReminders(
      places: () async { locked = true; return [{'name': 'Home', 'lat': 1, 'lon': 2}]; },
      arm: (_) async { sent = true; return 'armed'; },
    );
    final result = await runZoned(
      () => reminders.answer('remind me when I get home to feed Nova'),
      zoneValues: {HaleyExperience.lockedZoneKey: () => locked},
    );
    expect(result, contains('Unlock'));
    expect(sent, isFalse);
  });

  test('an ended place-reminder request cannot cancel after its lookup returns', () async {
    final read = Completer<List<Map<String, String>>>();
    final started = Completer<void>();
    var active = true, cancels = 0;
    final reminders = HaleyPlaceReminders(call: (method, [args]) async {
      if (method == 'list') {
        started.complete();
        return read.future;
      }
      cancels++;
      return 'canceled';
    });
    final pending = reminders.answer('cancel my location reminder', active: () => active);
    await started.future;
    active = false;
    read.complete([{'id': 'a', 'task': 'Fixture', 'name': 'Example place'}]);
    expect(await pending, contains('ended'));
    expect(cancels, 0);
  });

  test('list and cancel use a single exact saved reminder', () async {
    final canceled = <Object?>[];
    final reminders = HaleyPlaceReminders(call: (method, [args]) async {
      if (method == 'list') {
        return [
          {'id': 'a', 'task': 'Feed Nova', 'name': 'Home', 'phase': 'armed'},
          {'id': 'b', 'task': 'Take out trash', 'name': 'Home', 'phase': 'posting'},
        ];
      }
      canceled.add(args);
      return 'canceled';
    });
    expect(await reminders.answer('list my location reminders'), contains('delivery not confirmed'));
    expect(await reminders.answer('cancel my location reminder for Home'), contains('More than one'));
    expect(canceled, isEmpty);
    expect(await reminders.answer('cancel my location reminder to feed Nova'), 'Location reminder canceled.');
    expect(canceled, [{'id': 'a'}]);
  });
}
