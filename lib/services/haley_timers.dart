// Haley's own countdown timers (Dec 11: "cancel the timer" could only stop a ringing Clock
// timer, because Android gives no intent to stop a Clock countdown). Built on the
// flutter_local_notifications package Haley already carries: a silent countdown notification
// while it runs, an exact alarm-clock notification that rings with the alarm sound at the end,
// and one cancel for both. The list is kept in shared preferences, so the screen and the wake
// card see the same timers. Where the phone refuses exact alarms, the caller falls back to the
// Clock app as before.
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:timezone/timezone.dart' as tz;

/// One running (or ringing) timer.
class HaleyTimer {
  const HaleyTimer(this.id, this.ends, this.label, this.secs, {this.inClock = false, this.alarm = false, this.held});
  final int id;
  final DateTime ends;
  final String? label;
  /// The length it was set for ("the ten minute timer").
  final int secs;
  /// The phone's Clock app counts and rings this one; kept here only to say what is left.
  final bool inClock;
  /// An alarm for a date, which the Clock app cannot be asked for.
  final bool alarm;
  /// Seconds left while it is paused in the Clock app.
  final int? held;

  Map<String, Object?> toJson() => {'id': id, 'ends': ends.millisecondsSinceEpoch, if (label != null) 'label': label, 'secs': secs,
        if (inClock) 'clock': true, if (alarm) 'alarm': true, if (held != null) 'held': held};
  static HaleyTimer? fromJson(Object? j) {
    if (j is! Map) return null;
    final id = j['id'], ends = j['ends'];
    if (id is! int || ends is! int) return null;
    final label = j['label'];
    final secs = j['secs'];
    return HaleyTimer(id, DateTime.fromMillisecondsSinceEpoch(ends), label is String && label.isNotEmpty ? label : null,
        secs is int ? secs : 0, inClock: j['clock'] == true, alarm: j['alarm'] == true, held: j['held'] is int ? j['held'] as int : null);
  }
}

/// What actually rings: the notification plugin on the phone, a fake in tests.
abstract class HaleyTimerAlerts {
  /// Starts the countdown and schedules the ring; false when the phone will not ring on time.
  Future<bool> start(HaleyTimer t);
  Future<void> stop(int id);
}

class HaleyTimers {
  HaleyTimers({HaleyTimerAlerts? alerts, DateTime Function()? clock})
      : _alerts = alerts ?? _NotificationAlerts(),
        _clock = clock ?? DateTime.now;

  static final HaleyTimers instance = HaleyTimers();
  static const _key = 'haley_timers_v1';
  // A timer that rang stays stoppable this long ("stop the timer" while it rings).
  static const ringFor = Duration(minutes: 10);

  final HaleyTimerAlerts _alerts;
  final DateTime Function() _clock;

  Future<List<HaleyTimer>> _load() async {
    final p = await SharedPreferences.getInstance();
    await p.reload();
    final raw = p.getString(_key);
    if (raw == null) return [];
    try {
      final now = _clock();
      return [
        for (final j in jsonDecode(raw) as List)
          if (HaleyTimer.fromJson(j) case final t? when t.ends.add(t.held == null ? ringFor : const Duration(days: 1)).isAfter(now)) t
      ];
    } catch (_) {
      return [];
    }
  }

  Future<bool> _save(List<HaleyTimer> all) async {
    final p = await SharedPreferences.getInstance();
    return p.setString(_key, jsonEncode([for (final t in all) t.toJson()]));
  }

  /// Timers still counting down, soonest first.
  Future<List<HaleyTimer>> running() async =>
      [for (final t in await active()) if (t.held == null && t.ends.isAfter(_clock())) t]..sort((a, b) => a.ends.compareTo(b.ends));

  /// Timers counting down or ringing.
  Future<List<HaleyTimer>> active() async => [for (final t in await _load()) if (!t.alarm) t]..sort((a, b) => a.ends.compareTo(b.ends));

  /// Haley's own dated alarms, waiting or ringing, soonest first.
  Future<List<HaleyTimer>> alarms() async => [for (final t in await _load()) if (t.alarm) t]..sort((a, b) => a.ends.compareTo(b.ends));

  /// Remembers a timer the Clock app took.
  Future<HaleyTimer> noteClock(Duration length, String? label) async {
    final all = await _load();
    final t = HaleyTimer(_freeId(all), _clock().add(length), _name(label), length.inSeconds, inClock: true);
    await _save([...all, t]);
    known = true;
    return t;
  }

