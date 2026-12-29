import 'dart:convert';
import 'dart:io';

import 'package:haley_pc/windows_voice_receipt.dart';

Future<void> main(List<String> args) async {
  if (args.length != 3) {
    throw ArgumentError('Expected receipt, staged runtime and external voice');
  }
  final input =
      jsonDecode(await File(args[0]).readAsString()) as Map<String, dynamic>;
  if (input['format'] != 1) throw const FormatException('Unexpected format');
  for (final (key, location) in [('runtime', args[1]), ('voice', args[2])]) {
    final rows = input[key] as Map<String, dynamic>;
    final pins = <String, VoiceFileReceipt>{
      for (final entry in rows.entries)
        entry.key: (
          size: entry.value['size'] as int,
          digest: entry.value['sha256'] as String,
        ),
    };
    if (!await verifyWindowsVoiceTree(Directory(location), pins)) {
      throw StateError('$key did not match its receipt');
    }
    stdout.writeln('PASS: $key matched all ${pins.length} recorded files.');
  }
}
