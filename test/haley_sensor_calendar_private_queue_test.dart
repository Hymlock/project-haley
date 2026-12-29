import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_continuation.dart';
import 'package:private_agent/services/haley_run.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/haley_both_ways.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  const ask = 'do I walk more on days with meetings';
  test('calendar and Steps comparison stays local and does not enter task history', () async {
    final h = await HaleyBothWays.start(binding, standIn: false);
    final prefs = await SharedPreferences.getInstance();
    var calendarReads = 0;
    h.answers['haley/sensor_record.status'] = (_) => {'step_tracking': true};
    h.answers['haley/calendar.granted'] = (_) => true;
    h.answers['haley/calendar.events'] = (args) {
      calendarReads++;
      final from = (args as Map)['from'] as int;
      return [
        for (var i = 0; i < 3; i++)
          {'id': i, 'begin': from + (i + 1) * 3600000,
           'end': from + (i + 2) * 3600000, 'title': 'Synthetic private event'},
      ];
    };
    h.answers['haley/sensor_record.buckets'] = (_) => {'steps_total': []};

    for (final wake in [false, true]) {
      HaleyRuns.instance.resetForTest();
      final multi = 'brain dump: $ask; what time is it';
      if (wake) {
        await h.card(multi, fresh: false, dispatchFromHome: true);
      } else {
        await h.screen(multi, fresh: false);
      }
      final run = HaleyRuns.instance.runs.firstWhere((r) => r.steps.length == 2);
      for (var i = 0; !run.over && i < 100; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      expect(run.toJson().toString(), isNot(contains('your 3 calendar events')));
      expect(run.steps.map((s) => s.state), [RunState.failed, RunState.done]);
      expect(run.steps.first.note, contains('Ask for a sensor and calendar comparison separately'));
      expect(calendarReads, 0);
      String? saved;
      for (var i = 0; i < 100; i++) {
        await prefs.reload();
        saved = prefs.getString('haley_runs_v1');
        if (saved?.contains(jsonEncode(run.id)) == true) break;
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      expect(saved, contains(jsonEncode(run.id)));
      expect(saved, contains('what time is it'));
      expect(saved, isNot(contains(ask)));
      expect(saved, isNot(contains('your 3 calendar events')));
    }

    await h.screen(ask);
    expect(h.spoken, contains('your 3 calendar events'));
    expect(await HaleyOpenTurn.read(), isNull);
    await h.card(ask, fresh: false, dispatchFromHome: true);
    expect(h.spoken, contains('your 3 calendar events'));
    expect(h.result['privateRead'], true);
    expect(await HaleyOpenTurn.read(), isNull);
    expect(calendarReads, 2);
  });
}
