import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_document_workspace.dart';
import 'package:private_agent/services/ocr_chart_bridge.dart';

import 'haley_both_ways.dart';

const sampleReceiptRequest = 'make a chart from this receipt';

final class RegisterReceiptFixture {
  static const _name = 'Test Receipt.jpg';
  static const _id = 'synthetic-receipt';
  static final _sha = '7a' * 32;
  var _reads = 0;
  var _exports = 0;
  var _steps = 0;

  Future<void> seed(HaleyBothWays h) async {
    _reads = _exports = _steps = 0;
    final ticket = {
      'status': 'OK',
      'captureId': _id,
      'sha256': _sha,
      'kind': 'image/jpeg',
      'name': _name,
    };
    const native = 'com.local.haley/embedded_chat';
    h.answers.addAll({
      'haley/document.openFromFolder': (args) {
        expect(args, {'name': _name});
        return ticket;
      },
      'haley/document.read': (args) {
        _reads++;
        expect(args, {'captureId': _id, 'sha256': _sha});
        return {
          'status': 'OK',
          'captureId': _id,
          'captureSha256': _sha,
          'rows': [
            for (final row in [
              ['Item', 'Cost'],
              ['Tea', '4'],
              ['Bread', '7'],
            ])
              [
                for (final cell in row) {'text': cell, 'confidence': 0.99},
              ],
          ],
        };
      },
      'haley/document.current': (_) => ticket,
      'haley/document.close': (_) => null,
      'haley/files.createFile': (_) {
        _exports++;
        return null;
      },
      'haley/document.exportFile': (_) {
        _exports++;
        return null;
      },
      '$native.beginPlanner': (_) => 9,
      '$native.endPlanner': (_) => null,
      '$native.plan': (_) => {
        'reply': _steps++ == 0
            ? '{"action":"doc_read","params":{}}'
            : '{"action":"done","params":{}}',
        'timing': {},
      },
    });
    final opened = await HaleyDocumentWorkspace.instance.open(
      fromFolder: _name,
    );
    expect(opened, isA<DocDone>());
  }

  Future<String> verify(String side) async {
    expect(_reads, 1, reason: side);
    final step = HaleyDocumentWorkspace.instance.step;
    expect(step, isA<ChartReady>(), reason: side);
    final chart = (step as ChartReady).data;
    expect(chart.capture.sha256, _sha, reason: side);
    expect(chart.series.single.points.map((p) => p.label), [
      'Tea',
      'Bread',
    ], reason: side);
    expect(_exports, 0, reason: side);
    await HaleyDocumentWorkspace.instance.close();
    return 'receipt-chart-review';
  }
}
