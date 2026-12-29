// The windowless engine (the panel) finds the job queue's folder as Haley's screen does: from the
// native side that holds the queue's locks, registered on both engines before Dart starts, with
// no plugin in between ("open Houseplant care.pdf" from the panel: "The shared job queue is
// unavailable"). Why it is unavailable is logged as a step and an error kind, never its text.
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('Android asks queue_locks for the folder its locks live in', () {
    final dart = File('lib/services/haley_job_queue.dart').readAsStringSync();
    final open = dart.substring(dart.indexOf('_openShared() async'), dart.indexOf('static String? lastOpenError'));
    expect(open, contains("_locks.invokeMethod<String>('directory')"));
    expect(open.indexOf("'directory'"), lessThan(open.indexOf('getApplicationSupportDirectory')));
    expect(open, isNot(contains(r'$e')), reason: 'no raw error text in the log');
    final java = File('android/app/src/main/java/com/local/haley/agent/HaleyQueueLocks.java').readAsStringSync();
    expect(java, contains('"directory".equals(call.method)'));
    expect(java, contains('new File(context.getApplicationContext().getFilesDir(), "haley-jobs")'));
    expect(File('android/app/src/main/kotlin/com/privateagent/private_agent/HaleyHeadlessChannels.kt').readAsStringSync(),
        contains('HaleyQueueLocks.register(app, messenger)'));
  });
}
