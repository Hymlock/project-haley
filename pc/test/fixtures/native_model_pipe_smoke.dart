import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:haley_pc/pipe_local_text_backend.dart';

Future<void> main(List<String> args) async {
  if (!Platform.isWindows || args.length != 2) {
    throw ArgumentError('Expected the Windows helper and verified model paths');
  }
  final exe = File(args[0]).absolute.path;
  final model = File(args[1]).absolute.path;
  final watch = Stopwatch()..start();
  PipeLocalTextBackend backend(String weights) => PipeLocalTextBackend(
    () async => OwnedTextProcess(
      await Process.start(exe, [weights], runInShell: false),
    ),
  );
  Future<void> missingModel() async {
    final missing = '$model.nonexistent-smoke';
    if (File(missing).existsSync()) throw StateError('bad fixture path');
    try {
      await backend(missing).start('Synthetic request').answer;
    } on FormatException {
      return;
    }
    throw StateError('Missing model incorrectly succeeded');
  }

  await missingModel();
  final valid = backend(model);
  final cancelled = valid.start('Synthetic cancel');
  cancelled.cancel();
  try {
    await cancelled.answer;
    throw StateError('Cancelled request incorrectly completed');
  } on FormatException {
    // Subsequent request uses a distinct, fresh child.
  }
  final dispatched = Completer<void>();
  late ObservedProcess observed;
  final activeBackend = PipeLocalTextBackend(() async {
    observed = ObservedProcess(
      await Process.start(exe, [model], runInShell: false),
      dispatched,
    );
    return observed;
  });
  final inFlight = activeBackend.start('List one hundred fictional names.');
  final cancelledAfterSend = inFlight.answer.then(
    (_) => false,
    onError: (Object e) => e is FormatException,
  );
  try {
    await dispatched.future.timeout(const Duration(seconds: 10));
  } finally {
    inFlight.cancel();
  }
  if (!await cancelledAfterSend.timeout(const Duration(seconds: 10)) ||
      await observed.exitCode == 0 ||
      !observed.stopped) {
    throw StateError('Dispatched cancel did not stop the actual child');
  }
  final answer = await valid
      .start('Compute 2 plus 2. Reply with only the numeral. Gracias.')
      .answer
      .timeout(const Duration(seconds: 90));
  if (answer.trim() != '4') {
    throw StateError('Unexpected synthetic answer, length ${answer.length}');
  }
  stdout.writeln(
    'PASS: model-backed private stdin/stdout, missing weights, '
    'and early/after-dispatch cancellation followed by fresh request (${watch.elapsedMilliseconds} ms).',
  );
}

final class ObservedProcess implements TextPipeProcess {
  ObservedProcess(Process child, this.dispatched)
    : inner = OwnedTextProcess(child);
  final OwnedTextProcess inner;
  final Completer<void> dispatched;
  bool stopped = false;
  @override
  Stream<List<int>> get stdout => inner.stdout;
  @override
  Stream<List<int>> get stderr => inner.stderr;
  @override
  Future<int> get exitCode => inner.exitCode;
  @override
  Future<void> sendAndClose(Uint8List body) async {
    await inner.sendAndClose(body);
    dispatched.complete();
  }

  @override
  void stop() {
    stopped = true;
    inner.stop();
  }
}
