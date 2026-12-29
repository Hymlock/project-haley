import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_first_slice.dart';
import 'package:private_agent/services/haley_name_match.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  final mock = binding.defaultBinaryMessenger;
  const channel = MethodChannel('installed_apps');
  final started = <String>[];
  var catalog = <Map<String, String>>[];
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    HaleyNameMatch.instance.clear();
    started.clear();
    catalog = [];
    mock.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'getInstalledApps') return catalog;
      if (call.method == 'startApp') {
        started.add((call.arguments as Map)['package_name'] as String);
        return true;
      }
      return null;
    });
  });
  tearDown(() {
    HaleyNameMatch.instance.clear();
    mock.setMockMethodCallHandler(channel, null);
  });

  test('a dedicated or compound request is not reduced to opening an app', () {
    for (final said in [
      'open Play Store and install another app',
      'open VLC and play a song',
      'open Messages and send a text',
      'show my calendar',
    ]) {
      expect(foregroundAppName(said, hasTool: false), isNull);
    }
    expect(foregroundAppName('open the camera', hasTool: true), isNull);
    expect(
      foregroundAppName('open the Fixture Editor app', hasTool: false),
      'Fixture Editor',
    );
  });

  test('a personal résumé cannot open a same-named Android app', () async {
    catalog = [{'name': 'Resume', 'package_name': 'test.fixture.resume'}];
    expect(await answerForegroundApp('open my résumé', hasTool: false), isNull);
    expect(await answerForegroundApp('open my resume', hasTool: false), isNull);
    expect(started, isEmpty);
    await answerForegroundApp('open the Resume app', hasTool: false);
    expect(started, ['test.fixture.resume']);
  });

  test('opening this on a PC does not launch a matching local app', () async {
    catalog = [
      {'name': 'This on my PC', 'package_name': 'test.fixture.this_on_pc'},
    ];
    expect(foregroundAppName('open this on my PC', hasTool: false), isNull);
    expect(await answerForegroundApp('open this on my PC', hasTool: false), isNull);
    expect(started, isEmpty);
  });

  test('an exact app launches a single selected package', () async {
    catalog = [
      {'name': 'Fixture Editor', 'package_name': 'test.fixture.editor'},
      {'name': 'Fixture Notes', 'package_name': 'test.fixture.notes'},
    ];
    final answer = await answerForegroundApp(
      'open Fixture Editor',
      hasTool: false,
    );
    expect(answer?.result?['openedApp'], 'Fixture Editor');
    expect(started, ['test.fixture.editor']);
  });

  test('two exact labels wait for a package-bound choice', () async {
    catalog = [
      {'name': 'Fixture Editor', 'package_name': 'test.fixture.editor.first'},
      {'name': 'Fixture Editor', 'package_name': 'test.fixture.editor.second'},
    ];
    final answer = await answerForegroundApp(
      'open Fixture Editor',
      hasTool: false,
    );
    expect(answer, isNotNull);
    expect(answer?.result?['openedApp'], isNull);
    expect(HaleyNameMatch.instance.waitingKind, 'app');
    expect(started, isEmpty);
    await HaleyNameMatch.instance.reply('second');
    expect(started, hasLength(1));
    expect(started.single, startsWith('test.fixture.editor.'));
  });
}
