// One question put to the sensor record: any number of streams over any span, filtered, grouped
// and shown one way. The sensor pages, the voice, the saved views and the findings all use this
// one form, so a chart asked for by voice and one made by hand are the same thing. The numbers
// come from the phone side in periods (HaleySensorRecord.buckets); a period a stream has no
// reading for stays a gap in that stream only, and is never filled in.
import 'dart:math' as math;

import 'package:flutter/services.dart';

import 'haley_sensor_catalog.dart';
import 'haley_table_text.dart';

/// Several small readings of one stream, as the phone side hands them over.
class SensorBin {
  const SensorBin(this.at, {required this.n, this.mean, this.min, this.max, this.sum = 0, this.inc = 0, this.last, this.direction, this.coarse = false});

  factory SensorBin.fromMap(Map<Object?, Object?> m) {
    double? d(String k) => (m[k] as num?)?.toDouble();
    return SensorBin(DateTime.fromMillisecondsSinceEpoch((m['start'] as num).toInt()),
        n: (m['n'] as num?)?.toInt() ?? 0, mean: d('mean'), min: d('min'), max: d('max'), sum: d('sum') ?? 0, inc: d('inc') ?? 0,
        last: d('last'), direction: d('direction'), coarse: m['coarse'] == true);
  }

  final DateTime at;
  final int n;
  final double? mean, min, max, last, direction;
  final double sum, inc;
  final bool coarse;

  /// The one figure this stream is rolled into.
  double? value(SensorRoll roll) => n == 0 ? null : switch (roll) {
        SensorRoll.counter => inc,
        SensorRoll.direction => direction,
        _ => mean,
      };
}

enum SensorBucket { auto, quarter, hour, day, week, month }

enum SensorGroupBy { none, hourOfDay, weekday }

enum SensorForm { line, bars, scatter, heat, table }

enum SensorShape { plain, change, smooth, total, normal }

/// Only the times this holds count. A time where the stream gives no answer is left out, never guessed.
class SensorFilter {
  const SensorFilter({this.key, this.over, this.under, this.fromHour, this.toHour, this.days, required this.said});

  /// A stream that has to be over or under a figure (charging is 0 or 1).
  final String? key;
  final double? over, under;

  /// Hours of the day, from inclusive to exclusive; may run past midnight.
  final int? fromHour, toHour;

  /// 'weekdays' or 'weekends'.
  final String? days;
  final String said;

  bool timeFits(DateTime t) {
    if (days == 'weekdays' && t.weekday > 5 || days == 'weekends' && t.weekday <= 5) return false;
    final f = fromHour, to = toHour;
    if (f == null || to == null || f == to) return true;
    return f < to ? t.hour >= f && t.hour < to : t.hour >= f || t.hour < to;
  }

  bool valueFits(double? v) => v != null && (over == null || v > over!) && (under == null || v < under!);

  Map<String, Object?> toJson() => {'key': key, 'over': over, 'under': under, 'from': fromHour, 'to': toHour, 'days': days, 'said': said};
  static SensorFilter fromJson(Map<String, Object?> j) => SensorFilter(
      key: j['key'] as String?, over: (j['over'] as num?)?.toDouble(), under: (j['under'] as num?)?.toDouble(),
      fromHour: (j['from'] as num?)?.toInt(), toHour: (j['to'] as num?)?.toInt(), days: j['days'] as String?, said: '${j['said'] ?? ''}');
}

/// A span that can be kept: "the last 7 days" stays the last 7 days when a saved view is opened again.
class SensorTimes {
  const SensorTimes(this.unit, this.count, {this.back = 0});

  /// hour or day, week, month: [count] of them up to now. "calendar" units start at midnight, [back] of them ago.
  final String unit;
  final int count, back;

  static const today = SensorTimes('calendar day', 1), week = SensorTimes('day', 7), month = SensorTimes('day', 30), year = SensorTimes('day', 365);

