import 'package:flutter/services.dart';

import 'haley_experience.dart';
import 'haley_place_reminder_words.dart';
import 'haley_sensor_record.dart';

/// Uses the local Android location reminder, never a timed alarm or a model.
final class HaleyPlaceReminders {
  HaleyPlaceReminders({
    Future<List<Map<String, Object?>>> Function()? places,
    Future<String?> Function(Map<String, Object?>)? arm,
    Future<Object?> Function(String, [Object?])? call,
  }) : _places = places ?? HaleySensorRecord.locatedPlaces, _arm = arm ?? _nativeArm, _call = call ?? _nativeCall;

  static final instance = HaleyPlaceReminders();
  static const _channel = MethodChannel('haley/place_reminders');
  final Future<List<Map<String, Object?>>> Function() _places;
  final Future<String?> Function(Map<String, Object?>) _arm;
  final Future<Object?> Function(String, [Object?]) _call;
  static final _list = RegExp(r'^(?:list (?:my |the )?|what are my )location reminders[.!?]*$', caseSensitive: false);
  static final _cancel = RegExp(r'^cancel (?:my |the )?location reminder(?: (?:for |to )?(.+?))?[.!?]*$', caseSensitive: false);

  static bool wants(String text) => _list.hasMatch(text.trim()) || _cancel.hasMatch(text.trim()) ||
      HaleyPlaceReminderWords.containsPlaceCondition(text);

  static Future<String?> _nativeArm(Map<String, Object?> args) async =>
      await _nativeCall('arm', args) as String?;

  static Future<Object?> _nativeCall(String method, [Object? args]) async {
    try {
      return await _channel.invokeMethod<Object?>(method, args);
    } on PlatformException {
      return null;
    } on MissingPluginException {
      return null;
    }
  }

  static const _unlock = 'Unlock your phone to manage location reminders.';

  static const _ended = 'That location reminder request ended. Ask again to check the current reminders.';

  Future<String> answer(String text, {bool Function()? active}) async {
    if (HaleyExperience.locked) return _unlock;
    if (active?.call() == false) return _ended;
    final cancel = _cancel.firstMatch(text.trim());
    if (cancel != null || _list.hasMatch(text.trim())) return _manage(cancel, active);
    final request = HaleyPlaceReminderWords.parse(text);
    if (request == null) {
      return 'Tell me which named place and what to remind you to do. No reminder was set.';
    }
    final placeName = request.place, task = request.task;
    final places = (await _places()).where((p) {
      final name = p['name'], lat = p['lat'], lon = p['lon'];
      return name is String && name.trim().toLowerCase() == placeName.toLowerCase() &&
          lat is num && lat.isFinite && lat.abs() <= 90 &&
          lon is num && lon.isFinite && lon.abs() <= 180;
    }).toList();
    if (HaleyExperience.locked) return _unlock;
    if (active?.call() == false) return _ended;
    if (places.length != 1) {
      return 'I don’t have one saved location named $placeName. No reminder was set.';
    }
    final place = places.single;
    final name = place['name'];
    final answer = await _arm({'name': name, 'lat': place['lat'], 'lon': place['lon'], 'task': task});
    if (HaleyExperience.locked) return 'Unlock your phone to check the location reminder.';
    if (active?.call() == false) return _ended;
    return switch (answer) {
      'armed' => 'Reminder set for your next arrival at $name: $task',
      'already_armed' => 'That reminder for $name is already set.',
      'needs_location' => 'Turn on Precise Location in Permissions and choose Allow all the time for location reminders. No reminder was set.',
      'needs_notifications' => 'Turn on notifications for Haley in Permissions. No reminder was set.',
      'no_fix' => 'I couldn’t confirm a current location to start watching. No reminder was set.',
      'locked' => 'Unlock your phone to set that location reminder.',
      'place_changed' => 'That saved place changed. No reminder was set.',
      'full' => 'The location reminder list is full. No reminder was set.',
      'unavailable' => 'Android couldn’t register that location reminder.',
      _ => 'I couldn’t verify that the location reminder was set.',
    };
  }
  Future<String> _manage(RegExpMatch? cancel, bool Function()? active) async {
    final raw = await _call('list');
    if (raw == 'locked' || HaleyExperience.locked) return _unlock;
    if (active?.call() == false) return _ended;
    if (raw is! List) return 'I couldn’t read your location reminders.';
    final rows = raw.whereType<Map>().where((m) =>
        m['name'] is String && m['task'] is String && m['id'] is String).toList();
    if (rows.isEmpty) return 'You have no location reminders.';
    if (cancel == null) {
      final summaries = rows.map((r) {
        final phase = switch (r['phase']) {
          'armed' => '',
          'blocked' => ' (notification blocked)',
          'location_blocked' => ' (location access turned off)',
          'place_changed' => ' (the saved place changed)',
          'posting' => ' (delivery not confirmed)',
          _ => ' (not active)',
        };
        final task = r['task'], name = r['name'];
        return '$task at $name$phase';
      }).join('; ');
      return 'Location reminders: $summaries.';
    }
    final target = cancel[1]?.trim().toLowerCase();
    final matches = rows.where((r) => target == null ||
        (r['name'] as String).toLowerCase() == target || (r['task'] as String).toLowerCase() == target).toList();
    if (matches.isEmpty) return 'I couldn’t find that location reminder.';
    if (matches.length != 1) return 'Say the exact task to cancel. More than one location reminder matches.';
    final result = await _call('cancel', {'id': matches.single['id']});
    if (HaleyExperience.locked) return _unlock;
    if (active?.call() == false) return _ended;
    return result == 'canceled' ? 'Location reminder canceled.' : 'I couldn’t verify that it was canceled.';
  }

}
