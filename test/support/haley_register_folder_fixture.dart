import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_document_tools.dart';

import 'haley_both_ways.dart';

const sampleRenameRequest = 'rename the budget file to budget 2026';
const sampleDeleteRequest = 'delete the old draft file';
const sampleBatchRequest = 'rename all the photos in holiday to beach day';

void seedFolderReview(
  HaleyBothWays h,
  List<Object?> writes,
  List<String> plan, {
  bool batch = false,
  bool delete = false,
}) {
  writes.clear();
  plan.clear();
  const native = 'com.local.haley/embedded_chat';
  h.answers.addAll({
    '$native.beginPlanner': (_) => 9,
    '$native.endPlanner': (_) => null,
    '$native.plan': (_) {
      plan.add(
        delete
            ? 'file_delete'
            : batch
            ? 'file_batch'
            : 'file_rename',
      );
      return {
        'reply': delete
            ? '{"action":"file_delete","params":{"file":"Old Draft.txt"}}'
            : batch
            ? '{"action":"file_batch","params":{"op":"rename","folder":"holiday","match":"photos","name":"beach day"}}'
            : '{"action":"file_rename","params":{"file":"Budget.xlsx","to":"Budget 2026"}}',
        'timing': {},
      };
    },
    'haley/files.listTree': (_) => {
      'status': 'OK',
      'items': [
        if (delete) {'path': 'Old Draft.txt', 'directory': false, 'size': 12, 'writeKey': 'e' * 64},
        {
          'path': 'Budget.xlsx',
          'directory': false,
          'size': 20,
          'writeKey': 'd' * 64,
        },
        {'path': 'Holiday', 'directory': true, 'size': 0},
        {
          'path': 'Holiday/Boat.jpg',
          'directory': false,
          'size': 3,
          'writeKey': 'a' * 64,
        },
        {
          'path': 'Holiday/Sand.png',
          'directory': false,
          'size': 3,
          'writeKey': 'b' * 64,
        },
        {
          'path': 'Holiday/Trip.txt',
          'directory': false,
          'size': 3,
          'writeKey': 'c' * 64,
        },
      ],
      'total': delete ? 6 : 5,
      'receiptTree': 'synthetic tree',
      'receiptGeneration': 1,
      'receiptWritable': true,
      'more': false,
    },
    'haley/files.applyBatchStep': (args) {
      writes.add(args);
      return {'status': 'OK'};
    },
    'haley/files.deletePath': (args) {
      writes.add(args);
      return {'status': 'OK'};
    },
    'haley/files.renamePath': (args) {
      writes.add(args);
      return {'status': 'OK'};
    },
  });
}

void verifyFolderReview(
  HaleyBothWays h,
  List<Object?> writes,
  List<String> plan,
  String side, {
  bool batch = false,
  bool delete = false,
}) {
  expect(plan, [
    delete
        ? 'file_delete'
        : batch
        ? 'file_batch'
        : 'file_rename',
  ], reason: side);
  if (delete) {
    expect(h.spoken, contains('Old Draft.txt'), reason: side);
    expect(h.spoken, contains('cannot be undone'), reason: side);
  } else if (batch) {
    expect(h.spoken.toLowerCase(), contains('2 files'), reason: side);
    expect(h.spoken.toLowerCase(), contains('beach day'), reason: side);
    expect(h.spoken, isNot(contains('Trip.txt')), reason: side);
  } else {
    expect(h.spoken, contains('Budget 2026.xlsx'), reason: side);
  }
  expect(HaleyDocumentTools.instance.hasPendingReply, isTrue, reason: side);
  expect(
    writes,
    isEmpty,
    reason: 'The owner has not approved this exact change.',
  );
  HaleyDocumentTools.endSession();
}
