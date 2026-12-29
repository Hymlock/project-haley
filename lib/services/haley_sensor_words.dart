// The owner's words for the sensor record, read into one question (SensorQuery) or one change to the
// chart that is up. Every stream's names come from the catalog, so a new sensor answers to all of
// this the day it is added. Nothing here reads a sensor or draws anything.
import 'dart:math' as math;

import 'haley_sensor_catalog.dart';
import 'haley_sensor_query.dart';
import 'haley_sensor_record.dart';

typedef SensorLevel = ({String key, bool over, double level, int holdMinutes});

abstract final class SensorWords {
  static final List<(String, String)> _phrases = () {
    final all = <(String, String)>{
      for (final e in SensorCatalog.entries)
        if (e.shown) ...[
          (e.label.toLowerCase().replaceAll('-', ' '), e.key),
          for (final w in e.words) (w.replaceAll('-', ' '), e.key),
        ],
      for (final s in HaleySensorRecord.streams)
        for (final w in s.words) (w.replaceAll('-', ' '), s.key == 'steps' ? 'steps_total' : s.key),
    }.toList();
    return all..sort((a, b) => b.$1.length.compareTo(a.$1.length));
  }();

  static String _plain(String t) => ' ${t.toLowerCase().replaceAll(RegExp(r"[^a-z0-9.' ]+"), ' ').replaceAll(RegExp(r'\s+'), ' ').trim()} ';

  /// The streams named, in the order said; the longest name wins ("battery temperature" is not also "battery").
  static List<String> named(String t) {
    var s = _plain(t);
    final at = <String, int>{};
    for (final (w, key) in _phrases) {
      final i = s.indexOf(' $w ');
      if (i < 0) continue;
      at.putIfAbsent(key, () => i);
      // The same length, so where the others stand does not move.
      s = s.replaceAll(' $w ', ' ${'#' * w.length} ');
    }
    return (at.entries.toList()..sort((a, b) => a.value.compareTo(b.value))).map((e) => e.key).toList();
  }

  /// A figure an alert can wait for: not a count that only rises, nor a direction.
  static bool canWatch(SensorEntry e) =>
      e.shown && (e.roll == SensorRoll.mean || e.key == 'thermal_status' || e.key == 'near' || e.key == 'charging') && e.key != 'wifi_rtt_aps';

  static const _small = {'one': 1, 'two': 2, 'three': 3, 'four': 4, 'five': 5, 'six': 6, 'seven': 7, 'eight': 8, 'nine': 9, 'ten': 10, 'twelve': 12, 'a': 1, 'an': 1};
  static int? _count(String? w) => w == null ? 1 : int.tryParse(w) ?? _small[w];

  /// "my battery goes over 42 degrees for 5 minutes".
  static SensorLevel? level(String words) {
    final t = _plain(words);
    final event = t.trim().replaceFirst(RegExp(r'^(?:you hear |you detect |there is )?(?:a |an |the )?'), '')
        .replaceFirst(RegExp(r' (?:rings|sounds|is heard|is detected)$'), '');
    for (final e in SensorCatalog.entries) {
      if (e.key.startsWith('sound_') && event == e.label.toLowerCase()) {
        return (key: e.key, over: true, level: 0.5, holdMinutes: 0);
      }
    }
    final m = RegExp(r' (?:(?:goes|is|gets|rises|climbs|stays|falls|drops|dips|reads|hits|reaches|went|was|becomes|higher|lower|more|less|greater|brighter|darker|hotter|colder|warmer|stronger|weaker) )*'
            r'(over|above|past|under|below|beneath|higher than|lower than|more than|less than|greater than|hotter than|colder than|warmer than|brighter than|darker than|stronger than|weaker than|than) '
            r'(?:minus )?(\d+(?:\.\d+)?)')
        .firstMatch(t);
    if (m == null) return null;
    var keys = named(t.substring(0, m.start + 1));
    if (keys.length != 1) return null;
    var key = keys.first;
    final after = t.substring(m.end);
    if (key == 'battery_pct' && RegExp(r'^ ?(?:degrees?|c|celsius|f|fahrenheit)\b').hasMatch(after)) key = 'battery_c';
    final e = SensorCatalog.of(key)!;
    if (!canWatch(e)) return null;
    var way = m[1]!;
    final phrase = t.substring(m.start, m.end);
    if (way == 'than') {
      way = RegExp(r'\b(?:lower|less|darker|colder|weaker)\b').hasMatch(phrase) ? 'under' : 'over';
    }
    final over = !RegExp(r'^(?:under|below|beneath|lower|less|darker|colder|weaker)').hasMatch(way);
    var v = double.parse(m[2]!);
    if (phrase.contains(' minus ')) v = -v;
    if (e.unit == '°C' && RegExp(r'^ ?(?:degrees? )?(?:f|fahrenheit)\b').hasMatch(after)) v = (v - 32) * 5 / 9;
    if (e.unit == 'dBm' && v > 0) v = -v;
    final hold = RegExp(r' for (?:more than |at least |over )?(\d+|an?|two|three|four|five|ten) (minutes?|hours?)').firstMatch(after);
    final n = hold == null ? 0 : (_count(hold[1]) ?? 0) * (hold[2]!.startsWith('hour') ? 60 : 1);
    return (key: key, over: over, level: v, holdMinutes: n);
  }

  static SensorTimes? times(String text) {
    final t = _plain(text);
    final m = RegExp(r' (?:the )?(?:last|past) (?:(\d{1,3}|one|two|three|four|five|six|seven|eight|nine|ten|twelve) )?(hour|day|week|month|year)s? ').firstMatch(t);
    if (m != null) {
      final n = _count(m[1]) ?? 1;
      final said = m[1] != null;
      switch (m[2]) {
        case 'hour':
          return SensorTimes('hour', n);
        case 'week':
          return said ? SensorTimes('day', 7 * n) : const SensorTimes('calendar week', 1, back: 1);
        case 'month':
          return said ? SensorTimes('day', 30 * n) : const SensorTimes('calendar month', 1, back: 1);
        case 'year':
          return SensorTimes('day', 365 * math.min(n, 5));
        default:
          return SensorTimes('day', n);
      }
    }
    bool has(String w) => t.contains(' $w ');
    if (has('yesterday') || has('last night')) return const SensorTimes('calendar day', 1, back: 1);
    if (has('today') || has('so far') || has('tonight')) return SensorTimes.today;
    if (has('this week')) return const SensorTimes('calendar week', 1);
    if (has('this month')) return const SensorTimes('calendar month', 1);
    if (has('this year')) return SensorTimes.year;
    return null;
  }

  /// The weekday named, as its most recent day.
  static SensorTimes? _weekday(String t, DateTime now) {
    const names = ['monday', 'tuesday', 'wednesday', 'thursday', 'friday', 'saturday', 'sunday'];
    final i = names.indexWhere((n) => t.contains(' $n '));
    return i < 0 ? null : SensorTimes('calendar day', 1, back: (now.weekday - 1 - i + 7) % 7);
  }

  static int? _clock(String? h, String? half) {
    final n = int.tryParse(h ?? '');
    if (n == null || n > 24) return null;
    if (half == null) return n % 24;
    return n % 12 + (half.startsWith('p') ? 12 : 0);
  }

  /// "only while charging", "at night", "on weekdays", "between 10 PM and 6 AM", "when light is over 100".
  static SensorFilter? filter(String text) {
    final t = _plain(text);
    final h = RegExp(r' (?:between|from) (\d{1,2})(?: ?(am|pm|a\.m\.|p\.m\.))? (?:and|to|until) (\d{1,2})(?: ?(am|pm|a\.m\.|p\.m\.))? ').firstMatch(t);
    if (h != null) {
      final a = _clock(h[1], h[2]), b = _clock(h[3], h[4]);
      if (a != null && b != null) return SensorFilter(fromHour: a, toHour: b, said: 'between ${SensorQueries.hour(a)} and ${SensorQueries.hour(b)}');
    }
    if (RegExp(r' (?:only |just )?(?:on )?weekdays ').hasMatch(t)) return const SensorFilter(days: 'weekdays', said: 'on weekdays');
    if (RegExp(r' (?:only |just )?(?:on |at )?(?:the )?weekends? ').hasMatch(t)) return const SensorFilter(days: 'weekends', said: 'on weekends');
    if (t.contains(' at night ') || t.contains(' overnight ')) return const SensorFilter(fromHour: 22, toHour: 6, said: 'at night');
    if (RegExp(r' (?:in|during) the day(?:time)? ').hasMatch(t)) return const SensorFilter(fromHour: 8, toHour: 20, said: 'during the day');
    if (RegExp(r' (?:while|when|during) (?:it is |it s |it was |the phone is |my phone is |i am )?(?:not charging|unplugged|on battery) ').hasMatch(t)) {
      return const SensorFilter(key: 'charging', under: 0.5, said: 'while not charging');
    }
    if (RegExp(r' (?:while|when|during) (?:it is |it s |it was |the phone is |my phone is |i am )?(?:charging|plugged in) ').hasMatch(t)) {
      return const SensorFilter(key: 'charging', over: 0.5, said: 'while charging');
    }
    final w = RegExp(r' (?:while|when|where) (.+)$').firstMatch(t.trimRight());
    if (w != null) {
      if (level(w[1]!) case final l?) {
        final e = SensorCatalog.of(l.key)!;
        return SensorFilter(key: l.key, over: l.over ? l.level : null, under: l.over ? null : l.level,
            said: 'while ${e.label.toLowerCase()} is ${l.over ? 'over' : 'under'} ${SensorQueries.withUnit(l.level, e.unit)}');
      }
    }
    return null;
  }

  static SensorForm? form(String text) {
    final t = _plain(text);
    if (RegExp(r' (?:scatter|against each other|one against the other) ').hasMatch(t)) return SensorForm.scatter;
    if (RegExp(r' (?:heat ?map|heat table) ').hasMatch(t)) return SensorForm.heat;
    if (RegExp(r' (?:bars?|bar chart|bar graph|columns) ').hasMatch(t)) return SensorForm.bars;
    if (RegExp(r' (?:a |as )?table ').hasMatch(t)) return SensorForm.table;
    if (RegExp(r' (?:lines?|line chart|line graph) ').hasMatch(t)) return SensorForm.line;
    return null;
  }

  static SensorGroupBy? group(String text) {
    final t = _plain(text);
    if (RegExp(r' (?:by|per|for each) (?:the )?(?:hour of (?:the )?day|time of day) ').hasMatch(t)) return SensorGroupBy.hourOfDay;
    if (RegExp(r' (?:by|per|for each) (?:the )?(?:weekday|day of (?:the )?week) ').hasMatch(t)) return SensorGroupBy.weekday;
    return null;
  }

  static SensorBucket? bucket(String text) {
    final m = RegExp(r' (?:by|per|every|each) (?:the )?(hour|day|week|month) ').firstMatch(_plain(text)) ??
        RegExp(r' (hour|dai|week|month)ly ').firstMatch(_plain(text));
    return switch (m?[1]) { 'hour' => SensorBucket.hour, 'day' || 'dai' => SensorBucket.day, 'week' => SensorBucket.week, 'month' => SensorBucket.month, _ => null };
  }

  static SensorShape? shape(String text) {
    final t = _plain(text);
    if (RegExp(r' (?:smooth(?:ed|er)?(?: it| that)?(?: out)?|rolling average|running average|moving average) ').hasMatch(t)) return SensorShape.smooth;
    if (RegExp(r' (?:as changes?|rate of change|the changes? (?:in|of)|how (?:much|fast) it changes) ').hasMatch(t)) return SensorShape.change;
    if (RegExp(r' (?:running total|cumulative|added up) ').hasMatch(t)) return SensorShape.total;
    if (RegExp(r' (?:on the same scale|same scale|normali[sz]ed?(?: it| them)?) ').hasMatch(t)) return SensorShape.normal;
    if (RegExp(r' (?:as it was|as it is|unsmoothed|plain|the raw (?:numbers|readings)) ').hasMatch(t)) return SensorShape.plain;
    return null;
  }

  static final _against = RegExp(r' (?:against|compared? (?:it |that |this )?(?:to|with)|versus|vs) (?:the )?(?:last|previous|week before|month before|day before|time before|yesterday|one before)');

  /// Words without what only narrows the question, so "steps while charging" names steps alone.
  static String _body(String t) => _plain(t).replaceAll(RegExp(r' (?:only |just )?(?:while|when|where) .+$'), ' ');

  static final _verb = RegExp(
      r"^ (?:(?:can|could|would) you |please |hey |haley )*(?:show|chart|graph|plot|draw|compare|give me|let me see|pull up|bring up|how (?:has|have|did|was|were)|what (?:was|were|is|are|did))\b");
  static final _chartWord = RegExp(r' (?:chart|graph|plot|compare|over time|history|record|readings|scatter|heat ?map|trend) ');

  /// A whole question: "compare battery temperature and light this week by hour of day, only while charging".
  static SensorQuery? ask(String text, DateTime now) {
    final t = _plain(text);
    if (!_verb.hasMatch(t)) return null;
    final body = _body(t);
    final streams = named(body);
    if (streams.isEmpty) return null;
    final against = _against.hasMatch(t);
    // "This week against last week" is about this week.
    final span = times(against ? t.substring(0, _against.firstMatch(t)!.start + 1) : body) ?? _weekday(body, now);
    if (span == null && !against && !_chartWord.hasMatch(t)) return null;
    final f = filter(t), g = group(t) ?? SensorGroupBy.none;
    return SensorQuery(streams,
        times: span ?? (g != SensorGroupBy.none || against ? SensorTimes.week : SensorTimes.today), filters: [if (f != null) f], group: g,
        form: form(t) ?? (g != SensorGroupBy.none || streams.every((k) => SensorCatalog.of(k)!.roll == SensorRoll.counter) ? SensorForm.bars : SensorForm.line),
        bucket: bucket(t) ?? SensorBucket.auto, shape: shape(t) ?? SensorShape.plain, against: against);
  }

  static final _lead = RegExp(r"^ (?:(?:and |now |ok |okay |then |please |can you |could you |haley )*)");

  /// One change to the chart that is up, with how it is said; null when the words are not one.
  static (SensorQuery, String)? step(String text, SensorQuery live, DateTime now) {
    final t = ' ${_plain(text).replaceFirst(_lead, '')}';
    bool starts(String p) => RegExp('^ (?:$p)(?: |\$)').hasMatch(t);
    String low(Iterable<String> keys) => keys.map((k) => SensorCatalog.of(k)!.label.toLowerCase()).join(' and ');

    if (starts('add|include|put in|also|with|plus|overlay') || (_plain(text).startsWith(' and ') && named(t).isNotEmpty)) {
      final more = [for (final k in named(_body(t))) if (!live.streams.contains(k)) k];
      if (more.isNotEmpty) return (live.but(streams: [...live.streams, ...more], form: live.form == SensorForm.heat ? SensorForm.line : null), 'Added ${low(more)}.');
    }
    if (starts('take out|take away|remove|drop|without|leave out|hide')) {
      final out = [for (final k in named(t)) if (live.streams.contains(k)) k];
      if (out.isNotEmpty && out.length < live.streams.length) {
        return (live.but(streams: [for (final k in live.streams) if (!out.contains(k)) k], form: live.form == SensorForm.scatter ? SensorForm.line : null), 'Took out ${low(out)}.');
      }
      if (RegExp(r' (?:the )?(?:filter|condition)s? ').hasMatch(t)) return (live.but(filters: const []), 'All times again.');
    }
    if (starts('all times|any time|all the time|no filter|everything again')) return (live.but(filters: const []), 'All times again.');
    // From here on the words may name no other stream of their own: "show my steps" is a new question.
    if (starts('only|just|while|when|where') || (starts('at night|overnight|on weekdays|on weekends|during the day'))) {
      if (filter(t) case final f?) return (live.but(filters: [f]), 'Only ${f.said}.');
    }
    if (named(t).isNotEmpty) return null;
    const turn = r'(?:make|turn|show|change|switch|draw|see|give me|put|do)(?: (?:it|that|this|them|the chart|the graph|me|me that|me it))?(?: (?:as|into|to|in|on))?(?: an?| the)?';
    final rest = t.replaceFirst(RegExp('^ (?:$turn|(?:as|into|in|on)(?: an?| the)?|an?) '), ' ');
    if (_against.hasMatch(t) || starts('compare (?:it |that |this )?(?:to|with) (?:the )?(?:last|previous|week|month|day|time)')) {
      return (live.but(against: true, form: live.form == SensorForm.scatter || live.form == SensorForm.heat ? SensorForm.line : null), 'Against the time before.');
    }
    // Only words that are about the chart and nothing else: "table" alone is, "book a table" is not.
    bool only(String p) => RegExp('^ (?:$p)(?: (?:chart|graph|view|please|instead|now|again))*\$').hasMatch(rest.trimRight());
    if (only(r'scatter(?: plot)?')) {
      return live.streams.length < 2 ? null : (live.but(form: SensorForm.scatter, against: false), 'One against the other.');
    }
    if (only(r'lines?')) return (live.but(form: SensorForm.line), 'As a line.');
    if (only(r'bars?|columns')) return (live.but(form: SensorForm.bars), 'As bars.');
    if (only(r'heat ?map|heat table')) return (live.but(form: SensorForm.heat, streams: [live.streams.first], group: SensorGroupBy.none, against: false), 'Hour by weekday.');
    if (only(r'table|numbers')) return (live.but(form: SensorForm.table), 'As a table.');
    if (only(r'by (?:the )?(?:hour of (?:the )?day|time of day)')) return (live.but(group: SensorGroupBy.hourOfDay, form: SensorForm.bars, against: false), 'By hour of day.');
    if (only(r'by (?:the )?(?:weekday|day of (?:the )?week)')) return (live.but(group: SensorGroupBy.weekday, form: SensorForm.bars, against: false), 'By weekday.');
    if (only(r'(?:by|per) (?:the )?(?:hour|day|week|month)|hourly|daily|weekly|monthly')) {
      return (live.but(bucket: bucket(t), group: SensorGroupBy.none), 'By ${bucket(t)!.name}.');
    }
    if (only(r'smooth(?:ed|er)?(?: it| that| them)?(?: out)?|(?:a )?(?:rolling|running|moving) average|(?:as )?changes?|(?:the )?rate of change|(?:a )?running total|cumulative|(?:the )?same scale|normali[sz]ed?(?: it| them)?|as it was|unsmoothed|plain|(?:the )?raw (?:numbers|readings)')) {
      final s = only(r'(?:as )?changes?') ? SensorShape.change : shape(t) ?? shape(' $rest ');
      if (s != null) {
        return (live.but(shape: s), switch (s) {
          SensorShape.smooth => 'Smoothed.',
          SensorShape.change => 'As the change from one to the next.',
          SensorShape.total => 'As a running total.',
          SensorShape.normal => 'Each on its own range, so the shapes can be compared.',
          SensorShape.plain => 'As it was read.',
        });
      }
    }
    final when = times(t) ?? _weekday(t, now);
    if (when != null &&
        RegExp(r'^ (?:(?:zoom(?: in| out)?|go|look|show|what about|how about|and|for|over|make it|change it|switch|just|only|see) )*(?:me |it |that )?(?:to |on |at |in |for |over |into )*(?:the )?'
                r'(?:(?:last|past|this) [a-z0-9 ]+|today|yesterday|last night|monday|tuesday|wednesday|thursday|friday|saturday|sunday)(?: instead| please)? *$')
            .hasMatch(t)) {
      return (live.but(times: when, bucket: SensorBucket.auto), '${when.said[0].toUpperCase()}${when.said.substring(1)}.');
    }
    return null;
  }
}
