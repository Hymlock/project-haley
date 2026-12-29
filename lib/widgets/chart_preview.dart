// Accessible preview of typed ChartData (lib/services/chart_data.dart).
//
// One small bar chart per series (no dual axes, so units never mix), each
// with its own unit-labelled value axis. Source-stated uncertainty is drawn
// as an error bar; low-OCR-confidence values are drawn hollow with a "?"
// and listed as warnings. Every chart also has a plain data table and a
// spoken summary, so the same content works headless by voice and with
// TalkBack. If the capture it came from has changed, nothing is drawn.

import '../theme/app_theme.dart';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import '../services/chart_data.dart';
import '../services/chart_speech.dart';

export '../services/chart_speech.dart' show describeChart, describePoint;

/// Renders [data] to a PNG for attaching (same bars, error bars and "?"
/// marks as the preview, plus title, source photo and every warning).
/// Refuses (returns null) when [currentCapture] is not the exact source.
Future<Uint8List?> renderChartPng(
  ChartData data,
  CaptureRef currentCapture, {
  double width = 800,
  String? sourceLabel,
}) async {
  if (!data.matchesCapture(currentCapture)) return null;
  const pad = 24.0, chartH = 220.0, line = 22.0;
  const ink = Color(0xFF1B1B1F),
      muted = Color(0xFF5E5E66),
      bar = Color(0xFF2A5AA0);
  const grid = Color(0xFFD0D0D8), warn = Color(0xFF8C1D18);
  final style = const TextStyle(fontSize: HaleyDesign.label, color: ink);
  final warnLines = data.warnings.length;
  final height =
      pad * 2 +
      line * 2 +
      data.series.length * (chartH + line + 12) +
      (warnLines == 0 ? 0 : line * (warnLines + 1));
  final rec = ui.PictureRecorder();
  final canvas = Canvas(rec, Rect.fromLTWH(0, 0, width, height));
  canvas.drawRect(
    Rect.fromLTWH(0, 0, width, height),
    Paint()..color = const Color(0xFFFFFFFF),
  );
  var y = pad;
  void text(String s, TextStyle st) {
    final tp = TextPainter(
      text: TextSpan(text: s, style: st),
      textDirection: TextDirection.ltr,
      maxLines: 2,
      ellipsis: '…',
    )..layout(maxWidth: width - pad * 2);
    tp.paint(canvas, Offset(pad, y));
    y += math.max(line, tp.height + 4);
  }

  text(
    data.title.isEmpty ? 'Chart' : data.title,
    style.copyWith(fontSize: HaleyDesign.headline, fontWeight: FontWeight.w600),
  );
  text(
    '${sourceLabel ?? 'Source photo ${data.capture.id}'} · ${data.capture.sha256.substring(0, 12)}',
    style.copyWith(color: muted, fontSize: HaleyDesign.small),
  );
  for (final s in data.series) {
    text(
      s.unit == null ? s.name : '${s.name} (${s.unit})',
      style.copyWith(fontWeight: FontWeight.w600),
    );
    canvas.save();
    canvas.translate(pad, y);
    _BarPainter(
      series: s,
      axisLabel: s.name,
      categoryLabel: data.categoryLabel,
      bar: bar,
      ink: ink,
      muted: muted,
      grid: grid,
      textStyle: style.copyWith(fontSize: HaleyDesign.small),
    ).paint(canvas, Size(width - pad * 2, chartH));
    canvas.restore();
    y += chartH + 12;
  }
  if (warnLines > 0) {
    text(
      'Check before using:',
      style.copyWith(color: warn, fontWeight: FontWeight.w600),
    );
    for (final w in data.warnings) {
      text(w, style.copyWith(color: warn, fontSize: HaleyDesign.small));
    }
  }
  final img = await rec.endRecording().toImage(width.round(), height.ceil());
  try {
    final bytes = await img.toByteData(format: ui.ImageByteFormat.png);
    return bytes?.buffer.asUint8List();
  } finally {
    img.dispose();
  }
}

class ChartPreview extends StatelessWidget {
  const ChartPreview({
    super.key,
    required this.data,
    required this.currentCapture,
    this.embedded = false,
  });

