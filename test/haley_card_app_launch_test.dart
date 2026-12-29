import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/app_launcher_service.dart';
import 'package:private_agent/services/haley_headless_turn.dart';
import 'package:private_agent/services/haley_multi_request.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('Pandora launch and station stay distinct and scoped', () {
    expect(HaleyMultiRequest.split('Open Pandora, then play my rock station'),
        ['Open Pandora', 'play my rock station on Pandora']);
    expect(HaleyMultiRequest.split('Open Pandora then play jazz on Pandora'),
        ['Open Pandora', 'play jazz on Pandora']);
    expect(HaleyMultiRequest.split('Open YouTube and search for cats'), isNull);
    expect(AppLauncherService.cardApp('open my budget spreadsheet'), isNull);
  });

  test('Home routes launch once but does not claim station playback', () async {
    SharedPreferences.setMockInitialValues({});
    const channel = MethodChannel('haley/voice_apps');
    final bus = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final calls = <Object?>[];
    bus.setMockMethodCallHandler(channel, (call) async {
      expect(call.method, 'open');
      calls.add(call.arguments);
      return 'I asked Android to open Pandora.';
    });
    addTearDown(() => bus.setMockMethodCallHandler(channel, null));
    final h = HaleyHeadlessTurn();
    final first = await h.run('Open Pandora');
    expect(first['spoken'], 'I asked Android to open Pandora.');
    final second = await h.run('play my rock station on Pandora');
    expect(second['spoken'], contains('verified Pandora station shortcut'));
    expect(calls, ['Pandora']);
  });
}
