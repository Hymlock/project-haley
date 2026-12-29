import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:haley_pc/pipe_local_text_backend.dart';

Future<void> main(List<String> args) async {
  if (!Platform.isWindows || args.length != 2) {
    throw ArgumentError('Expected the silent QA helper and local voice folder');
  }
  final exe = File(args.first).absolute;
  final model = Directory(args.last).absolute.path;
  if (!exe.path.endsWith('haley-local-voice-qa.exe')) {
    throw ArgumentError('Use only the silent QA helper');
  }
  Future<Process> launch(String voice) =>
      Process.start(exe.path, [voice], runInShell: false);
  final absent = '$model.missing-test';
  if (Directory(absent).existsSync()) {
    throw StateError('Missing fixture exists');
  }
  final missing = PipeLocalTextBackend(
    () async => OwnedTextProcess(await launch(absent)),
  );
  await expectStopped(missing.start('Synthetic missing voice.').answer);

  final rendering = Completer<void>();
  late _ObservedProcess observed;
  final active = PipeLocalTextBackend(() async {
    observed = _ObservedProcess(await launch(model), rendering);
    return observed;
  });
  final first = active.start(
    'This is the first silent playback test. '
    'This is the second sentence in the same test. '
    'There is still more material queued at the point of cancellation.',
  );
  final cancelled = expectStopped(first.answer);
  try {
    await rendering.future.timeout(const Duration(seconds: 20));
  } finally {
    first.cancel();
  }
  await cancelled;
  if (!observed.stopSent || await observed.exitCode == 0) {
    throw StateError('Active renderer did not stop');
  }

  final fresh = PipeLocalTextBackend(
    () async => OwnedTextProcess(await launch(model)),
  );
  final result = await fresh
      .start('Haley is ready offline.')
      .answer
      .timeout(const Duration(seconds: 20));
  if (result.trim() != 'played') {
    throw StateError('Fresh renderer did not drain');
  }
  stdout.writeln(
    'PASS: missing voice refused, active silent playback cancelled, fresh Amy reply drained.',
  );
}

Future<void> expectStopped(Future<String> request) async {
  try {
    await request.timeout(const Duration(seconds: 25));
  } on FormatException {
    return;
  }
  throw StateError('A stopped or unsupported request acknowledged playback');
}

final class _ObservedProcess implements TextPipeProcess {
  _ObservedProcess(Process child, this.rendering)
    : inner = OwnedTextProcess(child);
  final OwnedTextProcess inner;
  final Completer<void> rendering;
  bool stopSent = false;

  @override
  Stream<List<int>> get stderr => inner.stderr
      .transform(utf8.decoder)
      .transform(const LineSplitter())
      .map((line) {
        if (line == 'qa-rendering' && !rendering.isCompleted) {
          rendering.complete();
        }
        return const <int>[]; // Do not retain or forward native diagnostics.
      });

  @override
  Stream<List<int>> get stdout => inner.stdout;

  @override
  Future<int> get exitCode => inner.exitCode;

  @override
  Future<void> sendAndClose(Uint8List body) => inner.sendAndClose(body);

  @override
  void stop() {
    stopSent = true;
    inner.stop();
  }
}
