import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_home_document_chart.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('exact CSV fixture uses the document renderer to produce a PNG', () async {
    final output = await HaleyHomeDocumentChart.preview('Month,Rain (mm)\nJan,12\nFeb,23\n');
    final png = output['png'] as Uint8List;
    expect(png.take(8).toList(), [137, 80, 78, 71, 13, 10, 26, 10]);
    expect(output['description'], contains('Rain'));
    expect(output['spoken'], contains('chart preview'));
  });

  test('malformed, empty, over-limit or nonnumeric data has no preview', () async {
    for (final text in [
      '',
      '"unclosed,here',
      'Item,Value\nAlpha,not a number\n',
      'Name,Amount\n' + List.filled(51, 'Name,1').join('\n'),
    ]) {
      final output = await HaleyHomeDocumentChart.preview(text);
      expect(output['png'], isNull, reason: text);
      expect(output['spoken'], isA<String>(), reason: text);
    }
  });
}

