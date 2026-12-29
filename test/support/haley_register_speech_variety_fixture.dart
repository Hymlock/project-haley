import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_phrasing.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// This feature is an output hook, not the literal line in the register.
Future<String> verifyRegisterSpeechVariety({required bool wake}) async {
  const key = 'haley_speech_variety_v1';
  final prefs = await SharedPreferences.getInstance();
  final previous = prefs.getBool(key);
  const cacheKey = 'haley_phrasing_cache_v1';
  final previousCache = prefs.getString(cacheKey);
  var calls = 0;
  const original = 'That needs the internet, and my online features are off.';
  const variants = [
    'I need the internet for that, but online features are off.',
    'Online features are off, and that needs the internet.',
    'That one needs the internet, and my online features are switched off.',
  ];
  final phrasing = HaleyPhrasing.forTest(
    random: Random(3),
    model: (_, text) async {
      expect(text.split('\n').first, original);
      return variants[calls++ % variants.length];
    },
  )..fillDelay = Duration.zero;
  Future<String> output() async =>
      wake ? phrasing.forPanel(original) : await phrasing.forSpeech(original);
  try {
    expect(await output(), original);
    expect(calls, 0, reason: 'the speech hook never waits for the model');
    await phrasing.fill();
    expect(phrasing.cached(original), unorderedEquals(variants));
    var different = false;
    for (var i = 0; i < 4; i++) {
      phrasing.prepared('');
      final line = await output();
      expect(line, anyOf(original, isIn(variants)));
      different = different || line != original;
    }
    expect(different, true);
    await phrasing.setEnabled(false);
    expect(await output(), original);
    return 'speech-variety-hook';
  } finally {
    if (previousCache == null) {
      await prefs.remove(cacheKey);
    } else {
      await prefs.setString(cacheKey, previousCache);
    }
    if (previous == null) {
      await prefs.remove(key);
    } else {
      await prefs.setBool(key, previous);
    }
  }
}
