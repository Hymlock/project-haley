import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'haley_calendar.dart';
import 'haley_sealed_prefs.dart';

/// One thing on the owner's calendar.
class CalendarItem {
  const CalendarItem({required this.id, required this.title, this.location, required this.dateTime, this.minutes = 60});

  final String id, title;
  final String? location;
  final DateTime dateTime;
  final int minutes;
}

/// What is coming up in the phone's own calendar. Haley has no calendar of her own (owner, Dec 13:
/// "use the user's calendar and schedule"); what an older copy kept in hers is moved over once.
class CalendarReminderService extends ChangeNotifier {
  CalendarReminderService._();
  static final CalendarReminderService instance = CalendarReminderService._();

  /// What begins within [ahead]. Never asks for the calendar permission, and is empty while the
  /// phone is locked.
  Future<List<CalendarItem>> soon(DateTime now, Duration ahead, {HaleyCalendar? phone}) async {
    final until = now.add(ahead);
    final found = await (phone ?? HaleyCalendar.instance).between(now, until, ask: false);
    return [
      for (final e in found.events ?? const <Map<String, Object?>>[])
        if (e['allDay'] != true && e['begin'] is num && (e['begin'] as num) >= now.millisecondsSinceEpoch)
          CalendarItem(
            id: 'phone_${e['id']}_${e['begin']}',
            title: '${e['title'] ?? ''}'.trim().isEmpty ? 'Something without a name' : '${e['title']}'.trim(),
            location: '${e['where'] ?? ''}'.trim().isEmpty ? null : '${e['where']}'.trim(),
            dateTime: DateTime.fromMillisecondsSinceEpoch((e['begin'] as num).toInt()),
          ),
    ]..sort((a, b) => a.dateTime.compareTo(b.dateTime));
  }

  /// Only when the next thing begins, for a locked phone. Null: nothing, or no permission.
  Future<int?> nextBegin(Duration ahead) async {
    try {
      return await const MethodChannel('haley/calendar').invokeMethod<int>('nextBegin', {'within': ahead.inMilliseconds});
    } on Object {
      return null;
    }
  }

  static const _oldKey = 'jarvis_calendar_items_v1';
  List<Map<String, Object?>> _old = const [];

  /// How many things an older copy's own list still holds.
  int get waiting => _old.length;

  Future<void> load() async {
    try {
      final raw = await HaleySealedPrefs.read(await SharedPreferences.getInstance(), _oldKey);
      final list = raw == null || raw.isEmpty ? const [] : jsonDecode(raw);
      _old = [if (list is List) for (final e in list) if (e is Map && DateTime.tryParse('${e['dateTime']}') != null) e.cast<String, Object?>()];
    } on Object {
      return; // unreadable now (a locked phone): nothing is lost, it is tried again next time
    }
    notifyListeners();
  }

  /// Puts the old list into the phone's calendar, one by one, each taken off the old list only once
  /// the calendar has it. Asks Android for the calendar the first time.
  Future<String> moveOld({HaleyCalendar? phone}) async {
    await load();
    final calendar = phone ?? HaleyCalendar.instance;
    var moved = 0;
    for (final e in [..._old]) {
      final said = await calendar.put(
        title: '${e['title'] ?? ''}'.trim().isEmpty ? 'Something without a name' : '${e['title']}'.trim(),
        start: DateTime.parse('${e['dateTime']}'),
        minutes: (e['durationMinutes'] as num?)?.toInt() ?? 30,
      );
      if (said != null) return moved == 0 ? said : 'I moved $moved to your calendar. The rest are still here. $said';
      _old = [..._old]..remove(e);
      final prefs = await SharedPreferences.getInstance();
      _old.isEmpty ? await prefs.remove(_oldKey) : await HaleySealedPrefs.write(prefs, _oldKey, jsonEncode(_old));
      moved++;
      notifyListeners();
    }
    return moved == 0 ? 'Everything is in your calendar already.' : 'I moved $moved to your calendar.';
  }
}