  ({DateTime from, DateTime to}) at(DateTime now) {
    final day = DateTime(now.year, now.month, now.day);
    switch (unit) {
      case 'hour':
        return (from: now.subtract(Duration(hours: count)), to: now);
      case 'calendar day':
        final from = DateTime(day.year, day.month, day.day - back), to = DateTime(day.year, day.month, day.day - back + count);
        return (from: from, to: to.isAfter(now) ? now : to);
      case 'calendar week':
        final monday = DateTime(day.year, day.month, day.day - (day.weekday - 1) - 7 * back);
        final to = DateTime(monday.year, monday.month, monday.day + 7);
        return (from: monday, to: to.isAfter(now) ? now : to);
      case 'calendar month':
        final to = DateTime(now.year, now.month - back + 1);
        return (from: DateTime(now.year, now.month - back), to: to.isAfter(now) ? now : to);
      default:
        return (from: DateTime(now.year, now.month, now.day - count, now.hour, now.minute,
            now.second, now.millisecond, now.microsecond), to: now);
    }
  }

  String get said {
    String many(String u) => count == 1 ? 'the last $u' : 'the last $count ${u}s';
    return switch (unit) {
      'hour' => 'over ${many('hour')}',
      'calendar day' => back == 0 ? 'today' : back == 1 ? 'yesterday' : '$back days ago',
      'calendar week' => back == 0 ? 'this week' : back == 1 ? 'last week' : '$back weeks ago',
      'calendar month' => back == 0 ? 'this month' : back == 1 ? 'last month' : '$back months ago',
      _ => 'over ${many('day')}',
    };
  }

  /// The same length of time, just before.
  SensorTimes get before => unit.startsWith('calendar') ? SensorTimes(unit, count, back: back + count) : this;

  List<Object> toJson() => [unit, count, back];
  static SensorTimes fromJson(Object? j) =>
      j is List && j.length == 3 ? SensorTimes('${j[0]}', (j[1] as num).toInt(), back: (j[2] as num).toInt()) : week;

  @override
  bool operator ==(Object other) => other is SensorTimes && other.unit == unit && other.count == count && other.back == back;
  @override
  int get hashCode => Object.hash(unit, count, back);
}

class SensorQuery {
  const SensorQuery(this.streams,
      {this.times = SensorTimes.today, this.bucket = SensorBucket.auto, this.group = SensorGroupBy.none, this.filters = const [],
      this.form = SensorForm.line, this.shape = SensorShape.plain, this.against = false});

  /// Catalog keys, in the order they were asked for.
  final List<String> streams;
  final SensorTimes times;
  final SensorBucket bucket;
  final SensorGroupBy group;
  final List<SensorFilter> filters;
  final SensorForm form;
  final SensorShape shape;

  /// The same streams over the span just before, drawn beside it.
  final bool against;

  SensorQuery but({List<String>? streams, SensorTimes? times, SensorBucket? bucket, SensorGroupBy? group, List<SensorFilter>? filters,
          SensorForm? form, SensorShape? shape, bool? against}) =>
      SensorQuery(streams ?? this.streams, times: times ?? this.times, bucket: bucket ?? this.bucket, group: group ?? this.group,
          filters: filters ?? this.filters, form: form ?? this.form, shape: shape ?? this.shape, against: against ?? this.against);

  Map<String, Object?> toJson() => {
        'streams': streams, 'times': times.toJson(), 'bucket': bucket.name, 'group': group.name,
        'filters': [for (final f in filters) f.toJson()], 'form': form.name, 'shape': shape.name, 'against': against,
      };

  static SensorQuery fromJson(Map<String, Object?> j) {
    T pick<T extends Enum>(List<T> all, Object? name) => all.where((e) => e.name == name).firstOrNull ?? all.first;
    return SensorQuery([for (final s in (j['streams'] as List?) ?? const []) if (SensorCatalog.of('$s') != null) '$s'],
        times: SensorTimes.fromJson(j['times']), bucket: pick(SensorBucket.values, j['bucket']), group: pick(SensorGroupBy.values, j['group']),
        filters: [for (final f in (j['filters'] as List?) ?? const []) SensorFilter.fromJson(Map<String, Object?>.from(f as Map))],
        form: pick(SensorForm.values, j['form']), shape: pick(SensorShape.values, j['shape']), against: j['against'] == true);
  }

  String get title {
    final names = [for (final s in streams) SensorCatalog.of(s)?.label ?? s];
    final what = names.length <= 1 ? names.join() : '${names.sublist(0, names.length - 1).join(', ')} and ${names.last}';
    return [
      '$what ${times.said}',
      for (final f in filters) f.said,
      if (group == SensorGroupBy.hourOfDay) 'by hour of day',
      if (group == SensorGroupBy.weekday) 'by weekday',
      if (against) 'against the time before',
    ].join(', ');
  }

