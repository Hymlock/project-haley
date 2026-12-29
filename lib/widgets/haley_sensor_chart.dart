// Charts of the sensor record: lines and bars over time, one stream against another, an hour by
// weekday map, and a plain table. One painter draws them on the sensor pages and into the picture
// shown on the card, so both look the same. Two units never share an axis: each unit has its own
// panel on the one time line. A gap in a stream is a gap in its line.
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import '../services/haley_sensor_catalog.dart';
import '../services/haley_sensor_query.dart';
import '../theme/app_theme.dart';

/// Series colours: eight hues told apart by colour-blind eyes too, one set for each background.
abstract final class SensorColors {
  static const _light = [0xFF257DE0, 0xFFF47230, 0xFF00B894, 0xFFF2A600, 0xFFEE7FAC, 0xFF008A17, 0xFF6A4CE2, 0xFFEC4647];
  static const _dark = [0xFF338CED, 0xFFE76624, 0xFF00A888, 0xFFD28E05, 0xFFE24D8B, 0xFF0AAC23, 0xFF9887EF, 0xFFEB6263];
  static final _slot = <String, int>{};

  /// A stream keeps its colour while others come and go.
  static Map<String, Color> of(Iterable<String> keys, bool dark) {
    final used = {for (final k in keys) if (_slot[k] != null) _slot[k]!};
    final seen = <int>{};
    for (final k in keys) {
      var s = _slot[k];
      if (s == null || !seen.add(s)) {
        s = List.generate(8, (i) => i).where((i) => !used.contains(i) && !seen.contains(i)).firstOrNull ?? (seen.length % 8);
        _slot[k] = s;
        seen.add(s);
      }
    }
    return {for (final k in keys) k: Color((dark ? _dark : _light)[_slot[k]!])};
  }

  /// Light to dark of one hue: how much, not which.
  static Color amount(double t, bool dark) => Color.lerp(
      dark ? const Color(0xFF0E3D7E) : const Color(0xFFCCE3FD), dark ? const Color(0xFF9DC8F7) : const Color(0xFF0E3D7E), t.clamp(0, 1))!;
}

class _Ink {
  const _Ink(this.dark);
  final bool dark;
  Color get ground => dark ? const Color(0xFF0B121C) : const Color(0xFFFFFFFF);
  Color get text => dark ? const Color(0xFFEFEFEF) : const Color(0xFF1B1B1F);
  Color get quiet => dark ? const Color(0xFF9CA7B4) : const Color(0xFF5E5E66);
  Color get grid => dark ? const Color(0xFF1E2A38) : const Color(0xFFE3E5EA);
}

/// One panel per unit, in the order the streams were asked for.
List<List<SensorLine>> sensorPanels(SensorView v) {
  final out = <String, List<SensorLine>>{};
  for (final l in v.lines) {
    // A state or a count has no unit; each is its own measure all the same.
    final unit = l.shownUnit.isEmpty ? '${l.entry.key} ' : l.shownUnit;
    out.putIfAbsent(unit, () => []).add(l);
  }
  return out.values.toList();
}

/// The height a chart wants at its usual size.
double sensorChartHeight(SensorView v) => switch (v.query.form) {
      SensorForm.scatter => 300,
      SensorForm.heat => 250,
      _ => math.max(1, sensorPanels(v).length) * 168.0 + 8,
    };

class _ChartPainter extends CustomPainter {
  _ChartPainter(this.v, this.dark, {this.at, this.text = 1});
  final SensorView v;
  final bool dark;

  /// The slot the finger is on.
  final int? at;
  final double text;
  static const left = 46.0, right = 12.0;

  late final _Ink ink = _Ink(dark);
  late final Map<String, Color> colors = SensorColors.of(v.query.streams, dark);

