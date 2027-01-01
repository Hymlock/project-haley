import 'dart:io';
import 'package:flutter_test/flutter_test.dart';

// The phone's memory guard (ZTE DefendManagerService) judges the model process by the size Android
// last recorded for it. After a rest Haley has Android record it again, so a stale answer-time
// figure never closes a resting model (RedMagic, Dec 31 8:17 PM).
void main() {
  final host = File('android/app/src/main/java/com/local/haley/agent/HaleyModelHost.java').readAsStringSync();
  final chat = File('android/app/src/main/java/com/local/haley/agent/LocalChat.java').readAsStringSync();

  test('the rest tells the caller, and the caller has the size recorded', () {
    final rested = chat.substring(chat.indexOf('private static void rested()'));
    final end = rested.indexOf('\n    }\n');
    final body = rested.substring(0, end);
    expect(body.indexOf('HaleyModelHost.rested()'), greaterThan(body.indexOf('pagesRested = true')),
        reason: 'only after the pages really were let go');
    expect(host, contains('static void rested() { send(lastCaller, RESTED'));
    expect(host, contains('if (reply != null) lastCaller = reply;'));
    expect(host, contains('if (m.what == RESTED) { restedSizeRecorded(); return true; }'));
  });

  test('the record binding never starts or lifts the model process for long', () {
    final at = host.indexOf('private static void recordOnce()');
    final body = host.substring(at, host.indexOf('/** Runs one call in the model process', at));
    expect(body, contains('bindService(new Intent(app, HaleyModelHost.class), RECORD, 0)'),
        reason: 'flags 0: no BIND_AUTO_CREATE, a closed model process stays closed');
    expect(body, contains('unbindService(RECORD)'));
    expect(body, contains('if (app == null || recording || host == null) return;'));
    expect(body, contains('if (!calls.isEmpty()) return;'), reason: 'never lifts the process during an answer');
    expect(host, contains('static final long RECORD_MS = 5_000;'));
  });

  test('the record waits until the size is due (measured: recorded again about a minute on), every two minutes past the guard\'s second look', () {
    expect(host, contains('static final long[] RECORD_AFTER_MS = {90_000, 210_000, 330_000, 450_000, 570_000, 690_000};'));
    expect(host, contains('h.removeCallbacksAndMessages(RECORD_TOKEN); // a later rest starts its own count'));
    final call = host.substring(host.indexOf('private static Bundle callHeld('));
    expect(call.indexOf('recordNotNeeded();'), lessThan(call.indexOf('Messenger to = connect(c);')));
  });
}
