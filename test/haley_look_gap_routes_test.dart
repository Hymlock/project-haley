import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/theme/haley_look.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/haley_both_ways.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();

  test('headless Android registers palette metadata without screenshot analysis', () {
    final card = File('android/app/src/main/kotlin/com/privateagent/private_agent/'
        'HaleyHeadlessChannels.kt').readAsStringSync();
    expect(card, contains('HaleyPhoneTheme(app).registerReadOnly(messenger)'));
    final bridge = File('android/app/src/main/java/com/local/haley/agent/'
        'HaleyPhoneTheme.java').readAsStringSync();
    expect(bridge, contains('registerReadOnly(BinaryMessenger messenger) { register(messenger, false); }'));
    expect(bridge, contains('if (!allowAnalysis) { result.notImplemented(); return; }'));
  });

  test('look.match reads the same system palette on app and unlocked wake, without capture', () async {
    final h = await HaleyBothWays.start(binding, standIn: false);
    HaleyLook.instance.setForTest(phone: {}, learned: {}, matchPhone: false);
    var reads = 0, captures = 0;
    h.answers['haley/phone_theme.read'] = (_) {
      reads++;
      return {'accentDark': 0xFFFFB4A8, 'accentLight': 0xFFB3261E};
    };
    h.answers['haley/phone_theme.analyse'] = (_) { captures++; return null; };
    h.answers['com.privateagent/accessibility.takeScreenshot'] = (_) { captures++; return null; };
    const words = "match my phone's theme";
    await h.screen(words);
    expect(h.spoken, contains("wearing your phone's theme colours"));
    expect(reads, 1);
    await HaleyLook.instance.setMatchPhone(false);
    await h.card(words, dispatchFromHome: true);
    expect(h.result['launch'], isNull, reason: 'palette metadata needs no foreground activity');
    expect(h.spoken, contains("wearing your phone's theme colours"));
    expect(reads, 2);
    expect((await SharedPreferences.getInstance()).getBool('haley_look_mode_v1'), true);
    await h.card(words, unlocked: false, dispatchFromHome: true);
    expect(h.spoken, contains('Unlock'));
    expect(reads, 2);
    final foreground = HaleyLook.forTest();
    addTearDown(foreground.dispose);
    expect(foreground.matchPhone, false);
    await foreground.init();
    expect(foreground.matchPhone, true);
    expect(foreground.phoneHasPalette, true);
    expect(captures, 0);
  });

  test('look.learn explicitly hands off a review without capturing from wake', () async {
    final h = await HaleyBothWays.start(binding, standIn: false);
    var captures = 0;
    h.answers['haley/phone_theme.analyse'] = (_) { captures++; return null; };
    h.answers['com.privateagent/accessibility.takeScreenshot'] = (_) { captures++; return null; };
    const words = 'learn my home screen';
    await h.card(words, dispatchFromHome: true);
    expect(h.result['launch'], 'haley-app');
    expect(h.result['words'], words);
    expect(captures, 0);
    await h.card(words, unlocked: false, dispatchFromHome: true);
    expect(h.spoken, contains('Unlock'));
    expect(h.result['launch'], isNull);
    expect(captures, 0);
  });
}