  /// A Clock timer was paused, or set going again.
  Future<void> hold(HaleyTimer t, bool pause) async {
    if (pause == (t.held != null)) return;
    final now = _clock(), left = t.held ?? t.ends.difference(now).inSeconds;
    await _save([
      for (final x in await _load())
        x.id == t.id ? HaleyTimer(t.id, now.add(Duration(seconds: left)), t.label, t.secs, inClock: t.inClock, held: pause ? left : null) : x
    ]);
  }

  static const _clockKey = 'haley_clock_timers_v1';

  /// Whether this phone's Clock timers can be stopped by voice: null until one was tried.
  Future<bool?> clockObeys() async {
    final p = await SharedPreferences.getInstance();
    await p.reload();
    return p.getBool(_clockKey);
  }

  Future<void> setClockObeys(bool yes) async => (await SharedPreferences.getInstance()).setBool(_clockKey, yes);

  static const _toldKey = 'haley_dated_alarm_told_v1';

  /// True the first time only: the owner is told once how an alarm of Haley's own rings.
  Future<bool> firstDatedAlarm() async {
    final p = await SharedPreferences.getInstance();
    if (p.getBool(_toldKey) == true) return false;
    await p.setBool(_toldKey, true);
    return true;
  }

  int _freeId(List<HaleyTimer> all) {
    var id = 7100 + (_clock().millisecondsSinceEpoch ~/ 1000) % 100000;
    while (all.any((t) => t.id == id)) {
      id++; // two set in the same second
    }
    return id;
  }

  static String? _name(String? label) {
    final name = label?.trim().replaceFirst(RegExp(r'^(?:the|my|a|an) ', caseSensitive: false), '');
    return name == null || name.isEmpty ? null : name;
  }

  /// An alarm of Haley's own for a date; null when the phone will not ring it on time.
  Future<HaleyTimer?> startAlarm(DateTime at, String? label) => _begin(at, label, at.difference(_clock()).inSeconds, true);

  /// Starts one; null when the phone will not ring it on time (the caller uses Clock then).
  Future<HaleyTimer?> start(Duration length, String? label) => _begin(_clock().add(length), label, length.inSeconds, false);

  Future<HaleyTimer?> _begin(DateTime ends, String? label, int secs, bool alarm) async {
    final all = await _load();
    final t = HaleyTimer(_freeId(all), ends, _name(label), secs, alarm: alarm);
    bool ok;
    try {
      ok = await _alerts.start(t);
    } catch (e) {
      debugPrint('Haley timer not scheduled: $e');
      ok = false;
    }
    if (!ok) return null;
    await _save([...all, t]);
    if (!alarm) known = true;
    return t;
  }

  static bool sameTimer(HaleyTimer a, HaleyTimer b) =>
      a.id == b.id && a.ends == b.ends && a.label == b.label && a.secs == b.secs &&
      a.inClock == b.inClock && a.alarm == b.alarm && a.held == b.held;

  /// Only removes records for confirmed stops. Clock records reach this
  /// method after the caller confirms the exact Android notification action.
  Future<Set<int>> cancel(Iterable<HaleyTimer> which) async {
    final before = await _load();
    final stopped = <HaleyTimer>[];
    for (final target in which) {
      if (stopped.any((t) => t.id == target.id) ||
          !before.any((t) => sameTimer(t, target))) continue;
      try {
        if (!target.inClock) await _alerts.stop(target.id);
        stopped.add(target);
      } on Object {
        // Retain the unsettled timer so the owner can still find it.
      }
    }
    if (stopped.isEmpty) return {};
    final left = [for (final t in await _load()) if (!stopped.any((s) => sameTimer(t, s))) t];
    try {
      if (!await _save(left)) return {};
    } on Object {
      return {};
    }
    known = left.any((t) => !t.alarm);
    return {for (final t in stopped) t.id};
  }
  /// After a restart or an update: the ring of each running timer is scheduled again (the
  /// notification plugin's boot receiver already brought it back; this also covers an update) and
  /// its countdown is shown again. Timers that ended while the phone was off are left to ring.
  Future<int> restore() async {
    final all = [for (final t in [...await running(), ...await alarms()]) if (!t.inClock && t.ends.isAfter(_clock())) t];
    var n = 0;
    for (final t in all) {
      try {
        if (await _alerts.start(t)) n++;
      } catch (e) {
        debugPrint('Haley timer not restored: $e');
      }
    }
    known = (await active()).isNotEmpty;
    return n;
  }