  double _say(Canvas c, String s, Offset o, {Color? color, double size = 11, bool bold = false, TextAlign align = TextAlign.left, double max = 400}) {
    final p = TextPainter(
        text: TextSpan(text: s, style: TextStyle(color: color ?? ink.quiet, fontSize: size * text, fontWeight: bold ? FontWeight.w600 : FontWeight.w400)),
        textDirection: TextDirection.ltr, maxLines: 1, ellipsis: '…')
      ..layout(maxWidth: math.max(8, max));
    final x = align == TextAlign.right ? o.dx - p.width : align == TextAlign.center ? o.dx - p.width / 2 : o.dx;
    p.paint(c, Offset(x, o.dy));
    return p.width;
  }

  @override
  void paint(Canvas c, Size size) {
    if (v.empty) {
      _say(c, 'No readings here yet', Offset(size.width / 2, size.height / 2 - 8), align: TextAlign.center, size: 13);
      return;
    }
    switch (v.query.form) {
      case SensorForm.scatter when v.lines.length >= 2:
        _scatter(c, size);
      case SensorForm.heat:
        _heat(c, size);
      default:
        final panels = sensorPanels(v);
        final h = size.height / panels.length;
        for (var i = 0; i < panels.length; i++) {
          _panel(c, Rect.fromLTWH(0, h * i, size.width, h), panels[i]);
        }
    }
  }

  static (double, double) _range(Iterable<double> all, {required bool zero}) {
    var lo = all.reduce(math.min), hi = all.reduce(math.max);
    if (zero) {
      lo = math.min(0, lo);
      hi = math.max(0, hi);
    }
    if (hi - lo < 1e-9) {
      hi += hi == 0 ? 1 : hi.abs() * 0.1;
      if (!zero) lo -= lo.abs() * 0.1;
    }
    final step = _step((hi - lo) / 3);
    return ((lo / step).floor() * step, (hi / step).ceil() * step);
  }

  static double _step(double rough) {
    final p = math.pow(10, (math.log(rough) / math.ln10).floor()).toDouble();
    final m = rough / p;
    return (m <= 1 ? 1 : m <= 2 ? 2 : m <= 5 ? 5 : 10) * p;
  }