  /// How wide the pieces asked of the phone are: fine enough to filter and group by.
  static Duration fine(Duration span) => span <= const Duration(days: 4)
      ? const Duration(minutes: 15)
      : span <= const Duration(days: 200) ? const Duration(hours: 1) : const Duration(hours: 3);

  SensorBucket resolved(Duration span) => bucket != SensorBucket.auto
      ? bucket
      : span <= const Duration(hours: 30)
          ? SensorBucket.quarter
          : span <= const Duration(days: 8)
              ? SensorBucket.hour
              : span <= const Duration(days: 100) ? SensorBucket.day : SensorBucket.week;
}

/// One line of a view.
class SensorLine {
  const SensorLine(this.entry, this.name, this.values, {this.lows = const [], this.highs = const [], this.faint = false, this.unit});
  final SensorEntry entry;
  final String name;

  /// One for each of the view's slots; null is a gap.
  final List<double?> values, lows, highs;

  /// The span before, drawn behind.
  final bool faint;
  final String? unit;
  String get shownUnit => unit ?? entry.unit;
}

class SensorView {
  const SensorView(this.query, this.labels, this.at, this.lines, {this.coarse = false, this.filled = 0});
  final SensorQuery query;
  final List<String> labels;

  /// When each slot starts; empty when grouped (an hour of the day has no one date).
  final List<DateTime> at;
  final List<SensorLine> lines;

  /// Some of it is from summaries, the detailed readings having been thinned out since.
  final bool coarse;

  /// The share of the slots that have any reading, 0 to 1.
  final double filled;
  bool get empty => lines.every((l) => l.values.every((v) => v == null));
}

typedef SensorFetch = Future<Map<String, List<SensorBin>>> Function(List<String> streams, DateTime from, DateTime to, Duration width);

abstract final class SensorQueries {
  static const _channel = MethodChannel('haley/sensor_record');

  static Future<Map<String, List<SensorBin>>> native(
      List<String> streams, DateTime from, DateTime to, Duration width,
      {bool exact = false, String? expectedSource, Map<String, String>? expectedSources,
       DateTime? chartOrigin}) async {
    final r = await _channel.invokeMapMethod<String, Object?>('buckets', {
      'streams': streams, 'from': from.millisecondsSinceEpoch, 'to': to.millisecondsSinceEpoch, 'bucketMs': width.inMilliseconds,
      if (exact) 'exact': true,
      if (exact && expectedSource != null) 'expectedSource': expectedSource,
      if (expectedSources != null) 'expectedSources': expectedSources,
      if (chartOrigin != null) 'chartOrigin': chartOrigin.millisecondsSinceEpoch,
    });
    if (r == null) throw PlatformException(code: 'RECORD', message: 'The sensor record did not answer.');
    return {for (final e in r.entries) e.key: [for (final b in (e.value as List?) ?? const []) SensorBin.fromMap(b as Map<Object?, Object?>)]};
  }

  /// Align buckets to the chart, not the sensor query's exact start.
  static Future<Map<String, List<SensorBin>>> chartNative(
      List<String> streams, DateTime from, DateTime to, Duration width,
      {bool exact = false, String? expectedSource, Map<String, String>? expectedSources}) {
    final midnight = DateTime(from.year, from.month, from.day);
    final origin = width.inMinutes == 15 ? _floor(from, SensorBucket.quarter)
        : width.inHours == 1 ? _floor(from, SensorBucket.hour)
        : midnight.add(Duration(milliseconds:
            from.difference(midnight).inMilliseconds ~/ width.inMilliseconds * width.inMilliseconds));
    return native(streams, from, to, width,
        exact: exact, expectedSource: expectedSource, expectedSources: expectedSources, chartOrigin: origin);
  }

  static Future<SensorView> run(SensorQuery q, {SensorFetch fetch = chartNative, DateTime? now}) async {
    final at = now ?? DateTime.now();
    final when = q.times.at(at);
    final main = await _pieces(q, when.from, when.to, fetch);
    final view = shape(q, main, when.from, when.to);
    if (!q.against || q.form == SensorForm.scatter || q.form == SensorForm.heat) return view;
    final length = when.to.difference(when.from);
    final b = q.times.unit.startsWith('calendar') ? q.times.before.at(at) : (from: when.from.subtract(length), to: when.from);
    // As much of the time before as has passed of this one, slot beside slot.
    final end = b.from.add(length).isBefore(b.to) ? b.from.add(length) : b.to;
    final old = shape(q, await _pieces(q, b.from, end, fetch), b.from, end);
    return SensorView(q, view.labels, view.at, [
      ...view.lines,
      for (final l in old.lines)
        SensorLine(l.entry, '${l.name}, before', [for (var i = 0; i < view.labels.length; i++) i < l.values.length ? l.values[i] : null], faint: true, unit: l.unit),
    ], coarse: view.coarse || old.coarse, filled: view.filled);
  }

