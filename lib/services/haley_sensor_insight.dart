// What the sensor record shows when it is looked through as a whole (design section 7): streams
// that move together, times that differ, days out of the ordinary, lasting changes, habits,
// trends and records. All of it is arithmetic on the recorded readings. Because hundreds of
// comparisons are tried, a finding has to survive three things before it is told: a correction
// for how many were tried (false discovery rate), the same sign in both halves of the time, and
// a placebo (the same streams slid out of step must not do as well). No model takes part.
import 'dart:math' as math;

import 'haley_sensor_catalog.dart';
import 'haley_sensor_query.dart';

enum InsightKind { together, condition, unusual, change, habit, trend, record }

class SensorInsight {
  const SensorInsight(this.kind, this.id, this.text, this.keys, this.strength, this.query);
  final InsightKind kind;

  /// The same finding keeps the same id from one look to the next.
  final String id, text;
  final List<String> keys;

  /// 0 to 1, for putting the most telling first.
  final double strength;

  /// The chart that shows it.
  final SensorQuery query;

  Map<String, Object?> toJson() => {'kind': kind.name, 'id': id, 'text': text, 'keys': keys, 'strength': strength, 'query': query.toJson()};
  static SensorInsight fromJson(Map<String, Object?> j) => SensorInsight(
      InsightKind.values.where((k) => k.name == j['kind']).firstOrNull ?? InsightKind.together, '${j['id']}', '${j['text']}',
      [for (final k in (j['keys'] as List?) ?? const []) '$k'], (j['strength'] as num?)?.toDouble() ?? 0,
      SensorQuery.fromJson(Map<String, Object?>.from(j['query'] as Map)));
}

/// The outcome of one look: what was found, and how much there was to look at.
class SensorFindings {
  const SensorFindings(this.found, {required this.days, required this.tested});
  final List<SensorInsight> found;

  /// Days with any reading, and how many comparisons were made.
  final int days, tested;
}

class _Test {
  _Test(this.p, this.make);
  final double p;
  final SensorInsight? Function() make;
}

abstract final class SensorMining {
  /// Streams that are the same thing measured twice; that they move together is no news.
  static const _family = {
    'battery_pct': 'battery', 'battery_c': 'battery', 'battery_ma': 'battery', 'battery_w': 'battery', 'charging': 'battery', 'thermal_status': 'battery',
    'wifi_rssi': 'radio', 'wifi_count': 'radio', 'wifi_best_dbm': 'radio', 'wifi_rtt_aps': 'radio', 'wifi_rtt_m': 'radio',
    'ble_count': 'radio', 'ble_best_dbm': 'radio', 'place_accuracy_m': 'radio',
    'room_c': 'air', 'humidity_pct': 'air', 'dew_c': 'air', 'pressure_hpa': 'press', 'altitude_m': 'press',
    'movement_ms2': 'move', 'steps_total': 'move', 'speed_ms': 'move', 'turn_dps': 'move',
  };
  static bool related(String a, String b) => a == b || (_family[a] != null && _family[a] == _family[b]);

  static const lags = [0, 1, 2, 3, 6, 12, 24, 48];
  static const _minHours = 72, _minDays = 14;

