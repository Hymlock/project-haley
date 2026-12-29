// Haley chart-data stage: OCR'd table from a camera capture -> bounded,
// typed chart data with units, values, uncertainty and the immutable
// capture identity. Pure Dart; no rendering, no network, no email.
//
// Rules: never invent a number. Missing or unreadable cells are reported,
// not zero-filled. Mixed units in one series are refused, never silently
// converted. Uncertainty comes only from the source ("12 ± 0.5"); low OCR
// confidence is flagged, not turned into a made-up error bar. The capture
// id and SHA-256 travel with the data and are checked before use.

/// One recognised cell from local OCR.
final class OcrCell {
  const OcrCell(this.text, {this.confidence = 1.0});
  final String text;
  final double confidence;
}

/// Immutable reference to the original captured image.
final class CaptureRef {
  const CaptureRef(this.id, this.sha256);
  final String id;
  final String sha256;
}

final class ChartPoint {
  const ChartPoint(this.label, this.value, this.uncertainty, this.row, this.col,
      {required this.lowConfidence});
  final String label;
  final double value;
  final double? uncertainty;
  final int row;
  final int col;
  final bool lowConfidence;
}

final class ChartSeries {
  ChartSeries(this.name, this.unit, List<ChartPoint> points)
      : points = List.unmodifiable(points);
  final String name;
  final String? unit;
  final List<ChartPoint> points;
}

final class ChartData {
  ChartData._(this.capture, this.title, this.categoryLabel, List<ChartSeries> series,
      List<String> warnings)
      : series = List.unmodifiable(series),
        warnings = List.unmodifiable(warnings);
  final CaptureRef capture;
  final String title;
  final String categoryLabel;
  final List<ChartSeries> series;
  final List<String> warnings;

  /// True only if [current] is the very capture this data came from.
  bool matchesCapture(CaptureRef current) =>
      current.id == capture.id && current.sha256 == capture.sha256;

  /// Plain data for Haley's private artifact store. Holds only reviewed
  /// values, never the photo or raw OCR text.
  Map<String, Object?> toJson() => {
    'schema': 1,
    'capture': {'id': capture.id, 'sha256': capture.sha256},
    'title': title,
    'categoryLabel': categoryLabel,
    'series': [
      for (final s in series)
        {
          'name': s.name,
          'unit': s.unit,
          'points': [
            for (final p in s.points)
              {
                'label': p.label,
                'value': p.value,
                'uncertainty': p.uncertainty,
                'row': p.row,
                'col': p.col,
                'low': p.lowConfidence,
              },
          ],
        },
    ],
    'warnings': warnings,
  };

  /// Strict inverse of [toJson]; any unexpected shape throws
  /// [ChartDataError] so a damaged file is never half-shown.
  static ChartData fromJson(Object? raw) {
    Never bad() => throw ChartDataError('bad_saved', 'Saved chart is damaged.');
    String str(Object? v, int max) =>
        v is String && v.length <= max ? v : bad();
    int count(Object? v) => v is int && v >= 0 && v <= 1000 ? v : bad();
    double number(Object? v) =>
        v is num && v.isFinite ? v.toDouble() : bad();
    if (raw is! Map || raw['schema'] != 1) bad();
    final cap = raw['capture'];
    if (cap is! Map) bad();
    final id = str(cap['id'], 80), sha = str(cap['sha256'], 64);
    if (id.isEmpty || !ChartDataBuilder._sha.hasMatch(sha)) bad();
    final rawSeries = raw['series'], rawWarnings = raw['warnings'];
    if (rawSeries is! List ||
        rawSeries.isEmpty ||
        rawSeries.length > ChartDataBuilder.maxSeries ||
        rawWarnings is! List ||
        rawWarnings.length > 500) {
      bad();
    }
    final series = <ChartSeries>[];
    for (final s in rawSeries) {
      if (s is! Map) bad();
      final points = s['points'];
      if (points is! List || points.length > ChartDataBuilder.maxRows) bad();
      final unit = s['unit'];
      series.add(ChartSeries(
        str(s['name'], ChartDataBuilder.maxCell),
        unit == null ? null : str(unit, 16),
        [
          for (final p in points)
            if (p is Map)
              ChartPoint(
                str(p['label'], ChartDataBuilder.maxCell),
                number(p['value']),
                p['uncertainty'] == null ? null : number(p['uncertainty']),
                count(p['row']),
                count(p['col']),
                lowConfidence: p['low'] == true,
              )
            else
              bad(),
        ],
      ));
    }
    return ChartData._(
      CaptureRef(id, sha),
      str(raw['title'], 200),
      str(raw['categoryLabel'], ChartDataBuilder.maxCell),
      series,
      [for (final w in rawWarnings) str(w, 400)],
    );
  }
}

