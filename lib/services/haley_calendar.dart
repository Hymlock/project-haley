import 'package:flutter/services.dart';
import 'package:permission_handler/permission_handler.dart';

import 'haley_name_match.dart';
import 'haley_undo.dart';

/// One resolved app target for the screen, wake card, and a remembered choice.
/// This is a launch, not permission to read or edit any calendar event.
enum HaleyCalendarTarget {
  phone('calendar-app', 'Opening your calendar.',
      "I couldn't find a calendar app to open on this phone."),
  google('google-calendar', 'Opening Google Calendar.',
      "I couldn't open Google Calendar on this phone.");

  const HaleyCalendarTarget(this.launchKind, this.opening, this.unavailable);
  final String launchKind;
  final String opening;
  final String unavailable;

  static HaleyCalendarTarget? fromOrder(String said) {
    if (!HaleyCalendar.opensApp(said)) return null;
    return HaleyCalendar.opensGoogle(said) ? google : phone;
  }
}
/// The owner's own calendar on the phone (haley/calendar -> Android's calendar provider, the store
/// every calendar app shows). Events are read, added, moved and removed there, with no app opened.
class HaleyCalendar {
  HaleyCalendar({MethodChannel? channel, DateTime Function()? now, Future<bool> Function()? ask})
      : _channel = channel ?? const MethodChannel('haley/calendar'),
        _now = now ?? DateTime.now,
        _ask = ask ?? _askAndroid;
  static final instance = HaleyCalendar();

  final MethodChannel _channel;
  final DateTime Function() _now;
  final Future<bool> Function() _ask;

  /// Android's own permission dialog, which only Haley's screen can show. The card outside
  /// the app has no screen of its own, so there it answers "denied" and she says how to allow it.
  static Future<bool> _askAndroid() async {
    try {
      return (await Permission.calendarFullAccess.request()).isGranted;
    } on Object {
      return false;
    }
  }

  static final _permissionRequest = RegExp(
    r"^(?:please\s+|can you\s+|could you\s+)*(?:(?:turn on|enable|activate)\s+(?:my\s+|the\s+)?calendar(?:\s+(?:access|permissions?))?|(?:open|show|show me|pull up)\s+(?:my\s+|the\s+)?calendar\s+(?:access|permissions?))(?:\s+please)?[?.!]*$",
    caseSensitive: false,
  );
  static bool wantsPermissionSettings(String words) => _permissionRequest.hasMatch(words.trim());

  static const permissionInstructions =
      "Open Android App info for Haley, tap Permissions, then Calendar.";
  /// A change to the calendar in words no route could read: what is missing, never a flat refusal.
  static const unclear = 'Tell me what it is and when, for example "add dentist appointment on Friday at 2 PM" or "move lunch to 1 PM". Nothing was changed.';

  static const permissionOpening = "In Haley's Android App info, tap Permissions, then Calendar.";
  static const accessOffer = 'Calendar access is off. Turn on Calendar for Haley in Permissions.';

  Future<String> openPermissionSettings() async {
    try {
      final page = await const MethodChannel('com.local.haley/permission_setup')
          .invokeMethod<String>('open', 'calendar');
      if (page == 'appInfo') return permissionOpening;
    } on PlatformException {
      // Android may refuse an activity launch; do not claim it opened.
    } on MissingPluginException {
      // Not available off the phone.
    }
    return permissionInstructions;
  }

  static const _days = ['monday', 'tuesday', 'wednesday', 'thursday', 'friday', 'saturday', 'sunday'];
  static const _months = ['january', 'february', 'march', 'april', 'may', 'june', 'july', 'august', 'september',
      'october', 'november', 'december'];
  static const _ord = {'first': 1, 'second': 2, 'third': 3, 'fourth': 4, 'fifth': 5, 'sixth': 6, 'seventh': 7,
      'eighth': 8, 'ninth': 9, 'tenth': 10, 'eleventh': 11, 'twelfth': 12, 'thirteenth': 13, 'fourteenth': 14,
      'fifteenth': 15, 'sixteenth': 16, 'seventeenth': 17, 'eighteenth': 18, 'nineteenth': 19, 'twentieth': 20,
      'thirtieth': 30};
  static const _counts = {'one': 1, 'two': 2, 'three': 3, 'four': 4, 'five': 5, 'six': 6, 'seven': 7, 'eight': 8,
      'nine': 9, 'ten': 10, 'a couple of': 2, 'a few': 3};