  /// Looks through [hourly] pieces (one hour wide). [weak] tries fewer lags, for slow phones.
  static SensorFindings look(Map<String, List<SensorBin>> hourly, DateTime now, {bool weak = false}) {
    final keys = [
      for (final e in SensorCatalog.entries)
        if (e.shown && e.roll != SensorRoll.print && (hourly[e.key]?.any((b) => b.n > 0) ?? false)) e.key,
    ];
    final hours = <String, Map<int, double>>{};
    for (final k in keys) {
      final roll = SensorCatalog.of(k)!.roll;
      if (roll == SensorRoll.direction) continue; // a heading has no high and low
      hours[k] = {
        for (final b in hourly[k]!)
          if (b.value(roll) case final v?) b.at.millisecondsSinceEpoch ~/ 3600000: v,
      };
    }
    final days = {for (final m in hours.values) for (final h in m.keys) _day(h)};
    final today = DateTime(now.year, now.month, now.day);
    final found = <SensorInsight>[];
    final tests = <_Test>[];
    final resid = {for (final e in hours.entries) e.key: _usualTakenOut(e.value)};
    final list = resid.keys.toList();
    for (var i = 0; i < list.length; i++) {
      for (var j = i + 1; j < list.length; j++) {
        if (related(list[i], list[j])) continue;
        final t = _together(list[i], list[j], resid[list[i]]!, resid[list[j]]!, weak ? const [0, 1, 3, 24] : lags);
        if (t != null) tests.add(t);
      }
    }
    final daily = {for (final e in hours.entries) e.key: _daily(e.key, e.value, today)};
    for (final k in daily.keys) {
      final d = daily[k]!;
      for (final t in [_weekend(k, d), _trend(k, d), _changed(k, d)]) {
        if (t != null) tests.add(t);
      }
      if (_unusual(k, d, today) case final u?) found.add(u);
      if (_record(k, d, today) case final r?) found.add(r);
    }
    if (hours['charging'] case final c?) {
      if (_plugTime(c) case final h?) found.add(h);
    }
    // Benjamini-Hochberg at one in ten: of what is told, about a tenth may be chance, however many were tried.
    tests.sort((a, b) => a.p.compareTo(b.p));
    var last = -1;
    for (var i = 0; i < tests.length; i++) {
      if (tests[i].p <= 0.1 * (i + 1) / tests.length) last = i;
    }
    for (var i = 0; i <= last; i++) {
      if (tests[i].make() case final x?) found.add(x);
    }
    found.sort((a, b) => b.strength.compareTo(a.strength));
    return SensorFindings(found, days: days.length, tested: tests.length);
  }

  // ---- the arithmetic -----------------------------------------------------------------------

  static DateTime _at(int hour) => DateTime.fromMillisecondsSinceEpoch(hour * 3600000);
  static DateTime _day(int hour) {
    final t = _at(hour);
    return DateTime(t.year, t.month, t.day);
  }

  static double mean(Iterable<double> v) => v.fold<double>(0, (a, b) => a + b) / v.length;
  static double median(List<double> v) {
    final s = [...v]..sort();
    return s.length.isOdd ? s[s.length ~/ 2] : (s[s.length ~/ 2 - 1] + s[s.length ~/ 2]) / 2;
  }

  /// Each hour against the usual for that hour of a weekday or weekend, so that two streams that
  /// merely follow the day are not said to follow each other. Hours without a usual are left out.
  static Map<int, double> _usualTakenOut(Map<int, double> v) {
    final at = <int, List<double>>{};
    int slot(int h) {
      final t = _at(h);
      return t.hour + (t.weekday > 5 ? 24 : 0);
    }

    for (final e in v.entries) {
      at.putIfAbsent(slot(e.key), () => []).add(e.value);
    }
    return {
      for (final e in v.entries)
        if (at[slot(e.key)]!.length >= 3) e.key: e.value - mean(at[slot(e.key)]!),
    };
  }

  static List<double> ranks(List<double> v) {
    final order = List.generate(v.length, (i) => i)..sort((a, b) => v[a].compareTo(v[b]));
    final out = List<double>.filled(v.length, 0);
    for (var i = 0; i < order.length;) {
      var j = i;
      while (j + 1 < order.length && v[order[j + 1]] == v[order[i]]) {
        j++;
      }
      for (var k = i; k <= j; k++) {
        out[order[k]] = (i + j) / 2;
      }
      i = j + 1;
    }
    return out;
  }

  static double? pearson(List<double> x, List<double> y) {
    if (x.length < 3) return null;
    final mx = mean(x), my = mean(y);
    var sxy = 0.0, sxx = 0.0, syy = 0.0;
    for (var i = 0; i < x.length; i++) {
      sxy += (x[i] - mx) * (y[i] - my);
      sxx += (x[i] - mx) * (x[i] - mx);
      syy += (y[i] - my) * (y[i] - my);
    }
    return sxx <= 1e-12 || syy <= 1e-12 ? null : sxy / math.sqrt(sxx * syy);
  }

  /// The rank correlation, so a few extreme readings do not decide it.
  static double? spearman(List<double> x, List<double> y) => pearson(ranks(x), ranks(y));