  /// Render content inside a parent's scroll view instead of nesting viewports.
  final bool embedded;

  final ChartData data;

  /// The capture as it is now in Haley's private store.
  final CaptureRef currentCapture;

  @override
  Widget build(BuildContext context) {
    if (!data.matchesCapture(currentCapture)) {
      return Semantics(
        liveRegion: true,
        child: const Padding(
          padding: EdgeInsets.all(HaleyDesign.gutter),
          child: Text(
            'The photo this chart came from has changed or is gone, '
            'so I am not showing it. Take or pick the photo again.',
          ),
        ),
      );
    }
    final theme = Theme.of(context);
    final items = <Widget>[
      Semantics(
        header: true,
        child: Text(
          data.title.isEmpty ? 'Chart' : data.title,
          style: theme.textTheme.titleLarge,
        ),
      ),
      Text('Source photo ${data.capture.id}', style: theme.textTheme.bodySmall),
      if (data.warnings.isNotEmpty) _Warnings(data.warnings),
      for (final s in data.series)
        _SeriesChart(series: s, categoryLabel: data.categoryLabel),
    ];
    const inset = EdgeInsets.all(HaleyDesign.gutter);
    if (embedded) {
      return Padding(
        padding: inset,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: items,
        ),
      );
    }
    return ListView(padding: inset, children: items);
  }
}

class _Warnings extends StatelessWidget {
  const _Warnings(this.warnings);
  final List<String> warnings;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Container(
      key: const Key('chart-warnings'),
      margin: const EdgeInsets.symmetric(vertical: 12),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: cs.errorContainer,
        borderRadius: BorderRadius.circular(HaleyDesign.radius),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Semantics(
            header: true,
            child: Text(
              'Check before using (${warnings.length})',
              style: TextStyle(
                color: cs.onErrorContainer,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
          for (final w in warnings)
            Text(w, style: TextStyle(color: cs.onErrorContainer)),
        ],
      ),
    );
  }
}

class _SeriesChart extends StatelessWidget {
  const _SeriesChart({required this.series, required this.categoryLabel});
  final ChartSeries series;
  final String categoryLabel;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    // The letters drawn on the chart follow the phone's text size, like the ones around it.
    final drawn = theme.textTheme.bodySmall ?? const TextStyle(fontSize: HaleyDesign.small);
    final size = MediaQuery.textScalerOf(context).scale(drawn.fontSize ?? HaleyDesign.small);
    final axis = series.unit == null
        ? series.name
        : '${series.name} (${series.unit})';
    final summary =
        '$axis by ${categoryLabel.isEmpty ? 'row' : categoryLabel}. '
        '${series.points.map((p) => describePoint(p, series.unit)).join('; ')}.';
    return Padding(
      padding: const EdgeInsets.only(top: 20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Semantics(
            header: true,
            child: Text(axis, style: theme.textTheme.titleMedium),
          ),
          const SizedBox(height: 8),
          Semantics(
            key: Key('chart-${series.name}'),
            container: true,
            label: summary,
            image: true,
            excludeSemantics: true,
            child: SizedBox(
              height: 172 + 28 * size / HaleyDesign.small,
              width: double.infinity,
              child: CustomPaint(
                painter: _BarPainter(
                  series: series,
                  axisLabel: axis,
                  categoryLabel: categoryLabel,
                  bar: theme.colorScheme.primary,
                  ink: theme.colorScheme.onSurface,
                  muted: theme.colorScheme.onSurfaceVariant,
                  grid: theme.colorScheme.outlineVariant,
                  textStyle: drawn.copyWith(fontSize: size),
                ),
              ),
            ),
          ),
          // Plain table: the exact values, readable without the drawing.
          Table(
            key: Key('table-${series.name}'),
            columnWidths: const {0: FlexColumnWidth(2), 1: FlexColumnWidth(3)},
            children: [
              TableRow(
                children: [
                  Text(
                    categoryLabel.isEmpty ? 'Row' : categoryLabel,
                    style: const TextStyle(fontWeight: FontWeight.w600),
                  ),
                  Text(
                    axis,
                    style: const TextStyle(fontWeight: FontWeight.w600),
                  ),
                ],
              ),
              for (final p in series.points)
                TableRow(
                  children: [
                    Text(p.label.isEmpty ? 'row ${p.row}' : p.label),
                    Text(
                      [
                        withChartUnit(
                          p.value,
                          series.unit,
                        ).replaceFirst('minus ', '−'),
                        if (p.uncertainty != null)
                          '± ${fmtChartNumber(p.uncertainty!)}',
                        if (p.lowConfidence) '(check)',
                      ].join(' '),
                    ),
                  ],
                ),
            ],
          ),
        ],
      ),
    );
  }
}