  /// "Open my calendar" (and launch, start, pull up, bring up, go to): the phone's calendar
  /// app, not a reading. Haley's own calendar sheet is named as hers.
  static bool opensApp(String said) => RegExp(
          r"^(?:please\s+|can you\s+|could you\s+)*(?:open|launch|start|pull up|bring up|go to)\s+(?:up\s+)?(?:my\s+|the\s+)?(?:google\s+)?calendar(?:\s+app)?(?:\s+please)?[?.!]*$",
          caseSensitive: false)
      .hasMatch(said.trim());

  /// "Open Google Calendar": that app by name (com.google.android.calendar on the panel), never
  /// another calendar in its place. "Open my calendar" is the default one.
  static bool opensGoogle(String said) => opensApp(said) && RegExp(r'\bgoogle\b', caseSensitive: false).hasMatch(said);

  /// A question about what is planned on a day, without the word calendar ("what do I have
  /// on Friday", "am I free on December 12th", "anything planned tomorrow").
  static bool asksAboutDay(String said) {
    final w = said.toLowerCase();
    final asks = RegExp(r"\b(?:what do i have|what have i got|do i have anything|have i got anything|anything (?:on|planned|scheduled)|am i (?:free|busy|booked)|what(?:'?s| is| have i got| do i have) (?:coming up|coming|happening|going on|next)(?: for me)?|what(?:'s| is) planned|what(?:'s| is) (?:on )?(?:for|on) (?:today|tonight|tomorrow)|my (?:plans|day))\b").hasMatch(w);
    if (!asks) return false;
    return RegExp(r"\b(?:today|tonight|tomorrow|yesterday|week|weekend|month|days?|morning|afternoon|evening|monday|tuesday|wednesday|thursday|friday|saturday|sunday|january|february|march|april|may|june|july|august|september|october|november|december|\d{1,2}(?:st|nd|rd|th)?)\b").hasMatch(w) ||
        w.contains('my day') || w.contains('my plans');
  }

  /// A day named by date: "December 12", "Dec 12th", "the 12th of December", "12/15", "on the 15th".
  DateTime? _date(String w, DateTime today) {
    int? month, day;
    final mon = r'(jan(?:uary)?|feb(?:ruary)?|mar(?:ch)?|apr(?:il)?|may|june?|july?|aug(?:ust)?|sep(?:t(?:ember)?)?|oct(?:ober)?|nov(?:ember)?|dec(?:ember)?)';
    final ordWords = _ord.keys.join('|');
    var m = RegExp('\\b$mon\\.?\\s+(?:the\\s+)?(\\d{1,2}|$ordWords)(?:st|nd|rd|th)?\\b').firstMatch(w);
    m ??= RegExp('\\b(?:the\\s+)?(\\d{1,2}|$ordWords)(?:st|nd|rd|th)?\\s+of\\s+$mon\\b').firstMatch(w);
    if (m != null) {
      final a = m.group(1)!, b = m.group(2)!;
      final monthWord = RegExp('^$mon\$').hasMatch(a) ? a : b;
      final dayWord = identical(monthWord, a) ? b : a;
      month = _months.indexWhere((x) => x.startsWith(monthWord.substring(0, 3))) + 1;
      day = int.tryParse(dayWord) ?? _ord[dayWord];
    } else {
      final n = RegExp(r'\b(\d{1,2})/(\d{1,2})\b').firstMatch(w);
      if (n != null) {
        month = int.parse(n.group(1)!);
        day = int.parse(n.group(2)!);
      } else {
        final t = RegExp('\\b(?:on\\s+)?the\\s+(\\d{1,2}|$ordWords)(?:st|nd|rd|th)?\\b').firstMatch(w);
        if (t == null) return null;
        day = int.tryParse(t.group(1)!) ?? _ord[t.group(1)!];
        if (day == null) return null;
        month = today.month;
        // "The 3rd" said on the 20th is next month's.
        if (day < today.day) {
          final next = DateTime(today.year, today.month + 1, day);
          return next.day == day ? next : null;
        }
      }
    }
    if (month < 1 || month > 12 || day == null || day < 1 || day > 31) return null;
    var year = today.year;
    var d = DateTime(year, month, day);
    if (d.month != (month - 1) % 12 + 1) return null; // February 31 and the like
    if (d.isBefore(_plus(today, -1)) && !w.contains('last ')) d = DateTime(year + 1, month, day);
    return d;
  }

  /// [d] moved by whole calendar days (the clock change does not shift it off midnight).
  static DateTime _plus(DateTime d, int days) => DateTime(d.year, d.month, d.day + days);

