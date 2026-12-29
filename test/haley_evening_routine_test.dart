import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_card_modes.dart';
import 'package:private_agent/services/routine_automation_service.dart';

import 'support/haley_both_ways.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();

  test('a casual good night or a question about bedtime does not change the phone', () async {
    final h = await HaleyBothWays.start(binding, standIn: false);
    final changes = <String>[];
    final old = HaleyCardModes.shellForTest;
    addTearDown(() => HaleyCardModes.shellForTest = old);
    HaleyCardModes.shellForTest = (words) async {
      changes.add(words);
      return '';
    };
    h.answers['com.privateagent/accessibility.setTorch'] = (_) {
      changes.add('torch write');
      return true;
    };
    for (final run in [h.screen, h.card]) {
      await run('good night');
      expect(h.spoken, contains('Rest well'));
      expect(changes, isEmpty, reason: 'a greeting is not consent to dim, mute or turn off a light');
      await run('what does my evening routine do');
      expect(changes, isEmpty, reason: 'asking about a routine does not start it');
      await run("don't start my evening routine");
      expect(changes, isEmpty, reason: 'negating a request is not a start command');
    }
  });

  test('an explicit start still sets and verifies the room on each unlocked surface', () async {
    final h = await HaleyBothWays.start(binding, standIn: false);
    final commands = <String>[];
    final old = HaleyCardModes.shellForTest;
    addTearDown(() => HaleyCardModes.shellForTest = old);
    HaleyCardModes.shellForTest = (words) async {
      commands.add(words);
      if (words.contains('--get')) {
        return words.contains('--set') ? 'volume is 3 in range [0..15]' : 'volume is 5 in range [0..15]';
      }
      if (words.contains('HALEY_READY')) return 'HALEY_READY';
      return '38 0';
    };
    var flashlight = 0;
    h.answers['com.privateagent/accessibility.setTorch'] = (args) {
      expect(args, {'enable': false});
      flashlight++;
      return true;
    };
    for (final run in [h.screen, h.card]) {
      commands.clear();
      flashlight = 0;
      await run('start my evening routine');
      expect(h.spoken, contains('media volume to 20 percent and the brightness to 15 percent'));
      expect(commands.where((s) => s.contains('--set')), hasLength(1));
      expect(commands.where((s) => s.contains('screen_brightness 38')), hasLength(1));
      expect(flashlight, 1);
    }
    commands.clear();
    flashlight = 0;
    await h.card('start my evening routine', unlocked: false);
    expect(h.spoken, contains('Unlock'));
    expect(commands, isEmpty);
    expect(flashlight, 0);
  });

  test('revoking the routine between the volume read and write prevents all writes', () async {
    await HaleyBothWays.start(binding, standIn: false);
    final started = Completer<void>();
    final read = Completer<String>();
    var active = true;
    final commands = <String>[];
    final old = HaleyCardModes.shellForTest;
    addTearDown(() => HaleyCardModes.shellForTest = old);
    HaleyCardModes.shellForTest = (words) async {
      commands.add(words);
      if (commands.length != 1) return 'Unexpected dispatch';
      started.complete();
      return read.future;
    };
    final pending = RoutineAutomationService.instance.executeEveningRoutine(stillActive: () => active);
    await started.future.timeout(const Duration(seconds: 2));
    active = false;
    read.complete('volume is 5 in range [0..15]');
    expect(await pending, contains('No further changes'));
    expect(commands, hasLength(1));
    expect(commands.single, contains('--get'));
  });
}