  static (List<double>, List<double>) _pair(Map<int, double> a, Map<int, double> b, int lag) {
    final x = <double>[], y = <double>[];
    for (final h in (a.keys.toList()..sort())) {
      final other = b[h + lag];
      if (other != null) {
        x.add(a[h]!);
        y.add(other);
      }
    }
    return (x, y);
  }

  /// How alike one hour is to the next: such a stream says less than its number of readings.
  static double _sticky(List<double> v) => v.length < 4 ? 0 : (pearson(v.sublist(0, v.length - 1), v.sublist(1)) ?? 0).clamp(0.0, 0.98);

  /// Two-sided chance of a correlation this strong from nothing, for the readings' real worth.
  static double chance(double r, int n, double stickyX, double stickyY) {
    final s = stickyX * stickyY;
    final worth = math.max(4.0, n * (1 - s) / (1 + s));
    final z = 0.5 * math.log((1 + r.abs().clamp(0, 0.999999)) / (1 - r.abs().clamp(0, 0.999999))) * math.sqrt(worth - 3);
    return tail(z);
  }

  /// Two-sided normal tail.
  static double tail(double z) {
    final x = z.abs() / math.sqrt2, t = 1 / (1 + 0.3275911 * x);
    final erfc = t * (0.254829592 + t * (-0.284496736 + t * (1.421413741 + t * (-1.453152027 + t * 1.061405429)))) * math.exp(-x * x);
    return erfc.clamp(1e-300, 1.0);
  }

  static _Test? _together(String a, String b, Map<int, double> x, Map<int, double> y, List<int> tried) {
    double best = 0;
    var bestLag = 0, n = 0, count = 0;
    var p = 1.0;
    for (final l in {for (final l in tried) ...[l, -l]}) {
      final (u, v) = _pair(x, y, l);
      if (u.length < _minHours) continue;
      final r = spearman(u, v);
      if (r == null) continue;
      count++;
      final q = chance(r, u.length, _sticky(u), _sticky(v));
      if (q < p) {
        p = q;
        best = r;
        bestLag = l;
        n = u.length;
      }
    }
    if (count == 0) return null;
    return _Test(math.min(1, p * count), () {
      if (best.abs() < 0.3) return null; // real perhaps, but too slight to be worth telling
      final (u, v) = _pair(x, y, bestLag);
      final half = u.length ~/ 2;
      final r1 = spearman(u.sublist(0, half), v.sublist(0, half)), r2 = spearman(u.sublist(half), v.sublist(half));
      if (r1 == null || r2 == null || r1.sign != best.sign || r2.sign != best.sign || math.min(r1.abs(), r2.abs()) < best.abs() / 2) return null;
      // The placebo: the same readings slid round by two days and more.
      final ru = ranks(u), rv = ranks(v);
      var asGood = 0, slides = 0;
      for (var s = 48; s <= u.length - 24 && slides < 60; s += math.max(7, (u.length - 72) ~/ 60)) {
        slides++;
        final r = pearson(ru, [...rv.sublist(s), ...rv.sublist(0, s)]);
        if (r != null && r.abs() >= best.abs()) asGood++;
      }
      if (slides < 3 || asGood / slides > 0.05) return null;
      final ea = SensorCatalog.of(a)!, eb = SensorCatalog.of(b)!;
      final first = bestLag >= 0 ? ea : eb, second = bestLag >= 0 ? eb : ea;
      final how = best > 0 ? 'higher' : 'lower';
      final when = bestLag == 0 ? 'at the same time' : 'about ${bestLag.abs()} hour${bestLag.abs() == 1 ? '' : 's'} later';
      return SensorInsight(InsightKind.together, 'together:${ea.key}:${eb.key}',
          'When ${first.label.toLowerCase()} is higher than usual for the hour, ${second.label.toLowerCase()} tends to be $how $when '
              '(strength ${best.abs().toStringAsFixed(2)} of 1, over $n hours). That does not say one causes the other.',
          [first.key, second.key], best.abs() * (n >= 336 ? 1 : 0.85),
          SensorQuery([first.key, second.key], times: SensorTimes.week, form: bestLag == 0 ? SensorForm.scatter : SensorForm.line));
    });
  }

