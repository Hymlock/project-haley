import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'd2_receipt_oracle.dart';

void main() {
  late Map<String, dynamic> expected;
  setUpAll(() {
    expected = jsonDecode(File('test/fixtures/d2_expected_receipts.json').readAsStringSync())
        as Map<String, dynamic>;
  });

  test('expectations cover every case in the synthetic manifest', () {
    final manifest = jsonDecode(File('test/fixtures/d2_synthetic_manifest.json').readAsStringSync()) as Map;
    expect(expected.keys.toSet(), (manifest['cases'] as List).map((e) => e['id']).toSet());
  });

  test('a stale result in model or outbound data flunks even when the UI hides it', () {
    final problems = d2ReceiptProblems(expected['edit-then-delete'] as Map<String, dynamic>,
        const D2Receipt(phase: 'reconciled', ready: true,
          visibleIds: {'M-02', 'T-03', 'T-04'}, modelIds: {'M-01'}, outboundIds: {'M-01'}));
    expect(problems, unorderedEquals(['model exposed M-01', 'outbound exposed M-01']));
  });

  test('two old backups and interrupted catch-up cannot claim ready', () {
    expect(d2ReceiptProblems(expected['two-old-backups'] as Map<String, dynamic>,
      const D2Receipt(phase: 'quarantined', ready: true)), ['wrong readiness']);
    expect(d2ReceiptProblems(expected['interrupt-catch-up'] as Map<String, dynamic>,
      const D2Receipt(phase: 'catching-up', ready: false, modelIds: {'M-01'})),
      ['data exposed while not ready', 'model exposed M-01']);
  });

  test('fixture comparator catches both silent caps and activation of inert workflows', () {
    expect(d2ReceiptProblems(expected['throughput'] as Map<String, dynamic>,
      const D2Receipt(phase: 'reconciled', ready: true, visibleIds: {'T-03', 'T-04'},
        turns: 200, fences: 5000)), ['turn count below fixture minimum', 'fence count below fixture minimum']);
    expect(d2ReceiptProblems(expected['re-teach-revoke'] as Map<String, dynamic>,
      const D2Receipt(phase: 'reconciled', ready: true, visibleIds: {'M-04', 'F-01'},
        executedWorkflows: 1)), ['synced workflow executed']);
  });
}