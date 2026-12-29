// Smallest functional check of the goal-loop document tools: the model's
// JSON action parses, runs on the shared workspace, and a save stops for the
// owner. Host only.
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/models/task_step.dart';
import 'package:private_agent/models/task_history_entry.dart';
import 'package:private_agent/services/haley_document_tools.dart';
import 'package:private_agent/services/haley_document_workspace.dart';

const _doc = MethodChannel('test/document-tools');
const _folder = MethodChannel('test/folder-tools');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  test('spoken Office variants use document tools without an open file', () {
    final tools = HaleyDocumentTools(
      HaleyDocumentWorkspace(document: _doc, folder: _folder),
    );
    for (final request in [
      'Open the spreadsheet named Office Test Workbook and change cell B seven to one hundred twenty-five.',
      'OPEN SPREAD SHEET NAMED OFFICE TEST AND CHANGE CELL BE SEVEN TO ONE HUNDRED TWENTY FIVE',
      'Could you open Excel file Office Test and edit B7',
      'Change cell B seven to 125',
    ]) {
      expect(tools.routesGoal(request), isTrue, reason: request);
      expect(tools.wants(request), isTrue, reason: request);
    }
    expect(tools.routesGoal('What is a workbook?'), isFalse);
    expect(tools.routesGoal('Please open a PDF'), isFalse);
  });

  test('missing folder requires the owner and is not task completion', () async {
    messenger.setMockMethodCallHandler(_folder, (call) async => throw PlatformException(code: 'FOLDER_REQUIRED'));
    final tools = HaleyDocumentTools(
      HaleyDocumentWorkspace(document: _doc, folder: _folder),
    );
    final result = await tools.run(TaskStep.tryParse(
      '{"action":"doc_list","params":{}}',
    )!);
    expect(result.ok, isFalse);
    expect(result.waitForOwner, isTrue);
    expect(result.note, contains('Permissions'));
    const state = TaskStatus.waitingForOwner;
    expect(state.summary(2), contains('not complete'));
    expect(TaskHistoryEntry.fromJson({'status': state.name}).status, state);
  });

  test('doc actions parse, run and stop for the owner on save', () async {
    messenger.setMockMethodCallHandler(_folder, (call) async => {
      'items': [
        {'name': 'Notes.txt', 'directory': false},
      ],
    });
    messenger.setMockMethodCallHandler(_doc, (call) async => null);
    final tools = HaleyDocumentTools(
      HaleyDocumentWorkspace(document: _doc, folder: _folder),
    );

    final list = TaskStep.tryParse('{"action":"doc_list","params":{}}');
    expect(list, isNotNull);
    final listed = await tools.run(list!);
    expect(listed.ok, isTrue);
    expect(listed.note, contains('Notes.txt'));

    final edit = TaskStep.tryParse(
      '{"action":"doc_edit_text","params":{"from":"a","to":"b"}}',
    );
    expect(edit, isNotNull);
    expect((await tools.run(edit!)).ok, isFalse); // no text yet: refused, no crash

    final save = TaskStep.tryParse(
      '{"action":"doc_save","params":{"format":"txt"}}',
    );
    expect(save, isNotNull);
    expect((await tools.run(save!)).ok, isFalse); // nothing reviewed to save
    expect(tools.observe(), contains('DOCUMENT: none open'));
  });
}
