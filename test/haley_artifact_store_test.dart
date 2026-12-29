import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/chart_data.dart';
import 'package:private_agent/services/haley_artifact_store.dart';
import 'package:private_agent/services/haley_document_voice.dart';

ChartData _chart([String title = 'Rain']) => ChartDataBuilder.build(
  capture: CaptureRef('doc-1', List.filled(64, 'b').join()),
  title: title,
  rows: [
    [const OcrCell('Month'), const OcrCell('Rain (mm)')],
    [const OcrCell('Jan'), const OcrCell('42 ± 2')],
    [const OcrCell('Feb'), const OcrCell('70', confidence: 0.5)],
  ],
);

void main() {
  late Directory root;
  late HaleyArtifactStore store;
  setUp(() {
    root = Directory.systemTemp.createTempSync('haley-artifacts-');
    store = HaleyArtifactStore(root: () async => root);
  });
  tearDown(() => root.deleteSync(recursive: true));

  test('chart JSON round-trips exactly and rejects damage', () {
    final c = _chart();
    final back = ChartData.fromJson(c.toJson());
    expect(back.toJson(), c.toJson());
    expect(back.matchesCapture(c.capture), isTrue);
    final bad = c.toJson()..['capture'] = {'id': 'x', 'sha256': 'nothex'};
    expect(() => ChartData.fromJson(bad), throwsA(isA<ChartDataError>()));
    expect(
      () => ChartData.fromJson({'schema': 2}),
      throwsA(isA<ChartDataError>()),
    );
  });

  test('save, list newest first, reopen, delete', () async {
    final a = await store.save(
      _chart('A'),
      const ArtifactSource(
        kind: 'pdf',
        name: 'report\u202e.pdf',
        page: 2,
        pages: 9,
      ),
      now: DateTime.utc(2026, 1, 1),
    );
    final b = await store.save(
      _chart('B'),
      const ArtifactSource(kind: 'camera', name: 'Camera photo'),
      now: DateTime.utc(2026, 1, 2),
    );
    final items = await store.list();
    expect(items.map((e) => e.data.title), ['B', 'A']);
    expect(items.last.source.describe, 'report .pdf, page 3 of 9');
    final opened = await store.open(a.id);
    expect(opened!.data.toJson(), _chart('A').toJson());
    expect(await store.delete(b.id), isTrue);
    expect(await store.delete(b.id), isFalse);
    expect((await store.list()).single.id, a.id);
  });

  test('ids are strict and damaged or foreign files are skipped', () async {
    final a = await store.save(
      _chart(),
      const ArtifactSource(kind: 'image', name: 'x.png'),
    );
    final dir = Directory('${root.path}/haley_artifacts');
    File(
      '${dir.path}/chart-0000000000000000.json',
    ).writeAsStringSync('{"schema":1');
    File('${dir.path}/notes.json').writeAsStringSync('{}');
    expect((await store.list()).single.id, a.id);
    expect(await store.open('../escape'), isNull);
    expect(await store.delete('../${a.id}'), isFalse);
    expect(dir.listSync().where((e) => e.path.endsWith('.tmp')), isEmpty);
  });

  test('voice requests map to one button action and ignore other speech', () {
    expect(matchDocumentRequest('open a PDF'), HaleyDocumentAction.pick);
    expect(
      matchDocumentRequest('read this document'),
      HaleyDocumentAction.pick,
    );
    expect(matchDocumentRequest('scan a receipt'), HaleyDocumentAction.camera);
    expect(
      matchDocumentRequest('show my saved charts'),
      HaleyDocumentAction.saved,
    );
    for (final other in [
      'read my messages',
      'open the garage',
      'what is this',
      'send the document to Sam',
    ]) {
      expect(matchDocumentRequest(other), isNull, reason: other);
    }
  });
}
