import 'dart:io';
import 'package:flutter_test/flutter_test.dart';

// After Haley's own process restarts, "not connected" to the model process is not "freed": it may
// still hold the chat model. A big model loads only once it answered or is not running at all.
void main() {
  final host = File('android/app/src/main/java/com/local/haley/agent/HaleyModelHost.java').readAsStringSync();
  test('not connected is not freed', () {
    final free = host.substring(host.indexOf('static boolean freeAndWait(Context c)'));
    final body = free.substring(0, free.indexOf('finally { calls.remove(token); }'));
    expect(body, isNot(contains('if (to == null) return true;')));
    expect(body, contains('if (!modelProcessRunning(c)) return true;'));
    expect(body, contains('to = connect(c);'));
    expect(body, contains('catch (IOException unreachable) { return false; }'));
    expect(host, contains('c.getPackageName() + ":model"'));
  });
}
