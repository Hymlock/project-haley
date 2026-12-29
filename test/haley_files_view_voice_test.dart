import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_document_tools.dart';
import 'package:private_agent/services/haley_document_workspace.dart';
import 'package:private_agent/services/haley_file_actions.dart';
import 'package:private_agent/services/haley_files.dart';
import 'package:private_agent/services/haley_files_view.dart';
import 'package:private_agent/services/haley_first_slice.dart';
import 'package:private_agent/services/haley_pictures.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// B25 step 4: voice on the Files list that is showing, the same in the app and on the wake card.
class _Files extends HaleyFiles {
  _Files() : super(channel: const MethodChannel('test/files-voice'));
  @override
  Future<List<Map<String, Object?>>> entries(String path) async => path == 'Download'
      ? [
          {'path': 'Download/b.txt', 'name': 'b.txt', 'directory': false, 'size': 5, 'modified': 1},
          {'path': 'Download/a.txt', 'name': 'a.txt', 'directory': false, 'size': 9, 'modified': 3},
          {'path': 'Download/c.pdf', 'name': 'c.pdf', 'directory': false, 'size': 2, 'modified': 2},
          {'path': 'Download/Trips', 'name': 'Trips', 'directory': true},
        ]
      : [
          {'path': '$path/x.txt', 'name': 'x.txt', 'directory': false, 'size': 1},
        ];
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late HaleyFilesView v;
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel('test/files-voice'), (call) async => call.method == 'access' ? {'allFiles': true} : null);
    v = HaleyFilesView(files: _Files());
    HaleyFilesView.instanceForTest = v;
    v.pretendInFront(true);
    await v.show('Download');
  });
  tearDown(() => HaleyFilesView.instanceForTest = null);

  Future<String> say(String words) async {
    final r = FileRequest.parse(words);
    expect(r, isNotNull, reason: words);
    return (await HaleyDocumentTools.instance.fileRequest(r!)).note;
  }

  test('list words reach the Files route on the app and on the wake card', () {
    for (final onCard in [false, true]) {
      final list = firstSliceAnswerers(withoutScreen: onCard);
      for (final said in ['open the second one', 'select the first one', 'go up', 'sort by date', 'open file 2', 'select the text files', 'go into Trips', 'new tab', 'filter by txt', 'select file 1 and file 3', 'open the third one']) {
        expect(list.firstWhere((a) => a.wants(said)).answerer.name, 'files', reason: '$said (card: $onCard)');
      }
    }
  });

  test('card words stay card words, and nothing is claimed with Files closed', () {
    for (final said in ['close the third one', 'make the second one bigger', 'card 3', 'dock the third one']) {
      expect(FileRequest.parse(said)?.op, isNot('view'), reason: said);
    }
    v.pretendInFront(false);
    expect(FileRequest.parse('sort by date'), isNull);
    expect(FileRequest.parse('open file 2')?.op, isNot('view'));
  });

  test('sort, open a folder by number, go up, filter', () async {
    expect(await say('sort by date'), startsWith('Sorted by date'));
    expect(v.shown.map((r) => r['name']), ['Trips', 'a.txt', 'c.pdf', 'b.txt']);
    expect(await say('open item 1'), 'Opened Trips.');
    await Future<void>.delayed(Duration.zero);
    expect(v.path, 'Download/Trips');
    expect(await say('go up'), 'Up to Download.');
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(await say('filter by pdf'), 'Showing 1 item with pdf in the name.');
    expect(await say('clear the filter'), 'Showing everything in Download.');
    expect(await say('open file 9'), contains('There are 4 items here'));
  });

  test('select by number and type, then act on them with a read-back', () async {
    expect(await say('select the text files'), startsWith('Selected 2: a.txt, b.txt.'));
    final r = FileRequest.parse('copy them to Documents')!;
    expect(r.paths, ['Download/a.txt', 'Download/b.txt']);
    final steps = await HaleyFileActions(_Files()).prepare(r);
    expect(steps.map((s) => s.to), ['Documents/a.txt', 'Documents/b.txt']);
    expect(HaleyFileActions.readBack(steps), 'Copy 2 files from Download to Documents?');
    expect(await say('select file 1 and file 3'), startsWith('Selected 2: Trips, b.txt'));
  });

  test('a selection that changed before the yes does nothing', () async {
    await say('select the text files');
    final asked = await HaleyDocumentTools.instance.fileRequest(FileRequest.parse('trash them')!);
    expect(asked.files?.kind, FileOutcomeKind.waiting);
    await say('select file 3');
    final out = await HaleyDocumentTools.instance.ownerReply('yes');
    expect(out, isA<DocFailed>());
    expect((out! as DocFailed).spoken, 'The selection changed, so I did nothing. Select them again.');
  });

  test('tabs and bookmarks by voice', () async {
    expect(await say('new tab'), 'Opened a new tab, tab 2.');
    await Future<void>.delayed(Duration.zero);
    expect(await say('switch to tab 1'), 'Tab 1, Download.');
    expect(await say('close this tab'), 'Closed the tab. This is tab 1.');
    expect(await say('bookmark this folder'), 'Bookmarked Download.');
  });

  test('only showing Files resumes; other requests on my files mean the library', () {
    v.pretendInFront(false);
    expect(FileRequest.parse('open my files')!.path, HaleyFilesView.resume);
    expect(FileRequest.parse('show me the file manager')!.path, HaleyFilesView.resume);
    for (final said in ['what is in my files', 'search my files for taxes', 'move report.pdf to my files']) {
      expect(FileRequest.parse(said)?.path ?? '', isNot(contains(HaleyFilesView.resume)), reason: said);
      expect(FileRequest.parse(said)?.to ?? '', isNot(contains(HaleyFilesView.resume)), reason: said);
    }
  });

  test('the card board leaves list words to Files while Files is in front', () {
    expect(haleyPictureBoard.command('open the second one'), isNull);
    expect(haleyPictureBoard.command('go up'), isNull);
    expect(haleyPictureBoard.wants('open the second one'), isFalse);
    expect(haleyPictureBoard.wants('Haley, please open the second one'), isFalse);
  });

  test('the early Files answer does nothing once Files has closed', () async {
    final v = HaleyFilesView.instance;
    v.pretendInFront(true);
    final early = firstSliceAnswerers().firstWhere((a) => a.wants('go into B25test'));
    v.pretendInFront(false);
    expect((await early.answerer.answer('go into B25test'))!.spoken, 'Files is closed now. Open it and ask again.');
  });
}