  /// How many days the month has.
  static int _daysIn(int year, int month) => DateTime(year, month + 1, 0).day;

  static String _dateName(DateTime d) =>
      'On ${_days[d.weekday - 1][0].toUpperCase()}${_days[d.weekday - 1].substring(1)}, '
      '${_months[d.month - 1][0].toUpperCase()}${_months[d.month - 1].substring(1)} ${d.day}';

  /// The days the words ask about: (first day, number of days, how to name them).
  ({DateTime from, int days, String name}) range(String said) {
    final w = said.toLowerCase();
    final today = DateTime(_now().year, _now().month, _now().day);
    if (w.contains('day after tomorrow')) return (from: _plus(today, 2), days: 1, name: 'The day after tomorrow');
    if (w.contains('yesterday')) return (from: _plus(today, -1), days: 1, name: 'Yesterday');
    final inDays = RegExp(r'\bin (\d{1,2}|one|two|three|four|five|six|seven|eight|nine|ten|a couple of|a few) days\b').firstMatch(w);
    if (inDays != null) {
      final n = int.tryParse(inDays.group(1)!) ?? _counts[inDays.group(1)!]!;
      final d = _plus(today, n);
      return (from: d, days: 1, name: _dateName(d));
    }
    final next = RegExp(r'\b(?:next|coming) (\d{1,2}|two|three|four|five|six|seven|eight|nine|ten|a couple of|a few) days\b').firstMatch(w);
    if (next != null) {
      final n = int.tryParse(next.group(1)!) ?? _counts[next.group(1)!]!;
      return (from: today, days: n, name: 'In the next $n days');
    }
    if (w.contains('next month')) {
      final first = DateTime(today.year, today.month + 1, 1);
      return (from: first, days: _daysIn(first.year, first.month), name: 'Next month');
    }
    if (w.contains('this month')) {
      return (from: today, days: _daysIn(today.year, today.month) - today.day + 1, name: 'For the rest of this month');
    }
    final dated = _date(w, today);
    if (dated != null) return (from: dated, days: 1, name: _dateName(dated));
    if (w.contains('tomorrow')) return (from: _plus(today, 1), days: 1, name: 'Tomorrow');
    if (w.contains('next week')) {
      final monday = _plus(today, 8 - today.weekday);
      return (from: monday, days: 7, name: 'Next week');
    }
    if (w.contains('weekend')) {
      final saturday = _plus(today, (6 - today.weekday) % 7);
      return (from: saturday, days: 2, name: 'This weekend');
    }
    if (RegExp(r'\b(this|the) week\b|\bnext (few|seven|7) days\b|\bcoming up\b|\bupcoming\b').hasMatch(w)) {
      return (from: today, days: 7, name: 'In the next seven days');
    }
    for (var i = 0; i < 7; i++) {
      if (RegExp('\\b${_days[i]}\\b').hasMatch(w)) {
        var ahead = (i + 1 - today.weekday) % 7;
        if (ahead == 0 && w.contains('next ')) ahead = 7;
        final day = _plus(today, ahead);
        return (from: day, days: 1, name: 'On ${_days[i][0].toUpperCase()}${_days[i].substring(1)}');
      }
    }
    return (from: today, days: 1, name: 'Today');
  }

  static String _clock(DateTime t) {
    final h = t.hour % 12 == 0 ? 12 : t.hour % 12;
    final m = t.minute == 0 ? '' : ':${t.minute.toString().padLeft(2, '0')}';
    return '$h$m ${t.hour < 12 ? 'AM' : 'PM'}';
  }

