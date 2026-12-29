// Run with the actual Windows Dart SDK, not flutter_tester.exe.
import 'dart:io';

import 'package:haley_pc/local_text_session.dart';
import 'package:haley_pc/pipe_local_text_backend.dart';

Future<void> main() async {
  final fixture = Platform.script.resolve('pipe_echo_child.dart');
  final session = LocalTextSession(
    PipeLocalTextBackend(
      () async => OwnedTextProcess(
        await Process.start(Platform.resolvedExecutable, [
          fixture.toFilePath(),
        ], runInShell: false),
      ),
    ),
    deadline: const Duration(seconds: 15),
  );
  try {
    final answer = await session.ask('synthetic café');
    if (answer.status != LocalTextStatus.answered || answer.text != 'réponse') {
      throw StateError('Windows private-pipe fixture failed');
    }
    stdout.writeln(
      'Windows private pipe: UTF-8 stdin, stdout and clean exit verified.',
    );
  } finally {
    session.close();
  }
}