  /// Whether this side last saw a timer of Haley's, so a bare "add five minutes" can mean it
  /// without a disk read in the word matcher.
  static bool known = false;

  /// Moves one timer's end by [by] (more time, or less).
  Future<HaleyTimer?> extend(HaleyTimer t, Duration by) async {
    final ends = t.ends.add(by);
    if (!ends.isAfter(_clock())) return null;
    if (!(await cancel([t])).contains(t.id)) return null;
    final moved = HaleyTimer(t.id, ends, t.label, t.secs + by.inSeconds);
    try {
      if (!await _alerts.start(moved)) return null;
    } catch (_) {
      return null;
    }
    await _save([...await _load(), moved]);
    known = true;
    return moved;
  }
}

class _NotificationAlerts implements HaleyTimerAlerts {
  final _plugin = FlutterLocalNotificationsPlugin();
  bool _ready = false;

  Future<AndroidFlutterLocalNotificationsPlugin?> _android() async {
    if (!_ready) {
      await _plugin.initialize(settings: const InitializationSettings(android: AndroidInitializationSettings('ic_haley')));
      _ready = true;
    }
    return _plugin.resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>();
  }

  String _title(HaleyTimer t) => t.alarm ? t.label ?? 'Alarm' : t.label == null ? 'Timer' : 'Timer: ${t.label}';

  @override
  Future<bool> start(HaleyTimer t) async {
    final android = await _android();
    if (android == null) return false;
    if (await android.canScheduleExactNotifications() != true) return false;
    // The ring: alarm sound on the alarm stream, repeating until stopped (or 10 minutes).
    await _plugin.zonedSchedule(
      id: t.id,
      title: _title(t),
      body: '${t.alarm ? 'Your alarm' : 'Time is up'}. Tap or swipe this away, or say "stop the ${t.alarm ? 'alarm' : 'timer'}".',
      scheduledDate: tz.TZDateTime.from(t.ends, tz.UTC),
      androidScheduleMode: AndroidScheduleMode.alarmClock,
      notificationDetails: NotificationDetails(
        android: AndroidNotificationDetails(
          'haley_timer_ring', 'Timers ringing',
          channelDescription: 'Haley\'s timers when they finish',
          importance: Importance.max,
          priority: Priority.max,
          category: AndroidNotificationCategory.alarm,
          audioAttributesUsage: AudioAttributesUsage.alarm,
          sound: const UriAndroidNotificationSound('content://settings/system/alarm_alert'),
          additionalFlags: Int32List.fromList([4]), // FLAG_INSISTENT: repeats the sound
          timeoutAfter: HaleyTimers.ringFor.inMilliseconds,
        ),
      ),
    );
    // The countdown, silent, while it runs; the ring replaces it (same id).
    if (!t.alarm) {
      await _plugin.show(
        id: t.id,
        title: _title(t),
        body: 'Say "cancel the timer" to stop it.',
        notificationDetails: NotificationDetails(
          android: AndroidNotificationDetails(
            'haley_timer_count', 'Timers counting down',
            channelDescription: 'Haley\'s running timers',
            importance: Importance.low,
            priority: Priority.low,
            ongoing: true,
            onlyAlertOnce: true,
            playSound: false,
            enableVibration: false,
            usesChronometer: true,
            chronometerCountDown: true,
            when: t.ends.millisecondsSinceEpoch,
            showWhen: true,
          ),
        ),
      );
    }
    // Shake or flip to stop it, when that switch is on (the native side checks it).
    try {
      await _gestures.invokeMethod<bool>('schedule', {'id': t.id, 'ends': t.ends.millisecondsSinceEpoch});
    } on Object {
      // Not on this engine or build: the ring works as before.
    }
    return true;
  }

  static const _gestures = MethodChannel('haley/timer_gestures');

  @override
  Future<void> stop(int id) async {
    await _android();
    await _plugin.cancel(id: id);
    try {
      await _gestures.invokeMethod<bool>('cancel', {'id': id});
    } on Object {
      // Nothing scheduled here.
    }
  }
}