  /// What is on the calendar for the days [said] asks about, in words to say.
  /// The next event in the coming 60 days whose title holds [name] (every word of it), for
  /// "move my dentist appointment": its id opens it in the Calendar app, where the owner edits
  /// or deletes it. Nothing is changed here. [error] says why there is no event.
  Future<({int? id, String title, DateTime? begin, bool allDay, String? error})> findEvent(String name, {DateTime? on}) async {
    const none = (id: null, title: '', begin: null, allDay: false);
    bool granted;
    try {
      granted = await _channel.invokeMethod<bool>('granted') ?? false;
    } on MissingPluginException {
      return (id: none.id, title: none.title, begin: none.begin, allDay: false, error: 'I can look in your calendar only on the phone.');
    } on PlatformException {
      granted = false;
    }
    if (!granted) {
      return (id: none.id, title: none.title, begin: none.begin, allDay: false,
          error: 'I am not allowed to read your calendar yet. Turn on Calendar for Haley in Android\'s app permissions.');
    }
    final from = DateTime(_now().year, _now().month, _now().day);
    final List<Object?>? raw;
    try {
      raw = await _channel.invokeMethod<List<Object?>>('events', {
        'from': from.millisecondsSinceEpoch,
        'to': _plus(from, 60).millisecondsSinceEpoch - 1,
      });
    } on PlatformException catch (e) {
      return (id: none.id, title: none.title, begin: none.begin, allDay: false,
          error: e.code == 'LOCKED' ? 'Unlock your phone first.' : 'I could not read your calendar just now.');
    } on MissingPluginException {
      return (id: none.id, title: none.title, begin: none.begin, allDay: false, error: 'I could not read your calendar just now.');
    }
    final words = name.toLowerCase().split(RegExp(r'\s+')).where((w) => w.length > 1).toList();
    for (final e in (raw ?? const []).whereType<Map>()) {
      final title = '${e['title'] ?? ''}'.trim();
      final lower = title.toLowerCase();
      if (title.isEmpty || e['id'] is! num || e['begin'] is! num || !words.every(lower.contains)) continue;
      final allDay = e['allDay'] == true;
      final at = DateTime.fromMillisecondsSinceEpoch((e['begin'] as num).toInt(), isUtc: allDay);
      if (on != null && (at.year != on.year || at.month != on.month || at.day != on.day)) continue;
      _length = e['end'] is num ? Duration(milliseconds: (e['end'] as num).toInt() - (e['begin'] as num).toInt()) : const Duration(hours: 1);
      return (id: (e['id'] as num).toInt(), title: title,
          begin: DateTime.fromMillisecondsSinceEpoch((e['begin'] as num).toInt(), isUtc: allDay), allDay: allDay, error: null);
    }
    return (id: none.id, title: none.title, begin: none.begin, allDay: false,
        error: 'I could not find "$name" on your calendar in the next two months. Nothing was changed.');
  }

  /// How long the event [findEvent] found last is.
  Duration _length = const Duration(hours: 1);

  static const _changed = 'Say "undo" to take that back.';

  static String _why(String code) => switch (code) {
        'LOCKED' => 'Unlock your phone first.',
        'GONE' => 'That event is not on your calendar any more.',
        _ => 'Your calendar did not take that. Nothing was changed.',
      };

  /// Whether events may be changed here, asking Android the first time.
  Future<bool> _mayWrite() async => await _channel.invokeMethod<bool>('mayWrite') ?? false;

  static int _ms(DateTime d, bool allDay) => (allDay ? DateTime.utc(d.year, d.month, d.day) : d).millisecondsSinceEpoch;

  /// Puts a new event in the calendar. Null when it cannot be done from here (no permission, no
  /// calendar to add to): the caller opens the Calendar app's own form instead.
  Future<String?> add({required String title, required DateTime start, required bool allDay, required String said, String? calendar}) async {
    try {
      if (!await _mayWrite()) return null;
      final all = (await _channel.invokeListMethod<Object?>('calendars') ?? const []).whereType<Map>().toList();
      if (all.isEmpty) return null;
      String name(Map c) => '${c['name']}'.trim().isEmpty ? '${c['account']}' : '${c['name']}'.trim();
      final names = HaleyNameMatch.unique([for (final c in all) name(c)]);
      Future<String> into(String pick) async {
        final event = {
          'calendar': all[names.indexOf(pick)]['id'], 'title': title, 'allDay': allDay, 'begin': _ms(start, allDay),
          'end': allDay ? _ms(_plus(start, 1), true) : _ms(start.add(const Duration(hours: 1)), false),
          if (!allDay) 'remind': 30,
        };
        final int? id;
        try {
          id = await _channel.invokeMethod<int>('add', event);
        } on PlatformException catch (e) {
          return 'I could not add $title. ${_why(e.code)}';
        }
        HaleyUndo.instance.did(() => _off(id, title));
        return 'Added $title, $said, to ${names.length == 1 ? 'your calendar' : 'the $pick calendar'}'
            '${allDay ? '' : ', with a reminder 30 minutes before'}. $_changed';
      }

      if (names.length == 1) return await into(names.single);
      if (calendar != null) {
        final hits = [for (final n in names) if (HaleyNameMatch.plain(n).contains(HaleyNameMatch.plain(calendar))) n];
        if (hits.isEmpty) return 'I could not find a calendar called $calendar that I can add to. You have ${names.join(', ')}.';
        return hits.length == 1 ? await into(hits.single) : await HaleyNameMatch.instance.choose('event_calendar', calendar, hits, into);
      }
      final main = [for (var i = 0; i < all.length; i++) if (all[i]['primary'] == true) names[i]];
      return await HaleyNameMatch.instance.choose('event_calendar', 'my calendar', names, into, sure: main.length == 1 ? main.single : null);
    } on PlatformException catch (e) {
      return e.code == 'LOCKED' ? _why(e.code) : null;
    } on MissingPluginException {
      return null;
    }
  }

