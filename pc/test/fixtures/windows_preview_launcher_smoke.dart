import 'dart:io';

import 'package:haley_pc/local_text_session.dart';
import 'package:haley_pc/windows_text_preview_launcher.dart';

Future<void> main(List<String> args) async {
  if (args.length != 2 || (args.first != 'valid' && args.first != 'denied')) {
    throw ArgumentError('Expected valid or denied, and a model path');
  }
  final backend = configureWindowsTextPreview([
    '--local-text-preview',
    args[1],
  ]);
  if (backend == null || configureWindowsTextPreview(const []) != null) {
    throw StateError('Preview gate did not match');
  }
  final runtime = WindowsLocalModelRuntime.forCurrentApp();
  if (runtime == null ||
      await runtime.verifyModel(args[1]) != (args.first == 'valid')) {
    throw StateError('Verification-only result did not match the fixture');
  }
  final session = LocalTextSession(backend);
  try {
    final reply = await session.ask(
      'What is 2 plus 2? Reply with only the numeral.',
    );
    final ok = args.first == 'valid'
        ? reply.status == LocalTextStatus.answered && reply.text == '4'
        : reply.status == LocalTextStatus.unavailable && reply.text == null;
    if (!ok) throw StateError('Unexpected result: ${reply.status.name}');
    stdout.writeln('PASS: ${args.first} (${reply.status.name})');
  } finally {
    session.close();
  }
}
