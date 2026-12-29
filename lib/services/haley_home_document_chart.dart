import 'dart:convert';
import 'package:crypto/crypto.dart';

import '../widgets/chart_preview.dart';
import 'chart_data.dart';
import 'haley_filing.dart';
import 'haley_library.dart' show LibraryKind;
import 'haley_table_text.dart';
import 'ocr_chart_bridge.dart';

/// Uses Documents' own CSV layout, chart rules and renderer. No model, shared
/// workspace, planner, files, or network. Native owns exact source and delivery.
final class HaleyHomeDocumentChart {
  static const maxText = 24000;

  static Future<Map<String, Object?>> preview(String csv) async {
    if (csv.isEmpty || csv.length > maxText) {
      return {'spoken': 'This table is empty or too large for a quick chart.'};
    }
    final table = HaleyTableText.parse(csv);
    if (table == null || table.length < 2 || table.length > ChartDataBuilder.maxRows + 1 ||
        table.first.length < 2 || table.first.length > ChartDataBuilder.maxSeries + 1) {
      return {'spoken': 'The CSV needs a header and labelled numeric data. Open Documents to review it.'};
    }
    final source = CaptureRef('document-card', sha256.convert(utf8.encode(csv)).toString());
    final flow = OcrChartFlow((_) async => source);
    final result = await flow.start({
      'status': 'OK', 'captureId': source.id, 'captureSha256': source.sha256,
      'rows': [
        for (final row in table)
          [for (final cell in row) {'text': cell, 'confidence': 1.0}],
      ],
      'questions': const [],
    }, title: 'Chart from this document');
    if (result is! ChartReady) {
      return {'spoken': 'This table needs review before I can chart it. Open it in Documents.'};
    }
    final png = await renderChartPng(result.data, source, sourceLabel: 'Source: selected document card');
    if (png != null) HaleyFiling.made(kind: LibraryKind.charts, bytes: png, ext: 'png', title: 'Chart from a document', source: 'Documents', same: true);
    return png == null
        ? {'spoken': 'I could not show the chart preview.'}
        : {'spoken': 'I opened a chart preview.', 'description': result.spoken, 'png': png};
  }
}