  static Future<Map<String, List<SensorBin>>> _pieces(SensorQuery q, DateTime from, DateTime to, SensorFetch fetch) async {
    final needed = {...q.streams, for (final f in q.filters) if (f.key != null) f.key!}.toList();
    final width = SensorQuery.fine(to.difference(from));
    return fetch(needed, from, to, width);
  }

  /// The pieces as a view. Pure: no phone, no clock.
  static SensorView shape(SensorQuery q, Map<String, List<SensorBin>> pieces, DateTime from, DateTime to) {
    final others = {
      for (final f in q.filters)
        if (f.key case final k?) k: {for (final b in pieces[k] ?? const <SensorBin>[]) b.at: b.value(SensorCatalog.of(k)?.roll ?? SensorRoll.mean)},
    };
    bool keep(SensorBin b) {
      for (final f in q.filters) {
        if (!f.timeFits(b.at)) return false;
        final k = f.key;
        if (k == null) continue;
        if (!f.valueFits(others[k]![b.at])) return false;
      }
      return true;
    }

    final kept = {
      for (final k in q.streams)
        k: [for (final b in pieces[k] ?? const <SensorBin>[]) if (b.n > 0 && keep(b)) b],
    };
    final coarse = kept.values.any((l) => l.any((b) => b.coarse));
    final size = q.resolved(to.difference(from));
    final labels = <String>[];
    final at = <DateTime>[];
    late int Function(DateTime) slot;
    if (q.form == SensorForm.heat) {
      // An hour by weekday table: 168 cells, Monday first.
      slot = (t) => (t.weekday - 1) * 24 + t.hour;
      for (var i = 0; i < 168; i++) {
        labels.add('${_days[i ~/ 24]} ${hour(i % 24)}');
      }
    } else if (q.group == SensorGroupBy.hourOfDay) {
      slot = (t) => t.hour;
      labels.addAll([for (var h = 0; h < 24; h++) hour(h)]);
    } else if (q.group == SensorGroupBy.weekday) {
      slot = (t) => t.weekday - 1;
      labels.addAll(_days);
    } else {
      final index = <int, int>{};
      for (var t = _floor(from, size); t.isBefore(to) && at.length < 2000; t = _next(t, size)) {
        index[t.millisecondsSinceEpoch] = at.length;
        at.add(t);
        labels.add(_label(t, size));
      }
      slot = (t) => index[_floor(t, size).millisecondsSinceEpoch] ?? -1;
    }
    final lines = <SensorLine>[];
    for (final k in q.streams) {
      final e = SensorCatalog.of(k);
      if (e == null) continue;
      final into = List<List<SensorBin>>.generate(labels.length, (_) => []);
      for (final b in kept[k]!) {
        final i = slot(b.at);
        if (i >= 0) into[i].add(b);
      }
      final grouped = q.group != SensorGroupBy.none || q.form == SensorForm.heat;
      var values = [for (final l in into) roll(l, e.roll, perDay: grouped)];
      String? unit;
      switch (q.shape) {
        case SensorShape.plain:
          break;
        case SensorShape.change:
          values = [for (var i = 0; i < values.length; i++) i == 0 || values[i] == null || values[i - 1] == null ? null : _turn(e, values[i]! - values[i - 1]!)];
        case SensorShape.smooth:
          values = [for (var i = 0; i < values.length; i++) values[i] == null ? null : _around(values, i, e)];
        case SensorShape.total:
          var sum = 0.0;
          values = [for (final v in values) v == null ? null : sum += v];
        case SensorShape.normal:
          final have = values.whereType<double>();
          final lo = have.isEmpty ? 0.0 : have.reduce(math.min), hi = have.isEmpty ? 0.0 : have.reduce(math.max);
          values = [for (final v in values) v == null ? null : hi == lo ? 0.5 : (v - lo) / (hi - lo)];
          unit = 'of its own range';
      }
      final band = q.shape == SensorShape.plain && e.roll == SensorRoll.mean;
      lines.add(SensorLine(e, e.label, values, unit: unit,
          lows: band ? [for (final l in into) _edge(l, (b) => b.min, math.min)] : const [],
          highs: band ? [for (final l in into) _edge(l, (b) => b.max, math.max)] : const []));
    }
    final any = [for (var i = 0; i < labels.length; i++) lines.any((l) => l.values[i] != null)];
    return SensorView(q, labels, at, lines, coarse: coarse, filled: any.isEmpty ? 0 : any.where((x) => x).length / any.length);
  }

