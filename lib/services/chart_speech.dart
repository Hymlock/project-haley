// Spoken / screen-reader text for ChartData. Pure Dart so the headless
// voice path (screen off) and host tools can use it without Flutter.

import 'chart_data.dart';

String fmtChartNumber(double v) {
  if (v == v.roundToDouble() && v.abs() < 1e15) return v.toInt().toString();
  return v.toStringAsFixed(2).replaceFirst(RegExp(r'0+$'), '').replaceFirst(RegExp(r'\.$'), '');
}

String withChartUnit(double v, String? unit) {
  final s = v < 0 ? 'minus ${fmtChartNumber(-v)}' : fmtChartNumber(v);
  if (unit == null) return s;
  if (unit == r'$' || unit == '€' || unit == '£') return '$unit$s';
  return '$s $unit';
}

/// Spoken / screen-reader text for one point.
String describePoint(ChartPoint p, String? unit) {
  final b = StringBuffer('${p.label.isEmpty ? 'row ${p.row}' : p.label}: ${withChartUnit(p.value, unit)}');
  if (p.uncertainty != null) b.write(' plus or minus ${fmtChartNumber(p.uncertainty!)}');
  if (p.lowConfidence) b.write(', low confidence, please check');
  return b.toString();
}

/// Headless summary for TTS. Mentions every value and every warning.
String describeChart(ChartData d) {
  final b = StringBuffer(d.title.isEmpty ? 'Chart' : d.title);
  b.write('. ${d.series.length} series by ${d.categoryLabel.isEmpty ? 'row' : d.categoryLabel}.');
  for (final s in d.series) {
    b.write(' ${s.name}${s.unit == null ? '' : ' in ${s.unit}'}: ');
    b.write(s.points.map((p) => describePoint(p, s.unit)).join('; '));
    b.write('.');
  }
  if (d.warnings.isNotEmpty) {
    b.write(' ${d.warnings.length} warning${d.warnings.length == 1 ? '' : 's'}: ');
    b.write(d.warnings.join(' '));
  }
  return b.toString();
}
