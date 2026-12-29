import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_files.dart';
import 'package:private_agent/services/haley_files_view.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// B25 step 1: one Files view per engine; place, tabs and sort resume in the other engine.
class _Files extends HaleyFiles {
  _Files() : super(channel: const MethodChannel('test/files-view'));
  @override
  Future<List<Map<String, Object?>>> entries(String path) async => [
        {'path': '$path/b.txt', 'name': 'b.txt', 'directory': false, 'size': 5, 'modified': 1},
        {'path': '$path/a.txt', 'name': 'a.txt', 'directory': false, 'size': 9, 'modified': 3},
        {'path': '$path/Zed', 'name': 'Zed', 'directory': true},
      ];
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('test/files-view');
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async => call.method == 'access' ? {'allFiles': true} : null);
  });

  test('the shown order is folders first, then the chosen sort', () async {
    final v = HaleyFilesView(files: _Files());
    await v.show('Download');
    expect(v.shown.map((r) => r['name']), ['Zed', 'a.txt', 'b.txt']);
    v.setSort('size');
    expect(v.shown.map((r) => r['name']), ['Zed', 'a.txt', 'b.txt']);
    v.setSort('modified');
    expect(v.shown.map((r) => r['name']), ['Zed', 'a.txt', 'b.txt']);
    v.setFilter('b');
    expect(v.shown.map((r) => r['name']), ['b.txt']);
  });

  test('the other engine resumes the place, tabs and sort, but not the selection', () async {
    final app = HaleyFilesView(files: _Files());
    await app.show('Download');
    app.newTab();
    app.go('Documents');
    app.setSort('size');
    app.toggle('Documents/a.txt');
    await Future<void>.delayed(Duration.zero);
    final card = HaleyFilesView(files: _Files());
    await card.restore();
    expect(card.tabs, ['Download', 'Documents']);
    expect(card.path, 'Documents');
    expect(card.sort, 'size');
    expect(card.selected, isEmpty);
  });

  test('a selection is bound to the list it was made on', () async {
    final v = HaleyFilesView(files: _Files());
    await v.show('Download');
    v.toggle('Download/a.txt');
    final epoch = v.selectionEpoch;
    await v.load();
    expect(v.selected, isEmpty);
    expect(v.selectionEpoch, greaterThan(epoch));
  });

  test('a place asked for before the saved one is restored still wins, and resume keeps the saved one', () async {
    SharedPreferences.setMockInitialValues({'files.view.v1': ['0', 'size', 'Music']});
    final asked = HaleyFilesView(files: _Files());
    asked.go('Download');
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(asked.path, 'Download');
    expect(asked.sort, 'size');
    SharedPreferences.setMockInitialValues({'files.view.v1': ['0', 'name', 'Music']});
    final plain = HaleyFilesView(files: _Files());
    plain.go(HaleyFilesView.resume);
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(plain.path, 'Music');
    final shelf = HaleyFilesView(files: _Files());
    await shelf.show(null);
    expect(shelf.path, 'Music');
  });

  test('a second Files surface in the same engine keeps the list and selection', () async {
    final v = HaleyFilesView(files: _Files());
    v.mount(#card, () => true);
    await v.show('Download');
    v.toggle('Download/a.txt');
    v.mount(#screen, () => true);
    await v.show(null);
    expect(v.selected, {'Download/a.txt'});
    await v.show('Download');
    expect(v.selected, {'Download/a.txt'});
  });

  test('with nothing showing, Files opens where the other engine left it', () async {
    final card = HaleyFilesView(files: _Files());
    await card.show('Download');
    final app = HaleyFilesView(files: _Files());
    await app.show('Music');
    await Future<void>.delayed(Duration.zero);
    await card.show(null);
    expect(card.path, 'Music');
  });

  test('an engine already running sees a place the other engine saved later', () async {
    SharedPreferences.setMockInitialValues({'files.view.v1': ['0', 'name', 'Download']});
    final card = HaleyFilesView(files: _Files());
    await card.show(null);
    expect(card.path, 'Download');
    // The app engine saves a newer place on disk; this engine's preferences cache is older.
    SharedPreferences.setMockInitialValues({'files.view.v1': ['0', 'size', 'Music']});
    card.go(HaleyFilesView.resume);
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(card.path, 'Music');
    expect(card.sort, 'size');
  });
}
