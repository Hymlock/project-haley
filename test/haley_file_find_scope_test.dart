import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_file_actions.dart';
import 'support/haley_both_ways.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  const said = 'where is my resume';

  test('a bounded name lookup is distinct from a broad search', () {
    final local = FileRequest.parse(said)!;
    expect(local.op, 'search');
    expect(local.approvedFolderOnly, isTrue);
    expect(local.contents, isFalse);
    expect(local.privateLookup, isTrue);
    expect(FileRequest.parse('find the file named plan in my Haley folder')!.approvedFolderOnly, isTrue);
    expect(FileRequest.parse('find the file containing budget')!.approvedFolderOnly, isFalse);
    expect(FileRequest.parse('where is my phone'), isNull);
  });

  test('app and wake locate a name only in the approved tree', () async {
    final h = await HaleyBothWays.start(binding, standIn: false);
    h.answers['haley/files.listTree'] = (_) => {
      'items': [
        {'path': 'Jobs/resume.pdf', 'directory': false},
        {'path': 'Other/plan.pdf', 'directory': false},
      ],
      'total': 2,
    };
    for (final wake in [false, true]) {
      if (wake) { await h.card(said); } else { await h.screen(said); }
      expect(h.spoken, contains('Jobs/resume.pdf'), reason: 'wake=$wake');
      expect(h.trace.where((c) => c.startsWith('haley/files.')), ['haley/files.listTree']);
    }
  });

  test('without a grant, offer only the narrow folder permission', () async {
    final h = await HaleyBothWays.start(binding, standIn: false);
    h.answers['haley/files.listTree'] = (_) => throw PlatformException(code: 'FOLDER_REQUIRED');
    for (final wake in [false, true]) {
      if (wake) { await h.card(said); } else { await h.screen(said); }
      expect(h.spoken, contains('Choose a folder for Haley in Permissions'), reason: 'wake=$wake');
      expect(h.spoken, contains('Want me to open Permissions?'), reason: 'wake=$wake');
      expect(h.trace.where((c) => c.startsWith('haley/files.')), ['haley/files.listTree']);
    }
    await h.card(said, unlocked: false);
    expect(h.trace.contains('haley/files.listTree'), isFalse);
  });
  test('an incomplete approved listing never broadens or claims a device-wide miss', () async {
    final h = await HaleyBothWays.start(binding, standIn: false);
    h.answers['haley/files.listTree'] = (_) => {
      'items': <Map<String, Object?>>[],
      'total': 501,
      'more': true,
    };
    for (final wake in [false, true]) {
      if (wake) { await h.card(said); } else { await h.screen(said); }
      expect(h.spoken, contains('I did not search other folders.'));
      expect(h.trace.where((c) => c.startsWith('haley/files.')), ['haley/files.listTree']);
    }
  });
}