  /// Adds one thing from Haley's old list to the owner's main calendar, as it was and with no
  /// reminder. Null when it is in; else what to say.
  Future<String?> put({required String title, required DateTime start, required int minutes}) async {
    try {
      if (!await _mayWrite()) return 'Calendar access is off. $permissionInstructions';
      final all = (await _channel.invokeListMethod<Object?>('calendars') ?? const []).whereType<Map>().toList();
      if (all.isEmpty) return 'There is no calendar on this phone I can add to.';
      final to = all.firstWhere((c) => c['primary'] == true, orElse: () => all.first);
      await _channel.invokeMethod<int>('add', {
        'calendar': to['id'], 'title': title, 'allDay': false, 'begin': _ms(start, false), 'end': _ms(start.add(Duration(minutes: minutes)), false),
      });
      return null;
    } on PlatformException catch (e) {
      return _why(e.code);
    } on MissingPluginException {
      return 'I can reach your calendar only on the phone.';
    }
  }

  /// Takes one event off, as an undo or a redo.
  Future<Undone> _off(int? id, String title) async {
    try {
      final was = await _channel.invokeMapMethod<Object?, Object?>('remove', {'id': id});
      return Undone.done('I took $title off your calendar.', redo: () => _back(was, title));
    } on PlatformException catch (e) {
      return e.code == 'GONE' ? const Undone.gone('That event is already gone.') : Undone.failed(_why(e.code));
    }
  }

  Future<Undone> _back(Map<Object?, Object?>? was, String title) async {
    try {
      final id = await _channel.invokeMethod<int>('putBack', {'event': was});
      return Undone.done('$title is back on your calendar.', redo: () => _off(id, title));
    } on PlatformException catch (e) {
      return Undone.failed(_why(e.code));
    }
  }

  /// Removes the next event called [name], or moves it: to [day], to [time] (minutes after midnight),
  /// or both. Null when it has to be done in the Calendar app (no permission, a repeating event, one
  /// with guests, a calendar that is only shared to look at).
  Future<String?> change(String name, {required bool remove, DateTime? on, DateTime? day, int? time}) async {
    try {
      if (!await _mayWrite()) return null;
      final e = await findEvent(name, on: on);
      if (e.id == null) return e.error ?? 'Nothing was changed.';
      final begin = e.begin!, was = whenSaid(begin, e.allDay);
      if (remove) {
        final row = await _channel.invokeMapMethod<Object?, Object?>('remove', {'id': e.id});
        HaleyUndo.instance.did(() => _back(row, e.title));
        return 'I took ${e.title}, $was, off your calendar. $_changed';
      }
      if (day == null && time == null) return 'Say when to move ${e.title} to. It is on $was now.';
      final d = day ?? begin;
      final allDay = e.allDay && time == null;
      final minutes = allDay ? 0 : time ?? begin.hour * 60 + begin.minute;
      final at = DateTime(d.year, d.month, d.day, minutes ~/ 60, minutes % 60);
      final length = e.allDay && !allDay ? const Duration(hours: 1) : _length;
      final from = {'id': e.id, 'allDay': e.allDay, 'begin': begin.millisecondsSinceEpoch, 'end': begin.add(_length).millisecondsSinceEpoch};
      final to = {'id': e.id, 'allDay': allDay, 'begin': _ms(at, allDay), 'end': _ms(at, allDay) + length.inMilliseconds};
      Future<Undone> go(Map<String, Object?> there, Map<String, Object?> back, String say, String sayBack) async {
        try {
          await _channel.invokeMethod<Object?>('move', {...there, 'from': back['begin']});
          return Undone.done(say, redo: () => go(back, there, sayBack, say));
        } on PlatformException catch (e) {
          return switch (e.code) {
            'GONE' => const Undone.gone('That event is gone.'),
            'MOVED' => const Undone.gone('That event was moved since, so I left it.'),
            _ => Undone.failed(_why(e.code)),
          };
        }
      }

      await _channel.invokeMethod<Object?>('move', to);
      final now = whenSaid(at, allDay);
      HaleyUndo.instance.did(() => go(from, to, 'I moved ${e.title} back to $was.', 'I moved ${e.title} to $now.'));
      return 'I moved ${e.title} from $was to $now. $_changed';
    } on PlatformException catch (e) {
      return const {'SERIES', 'GUESTS', 'READONLY', 'DENIED'}.contains(e.code) ? null : _why(e.code);
    } on MissingPluginException {
      return null;
    }
  }

