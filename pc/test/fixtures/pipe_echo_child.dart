// Development-only child. It never starts the real model.
import 'dart:convert';
import 'dart:io';

Future<void> main() async {
  if (Platform.executableArguments.any((a) => a.contains('synthetic'))) {
    exitCode = 9;
    return;
  }
  final input = <int>[];
  await for (final chunk in stdin) {
    if (input.length + chunk.length > 4096) {
      exitCode = 2;
      return;
    }
    input.addAll(chunk);
  }
  final prompt = utf8.decode(input);
  if (prompt != 'synthetic café') {
    exitCode = 3;
    return;
  }
  stderr.write('synthetic diagnostics must not become the answer');
  stdout.add(utf8.encode('réponse'));
}