  void _panel(Canvas c, Rect r, List<SensorLine> lines) {
    final single = lines.length == 1;
    var x = r.left + 4;
    for (final l in lines) {
      final color = colors[l.entry.key]!.withValues(alpha: l.faint ? 0.45 : 1);
      c.drawRRect(RRect.fromRectAndRadius(Rect.fromLTWH(x, r.top + 8 * text, 10, 3), const Radius.circular(2)), Paint()..color = color);
      final name = single || l == lines.first ? (l.shownUnit.isEmpty ? l.name : '${l.name}, ${l.shownUnit}') : l.name;
      x += 14 + _say(c, name, Offset(x + 14, r.top + 2), color: ink.text, size: 12, bold: true, max: r.right - x - 16) + 12;
      if (x > r.right - 40) break;
    }
    final plot = Rect.fromLTRB(r.left + left, r.top + 20 * text + 4, r.right - right, r.bottom - 18 * text - 4);
    if (plot.height < 20 || plot.width < 20) return;
    final bars = v.query.form == SensorForm.bars;
    final state = lines.every((l) => const {'charging', 'near', 'screen_on', 'uwb_available'}.contains(l.entry.key)) && v.query.shape == SensorShape.plain;
    final have = [for (final l in lines) ...l.values.whereType<double>()];
    if (have.isEmpty) {
      _say(c, 'No readings', plot.center - const Offset(30, 6));
      return;
    }
    var (lo, hi) = state ? (0.0, 1.0) : lines.every((l) => l.entry.roll == SensorRoll.direction) ? (0.0, 360.0) : _range(have, zero: bars);
    final step = state ? 0.5 : hi - lo == 360 ? 90.0 : _step((hi - lo) / 3);
    double y(double d) => plot.bottom - (d - lo) / (hi - lo) * plot.height;
    final n = v.labels.length;
    double xOf(num i) => bars ? plot.left + (i + 0.5) * plot.width / n : plot.left + (n == 1 ? 0.5 : i / (n - 1)) * plot.width;
    for (var t = lo; t <= hi + step / 1000; t += step) {
      c.drawLine(Offset(plot.left, y(t)), Offset(plot.right, y(t)), Paint()..color = ink.grid..strokeWidth = 1);
      _say(c, state ? (t == 0 ? 'no' : t == 1 ? 'yes' : '') : SensorQueries.number(t), Offset(plot.left - 6, y(t) - 7 * text), align: TextAlign.right, size: 10.5);
    }
    _times(c, plot, xOf);
    final shown = lines.where((l) => !l.faint).length;
    for (final l in [...lines.where((l) => l.faint), ...lines.where((l) => !l.faint)]) {
      final color = colors[l.entry.key]!.withValues(alpha: l.faint ? 0.45 : 1);
      if (bars) {
        final all = lines.indexOf(l), w = math.min(28.0, plot.width / n * 0.8 / lines.length);
        for (var i = 0; i < n; i++) {
          final d = l.values[i];
          if (d == null) continue;
          final cx = xOf(i) + (all - (lines.length - 1) / 2) * w;
          final top = math.min(y(d), y(0)), bottom = math.max(y(d), y(0));
          c.drawRRect(RRect.fromRectAndCorners(Rect.fromLTRB(cx - w / 2 + 1, top, math.max(cx - w / 2 + 1.5, cx + w / 2 - 1), bottom),
              topLeft: Radius.circular(d >= 0 ? math.min(4, w / 3) : 0), topRight: Radius.circular(d >= 0 ? math.min(4, w / 3) : 0),
              bottomLeft: Radius.circular(d < 0 ? math.min(4, w / 3) : 0), bottomRight: Radius.circular(d < 0 ? math.min(4, w / 3) : 0)),
              Paint()..color = color.withValues(alpha: at == null || at == i ? color.a : color.a * 0.45));
        }
        continue;
      }
      // The lowest and highest of each period, behind a single line only.
      if (shown == 1 && !l.faint && l.lows.isNotEmpty) {
        final band = Paint()..color = color.withValues(alpha: 0.14);
        for (final (a, b) in _runs(l.values)) {
          if (a == b) continue;
          final path = Path()..moveTo(xOf(a), y(l.highs[a]!.clamp(lo, hi)));
          for (var i = a + 1; i <= b; i++) {
            path.lineTo(xOf(i), y(l.highs[i]!.clamp(lo, hi)));
          }
          for (var i = b; i >= a; i--) {
            path.lineTo(xOf(i), y(l.lows[i]!.clamp(lo, hi)));
          }
          c.drawPath(path..close(), band);
        }
      }
      final pen = Paint()..color = color..strokeWidth = 2..style = PaintingStyle.stroke..strokeJoin = StrokeJoin.round..strokeCap = StrokeCap.round;
      final direction = l.entry.roll == SensorRoll.direction;
      for (final (a, b) in _runs(l.values)) {
        if (a == b || direction) {
          // Headings as dots: a line from 359 to 1 would cross the whole chart.
          for (var i = a; i <= b; i++) {
            c.drawCircle(Offset(xOf(i), y(l.values[i]!)), 2.2, Paint()..color = color);
          }
          continue;
        }
        final path = Path()..moveTo(xOf(a), y(l.values[a]!));
        for (var i = a + 1; i <= b; i++) {
          path.lineTo(xOf(i), y(l.values[i]!));
        }
        c.drawPath(path, pen);
      }
    }
    final i = at;
    if (i != null && i < n) {
      c.drawLine(Offset(xOf(i), plot.top), Offset(xOf(i), plot.bottom), Paint()..color = ink.quiet..strokeWidth = 1);
      if (!bars) {
        for (final l in lines) {
          final d = l.values[i];
          if (d == null) continue;
          c.drawCircle(Offset(xOf(i), y(d)), 6, Paint()..color = ink.ground);
          c.drawCircle(Offset(xOf(i), y(d)), 4, Paint()..color = colors[l.entry.key]!);
        }
      }
    }
  }

