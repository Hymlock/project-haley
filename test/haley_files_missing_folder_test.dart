import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_files.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('test/files-missing');
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  late List<String> calls;
  late Set<String> present;
  late Map<String, List<Object?>> contents;
  String? mkdirFails;

  setUp(() {
    calls = [];
    present = {'Documents'};
    contents = {};
    mkdirFails = null;
    messenger.setMockMethodCallHandler(channel, (c) async {
      final path = (c.arguments as Map)['path'] as String;
      calls.add('${c.method} $path');
      switch (c.method) {
        case 'list':
          if (!present.contains(path)) throw PlatformException(code: 'missing', message: path);
          return contents[path] ?? <Object?>[];
        case 'mkdir':
          if (mkdirFails != null) throw PlatformException(code: mkdirFails!, message: 'refused');
          if (present.contains(path)) throw PlatformException(code: 'exists', message: path);
          present.add(path);
          return path;
      }
      return null;
    });
  });

  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  Matcher problem(String words) => throwsA(isA<HaleyFilesProblem>().having((e) => e.message, 'message', contains(words)));

  test("a missing folder of Haley's own is made level by level and listed afresh", () async {
    expect(await HaleyFiles(channel: channel).entries('Documents/Haley/Pictures'), isEmpty);
    expect(present, containsAll(['Documents/Haley', 'Documents/Haley/Pictures']));
    expect(calls.last, 'list Documents/Haley/Pictures');
  });

  test('a folder another writer made and filled meanwhile shows its contents, not empty', () async {
    present.add('Documents/Haley');
    var first = true;
    messenger.setMockMethodCallHandler(channel, (c) async {
      final path = (c.arguments as Map)['path'] as String;
      if (c.method == 'list' && first) { first = false; throw PlatformException(code: 'missing', message: path); }
      if (c.method == 'mkdir') throw PlatformException(code: 'exists', message: path);
      if (c.method == 'list') return [{'name': 'apple.png', 'path': '$path/apple.png', 'directory': false}];
      return null;
    });
    final got = await HaleyFiles(channel: channel).entries('Documents/Haley/Pictures');
    expect(got, isNotEmpty);
  });

  test('another missing folder is said in plain words, and nothing is made', () async {
    await expectLater(HaleyFiles(channel: channel).entries('Download/Old'), problem("Old isn't on the phone"));
    expect(calls.where((c) => c.startsWith('mkdir')), isEmpty);
  });

  test('a denied or locked listing is a plain problem, never an empty folder or a made folder', () async {
    messenger.setMockMethodCallHandler(channel, (c) async {
      calls.add(c.method);
      throw PlatformException(code: 'files', message: 'Unlock the phone to use Files.');
    });
    await expectLater(HaleyFiles(channel: channel).entries('Documents/Haley/Pictures'), problem("Files couldn't read Pictures"));
    expect(calls, ['list']);
  });

  test("when Haley's folder cannot be made (no storage access) the card says so in plain words", () async {
    mkdirFails = 'files';
    await expectLater(HaleyFiles(channel: channel).entries('Documents/Haley/Pictures'), problem("Haley couldn't make her Pictures folder"));
  });
}