  /// One figure a day: a counter's total, or the mean. Days with fewer than 12 recorded hours, and today, are left out.
  static Map<DateTime, double> _daily(String key, Map<int, double> v, DateTime today) {
    final by = <DateTime, List<double>>{};
    for (final e in v.entries) {
      by.putIfAbsent(_day(e.key), () => []).add(e.value);
    }
    final counter = SensorCatalog.of(key)!.roll == SensorRoll.counter;
    return {
      for (final d in (by.keys.toList()..sort()))
        if (d.isBefore(today) && by[d]!.length >= 12) d: counter ? by[d]!.reduce((a, b) => a + b) : mean(by[d]!),
    };
  }

  /// The chance of two groups of days this far apart from nothing (rank sum, with ties).
  static double? rankSum(List<double> a, List<double> b) {
    if (a.length < 4 || b.length < 4) return null;
    final r = ranks([...a, ...b]);
    final n = a.length, m = b.length;
    final w = r.take(n).fold<double>(0, (s, x) => s + x + 1);
    final ties = <double, int>{};
    for (final x in r) {
      ties.update(x, (c) => c + 1, ifAbsent: () => 1);
    }
    final total = n + m;
    final adjust = ties.values.fold<double>(0, (s, c) => s + (c * c * c - c)) / (total * (total - 1));
    final sd = math.sqrt(n * m / 12 * (total + 1 - adjust));
    if (sd < 1e-9) return null;
    return tail((w - n * (total + 1) / 2).abs() / sd);
  }

  static String _fig(String key, double v) => SensorQueries.withUnit(v, SensorCatalog.of(key)!.unit);
  static String _low(String key) => SensorCatalog.of(key)!.label.toLowerCase();
  static String _cap(String s) => s[0].toUpperCase() + s.substring(1);
  static bool _worth(double a, double b, List<double> all) {
    final m = median(all), spread = median([for (final v in all) (v - m).abs()]);
    return (a - b).abs() > math.max(spread, 1e-9) && (a - b).abs() > 0.02 * math.max(a.abs(), b.abs());
  }

  static _Test? _weekend(String k, Map<DateTime, double> d) {
    if (k == 'charging') return null;
    final off = [for (final e in d.entries) if (e.key.weekday > 5) e.value], on = [for (final e in d.entries) if (e.key.weekday <= 5) e.value];
    final p = rankSum(off, on);
    if (p == null) return null;
    return _Test(p, () {
      final a = median(off), b = median(on);
      if (!_worth(a, b, [...off, ...on])) return null;
      return SensorInsight(InsightKind.condition, 'weekend:$k',
          '${_cap(_low(k))} is usually ${a > b ? 'higher' : 'lower'} on weekends: about ${_fig(k, a)} a day, against ${_fig(k, b)} on weekdays '
              '(${off.length} weekend days and ${on.length} weekdays).',
          [k], 0.6, SensorQuery([k], times: SensorTimes.month, group: SensorGroupBy.weekday, form: SensorForm.bars));
    });
  }

  static _Test? _trend(String k, Map<DateTime, double> d) {
    if (k == 'charging' || d.length < _minDays) return null;
    final v = d.values.toList(), n = v.length;
    // Mann-Kendall on the day figures, thinned when one day is much like the next.
    var s = 0;
    for (var i = 0; i < n; i++) {
      for (var j = i + 1; j < n; j++) {
        s += v[j].compareTo(v[i]);
      }
    }
    final sticky = _sticky(v);
    final sd = math.sqrt(n * (n - 1) * (2 * n + 5) / 18 * (1 + sticky) / (1 - sticky));
    return _Test(tail((s.abs() - 1).clamp(0, double.infinity) / sd), () {
      final third = math.max(3, n ~/ 3);
      final a = median(v.sublist(0, third)), b = median(v.sublist(n - third));
      if (!_worth(a, b, v)) return null;
      return SensorInsight(InsightKind.trend, 'trend:$k',
          '${_cap(_low(k))} has been ${b > a ? 'rising' : 'falling'} over the last $n recorded days: about ${_fig(k, a)} a day at the start, ${_fig(k, b)} lately.',
          [k], 0.65, SensorQuery([k], times: SensorTimes.month, bucket: SensorBucket.day, shape: SensorShape.plain));
    });
  }