  /// The stretches with a reading in every slot.
  static List<(int, int)> _runs(List<double?> v) {
    final out = <(int, int)>[];
    for (var i = 0; i < v.length; i++) {
      if (v[i] == null) continue;
      var j = i;
      while (j + 1 < v.length && v[j + 1] != null) {
        j++;
      }
      out.add((i, j));
      i = j;
    }
    return out;
  }

  void _times(Canvas c, Rect plot, double Function(num) xOf) {
    final n = v.labels.length;
    final fit = math.max(1, (plot.width / (76 * text)).floor());
    final every = math.max(1, (n / fit).ceil());
    for (var i = 0; i < n; i += every) {
      final x = xOf(i);
      if (x > plot.right - 18) break;
      _say(c, v.labels[i], Offset(i == 0 && v.query.form != SensorForm.bars ? x : x, plot.bottom + 4),
          align: i == 0 && v.query.form != SensorForm.bars ? TextAlign.left : TextAlign.center, size: 10.5);
    }
  }

  void _scatter(Canvas c, Size size) {
    final a = v.lines[0], b = v.lines[1];
    final points = [for (var i = 0; i < v.labels.length; i++) if (a.values[i] != null && b.values[i] != null) (i, a.values[i]!, b.values[i]!)];
    String name(SensorLine l) => l.shownUnit.isEmpty ? l.name : '${l.name}, ${l.shownUnit}';
    _say(c, '${name(b)} (up)', const Offset(4, 2), color: ink.text, size: 12, bold: true, max: size.width - 8);
    final plot = Rect.fromLTRB(left, 24 * text, size.width - right, size.height - 38 * text);
    _say(c, '${name(a)} (across)', Offset(plot.center.dx, size.height - 18 * text), color: ink.text, size: 12, bold: true, align: TextAlign.center, max: size.width - 8);
    if (points.isEmpty) {
      _say(c, 'These were never read at the same time', plot.center, align: TextAlign.center, size: 13);
      return;
    }
    final (x0, x1) = _range(points.map((p) => p.$2), zero: false);
    final (y0, y1) = _range(points.map((p) => p.$3), zero: false);
    double x(double d) => plot.left + (d - x0) / (x1 - x0) * plot.width;
    double y(double d) => plot.bottom - (d - y0) / (y1 - y0) * plot.height;
    final sx = _step((x1 - x0) / 3), sy = _step((y1 - y0) / 3);
    for (var t = y0; t <= y1 + sy / 1000; t += sy) {
      c.drawLine(Offset(plot.left, y(t)), Offset(plot.right, y(t)), Paint()..color = ink.grid);
      _say(c, SensorQueries.number(t), Offset(plot.left - 6, y(t) - 7 * text), align: TextAlign.right, size: 10.5);
    }
    for (var t = x0; t <= x1 + sx / 1000; t += sx) {
      _say(c, SensorQueries.number(t), Offset(x(t), plot.bottom + 4), align: TextAlign.center, size: 10.5);
    }
    final color = colors[b.entry.key]!;
    for (final (i, px, py) in points) {
      final on = i == at;
      c.drawCircle(Offset(x(px), y(py)), on ? 7 : 5, Paint()..color = ink.ground);
      c.drawCircle(Offset(x(px), y(py)), on ? 6 : 4, Paint()..color = color.withValues(alpha: on || at == null ? 0.8 : 0.4));
    }
  }

