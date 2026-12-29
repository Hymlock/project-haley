import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  late Map<String, dynamic> fixture;
  setUpAll(() {
    fixture = jsonDecode(File('test/fixtures/d2_synthetic_manifest.json').readAsStringSync())
        as Map<String, dynamic>;
  });

  test('D2 fixture manifest is synthetic, scoped, and versioned', () {
    expect(fixture['schema'], 'haley-d2-fixture-v1');
    expect(fixture['syntheticOnly'], isTrue);
    expect(fixture['transport'], startsWith('none'));
    final records = (fixture['records'] as List).cast<Map<String, dynamic>>();
    final kinds = records.map((r) => r['kind']).toSet();
    expect(kinds, {'memory', 'personality', 'setting', 'turn', 'workflow'});
    expect(records.map((r) => r['id']).toSet().length, records.length);
    expect(fixture['mustStayLocal'], containsAll(['credentials', 'devicePermissions',
      'notificationContents', 'fileBodies', 'onlinePermission']));
    for (final row in records) {
      expect(row.keys.toSet().difference({'id', 'kind', 'text', 'key', 'clock'}), isEmpty);
    }
  });

  test('D2 named cases cover both orders, two backups, and suspended catch-up', () {
    final records = {for (final r in fixture['records'] as List) r['id']: r};
    final cases = {for (final c in fixture['cases'] as List) c['id']: c};
    expect(cases.keys, containsAll(['pair-denied', 'edit-then-delete', 'delete-then-edit',
      'one-old-backup', 'two-old-backups', 'interrupt-catch-up', 're-teach-revoke', 'throughput']));
    for (final c in cases.values) {
      expect((c['records'] as List).every(records.containsKey), isTrue);
    }
    expect(records['M-01']['text'], records['M-04']['text']);
    expect(records['M-01']['text'], isNot(records['M-02']['text']));
    expect(records['T-03']['clock'], records['T-04']['clock']);
    expect(cases['throughput']['minimumFences'], greaterThan(5000));
    expect(cases['throughput']['minimumTurns'], greaterThan(200));
  });
}