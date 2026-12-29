import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:haley_pc/windows_voice_receipt.dart';

/// Version 1 covers only the typed, unsigned development preview. This is
/// deliberately insufficient to approve an installer or any signed release.
const previewBundlePaths = {
  'data/app.so',
  'data/flutter_assets/assetmanifest.bin',
  'data/flutter_assets/fontmanifest.json',
  'data/flutter_assets/fonts/materialicons-regular.otf',
  'data/flutter_assets/nativeassetsmanifest.json',
  'data/flutter_assets/notices.z',
  'data/flutter_assets/packages/cupertino_icons/assets/cupertinoicons.ttf',
  'data/flutter_assets/shaders/ink_sparkle.frag',
  'data/flutter_assets/shaders/stretch_effect.frag',
  'data/icudtl.dat',
  'flutter_windows.dll',
  'haley.exe',
  'runtime/haley-local-text.exe',
};

/// Planned exact inventory for the unsigned voice preview. Both workers have
/// isolated runtime folders; voice and recognition models remain external.
/// A future built bundle must be compared against this list, not assumed exact.
const voicePreviewBundlePaths = {
  ...previewBundlePaths,
  'record_windows_plugin.dll',
  'runtime/speech/haley-local-voice.exe',
  'runtime/speech/onnxruntime.dll',
  'runtime/speech/sherpa-onnx-c-api.dll',
  'runtime/recognizer/haley-local-recognizer.exe',
  'runtime/recognizer/onnxruntime.dll',
  'runtime/recognizer/sherpa-onnx-c-api.dll',
};

Map<String, VoiceFileReceipt>? parsePreviewBundle(String manifest) {
  if (manifest.length > 32768) return null;
  try {
    final value = jsonDecode(manifest);
    if (value is! Map<String, dynamic> ||
        value['modelWeightsBundled'] != false ||
        value['cleanMachineRuntimeTested'] != false ||
        value['signatureVerified'] != false ||
        value['installableRelease'] != false ||
        value['files'] is! List) {
      return null;
    }
    final paths = switch (value['schema']) {
      'haley-windows-preview-bundle-v1' => previewBundlePaths,
      'haley-windows-voice-preview-bundle-v1' => voicePreviewBundlePaths,
      _ => null,
    };
    if (paths == null) return null;
    final rows = value['files'] as List;
    if (rows.length != paths.length) return null;
    final files = <String, VoiceFileReceipt>{};
    final sha256Hex = RegExp(r'^[0-9a-fA-F]{64}$');
    for (final row in rows) {
      if (row is! Map<String, dynamic>) return null;
      final path = row['path'];
      final bytes = row['bytes'];
      final sha = row['sha256'];
      if (path is! String ||
          bytes is! int ||
          bytes < 1 ||
          sha is! String ||
          !sha256Hex.hasMatch(sha)) {
        return null;
      }
      final key = path.toLowerCase();
      if (!paths.contains(key) || files.containsKey(key)) {
        return null;
      }
      files[key] = (size: bytes, digest: sha.toLowerCase());
    }
    return Map.unmodifiable(files);
  } on FormatException {
    return null;
  }
}

/// The expected digest must come from the reviewed handoff, not from the
/// staged bundle whose contents we are about to check.
Map<String, VoiceFileReceipt>? parsePinnedPreviewBundle(
  List<int> bytes,
  String expectedSha256,
) {
  if (bytes.isEmpty ||
      bytes.length > 32768 ||
      !RegExp(r'^[a-fA-F0-9]{64}$').hasMatch(expectedSha256) ||
      sha256.convert(bytes).toString() != expectedSha256.toLowerCase()) {
    return null;
  }
  try {
    return parsePreviewBundle(utf8.decode(bytes));
  } on FormatException {
    return null;
  }
}

Future<void> main(List<String> arguments) async {
  if (arguments.length != 3) {
    stderr.writeln(
      'Usage: dart run tool/check_windows_preview_bundle.dart <bundle directory> <preview receipt> <independently reviewed SHA-256>',
    );
    exitCode = 2;
    return;
  }
  try {
    final receipt = await File(arguments[1]).open();
    late final List<int> bytes;
    try {
      // Read at most one byte past the maximum to detect oversized input.
      bytes = await receipt.read(32769);
    } finally {
      await receipt.close();
    }
    final files = parsePinnedPreviewBundle(bytes, arguments[2]);
    if (files == null ||
        !await verifyWindowsVoiceTree(Directory(arguments[0]), files)) {
      throw const FormatException();
    }
    stdout.writeln(
      'Pinned preview payload matched its receipt. No installer, signature, or clean-machine approval.',
    );
  } on Object {
    stderr.writeln('Windows preview verification failed.');
    exitCode = 1;
  }
}
