import 'dart:convert';
import 'dart:io';

/// Guard the sealed voice preview against native plugin inventory drift before
/// a coordinated build. This is not a receipt for package contents or a proof
/// of offline compilation: the lockfile, native inputs, and final bundle still
/// need their own verification.
const maxPluginManifestBytes = 256 * 1024;

bool isVoicePreviewPluginInventory(List<int> bytes) {
  if (bytes.isEmpty || bytes.length > maxPluginManifestBytes) return false;
  try {
    final value = jsonDecode(utf8.decode(bytes));
    if (value is! Map<String, dynamic>) return false;
    final platforms = value['plugins'];
    if (platforms is! Map<String, dynamic>) return false;
    final windows = platforms['windows'];
    if (windows is! List || windows.length != 1) return false;
    final row = windows.single;
    return row is Map<String, dynamic> &&
        row['name'] == 'record_windows' &&
        row['native_build'] == true &&
        row['dev_dependency'] == false &&
        row['dependencies'] is List &&
        (row['dependencies'] as List).isEmpty;
  } on FormatException {
    return false;
  }
}

Future<void> main(List<String> arguments) async {
  if (arguments.length != 1) {
    stderr.writeln(
      'Usage: dart run tool/check_windows_voice_preview_plugins.dart '
      '<generated Flutter plugin manifest>',
    );
    exitCode = 2;
    return;
  }
  try {
    final file = await File(arguments.single).open();
    late final List<int> bytes;
    try {
      bytes = await file.read(maxPluginManifestBytes + 1);
    } finally {
      await file.close();
    }
    if (isVoicePreviewPluginInventory(bytes)) {
      stdout.writeln(
        'Windows voice-preview inventory matches: record_windows.',
      );
      return;
    }
  } on FileSystemException {
    // Keep local build paths out of the output.
  }
  stderr.writeln('Windows voice-preview plugin inventory did not match.');
  exitCode = 1;
}