  static _Test? _changed(String k, Map<DateTime, double> d) {
    if (k == 'charging' || d.length < _minDays + 7) return null;
    final v = d.values.toList();
    final lately = v.sublist(v.length - 7), before = v.sublist(0, v.length - 7);
    final p = rankSum(lately, before);
    if (p == null) return null;
    return _Test(p, () {
      final a = median(lately), b = median(before);
      if (!_worth(a, b, v)) return null;
      return SensorInsight(InsightKind.change, 'change:$k',
          '${_cap(_low(k))} changed about a week ago: around ${_fig(k, a)} a day over the last 7 recorded days, against ${_fig(k, b)} before that.',
          [k], 0.75, SensorQuery([k], times: SensorTimes.month, bucket: SensorBucket.day));
    });
  }

  /// Yesterday against the owner's own normal, from at least two weeks of it.
  static SensorInsight? _unusual(String k, Map<DateTime, double> d, DateTime today) {
    final yesterday = DateTime(today.year, today.month, today.day - 1);
    final v = d[yesterday];
    final rest = [for (final e in d.entries) if (e.key != yesterday) e.value];
    if (v == null || rest.length < _minDays || k == 'charging') return null;
    final m = median(rest), spread = median([for (final x in rest) (x - m).abs()]) * 1.4826;
    if (spread < 1e-9) return null;
    final z = (v - m) / spread;
    if (z.abs() < 4 || !_worth(v, m, rest)) return null;
    return SensorInsight(InsightKind.unusual, 'unusual:$k:${yesterday.toIso8601String().substring(0, 10)}',
        'Yesterday was out of the ordinary for ${_low(k)}: ${_fig(k, v)}, when ${_fig(k, m)} is your normal over ${rest.length} days.',
        [k], math.min(1, 0.5 + z.abs() / 20), SensorQuery([k], times: SensorTimes.month, bucket: SensorBucket.day));
  }

  static SensorInsight? _record(String k, Map<DateTime, double> d, DateTime today) {
    if (k != 'steps_total' || d.length < _minDays) return null;
    final yesterday = DateTime(today.year, today.month, today.day - 1);
    final v = d[yesterday];
    if (v == null || d.entries.any((e) => e.key != yesterday && e.value >= v)) return null;
    return SensorInsight(InsightKind.record, 'record:$k:${yesterday.toIso8601String().substring(0, 10)}',
        'Yesterday was your highest day for steps in the ${d.length} recorded days: ${_fig(k, v)}.', [k], 0.7,
        SensorQuery([k], times: SensorTimes.month, bucket: SensorBucket.day, form: SensorForm.bars));
  }

  /// The hour the phone usually goes on the charger for its longest stay, when there is one.
  static SensorInsight? _plugTime(Map<int, double> charging) {
    final hours = charging.keys.toList()..sort();
    final begins = <DateTime, (int, int)>{}; // day -> (start hour, length)
    for (var i = 0; i < hours.length; i++) {
      if (charging[hours[i]]! < 0.5 || (i > 0 && hours[i - 1] == hours[i] - 1 && charging[hours[i - 1]]! >= 0.5)) continue;
      if (i == 0 || hours[i - 1] != hours[i] - 1) continue; // it began while nothing was recorded
      var end = i;
      while (end + 1 < hours.length && hours[end + 1] == hours[end] + 1 && charging[hours[end + 1]]! >= 0.5) {
        end++;
      }
      // A night starts at noon, so 11 PM and 1 AM are the same evening.
      final day = _day(hours[i] - 12);
      final length = end - i + 1;
      if (length > (begins[day]?.$2 ?? 1)) begins[day] = (hours[i], length);
    }
    if (begins.length < 7) return null;
    var s = 0.0, c = 0.0;
    for (final b in begins.values) {
      final a = _at(b.$1).hour * math.pi / 12;
      s += math.sin(a);
      c += math.cos(a);
    }
    final together = math.sqrt(s * s + c * c) / begins.length;
    if (together < 0.9) return null;
    final h = ((math.atan2(s, c) * 12 / math.pi + 24) % 24).round() % 24;
    return SensorInsight(InsightKind.habit, 'habit:charging',
        'You usually plug in for the longest charge around ${SensorQueries.hour(h)} (${begins.length} nights).', const ['charging'], 0.55,
        const SensorQuery(['charging'], times: SensorTimes.month, group: SensorGroupBy.hourOfDay, form: SensorForm.bars));
  }
}