  void _heat(Canvas c, Size size) {
    final l = v.lines.first;
    _say(c, l.shownUnit.isEmpty ? l.name : '${l.name}, ${l.shownUnit}', const Offset(4, 2), color: ink.text, size: 12, bold: true, max: size.width - 8);
    final have = l.values.whereType<double>();
    final lo = have.reduce(math.min), hi = have.reduce(math.max);
    final plot = Rect.fromLTRB(left, 24 * text, size.width - right, size.height - 42 * text);
    final w = plot.width / 24, h = plot.height / 7;
    const days = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
    for (var d = 0; d < 7; d++) {
      _say(c, days[d], Offset(plot.left - 6, plot.top + h * (d + 0.5) - 7 * text), align: TextAlign.right, size: 10.5);
      for (var hour = 0; hour < 24; hour++) {
        final i = d * 24 + hour, x = l.values[i];
        final cell = RRect.fromRectAndRadius(Rect.fromLTWH(plot.left + w * hour + 1, plot.top + h * d + 1, w - 2, h - 2), const Radius.circular(2));
        c.drawRRect(cell, Paint()..color = x == null ? ink.grid : SensorColors.amount(hi == lo ? 0.5 : (x - lo) / (hi - lo), dark));
        if (i == at) c.drawRRect(cell, Paint()..color = ink.text..style = PaintingStyle.stroke..strokeWidth = 2);
      }
    }
    for (var hour = 0; hour < 24; hour += 6) {
      _say(c, SensorQueries.hour(hour), Offset(plot.left + w * hour, plot.bottom + 3), size: 10.5);
    }
    final y = size.height - 14 * text;
    for (var i = 0; i < 40; i++) {
      c.drawRect(Rect.fromLTWH(plot.left + i * 2.0, y, 2, 8), Paint()..color = SensorColors.amount(i / 39, dark));
    }
    _say(c, SensorQueries.number(lo), Offset(plot.left - 6, y - 3), align: TextAlign.right, size: 10.5);
    final end = _say(c, SensorQueries.number(hi), Offset(plot.left + 86, y - 3), size: 10.5);
    _say(c, 'plain squares: no readings', Offset(plot.left + 98 + end, y - 3), size: 10.5, max: plot.right - plot.left - 98 - end);
  }

  /// The slot under a touch.
  int slotAt(Offset p, Size size) {
    final n = v.labels.length;
    if (v.query.form == SensorForm.heat) {
      final plot = Rect.fromLTRB(left, 24 * text, size.width - right, size.height - 42 * text);
      final h = ((p.dx - plot.left) / plot.width * 24).floor().clamp(0, 23), d = ((p.dy - plot.top) / plot.height * 7).floor().clamp(0, 6);
      return d * 24 + h;
    }
    if (v.query.form == SensorForm.scatter && v.lines.length >= 2) {
      final a = v.lines[0], b = v.lines[1];
      final (x0, x1) = _range(a.values.whereType<double>(), zero: false);
      final (y0, y1) = _range(b.values.whereType<double>(), zero: false);
      final plot = Rect.fromLTRB(left, 24 * text, size.width - right, size.height - 38 * text);
      var best = 0, near = double.infinity;
      for (var i = 0; i < n; i++) {
        if (a.values[i] == null || b.values[i] == null) continue;
        final o = Offset(plot.left + (a.values[i]! - x0) / (x1 - x0) * plot.width, plot.bottom - (b.values[i]! - y0) / (y1 - y0) * plot.height);
        final d = (o - p).distanceSquared;
        if (d < near) {
          near = d;
          best = i;
        }
      }
      return best;
    }
    final t = (p.dx - left) / (size.width - left - right);
    return v.query.form == SensorForm.bars ? (t * n).floor().clamp(0, n - 1) : (t * (n - 1)).round().clamp(0, n - 1);
  }

  @override
  bool shouldRepaint(_ChartPainter old) => old.v != v || old.at != at || old.dark != dark || old.text != text;
}

/// The chart to touch: a finger along it reads out each moment.
class HaleySensorChart extends StatefulWidget {
  const HaleySensorChart(this.view, {super.key, this.height});
  final SensorView view;
  final double? height;

  @override
  State<HaleySensorChart> createState() => _HaleySensorChartState();
}

class _HaleySensorChartState extends State<HaleySensorChart> {
  int? _at;

  @override
  void didUpdateWidget(HaleySensorChart old) {
    super.didUpdateWidget(old);
    if (old.view != widget.view) _at = null;
  }