class _BarPainter extends CustomPainter {
  _BarPainter({
    required this.series,
    required this.axisLabel,
    required this.categoryLabel,
    required this.bar,
    required this.ink,
    required this.muted,
    required this.grid,
    required this.textStyle,
  });

  final ChartSeries series;
  final String axisLabel;
  final String categoryLabel;
  final Color bar, ink, muted, grid;
  final TextStyle textStyle;

  TextPainter _text(String s, Color c) => TextPainter(
    text: TextSpan(
      text: s,
      style: textStyle.copyWith(color: c),
    ),
    textDirection: TextDirection.ltr,
    maxLines: 1,
    ellipsis: '…',
  );

  @override
  void paint(Canvas canvas, Size size) {
    final pts = series.points;
    if (pts.isEmpty) return;
    var lo = 0.0, hi = 0.0;
    for (final p in pts) {
      final u = p.uncertainty ?? 0;
      lo = math.min(lo, p.value - u);
      hi = math.max(hi, p.value + u);
    }
    if (hi == lo) hi = lo + 1;
    // Room for the numbers and names grows with the size of their letters.
    final grow = (textStyle.fontSize ?? HaleyDesign.small) / HaleyDesign.small;
    final left = 48.0 * grow, bottom = 28.0 * grow, top = 8.0 * grow;
    final w = size.width - left - 8, h = size.height - bottom - top;
    double y(double v) => top + h * (hi - v) / (hi - lo);

    final gridPaint = Paint()
      ..color = grid
      ..strokeWidth = 1;
    for (final v in [lo, if (lo < 0 && hi > 0) 0.0, hi]) {
      canvas.drawLine(Offset(left, y(v)), Offset(left + w, y(v)), gridPaint);
      final t = _text(fmtChartNumber(v), muted)..layout(maxWidth: left - 4);
      t.paint(canvas, Offset(left - 4 - t.width, y(v) - t.height / 2));
    }

    final slot = w / pts.length;
    final bw = math.max(4.0, slot * 0.6);
    final fill = Paint()..color = bar;
    final hollow = Paint()
      ..color = bar
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2;
    final err = Paint()
      ..color = ink
      ..strokeWidth = 1.5;
    for (var i = 0; i < pts.length; i++) {
      final p = pts[i];
      final cx = left + slot * (i + 0.5);
      final r = Rect.fromLTRB(
        cx - bw / 2,
        math.min(y(p.value), y(0)),
        cx + bw / 2,
        math.max(y(p.value), y(0)),
      );
      canvas.drawRect(r, p.lowConfidence ? hollow : fill);
      if (p.lowConfidence) {
        final q = _text('?', ink)..layout();
        q.paint(canvas, Offset(cx - q.width / 2, r.top - q.height));
      }
      final u = p.uncertainty;
      if (u != null && u > 0) {
        final a = y(p.value + u), b = y(p.value - u);
        canvas.drawLine(Offset(cx, a), Offset(cx, b), err);
        canvas.drawLine(Offset(cx - 5, a), Offset(cx + 5, a), err);
        canvas.drawLine(Offset(cx - 5, b), Offset(cx + 5, b), err);
      }
      final l = _text(p.label, ink)..layout(maxWidth: slot);
      l.paint(canvas, Offset(cx - l.width / 2, top + h + 4));
    }
  }

  @override
  bool shouldRepaint(_BarPainter old) =>
      old.series != series ||
      old.bar != bar ||
      old.ink != ink ||
      old.textStyle != textStyle;
}