  static double? _edge(List<SensorBin> l, double? Function(SensorBin) of, double Function(double, double) pick) {
    final v = [for (final b in l) if (of(b) != null) of(b)!];
    return v.isEmpty ? null : v.reduce(pick);
  }

  /// One figure for several pieces: a mean weighted by how many readings each had, a counter's
  /// rise added up, a heading as a direction. [perDay]: a counter over many days is a day's share.
  static double? roll(List<SensorBin> l, SensorRoll how, {bool perDay = false}) {
    if (l.isEmpty) return null;
    if (how == SensorRoll.counter) {
      final all = l.fold<double>(0, (a, b) => a + b.inc);
      return perDay ? all / {for (final b in l) DateTime(b.at.year, b.at.month, b.at.day)}.length : all;
    }
    if (how == SensorRoll.direction) {
      var s = 0.0, c = 0.0;
      for (final b in l) {
        final d = b.direction;
        if (d == null) continue;
        s += b.n * math.sin(d * math.pi / 180);
        c += b.n * math.cos(d * math.pi / 180);
      }
      return s.abs() < 1e-9 && c.abs() < 1e-9 ? null : (math.atan2(s, c) * 180 / math.pi + 360) % 360;
    }
    var sum = 0.0, n = 0;
    for (final b in l) {
      if (b.mean == null) continue;
      sum += b.mean! * b.n;
      n += b.n;
    }
    return n == 0 ? null : sum / n;
  }

  /// The shorter way round, for a change of heading.
  static double _turn(SensorEntry e, double d) => e.roll != SensorRoll.direction ? d : (d + 540) % 360 - 180;

  /// The mean of a slot and up to two on either side; gaps beside it are not counted.
  static double? _around(List<double?> v, int i, SensorEntry e) {
    if (e.roll == SensorRoll.direction) return v[i];
    final near = [for (var j = math.max(0, i - 2); j <= math.min(v.length - 1, i + 2); j++) if (v[j] != null) v[j]!];
    return near.reduce((a, b) => a + b) / near.length;
  }

  static DateTime _floor(DateTime t, SensorBucket b) => switch (b) {
        SensorBucket.quarter => DateTime.fromMillisecondsSinceEpoch(t.millisecondsSinceEpoch ~/ 900000 * 900000),
        SensorBucket.hour => DateTime.fromMillisecondsSinceEpoch(
            t.millisecondsSinceEpoch - (t.minute * 60 + t.second) * 1000 - t.millisecond),
        SensorBucket.week => DateTime(t.year, t.month, t.day - (t.weekday - 1)),
        SensorBucket.month => DateTime(t.year, t.month),
        _ => DateTime(t.year, t.month, t.day),
      };

  static DateTime _next(DateTime t, SensorBucket b) => switch (b) {
        SensorBucket.quarter => t.add(const Duration(minutes: 15)),
        SensorBucket.hour => t.add(const Duration(hours: 1)),
        SensorBucket.week => DateTime(t.year, t.month, t.day + 7),
        SensorBucket.month => DateTime(t.year, t.month + 1),
        _ => DateTime(t.year, t.month, t.day + 1),
      };

  static const _days = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
  static const _months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
  static String hour(int h) => '${h % 12 == 0 ? 12 : h % 12} ${h < 12 ? 'AM' : 'PM'}';

  static String _label(DateTime t, SensorBucket b) => switch (b) {
        SensorBucket.quarter => '${t.hour % 12 == 0 ? 12 : t.hour % 12}:${t.minute.toString().padLeft(2, '0')} ${t.hour < 12 ? 'AM' : 'PM'}',
        SensorBucket.hour => '${_days[t.weekday - 1]} ${hour(t.hour)}',
        SensorBucket.month => '${_months[t.month - 1]} ${t.year}',
        _ => '${_months[t.month - 1]} ${t.day}',
      };

