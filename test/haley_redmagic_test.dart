import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_learned_settings.dart';
import 'package:private_agent/services/haley_redmagic.dart';
import 'package:private_agent/services/haley_setting_routes.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  var maker = 'nubia REDMAGIC NX799J';
  String? panel = 'Game Space';
  final asked = <String>[];
  setUp(() {
    maker = 'nubia REDMAGIC NX799J';
    panel = 'Game Space';
    asked.clear();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(const MethodChannel('haley/voice_apps'), (c) async {
      asked.add(c.method);
      return c.method == 'maker' ? maker : panel;
    });
  });
  final none = HaleyRedMagicRoute(learned: (_) async => []);

  test('elsewhere, she says this phone has no fan and opens nothing', () async {
    maker = 'motorola motorola moto g';
    expect(await none.answer('turn the fan up'), 'This phone has no fan I can set.');
    expect(await none.answer('turn the fan on'), isNull, reason: 'a fan in the house, perhaps');
    expect(asked, ['maker', 'maker']);
  });

  test('with nothing learned the panel is really opened, and only then is that said', () async {
    expect(await none.answer('turn the fan up'), contains('I opened Game Space'));
    expect(asked, ['maker', 'gamePanel']);
    panel = null;
    expect(await none.answer('performance mode'), contains('did not open'));
  });

  test('a value this phone has shown her is set, on and off', () async {
    final sent = <(String, String)>[];
    final row = LearnedSetting(label: 'Fan', table: 'system', name: 'fan_x', a: '0', b: '3', build: 'b', proven: true, on: '3');
    final r = HaleyRedMagicRoute(learned: (m) async => [if (m(row.label)) row], set: (n, v) async {
      sent.add((n, v));
      return SettingSet.done;
    });
    expect(await r.answer('turn the fan on'), 'The fan is on.');
    expect(await r.answer('turn off the fan'), 'The fan is off.');
    expect(sent, [('learned:system/fan_x', '3'), ('learned:system/fan_x', '0')]);
    expect(asked, isNot(contains('gamePanel')));
  });

  test('the route hears fan and performance words only', () {
    for (final s in ['turn the fan up', 'Turn on performance mode.', "turn my phone's fan off", 'performance mode']) {
      expect(none.wants(s), isTrue, reason: s);
    }
    for (final s in ['turn on the flashlight', 'make it faster', 'game mode', 'turn on the living room fan']) {
      expect(none.wants(s), isFalse, reason: s);
    }
  });
}
