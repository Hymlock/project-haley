import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_skill_book.dart';
import 'package:private_agent/theme/app_theme.dart';
import 'package:private_agent/theme/haley_look.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Owner, Dec 6: "Match my phone's theme", learning from the home screen after a yes, and
/// the existing System / Light / Dark control overriding either look.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const theme = MethodChannel('haley/phone_theme');
  const screen = MethodChannel('com.privateagent/accessibility');
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    messenger.setMockMethodCallHandler(theme, (call) async => switch (call.method) {
          'read' => {'accentDark': 0xFFFFB4A8, 'accentLight': 0xFFB3261E, 'secondary': 0xFFE7BDB6, 'dark': true},
          'analyse' => {'accent': 0xFF7B1FA2, 'secondary': 0xFF00897B, 'brightness': 0.4},
          _ => null,
        });
    await HaleyLook.instance.setMatchPhone(false);
    await HaleyLook.instance.clearLearned();
  });

  tearDown(() {
    debugDefaultTargetPlatformOverride = null;
    messenger.setMockMethodCallHandler(theme, null);
    messenger.setMockMethodCallHandler(screen, null);
  });

  test('Haley classic is the default and keeps the Jarvis cyan', () {
    expect(HaleyLook.instance.matchPhone, isFalse);
    expect(haleyAccent, HaleyLook.classicAccent);
  });

  test("matching the phone's theme recolours the HUD and the app's colour scheme", () async {
    expect(await HaleyLook.instance.handleVoice("match my phone's theme"), startsWith('Done'));
    expect(haleyAccent, isNot(HaleyLook.classicAccent));
    expect(HSLColor.fromColor(haleyAccent).hue, closeTo(HSLColor.fromColor(const Color(0xFFFFB4A8)).hue, 2));
    final dark = AppTheme.dark(seed: HaleyLook.instance.accent);
    expect(dark.colorScheme.primary, HaleyLook.instance.accent);
    expect(AppTheme.dark().colorScheme.primary, AppTheme.indigoLight, reason: 'classic unchanged');
    expect(await HaleyLook.instance.handleVoice('go back to classic'), contains('classic'));
    expect(haleyAccent, HaleyLook.classicAccent);
  });

  test('learning from the home screen asks first, then keeps only colours', () async {
    final calls = <String>[];
    messenger.setMockMethodCallHandler(screen, (call) async {
      calls.add(call.method);
      return call.method == 'takeScreenshot' ? 'iVBORw0KGgo=' : true;
    });
    final ask = await HaleyLook.instance.handleVoice('learn my home screen');
    expect(ask, endsWith('Go ahead?'));
    expect(calls, isEmpty, reason: 'nothing happens before the yes');
    expect(await HaleyLook.instance.handleVoice('yes'), contains('not kept'));
    expect(calls, ['pressKey', 'takeScreenshot']);
    expect(HaleyLook.instance.matchPhone, isTrue);
    expect(HSLColor.fromColor(haleyAccent).hue, closeTo(HSLColor.fromColor(const Color(0xFF7B1FA2)).hue, 2));
    final p = await SharedPreferences.getInstance();
    expect(p.getKeys().any((k) => '${p.get(k)}'.contains('iVBOR')), isFalse, reason: 'the picture is not stored');
  });

  test('with screen control off it says so and uses the phone palette', () async {
    messenger.setMockMethodCallHandler(screen, (call) async => throw PlatformException(code: 'SERVICE_OFF'));
    expect(await HaleyLook.instance.learnFromHomeScreen(), contains('screen control is off'));
  });

  test('HUD colours stay readable on the dark HUD', () {
    final dim = HaleyLook.readableOnDark(const Color(0xFF1A237E));
    expect(HSLColor.fromColor(dim).lightness, greaterThanOrEqualTo(0.6));
  });

  test('the skill book routes the look phrases', () {
    for (final s in ["match my phone's theme", 'go back to classic', 'learn my home screen']) {
      expect(HaleyLook.instance.wantsVoice(s), isTrue, reason: s);
    }
    expect(HaleyLook.instance.wantsVoice('what is the theme of this book'), isFalse);
    expect(HaleySkillBook.all.any((s) => s.id == 'look.match'), isTrue);
  });
}