  /// 1200 -> "1200", 21.37 -> "21.4", 0.5 -> "0.5".
  static String number(double v) =>
      v.abs() >= 100 ? v.round().toString() : v.toStringAsFixed(v.abs() >= 10 ? 1 : 2).replaceAll(RegExp(r'\.?0+$'), '');

  static String withUnit(double v, String unit) => unit.isEmpty ? number(v) : unit == '%' || unit == '°' || unit == '°C' ? '${number(v)}$unit' : '${number(v)} $unit';

  /// The view in spoken words: every figure is one of the view's own.
  static String describe(SensorView v) {
    if (v.empty) {
      return 'There are no ${[for (final l in v.lines.where((l) => !l.faint)) l.name.toLowerCase()].join(' or ')} readings ${v.query.times.said}'
          '${v.query.filters.isEmpty ? '' : ' ${v.query.filters.map((f) => f.said).join(' ')}'} yet.';
    }
    final out = <String>[];
    for (var i = 0; i < v.lines.length; i++) {
      final l = v.lines[i];
      if (l.faint) continue;
      final have = l.values.whereType<double>().toList();
      if (have.isEmpty) {
        out.add('${l.name}: no readings.');
        continue;
      }
      String at(double x) => v.labels[l.values.indexOf(x)];
      if (l.entry.roll == SensorRoll.direction) {
        out.add('${l.name}: ${have.length} readings of direction, the last ${number(have.last)}°.');
      } else if (l.entry.key == 'charging' && v.query.shape == SensorShape.plain) {
        out.add('Charging ${(have.reduce((a, b) => a + b) / have.length * 100).round()}% of the recorded time.');
      } else if (l.entry.roll == SensorRoll.counter && v.query.shape == SensorShape.plain) {
        final top = have.reduce(math.max), all = have.reduce((a, b) => a + b);
        out.add(v.query.group == SensorGroupBy.none
            ? '${l.name}: ${number(all)} in all, the most at ${at(top)} (${number(top)}).'
            : '${l.name}: most at ${at(top)}, ${number(top)} a day on average.');
      } else {
        final lo = have.reduce(math.min), hi = have.reduce(math.max), mean = have.reduce((a, b) => a + b) / have.length;
        out.add(lo == hi
            ? '${l.name}: ${withUnit(lo, l.shownUnit)} throughout.'
            : '${l.name}: ${withUnit(mean, l.shownUnit)} on average, lowest ${withUnit(lo, l.shownUnit)} at ${at(lo)}, highest ${withUnit(hi, l.shownUnit)} at ${at(hi)}.');
      }
      if (v.query.against) {
        final before = v.lines.where((x) => x.faint && x.entry.key == l.entry.key).firstOrNull;
        // Only slots both spans have: half a week is not set against a whole one.
        final both = [for (var j = 0; j < l.values.length; j++) if (l.values[j] != null && before?.values[j] != null) j];
        if (before != null && both.length >= 2 && l.entry.roll != SensorRoll.direction) {
          final a = both.fold<double>(0, (s, j) => s + l.values[j]!), b = both.fold<double>(0, (s, j) => s + before.values[j]!);
          final counter = l.entry.roll == SensorRoll.counter;
          final x = counter ? a : a / both.length, y = counter ? b : b / both.length;
          out.add('The time before it was ${withUnit(y, l.shownUnit)} over the same stretch, against ${withUnit(x, l.shownUnit)} now.');
        } else {
          out.add('There is too little from the time before to compare.');
        }
      }
    }
    if (v.filled < 0.5 && v.query.group == SensorGroupBy.none) out.add('Only ${(v.filled * 100).round()}% of that time has readings.');
    return out.join(' ');
  }

  /// The view as a table, units in the heading and gaps left empty.
  static String csv(SensorView v) {
    return [
      [v.at.isEmpty ? 'When' : 'Time (local)', for (final l in v.lines) HaleyTableText.writeCell(l.shownUnit.isEmpty ? l.name : '${l.name} (${l.shownUnit})')].join(','),
      for (var i = 0; i < v.labels.length; i++)
        if (v.lines.any((l) => l.values[i] != null))
          [v.at.isEmpty ? HaleyTableText.writeCell(v.labels[i]) : v.at[i].toIso8601String().substring(0, 16).replaceFirst('T', ' '),
            for (final l in v.lines) l.values[i] == null ? '' : number(l.values[i]!)].join(','),
    ].join('\n');
  }
}
