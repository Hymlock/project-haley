import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';

import 'windows_ordinary_path.dart';

typedef VoiceFileReceipt = ({int size, String digest});

/// A release manifest describes two separate trees. Only a digest supplied
/// by the reviewed build (never by either candidate tree) can authorize it.
final class WindowsVoiceBundleReceipt {
  WindowsVoiceBundleReceipt._(this.runtime, this.voice);

  final Map<String, VoiceFileReceipt> runtime;
  final Map<String, VoiceFileReceipt> voice;

  static WindowsVoiceBundleReceipt? parsePinned(
    List<int> bytes, {
    required String expectedSha256,
  }) {
    final digestPattern = RegExp(r'^[a-f0-9]{64}$');
    if (bytes.isEmpty ||
        bytes.length > 256 * 1024 ||
        !digestPattern.hasMatch(expectedSha256) ||
        sha256.convert(bytes).toString() != expectedSha256) {
      return null;
    }
    Map<String, VoiceFileReceipt>? readRows(Object? value) {
      if (value is! List || value.isEmpty || value.length > 1024) return null;
      final files = <String, VoiceFileReceipt>{};
      for (final row in value) {
        if (row is! Map<String, dynamic> || row.length != 3) return null;
        final path = row['path'];
        final size = row['size'];
        final digest = row['sha256'];
        if (path is! String ||
            path.isEmpty ||
            path.length > 240 ||
            size is! int ||
            size < 0 ||
            size > 200 * 1024 * 1024 ||
            digest is! String ||
            !digestPattern.hasMatch(digest)) {
          return null;
        }
        final key = path.toLowerCase();
        if (files.containsKey(key)) return null;
        files[key] = (size: size, digest: digest);
      }
      return Map.unmodifiable(files);
    }

    try {
      final value = jsonDecode(utf8.decode(bytes));
      if (value is! Map<String, dynamic> ||
          value.length != 3 ||
          value['schema'] != 'haley-windows-voice-v1') {
        return null;
      }
      final runtime = readRows(value['runtime']);
      final voice = readRows(value['voice']);
      if (runtime == null || voice == null) return null;
      // The worker still enforces executable names and safe relative paths,
      // then hashes every file before it starts an exact verified runtime.
      return WindowsVoiceBundleReceipt._(runtime, voice);
    } on FormatException {
      return null;
    }
  }
}

/// Verify one dedicated tree against a receipt supplied by a trusted caller.
/// Files are checked without following links. Do not obtain the expected
/// receipt from inside the candidate directory or use this as a sandbox.
Future<bool> verifyWindowsVoiceTree(
  Directory root,
  Map<String, VoiceFileReceipt> expected, {
  bool Function()? isCancelled,
}) async {
  bool cancelled() => isCancelled?.call() ?? false;
  if (cancelled()) return false;
  const maxBytes = 200 * 1024 * 1024;
  if (expected.isEmpty || expected.length > 1024) return false;
  final normalized = <String, VoiceFileReceipt>{};
  final allowedDirectories = <String>{''};
  var bytes = 0;
  final validPart = RegExp(r'^[a-zA-Z0-9_!. -]+$');
  final validDigest = RegExp(r'^[a-f0-9]{64}$');
  for (final entry in expected.entries) {
    final parts = entry.key.split('/');
    if (parts.length > 12 ||
        parts.any(
          (part) =>
              !validPart.hasMatch(part) ||
              (!isOrdinaryWindowsComponent(part) || part.trim() != part),
        ) ||
        entry.value.size < 0 ||
        !validDigest.hasMatch(entry.value.digest)) {
      return false;
    }
    var parent = '';
    for (final part in parts.take(parts.length - 1)) {
      parent = parent.isEmpty ? part : '$parent/$part';
      allowedDirectories.add(parent.toLowerCase());
    }
    final key = entry.key.toLowerCase();
    if (normalized.containsKey(key)) return false;
    normalized[key] = entry.value;
    bytes += entry.value.size;
    if (bytes > maxBytes) return false;
  }
  if (normalized.keys.any(allowedDirectories.contains)) return false;
  try {
    final absolute = root.absolute;
    if (await FileSystemEntity.type(absolute.path, followLinks: false) !=
        FileSystemEntityType.directory) {
      return false;
    }
    bool samePath(String a, String b) => Platform.isWindows
        ? a
                  .replaceAll('/', r'\')
                  .replaceFirst(RegExp(r'\\+$'), '')
                  .toLowerCase() ==
              b
                  .replaceAll('/', r'\')
                  .replaceFirst(RegExp(r'\\+$'), '')
                  .toLowerCase()
        : a == b;

    if (!samePath(await absolute.resolveSymbolicLinks(), absolute.path)) {
      return false;
    }
    final entries = <(Directory, String)>[(absolute, '')];
    final checked = <String>{};
    final visited = <String>{''};
    while (entries.isNotEmpty) {
      final (directory, relative) = entries.removeLast();
      await for (final item in directory.list(followLinks: false)) {
        if (cancelled()) return false;
        final name = item.uri.pathSegments
            .where((part) => part.isNotEmpty)
            .last;
        if (!validPart.hasMatch(name) ||
            (!isOrdinaryWindowsComponent(name) || name.trim() != name)) {
          return false;
        }
        final key = (relative.isEmpty ? name : '$relative/$name').toLowerCase();
        if (item is Link ||
            !samePath(await item.resolveSymbolicLinks(), item.absolute.path)) {
          return false;
        }
        if (item is Directory) {
          if (!allowedDirectories.contains(key) || !visited.add(key)) {
            return false;
          }
          entries.add((item, key));
        } else if (item is File) {
          final file = normalized[key];
          if (file == null ||
              !checked.add(key) ||
              await item.length() != file.size) {
            return false;
          }
          final digest = await sha256
              .bind(item.openRead(0, file.size).takeWhile((_) => !cancelled()))
              .first;
          if (cancelled() ||
              digest.toString() != file.digest ||
              await item.length() != file.size) {
            return false;
          }
        } else {
          return false;
        }
      }
    }
    return !cancelled() && checked.length == normalized.length;
  } on Object {
    return false;
  }
}
