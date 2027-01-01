import 'dart:io';
import 'package:flutter_test/flutter_test.dart';

// A kill by the phone (the RedMagic memory guard, Dec 30) must never count against the larger window:
// only a crash of the engine itself, as Android recorded the exit.
void main() {
  final src = File('android/app/src/main/java/com/local/haley/agent/HaleyEngine.java').readAsStringSync();
  test('only a recorded crash counts, a kill from outside does not', () {
    expect(src, contains('getHistoricalProcessExitReasons(c.getPackageName(), pid, 1)'));
    final crashed = src.substring(src.indexOf('static boolean crashed(int reason)'));
    final body = crashed.substring(0, crashed.indexOf('}'));
    expect(body, contains('REASON_CRASH_NATIVE'));
    expect(body, isNot(contains('REASON_LOW_MEMORY')));
    expect(body, isNot(contains('REASON_SIGNALED')));
    expect(body, isNot(contains('REASON_OTHER')));
    expect(src, contains('return DIED_OUTSIDE;'), reason: 'no record: not counted');
  });
  test('one low-memory kill passes, a second in a row on the window steps it down, success starts over', () {
    expect(src, contains('return reason == android.app.ApplicationExitInfo.REASON_LOW_MEMORY ? DIED_LOW_MEMORY : DIED_OUTSIDE;'));
    final once = src.indexOf('if (how == DIED_LOW_MEMORY && !p.getBoolean("tunedLowMemoryOnce", false))');
    final again = src.indexOf('} else if (how == DIED_LOW_MEMORY) {');
    expect(once, greaterThan(0));
    expect(again, greaterThan(once));
    expect(src.substring(once, again), contains('putBoolean("tunedLowMemoryOnce", true)'));
    expect(src.substring(once, again), isNot(contains('tunedDeaths')));
    expect(src.substring(again, again + 200), contains('putInt("tunedDeaths", 2)'), reason: 'two in a row steps down');
    expect(src, contains('putInt("tunedDeaths", 0).putBoolean("tunedLowMemoryOnce", false)'));
  });

  test('deaths counted before reasons were read are cleared once', () {
    expect(src, contains('putBoolean("tunedReasonsRead", true).putInt("tunedDeaths", 0)'));
  });
}
