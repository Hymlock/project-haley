import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:private_agent/services/haley_card_modes.dart';
import 'package:private_agent/services/settings_service.dart';
import 'package:private_agent/services/workflow_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  SharedPreferences.setMockInitialValues({});
  final ran = <String>[];
  var shellOn = true;
  setUp(() {
    ran.clear();
    shellOn = true;
    HaleyCardModes.shellForTest = (c) async {
      ran.add(c);
      if (!shellOn) return null;
      if (c.contains('--get')) {
        final set = RegExp(r'--set (\d+)').firstMatch(c);
        return 'volume is ${set?[1] ?? 5} in range [0..15]';
      }
      if (c.contains('HALEY_READY')) return 'HALEY_READY';
      final lvl = RegExp(r'screen_brightness (\d+)').firstMatch(c);
      return '${lvl?[1]} 0';
    };
  });

  test('only plain requests to start a mode count', () {
    expect(HaleyCardModes.wants('start cinema mode'), isTrue);
    expect(HaleyCardModes.wants('Turn on study mode, please.'), isTrue);
    expect(HaleyCardModes.wants('run my workout routine'), isTrue);
    expect(HaleyCardModes.wants('run my morning routine'), isFalse, reason: 'the morning briefing');
    expect(HaleyCardModes.wants('I have an exam tomorrow'), isFalse);
    expect(HaleyCardModes.wants('what is cinema mode'), isFalse);
    expect(HaleyCardModes.wants('turn on privacy mode'), isFalse, reason: 'one of her own settings');
  });

  test('a mode changes volume and brightness through the shell and says only what changed', () async {
    final said = await HaleyCardModes.answer('start cinema mode');
    expect(said, 'Cinema mode is on. I set the media volume to 70 percent and the brightness to 20 percent.');
    expect(ran.any((c) => c.contains('screen_brightness 51')), isTrue);
    expect(await HaleyCardModes.answer('turn on study mode'), contains('media volume to 0 percent'));
  });

  test('a routine reports an uncertain setting and does not dispatch it twice', () async {
    const media = MethodChannel('haley/media');
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    var nativeVolume = 0;
    messenger.setMockMethodCallHandler(media, (call) async { nativeVolume++; return 60; });
    addTearDown(() => messenger.setMockMethodCallHandler(media, null));
    HaleyCardModes.shellForTest = (c) async {
      ran.add(c);
      if (c.contains(' --set ')) return null;
      if (c.contains('--get')) return 'volume is 2 in range [0..15]';
      if (c.contains('HALEY_READY')) return 'HALEY_READY';
      return '191 0';
    };
    final result = await HaleyCardModes.room(volume: .6, brightness: .75);
    expect(result.changed, ['brightness to 75 percent']);
    expect(result.uncertain, ['media volume']);
    expect(ran.where((c) => c.contains(' --set ')), hasLength(1));
    expect(nativeVolume, 0);
  });

  test('a saved workflow runs by its trigger, in its own words; the owner\'s switch is kept', () async {
    await SettingsService.instance.init();
    await WorkflowService.instance.learnWorkflow(const JarvisWorkflow(
        id: 'gym', name: 'Gym', triggerKeywords: ['gym time'], description: '', volume: .7, spokenConfirmation: 'Go get it.'));
    addTearDown(() => WorkflowService.instance.removeWorkflow('gym'));
    expect(HaleyCardModes.wants('gym time'), isTrue);
    expect(await HaleyCardModes.answer('gym time'), 'Go get it.');
    await SettingsService.instance.setJarvisWorkflowsEnabled(false);
    ran.clear();
    expect(await HaleyCardModes.answer('start cinema mode'), contains('Saved workflows are off'));
    expect(ran, isEmpty);
    await SettingsService.instance.setJarvisWorkflowsEnabled(true);
  });

  test('unknown modes list the real ones; sentry and no shell are said plainly', () async {
    expect(await HaleyCardModes.answer('run my workout routine'), allOf(contains('I have no workout routine'), contains('Cinema')));
    expect(await HaleyCardModes.answer('activate sentry mode'), isNull, reason: 'it needs her screen, which opens with the request');
    shellOn = false;
    expect(await HaleyCardModes.answer('start night mode'), allOf(contains('could not'), isNot(contains('is on'))));
  });
}
