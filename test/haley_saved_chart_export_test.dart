import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/screens/settings/haley_document_screen.dart';
import 'package:private_agent/services/chart_data.dart';

void main() {
  for (final allowed in [false, true]) {
    testWidgets('reopened chart checks the folder before approval (allowed=$allowed)', (tester) async {
      final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      const folder = MethodChannel('haley/files');
      const doc = HaleyDocumentScreen.channel;
      var reads = 0;
      var exports = 0;
      messenger.setMockMethodCallHandler(folder, (method) async {
        reads++;
        expect(method.method, 'currentTree');
        return !allowed ? {'status': 'FOLDER_REQUIRED'} :
          {'status': 'OK', 'tree': 'content://synthetic/tree/selected', 'generation': 3};
      });
      messenger.setMockMethodCallHandler(doc, (_) async {
        exports++;
        throw StateError('Chart must not export without explicit approval');
      });
      addTearDown(() {
        messenger.setMockMethodCallHandler(folder, null);
        messenger.setMockMethodCallHandler(doc, null);
      });
      final capture = CaptureRef('chart-review', '7a' * 32);
      final data = ChartDataBuilder.build(capture: capture, title: 'Reviewed chart', rows: const [
        [OcrCell('Month'), OcrCell('Count')],
        [OcrCell('January'), OcrCell('12')],
      ]);
      var completed = false;
      String? outcome;
      await tester.pumpWidget(MaterialApp(home: Builder(builder: (context) =>
          Scaffold(body: TextButton(onPressed: () async {
            outcome = await exportChartPicture(context, data, capture);
            completed = true;
          }, child: const Text('Export ready chart'))))));
      await tester.tap(find.text('Export ready chart'));
      await tester.pumpAndSettle();
      if (allowed) {
        expect(find.text('Save chart picture?'), findsOneWidget);
        await tester.tap(find.text('Cancel'));
        await tester.pumpAndSettle();
        expect(outcome, isNull);
      } else {
        expect(find.text('Save chart picture?'), findsNothing);
        expect(outcome, contains('Permissions'));
      }
      expect(completed, isTrue);
      expect(reads, 1);
      expect(exports, 0);
    });
  }
}
