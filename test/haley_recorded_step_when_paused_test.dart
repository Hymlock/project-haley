import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_continuation.dart';
import 'package:private_agent/services/haley_run.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/haley_both_ways.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  test('saved Steps stay out of a multi-step task on both surfaces', () async {
    final h = await HaleyBothWays.start(binding, standIn: false);
    final prefs = await SharedPreferences.getInstance();
    var reads = 0, statusReads = 0;
    h.answers['haley/sensor_record.status'] = (_) {
      statusReads++;
      return {'step_tracking': false};
    };
    h.answers['haley/sensor_record.buckets'] = (args) {
      reads++;
      final a = args as Map;
      return {'steps_total': [{'start': a['from'], 'n': 2, 'inc': 3709}]};
    };
    const ask = 'how many steps did I take yesterday';
    const multi = 'brain dump: $ask; what time is it';
    for (final wake in [false, true]) {
      HaleyRuns.instance.resetForTest();
      if (wake) {
        await h.card(multi, fresh: false, dispatchFromHome: true);
      } else {
        await h.screen(multi, fresh: false);
      }
      final run = HaleyRuns.instance.runs.firstWhere((r) => r.steps.length == 2);
      for (var i = 0; !run.over && i < 100; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      expect(run.toJson().toString(), isNot(contains('3709 steps')));
      expect(run.steps.map((s) => s.state), [RunState.failed, RunState.done]);
      expect(run.steps.first.note, contains('Ask for saved Steps separately'));
      expect(statusReads, 0);
      expect(reads, 0);
      String? saved;
      for (var i = 0; i < 100; i++) {
        await prefs.reload();
        saved = prefs.getString('haley_runs_v1');
        if (saved?.contains('what time is it') == true) break;
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      expect(saved, contains('what time is it'));
      expect(saved, isNot(contains('3709 steps')));
    }
    await h.screen(ask);
    expect(h.spoken, contains('3709 steps yesterday'));
    expect(await HaleyOpenTurn.read(), isNull);
    await h.card(ask, fresh: false, dispatchFromHome: true);
    expect(h.spoken, contains('3709 steps yesterday'));
    expect(h.result['privateRead'], true);
    expect(await HaleyOpenTurn.read(), isNull);
    expect(reads, 2);
  });

  test('Steps still answers from saved readings while recording is paused', () async {
    final h = await HaleyBothWays.start(binding, standIn: false);
    var buckets = 0;
    var hardwareReads = 0;
    var omitted = 2;
    Map<String, Object?> status = {'step_tracking': false};
    h.answers['haley/sensor_record.status'] = (_) => status;
    h.answers['haley/sensor_record.buckets'] = (args) {
      buckets++;
      final a = args! as Map;
      expect(a['streams'], ['steps_total']);
      return {'steps_total': omitted == 0 ? [] : [{'start': a['from'], 'n': omitted, 'inc': 37}]};
    };
    h.answers['haley/sensor_record.sampleNow'] = (_) { hardwareReads++; return null; };
    for (final run in [h.screen, h.card]) {
      final start = buckets;
      omitted = 2;
      await run('how many steps did I take yesterday');
      expect(buckets, start + 1, reason: h.spoken);
      expect(h.spoken, contains('37 steps yesterday, from the sensor record.'));
      expect(h.spoken, contains('recording is off'));
      expect(h.asked, isEmpty);
      omitted = 0;
      await run('how many steps did I take yesterday');
      expect(buckets, start + 2);
      expect(h.spoken, contains('No steps were saved yesterday.'));
      expect(h.spoken, isNot(contains('0 steps')));
      expect(h.asked, isEmpty);
    }
    status = {'step_tracking': true, 'paused': true};
    omitted = 2;
    await h.screen('how many steps did I take yesterday');
    expect(h.spoken, contains('37 steps yesterday, from the sensor record.'));
    expect(h.spoken, contains('recording is paused'));
    final start = buckets;
    status = {};
    await h.screen('how many steps did I take yesterday');
    expect(buckets, start);
    expect(h.spoken, contains('could not check the Steps record'));
    status = {'step_tracking': false};
    await h.card('how many steps did I take yesterday', unlocked: false);
    expect(buckets, start);
    expect(h.spoken, isNot(contains('37 steps')));
    expect(hardwareReads, 0);
  });
}