  @override
  Widget build(BuildContext context) {
    final v = widget.view;
    if (v.query.form == SensorForm.table) return _SensorTable(v);
    final dark = Theme.of(context).brightness == Brightness.dark;
    final text = MediaQuery.textScalerOf(context).scale(1).clamp(1.0, 1.6);
    final painter = _ChartPainter(v, dark, at: _at, text: text);
    final ink = _Ink(dark);
    final colors = SensorColors.of(v.query.streams, dark);
    final i = _at;
    return Semantics(
      label: '${v.query.title}. ${SensorQueries.describe(v)}',
      child: ExcludeSemantics(
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          // Always the same height, so the chart does not jump when a finger lands on it.
          ConstrainedBox(
            constraints: BoxConstraints(minHeight: 20 * text),
            child: i == null || i >= v.labels.length
                ? Text(v.empty ? '' : 'Slide a finger along the chart to read it', style: TextStyle(fontSize: HaleyDesign.small, color: ink.quiet))
                : Wrap(spacing: 10, children: [
                    Text(v.labels[i], style: TextStyle(fontSize: HaleyDesign.small, fontWeight: FontWeight.w600, color: ink.text)),
                    for (final l in v.lines)
                      Row(mainAxisSize: MainAxisSize.min, children: [
                        Container(width: 8, height: 8, margin: const EdgeInsets.only(right: 4),
                            decoration: BoxDecoration(shape: BoxShape.circle, color: colors[l.entry.key]!.withValues(alpha: l.faint ? 0.45 : 1))),
                        Text('${l.faint ? 'before: ' : ''}${l.values[i] == null ? 'no reading' : SensorQueries.withUnit(l.values[i]!, l.shownUnit)}',
                            style: TextStyle(fontSize: HaleyDesign.small, color: ink.text)),
                      ]),
                  ]),
          ),
          const SizedBox(height: 4),
          LayoutBuilder(builder: (context, box) {
            final size = Size(box.maxWidth, (widget.height ?? sensorChartHeight(v)) * (1 + (text - 1) * 0.4));
            void touch(Offset p) => setState(() => _at = painter.slotAt(p, size));
            return GestureDetector(
              onTapDown: (d) => touch(d.localPosition),
              onHorizontalDragStart: (d) => touch(d.localPosition),
              onHorizontalDragUpdate: (d) => touch(d.localPosition),
              child: CustomPaint(size: size, painter: painter),
            );
          }),
          if (v.coarse)
            Text('Older parts are from summaries; the detailed readings have been thinned out.', style: TextStyle(fontSize: HaleyDesign.small, color: ink.quiet)),
        ]),
      ),
    );
  }
}

class _SensorTable extends StatelessWidget {
  const _SensorTable(this.v);
  final SensorView v;

  @override
  Widget build(BuildContext context) {
    final rows = [for (var i = v.labels.length - 1; i >= 0; i--) if (v.lines.any((l) => l.values[i] != null)) i];
    if (rows.isEmpty) return const Padding(padding: EdgeInsets.all(16), child: Text('No readings here yet'));
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: DataTable(
          headingRowHeight: 40, dataRowMinHeight: 30, dataRowMaxHeight: 38, columnSpacing: 22,
          columns: [
            const DataColumn(label: Text('When')),
            for (final l in v.lines) DataColumn(numeric: true, label: Text(l.shownUnit.isEmpty ? l.name : '${l.name} (${l.shownUnit})')),
          ],
          rows: [
            for (final i in rows.take(60))
              DataRow(cells: [
                DataCell(Text(v.labels[i])),
                for (final l in v.lines) DataCell(Text(l.values[i] == null ? '' : SensorQueries.number(l.values[i]!))),
              ]),
          ],
        ),
      ),
      if (rows.length > 60) Text('The newest 60 of ${rows.length}. Save it as a spreadsheet for all of them.', style: Theme.of(context).textTheme.bodySmall),
    ]);
  }
}

/// A small line of the last day beside a sensor's name.
class SensorSpark extends StatelessWidget {
  const SensorSpark(this.values, {super.key, required this.color});
  final List<double?> values;
  final Color color;