  /// "Thursday at 3 PM", for saying which event was found.
  static String whenSaid(DateTime begin, bool allDay) {
    final day = _days[begin.weekday - 1];
    final name = '${day[0].toUpperCase()}${day.substring(1)} ${_months[begin.month - 1][0].toUpperCase()}${_months[begin.month - 1].substring(1)} ${begin.day}';
    return allDay ? name : '$name at ${_clock(begin)}';
  }

  /// The raw events between two times, for comparing with the sensor record (at most 100 days).
  /// [ask]: whether Android's question may come up.
  Future<({List<Map<String, Object?>>? events, String? error})> between(DateTime from, DateTime to, {required bool ask}) async {
    try {
      var granted = await _channel.invokeMethod<bool>('granted') ?? false;
      if (!granted && ask) granted = await _ask();
      if (!granted) return (events: null, error: 'Calendar access is off. Say "open calendar permissions", or $permissionInstructions');
      final most = to.subtract(const Duration(days: 100));
      final raw = await _channel.invokeMethod<List<Object?>>('events', {
        'from': (from.isBefore(most) ? most : from).millisecondsSinceEpoch,
        'to': to.millisecondsSinceEpoch,
        'most': 1000,
      });
      if (raw != null) return (events: [for (final e in raw.whereType<Map>()) e.cast<String, Object?>()], error: null);
    } on PlatformException catch (e) {
      if (e.code == 'LOCKED') return (events: null, error: 'Unlock your phone first.');
    } on MissingPluginException {
      return (events: null, error: 'I can read your calendar only on the phone.');
    }
    return (events: null, error: 'I could not read your calendar just now.');
  }

  Future<String> answer(String said, {bool askPermission = true}) async {
    bool granted;
    try {
      granted = await _channel.invokeMethod<bool>('granted') ?? false;
    } on MissingPluginException {
      return 'I can read your calendar only on the phone.';
    } on PlatformException {
      granted = false;
    }
    if (!granted && askPermission) granted = await _ask();
    if (!granted) {
      return accessOffer;
    }
    final r = range(said);
    final List<Object?>? raw;
    try {
      raw = await _channel.invokeMethod<List<Object?>>('events', {
            'from': r.from.millisecondsSinceEpoch,
            'to': _plus(r.from, r.days).millisecondsSinceEpoch - 1,
          });
    } on PlatformException {
      return 'I could not read your calendar just now.';
    } on MissingPluginException {
      return 'I could not read your calendar just now.';
    }
    if (raw == null || raw.any((e) => e is! Map || e['begin'] is! num)) {
      return 'I could not read your calendar just now.';
    }
    final events = raw.cast<Map>();
    final name = r.name;
    if (events.isEmpty) return '$name your calendar is clear.';
    final many = r.days > 1;
    final parts = <String>[];
    for (final e in events.take(8)) {
      // Android CalendarContract stores all-day instants at UTC midnight.
      // Reading them as local instants can move appointments to the prior day.
      final allDay = e['allDay'] == true;
      final begin = DateTime.fromMillisecondsSinceEpoch((e['begin'] as num).toInt(), isUtc: allDay);
      final label = '${e['title'] ?? ''}'.trim();
      final title = label.isEmpty ? 'an event with no title' : label;
      final where = '${e['where'] ?? ''}'.trim();
      final day = many ? '${_days[begin.weekday - 1][0].toUpperCase()}${_days[begin.weekday - 1].substring(1)} ' : '';
      final when = allDay ? '${day}all day' : '${day}at ${_clock(begin)}';
      parts.add('$title, $when${where.isEmpty ? '' : ', at $where'}');
    }
    final count = events.length == 1 ? 'one thing' : '${events.length} things';
    final more = events.length > 8 ? ' And ${events.length - 8} more.' : '';
    return '$name you have $count: ${parts.join('. ')}.$more';
  }
}