final class ChartDataError implements Exception {
  ChartDataError(this.code, this.message);
  final String code;
  final String message;
  @override
  String toString() => 'ChartDataError($code): $message';
}

abstract final class ChartDataBuilder {
  static const maxRows = 50;
  static const maxSeries = 8;
  static const maxCell = 64;
  static const lowConfidence = 0.8;

  static final _sha = RegExp(r'^[0-9a-f]{64}$');
  static final _headerUnit = RegExp(r'^(.*?)\s*[\(\[]\s*([^\)\]]{1,16})\s*[\)\]]\s*$');
  static final _number = RegExp(
      r'^(?<neg>[-−])?\s*(?<cur>[$€£])?\s*(?<num>\d{1,3}(?:,\d{3})+(?:\.\d+)?|\d+(?:\.\d+)?)'
      r'\s*(?:(?:±|\+/-|\+-)\s*(?<unc>\d+(?:\.\d+)?))?\s*(?<unit>%|[A-Za-zµ°/²³]{1,8})?$');

  /// [rows][0] is the header row; column 0 holds category labels.
  static ChartData build({
    required CaptureRef capture,
    required String title,
    required List<List<OcrCell>> rows,
    List<String> notes = const [],
  }) {
    if (capture.id.isEmpty || !_sha.hasMatch(capture.sha256)) {
      throw ChartDataError('no_capture', 'Data must cite an exact capture.');
    }
    if (rows.length < 2) throw ChartDataError('too_small', 'Need a header and one row.');
    if (rows.length - 1 > maxRows) throw ChartDataError('too_large', 'More than $maxRows rows.');
    final header = rows.first;
    if (header.length < 2) throw ChartDataError('too_small', 'Need a value column.');
    if (header.length - 1 > maxSeries) {
      throw ChartDataError('too_large', 'More than $maxSeries value columns.');
    }
    for (final r in rows) {
      for (final c in r) {
        if (c.text.length > maxCell) throw ChartDataError('cell_too_long', 'Cell over $maxCell chars.');
      }
    }

    final warnings = <String>[];
    final series = <ChartSeries>[];
    for (var col = 1; col < header.length; col++) {
      var name = _clean(header[col].text);
      String? unit;
      final hu = _headerUnit.firstMatch(name);
      if (hu != null) {
        name = hu.group(1)!.trim();
        unit = hu.group(2)!.trim();
      }
      final points = <ChartPoint>[];
      String? seenUnit = unit;
      var parsedAny = false;
      for (var row = 1; row < rows.length; row++) {
        final r = rows[row];
        final label = r.isEmpty ? '' : _clean(r[0].text);
        if (col >= r.length || _clean(r[col].text).isEmpty) {
          warnings.add('Missing value: "$name" row $row ($label).');
          continue;
        }
        final cell = r[col];
        final m = _number.firstMatch(_clean(cell.text).replaceAll(' ', ' '));
        if (m == null) {
          warnings.add('Unreadable value "${_clean(cell.text)}": "$name" row $row ($label).');
          continue;
        }
        parsedAny = true;
        final cellUnit = m.namedGroup('cur') ?? m.namedGroup('unit');
        if (cellUnit != null) {
          if (seenUnit != null && seenUnit != cellUnit) {
            throw ChartDataError('mixed_units',
                '"$name" mixes $seenUnit and $cellUnit; I will not convert silently.');
          }
          seenUnit = cellUnit;
        }
        var v = double.parse(m.namedGroup('num')!.replaceAll(',', ''));
        if (m.namedGroup('neg') != null) v = -v;
        final unc = m.namedGroup('unc') == null ? null : double.parse(m.namedGroup('unc')!);
        final low = cell.confidence < lowConfidence;
        if (low) warnings.add('Low OCR confidence: "$name" row $row ($label); please check.');
        points.add(ChartPoint(label, v, unc, row, col, lowConfidence: low));
      }
      if (!parsedAny) {
        warnings.add('Column "$name" has no numbers; left out.');
        continue;
      }
      series.add(ChartSeries(name, seenUnit, points));
    }
    if (series.isEmpty) throw ChartDataError('no_numbers', 'No numeric column found.');
    warnings.addAll(notes.map(_clean));
    return ChartData._(capture, _clean(title), _clean(header[0].text), series, warnings);
  }

  static String _clean(String s) => s
      .replaceAll(RegExp(r'[\u0000-\u001f\u007f\u202a-\u202e\u2066-\u2069]'), ' ')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();
}