  @override
  Widget build(BuildContext context) => ExcludeSemantics(child: CustomPaint(size: const Size(64, 24), painter: _SparkPainter(values, color)));
}

class _SparkPainter extends CustomPainter {
  const _SparkPainter(this.v, this.color);
  final List<double?> v;
  final Color color;

  @override
  void paint(Canvas c, Size s) {
    final have = v.whereType<double>().toList();
    if (have.length < 2) return;
    final lo = have.reduce(math.min), hi = have.reduce(math.max);
    Offset at(int i) => Offset(i / (v.length - 1) * s.width, s.height - 2 - (hi == lo ? 0.5 : (v[i]! - lo) / (hi - lo)) * (s.height - 4));
    final pen = Paint()..color = color..strokeWidth = 1.5..style = PaintingStyle.stroke..strokeJoin = StrokeJoin.round;
    for (final (a, b) in _ChartPainter._runs(v)) {
      if (a == b) {
        c.drawCircle(at(a), 1, Paint()..color = color);
        continue;
      }
      final path = Path()..moveTo(at(a).dx, at(a).dy);
      for (var i = a + 1; i <= b; i++) {
        path.lineTo(at(i).dx, at(i).dy);
      }
      c.drawPath(path, pen);
    }
  }

  @override
  bool shouldRepaint(_SparkPainter old) => old.v != v || old.color != color;
}

/// The same chart as a picture, for the card, the picture table and saving.
Future<Uint8List?> sensorChartPng(SensorView v, {bool dark = true, double width = 720}) async {
  final ink = _Ink(dark);
  const pad = 20.0, text = 1.35;
  final table = v.query.form == SensorForm.table;
  final rows = [for (var i = v.labels.length - 1; i >= 0; i--) if (v.lines.any((l) => l.values[i] != null)) i].take(24).toList();
  final body = table ? (rows.length + 1) * 26.0 : sensorChartHeight(v) * 1.35;
  final height = pad * 2 + 40 + body;
  final rec = ui.PictureRecorder();
  final c = Canvas(rec, Rect.fromLTWH(0, 0, width, height));
  c.drawRect(Rect.fromLTWH(0, 0, width, height), Paint()..color = ink.ground);
  void say(String s, Offset o, {Color? color, double size = 15, bool bold = false, double max = 600}) {
    (TextPainter(
            text: TextSpan(text: s, style: TextStyle(color: color ?? ink.text, fontSize: size, fontWeight: bold ? FontWeight.w700 : FontWeight.w400)),
            textDirection: TextDirection.ltr, maxLines: 1, ellipsis: '…')
          ..layout(maxWidth: max))
        .paint(c, o);
  }

  say(v.query.title, const Offset(pad, pad), size: 19, bold: true, max: width - pad * 2);
  if (table) {
    final w = (width - pad * 2 - 150) / v.lines.length;
    for (var k = 0; k < v.lines.length; k++) {
      final l = v.lines[k];
      say(l.shownUnit.isEmpty ? l.name : '${l.name} (${l.shownUnit})', Offset(pad + 150 + k * w, pad + 40), color: ink.quiet, max: w - 8);
    }
    for (var i = 0; i < rows.length; i++) {
      final y = pad + 40 + (i + 1) * 26.0;
      say(v.labels[rows[i]], Offset(pad, y), max: 144);
      for (var k = 0; k < v.lines.length; k++) {
        final d = v.lines[k].values[rows[i]];
        if (d != null) say(SensorQueries.number(d), Offset(pad + 150 + k * w, y), max: w - 8);
      }
    }
  } else {
    c.translate(pad, pad + 40);
    _ChartPainter(v, dark, text: text).paint(c, Size(width - pad * 2, body));
  }
  final picture = rec.endRecording();
  final image = await picture.toImage(width.round(), height.round());
  picture.dispose();
  final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
  image.dispose();
  return bytes?.buffer.asUint8List();
}
