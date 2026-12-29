import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_screen_only.dart';
import 'package:private_agent/services/haley_app_control.dart';
import 'package:private_agent/services/haley_headless_turn.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  test("what only her own screen can do opens there with the request; the rest says why", () {
    for (final said in ['arm sentry mode', 'optical solver', 'undo last evolve', 'open the live interpreter']) {
      expect(HaleyScreenOnly.find(said)?.opens, isTrue, reason: said);
    }
    for (final (said, why) in [
      ('how are my stocks', 'one price'),
      ('dismiss the queue', 'View queue'),
    ]) {
      final r = HaleyScreenOnly.find(said)!;
      expect((r.opens, r.say.contains(why)), (false, true), reason: said);
    }
    for (final said in ['add a translate step', 'add a slide titled Summary', 'change your voice', 'turn on air gestures', 'start sound radar', 'create a QR code', 'what is a QR code', 'scan this barcode', 'read the QR code in this picture', 'what is sentry mode', 'set a timer for 5 minutes',
        'add milk to my shopping list', 'how is my commute', 'planes above me', 'how is Apple stock']) {
      expect(HaleyScreenOnly.find(said), isNull, reason: said);
    }
  });

  test('what her screen carries out by itself opens there; the rest only says what it needs', () {
    for (final said in ['arm sentry mode', 'activate sentry mode', 'disarm sentry mode', 'is sentry mode on',
        'guard my phone', 'optical solver', 'open the live interpreter']) {
      expect(HaleyScreenOnly.find(said)?.opens, isTrue, reason: said);
      expect(HaleyScreenOnly.carriesOn(said), isTrue, reason: said);
    }
    for (final said in ['pairing code 123456', 'what is sentry mode', "don't arm sentry mode", 'add a slide titled Summary']) {
      expect(HaleyScreenOnly.carriesOn(said), isFalse, reason: said);
    }
  });

  test('card tells why and launches only a safe screen destination', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    HaleyHeadlessTurn.cardUnlocked = true;
    addTearDown(() => HaleyHeadlessTurn.cardUnlocked = false);
    final turn = HaleyHeadlessTurn(documentReply: (_) async => null, documentGoal: (_) async => null);
    for (final (words, reason, destination) in [
      ('open default assistant settings', 'default assistant controls', 'open default assistant settings'),
      ('open voice check', 'microphone', 'open voice check'),
      ('open office editor', 'Office editor', 'open office editor'),
      ('open trigger settings', 'cannot start twice', 'open trigger settings'),
      ('erase my Haley data', 'requires typing ERASE', 'open settings'),
      ('choose a photo for studio', 'photo picker', 'open pipeline studio'),
      ('learn my home screen', 'home-screen sample', 'learn my home screen'),
    ]) {
      final reply = await turn.run(words);
      expect(reply['spoken'], contains(reason), reason: '$words: $reply');
      expect((reply['launch'], reply['words']), ('haley-app', destination), reason: words);
    }
    expect(HaleyAppControl.match('open settings'), isA<OpenPage>());
    final otp = await turn.run('read my verification code');
    expect(otp['spoken'], contains('enter codes from the wake card'));
    expect(otp['launch'], isNull);
    HaleyHeadlessTurn.cardUnlocked = false;
    final locked = await turn.run('erase my Haley data');
    expect(locked['launch'], isNull);
  });

  test('no reply sends the owner into Haley to ask again (owner: she is never supposed to)', () {
    // Each one left, with the reason.
    const left = {
      'Open Haley to bring up Pipeline Studio': 'her screen was asked to open and Android refused',
      'Open Haley, then Settings, then Permissions': 'the same, for Permissions',
      'Open Haley and ask there, or turn on': 'doors and garages from the card wait for the owner check switch',
      'Open Haley in the foreground and unlock': 'a file picker or the document camera needs a screen in front',
      'Audio ready. Open Haley': 'only said while the phone shows another app and the sound is ready',
      'Open Haley to use the document tools': 'the same, for the document picker',
      'Open Haley and tap Stop if it is still recording': 'her screen, where the recording runs, was asked to open and did not come up',
      'Open Haley to check.': "said on her own screen's turn when the recorder there could not be asked: only the owner can look",
      'If it is playing, open Haley and tap Pause': "her own player could not be asked: the tap is the only sure way",
    };
    final sends = RegExp(r"""['" ](?:[Oo]pen|go (?:in)?to) Haley(?:,|\.| (?:to|and|in|while|if|settings|Settings|then)\b)""");
    final found = <String>[];
    for (final f in Directory('lib').listSync(recursive: true).whereType<File>()) {
      if (!f.path.endsWith('.dart') || f.path.endsWith('haley_skill_book.dart')) continue;
      for (final line in f.readAsLinesSync()) {
        if (line.trimLeft().startsWith('//') || !sends.hasMatch(line) || left.keys.any(line.contains)) continue;
        found.add('${f.uri.pathSegments.last}: ${line.trim()}');
      }
    }
    expect(found, isEmpty);
  });
}
