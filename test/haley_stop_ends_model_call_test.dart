import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

// RedMagic, Dec 31: "stop" while her words were still being sorted closed the card, yet that model
// call ran on five minutes at her own limit. An outright stop ends it; a thank-you does not.
void main() {
  final service = File('android/app/src/main/java/com/local/haley/agent/HaleyAssistantSessionService.java').readAsStringSync();
  final chat = File('android/app/src/main/java/com/local/haley/agent/EmbeddedHaleyChat.java').readAsStringSync();

  test('an outright stop stops the carried answer and every running model call', () {
    final at = service.indexOf('if (HALT.matcher(words).find()) {');
    expect(at, greaterThan(0));
    final body = service.substring(at, at + 120);
    expect(body, contains('stopCarried();'));
    expect(body, contains('EmbeddedHaleyChat.stopAll();'));
    expect(chat, contains('static void stopAll() {'));
    expect(chat, contains('LIVE.add(this);'));
  });

  test('stop words that stop work are stop words, not thanks or goodbye', () {
    final halt = RegExp(r'\b(?:stop|cancel|never ?mind|nevermind|enough|quiet|shut up|be quiet|hush)\b', caseSensitive: false);
    expect(service, contains(r'(?i)\\b(?:stop|cancel|never ?mind|nevermind|enough|quiet|shut up|be quiet|hush)\\b'));
    for (final s in ['stop', 'Haley stop', 'cancel that', 'never mind', 'that is enough']) {
      expect(halt.hasMatch(s), isTrue, reason: s);
    }
    for (final s in ['thank you', 'goodbye', 'good night', 'no thanks']) {
      expect(halt.hasMatch(s), isFalse, reason: s);
    }
  });
}
