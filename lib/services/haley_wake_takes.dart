import 'package:flutter/services.dart';

import 'haley_wake_training.dart';

/// The owner's 3 to 5 takes of a new custom wake word (WAKE-LOOP-DESIGN Part 2 item 3), through
/// the native HaleyWakeTakes. The takes stay in memory on the phone; saving keeps only their
/// features, and leaving the screen drops them. The screen never names the word.
class HaleyWakeTakes {
  HaleyWakeTakes._();

  static const channel = HaleyWakeTraining.channel;
  static const minTakes = 3, maxTakes = 5;

  /// Which of the 5 take slots hold a take.
  static Future<List<bool>> slots() async {
    try {
      final got = await channel.invokeListMethod<Object?>('wakeTakes');
      final out = [for (final s in got ?? const []) s == true];
      return out.length == maxTakes ? out : List.filled(maxTakes, false);
    } on PlatformException {
      return List.filled(maxTakes, false);
    } on MissingPluginException {
      return List.filled(maxTakes, false);
    }
  }

  /// Records take [slot] (0 to 4): "ok" or what went wrong (see [explain]).
  static Future<String> record(int slot) => _call('wakeTakeRecord', slot);

  /// Keeps the takes as features: "saved" or why not.
  static Future<String> save() => _call('wakeTakesSave');

  /// Drops every take.
  static Future<void> clear() async {
    try {
      await channel.invokeMethod<void>('wakeTakesClear');
    } on PlatformException {
      // nothing kept to drop
    } on MissingPluginException {
      // nothing kept to drop
    }
  }

  static Future<String> _call(String method, [Object? args]) async {
    try {
      return await channel.invokeMethod<String>(method, args) ?? 'failed';
    } on PlatformException {
      return 'failed';
    } on MissingPluginException {
      return 'unavailable';
    }
  }

  /// What the owner is told after a take or a save.
  static String explain(String code) => switch (code) {
    'ok' => 'Got it.',
    'nothing heard' => "I didn't hear anything. Tap Record and say your wake word once.",
    'too quiet' => 'That was too quiet. Say it a little louder, or hold the phone closer.',
    'too loud' => 'That was too loud and got distorted. Say it a little softer, or hold the phone further away.',
    'too short' => 'That was very short. Say your whole wake word once, at your normal pace.',
    'too long' => 'That was longer than a wake word. Say just the word, once.',
    'cut off' => 'It got cut off. Start right after you tap Record, and finish within three seconds.',
    'mic busy' => 'The microphone is in use. Try again in a moment.',
    'not allowed' => 'Haley needs the microphone, with the phone unlocked.',
    'microphone failed' => 'The microphone stopped. Try again.',
    'busy' => 'Still recording the last take.',
    'need 3 takes' => 'Record at least 3 takes first.',
    'saved' => 'Saved. She learns from them while the phone is idle and charging.',
    'waiting for the feature extractor' =>
      "Kept for now, but not saved yet: Haley's word model isn't ready in this build. Leaving this screen discards them.",
    'not a custom word' => 'Takes are only for a custom wake word. "Haley" already has her own model.',
    'unavailable' => 'Recording takes is not available in this build.',
    _ => 'Something went wrong. Try again.',
  };
}
