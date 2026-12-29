// Haley's own timers, for a phone whose Clock app will not take one: cancelled, named, extended and
// asked about. The Clock app comes first (haley_clock_phrases_test.dart).
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_name_match.dart';
import 'package:private_agent/services/haley_standard_commands.dart';
import 'package:private_agent/services/haley_timers.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Alerts implements HaleyTimerAlerts {
  bool allow = true;
  bool refuseStop = false;
  final ringing = <int, DateTime>{};
  final stopped = <int>[];
  @override
  Future<bool> start(HaleyTimer t) async {
    if (allow) ringing[t.id] = t.ends;
    return allow;
  }

  @override
  Future<void> stop(int id) async {
    stopped.add(id);
    if (refuseStop) throw StateError('Synthetic timer cancellation refused');
    ringing.remove(id);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  var now = DateTime(2026, 12, 11, 9);
  late _Alerts alerts;
  late HaleyStandardCommands c;
  final sent = <String>[];

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    now = DateTime(2026, 12, 11, 9);
    alerts = _Alerts();
    sent.clear();
    HaleyTimers.known = false;
    c = HaleyStandardCommands(
      launch: (s) async { sent.add(s.action); return !s.action.endsWith('SET_TIMER'); },
      clock: () => now,
      timers: HaleyTimers(alerts: alerts, clock: () => now),
    );
  });

  Future<String> say(String t) async => (await c.answer(t))!.spoken;

  test('set, ask, cancel: the countdown is stopped, not Clock', () async {
    expect(await say('set a timer for 10 minutes'), 'Timer set for 10 minutes. Say cancel the timer to stop it.');
    sent.clear();
    expect(alerts.ringing.values.single, now.add(const Duration(minutes: 10)));
    now = now.add(const Duration(minutes: 3, seconds: 30));
    expect(await say('how much time is left'), '6 minutes and 30 seconds left.');
    for (final t in ['cancel the timer']) {
      expect(await say(t), 'Cancelled the 10 minutes timer.', reason: t);
    }
    expect(alerts.ringing, isEmpty);
    // Nothing of hers left: Clock is asked about a ringing one, said plainly.
    expect(await say('stop the timer'), startsWith('I have no timer of mine running'));
    expect(sent.single, 'android.intent.action.DISMISS_TIMER');
  });

  test('varied ways to name one of several', () async {
    await say('set a timer for 3 minutes for the eggs');
    expect(await say('start a 20 minute timer for pasta'), 'Timer set for 20 minutes for pasta. Say cancel the timer to stop it.');
    now = now.add(const Duration(seconds: 1));
    await say('set a timer for ten minutes');
    expect(await say('cancel the timer'), startsWith('You have 3 timers. Did you mean'));
    expect(HaleyNameMatch.instance.choices, hasLength(4), reason: 'each timer, and all of them');
    expect(alerts.stopped, isEmpty);
    expect(await say('cancel the egg timer'), 'Cancelled the eggs timer.');
    expect(await say('stop the ten minute timer'), 'Cancelled the 10 minutes timer.');
    expect(alerts.ringing.length, 1, reason: '${alerts.ringing}');
    expect(await say('kill the bread timer'), startsWith('I have no timer like that. Running: the pasta timer'));
    expect(await say('delete my pasta timer'), 'Cancelled the pasta timer.');
    expect(alerts.ringing, isEmpty);
  });

  test('named timer never cancels a partial-name match or a different timer', () async {
    await say('set a timer for 3 minutes called kitchen smoke');
    await say('set a timer for 4 minutes called kitchen tea');
    sent.clear();
    expect(await say('cancel the kitchen timer'), contains('no timer like that'));
    expect(alerts.stopped, isEmpty);
    expect(await say('cancel the kitchen tea timer'), 'Cancelled the kitchen tea timer.');
    expect(alerts.ringing.length, 1);
    expect(sent, isEmpty);
  });

  test('a duplicate name prompts to choose one timer, without cancelling any', () async {
    await say('set a timer for 3 minutes called tea');
    await say('set a timer for 4 minutes called tea');
    expect(await say('cancel the tea timer'), contains('Did you mean'));
    expect(alerts.stopped, isEmpty);
    expect(alerts.ringing, hasLength(2));
  });

  test('a stale timer choice cannot stop its replacement even when the ID was reused', () async {
    final list = HaleyTimers(alerts: alerts, clock: () => now);
    await say('set a timer for 3 minutes called tea');
    await say('set a timer for 4 minutes called pasta');
    expect(await say('cancel the timer'), contains('Did you mean'));
    final tea = (await list.active()).first;
    await list.cancel([tea]);
    final replacement = await list.start(const Duration(minutes: 5), 'coffee');
    expect(replacement?.id, tea.id);
    final reply = await HaleyNameMatch.instance.reply('the tea timer');
    expect(reply, contains('timers changed'));
    expect((await list.active()).map((t) => t.label), containsAll(['pasta', 'coffee']));
  });

  test('unknown named Clock timer opens review, never dismisses an unrelated timer', () async {
    expect(await say('cancel the roast timer'), contains('stop'));
    expect(sent, ['android.intent.action.SHOW_TIMERS']);
    expect(alerts.stopped, isEmpty);
  });

  test('an unconfirmed stop keeps the timer and never claims it cancelled', () async {
    final list = HaleyTimers(alerts: alerts, clock: () => now);
    await say('set a timer for 3 minutes called tea');
    alerts.refuseStop = true;
    expect(await say('cancel the tea timer'), contains('could not confirm'));
    expect(alerts.ringing, hasLength(1));
    expect((await list.active()).single.label, 'tea');
  });

  test('cancel all, and a ringing one is stopped', () async {
    await say('set a timer for 1 minute');
    await say('set a timer for 2 minutes called tea');
    expect(await say('cancel all timers'), 'Cancelled 2 timers.');
    await say('set a timer for 1 minute');
    now = now.add(const Duration(minutes: 1, seconds: 5));
    expect(await say('how much time is left on my timer'), contains('is ringing'));
    expect(await say('stop the timer'), 'Stopped the 1 minute timer.');
    expect(alerts.ringing, isEmpty);
  });

  test('add time to a running one', () async {
    await say('set a timer for 5 minutes');
    expect(await say('add 2 minutes to the timer'), 'Added 2 minutes. 7 minutes left.');
    expect(await say('add another five minutes'), 'Added 5 minutes. 12 minutes left.');
    expect(alerts.ringing.values.single, now.add(const Duration(minutes: 12)));
  });

  test('neither Clock nor the phone takes it: said plainly', () async {
    alerts.allow = false;
    expect(await say('set a timer for 10 minutes'), 'The Clock app did not take the timer.');
    expect(sent.single, 'android.intent.action.SET_TIMER');
  });

  test('after a restart the running timers come back, ended ones are not rescheduled', () async {
    final before = HaleyTimers(alerts: alerts, clock: () => now);
    await before.start(const Duration(minutes: 30), 'the roast');
    await before.start(const Duration(minutes: 2), 'tea');
    // The phone restarts five minutes later: a new process, nothing scheduled.
    now = now.add(const Duration(minutes: 5));
    final fresh = _Alerts();
    HaleyTimers.known = false;
    final after = HaleyTimers(alerts: fresh, clock: () => now);
    expect(await after.restore(), 1);
    expect(fresh.ringing.values.single, DateTime(2026, 12, 11, 9, 30));
    expect(HaleyTimers.known, isTrue);
    expect((await after.running()).single.label, 'roast');
  });
}
