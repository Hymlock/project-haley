import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_document_workspace.dart';

import 'haley_both_ways.dart';

/// Only the SDK channel and model response are simulated. No real file is edited.
Future<void> seedOfficeCell(HaleyBothWays h, List<Map> calls) async {
  calls.clear();
  const native = 'com.local.haley/embedded_chat';
  var planned = false;
  h.answers.addAll({
    'haley/office.open': (_) => {
      'status': 'OK',
      'name': 'Budget.xlsx',
      'kind': 'xlsx',
      'sessionId': 4,
    },
    // The shared live session native reports for the document just opened.
    'haley/office.session': (_) => {
      'status': 'OK', 'sessionId': 4, 'name': 'Budget.xlsx', 'kind': 'xlsx',
      'modified': false, 'ready': true, 'ownerHold': false,
    },
    'haley/office.close': (_) => {'status': 'OK'},
    'haley/office.uno': (args) {
      calls.add(args as Map);
      return {'status': 'OK'};
    },
    '$native.beginPlanner': (_) => 9,
    '$native.endPlanner': (_) => null,
    '$native.plan': (_) {
      final reply = planned
          ? '{"action":"done","is_complete":true,"params":{}}'
          : '{"action":"doc_set_cell","params":{"cell":"B7","value":"125"}}';
      planned = true;
      return {'reply': reply, 'timing': {}};
    },
  });
  final opened = await HaleyDocumentWorkspace.instance.openExactFromVoice(
    'Budget.xlsx',
  );
  expect(opened, isA<DocDone>());
}

void verifyOfficeCell(HaleyBothWays h, List<Map> calls) {
  expect(calls.map((c) => c['command']), [
    '.uno:GoToCell',
    '.uno:EnterString',
  ], reason: h.spoken);
  expect(jsonDecode(calls.first['args'] as String)['ToPoint']['value'], 'B7');
  expect(
    jsonDecode(calls.last['args'] as String)['StringName']['value'],
    '125',
  );
  expect(h.trace, isNot(contains('haley/office.saveCopy')));
}
