import 'dart:convert';
import 'package:private_agent/services/haley_document_workspace.dart';
import 'haley_both_ways.dart';

const shortPlant = 'write a short document about caring for a houseplant';

/// Stand-in for the native planner and approved-folder channels. No real
/// document, model, folder grant or filesystem write is used.
void seedPlantDraft(
  HaleyBothWays h, {
  required List<String> steps,
  required List<Object?> writes,
}) {
  const native = 'com.local.haley/embedded_chat';
  h.answers.addAll({
    '$native.beginPlanner': (_) => 9,
    '$native.endPlanner': (_) => null,
    '$native.plan': (raw) {
      final messages = (raw as Map)['full'] as List;
      if (!(messages.last as Map)['content'].toString().contains(
        'GOAL: $shortPlant',
      )) {
        throw StateError(
          'The mock planner only responds to the houseplant test request.',
        );
      }
      final action = steps.isEmpty ? 'doc_write' : 'done';
      steps.add(action);
      return {
        'reply': jsonEncode({
          'action': action,
          'params': action == 'doc_write'
              ? {
                  'about': 'a short document about caring for a houseplant',
                  'title': 'Houseplant Care',
                  'format': 'docx',
                }
              : {},
          if (action == 'done') 'is_complete': true,
        }),
        'timing': {},
      };
    },
    '$native.chat': (_) =>
        'Houseplant Care\nUse bright indirect light.\nWater only when the surface is dry.',
    'haley/files.currentTree': (_) => {
      'status': 'OK',
      'tree': 'content://tree/haley-fixture', 'generation': 1,
    },
    'haley/files.createFile': (args) {
      writes.add(args);
      return {
        'status': 'OK',
        'uri': 'content://tree/document/Houseplant%20Care.docx',
      };
    },
  });
}

/// A real draft is already open. Only the planner's response is substituted;
/// permission and mutation still run through Haley's existing document path.
Future<void> seedTextEdit(HaleyBothWays h, List<String> steps) async {
  const native = 'com.local.haley/embedded_chat';
  await HaleyDocumentWorkspace.instance.newDocument(
    'Fixture',
    'The appointment is Monday.',
  );
  h.answers.addAll({
    '$native.beginPlanner': (_) => 9,
    '$native.endPlanner': (_) => null,
    '$native.plan': (raw) {
      final messages = (raw as Map)['full'] as List;
      const goal = 'replace Monday with Tuesday in this document';
      if (!(messages.last as Map)['content'].toString().contains(
        'GOAL: $goal',
      )) {
        throw StateError('Unexpected text edit goal.');
      }
      final action = steps.isEmpty ? 'doc_edit_text' : 'done';
      steps.add(action);
      return {
        'reply': jsonEncode({
          'action': action,
          'params': action == 'done' ? {} : {'from': 'Monday', 'to': 'Tuesday'},
          if (action == 'done') 'is_complete': true,
        }),
        'timing': {},
      };
    },
  });
}

/// The approved folder contains one exact spreadsheet. Its native open is
/// a test double, but both goal routing and file choice are real.
void seedBudgetOpen(HaleyBothWays h, List<Object?> opened) {
  const native = 'com.local.haley/embedded_chat';
  var planned = false;
  h.answers.addAll({
    '$native.beginPlanner': (_) => 9,
    '$native.endPlanner': (_) => null,
    '$native.plan': (_) {
      final reply = planned
          ? {'action': 'done', 'params': {}, 'is_complete': true}
          : {
              'action': 'doc_open',
              'params': {'name': 'Budget.csv'},
            };
      planned = true;
      return {'reply': jsonEncode(reply), 'timing': {}};
    },
    'haley/files.listSelectedFolder': (_) => {
      'status': 'OK',
      'items': [
        {'name': 'Budget.csv', 'directory': false, 'openKey': 'a' * 64},
        {'name': 'Staff.txt', 'directory': false},
      ],
      'more': false,
    },
    'haley/document.openFromFolder': (args) {
      opened.add(args);
      if (args is! Map || args['name'] != 'Budget.csv')
        return {'status': 'NOT_DOCUMENT'};
      return {
        'status': 'OK',
        'captureId': 'fixture-budget',
        'sha256': 'a' * 64,
        'kind': 'text/csv',
        'name': 'Budget.csv',
      };
    },
  });
}

/// The planner's documented default "main" means the approved root.
void seedNewSheet(HaleyBothWays h, List<String> planned, List<Object?> writes) {
  const native = 'com.local.haley/embedded_chat';
  h.answers.addAll({
    '$native.beginPlanner': (_) => 7,
    '$native.endPlanner': (_) => null,
    '$native.plan': (_) {
      planned.add('sheet_create');
      return {
        'reply':
            '{"action":"sheet_create","params":{"name":"groceries","in":"main"}}',
        'timing': {},
      };
    },
    'haley/files.currentTree': (_) => {
      'status': 'OK',
      'tree': 'content://tree/fixture', 'generation': 1,
    },
    'haley/files.listTree': (_) => {'status': 'OK', 'items': [], 'more': false},
    'haley/files.createFile': (args) {
      writes.add(args);
      return null;
    },
  });
}
