import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  test('wake glow uses the existing setting and only shows on real capture', () {
    const base = 'android/app/src/main/java/com/local/haley/agent';
    final panel = File('$base/HaleyAssistantSessionService.java').readAsStringSync();
    final work = File('$base/HaleyAnswerActivity.java').readAsStringSync();
    final settings = File('lib/screens/settings/haley_wake_settings_screen.dart').readAsStringSync();
    expect(work, contains('HaleyBackgroundWakeService.edgeGlow(this)'));
    expect(panel, contains('new HaleyAnswerActivity.EdgeGlow(context)'));
    expect(panel, contains('on && micReady && panelVisible && !held'));
    expect(panel, contains('HaleyBackgroundWakeService.edgeGlow(getContext())'));
    expect(panel, matches(RegExp(r'case "captureOpened" -> \{\s*micReady = true;\s*(?:HaleyWakeLearning\.listening\(wakeAttempt\);\s*)?showListeningGlow\(true\);')));
    expect(panel, contains('case "captureEnd", "playbackRequested" -> showListeningGlow(false);'));
    expect(panel, matches(RegExp(r'private void endVoice\(\) \{[^}]*?micReady = false;\s*showListeningGlow\(false\);')));
    expect(panel, contains('listeningGlow.setClickable(false)'));
    expect(panel, contains('listeningGlow.setFocusable(false)'));
    expect(settings, contains('Edge glow while Haley listens or works'));
    expect(settings, contains("'setEdgeGlow'"));
  });
}