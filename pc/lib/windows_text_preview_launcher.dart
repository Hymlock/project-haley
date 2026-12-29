import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import 'local_text_session.dart';
import 'pipe_local_text_backend.dart';
import 'windows_ordinary_path.dart';

const _helperReceipt =
    '22cd9ee94bff2edc76ef01ec3c8aa33f20fa54393d857f8d3fba055539805620';
const _previewArg = '--local-text-preview';

/// The app never searches PATH or accepts an executable from a picker.
class WindowsLocalModelRuntime {
  WindowsLocalModelRuntime._(this._root, this._systemRoot);
  final Directory _root;
  final String _systemRoot;

  static WindowsLocalModelRuntime? forCurrentApp() {
    if (!Platform.isWindows) return null;
    final systemRoot = Platform.environment['SystemRoot'];
    if (systemRoot == null || systemRoot.isEmpty) return null;
    return WindowsLocalModelRuntime._(
      File(Platform.resolvedExecutable).parent,
      systemRoot,
    );
  }

  /// No inference, text, download or authorization change. Call only in
  /// response to model setup; verification is not a chat request.
  Future<bool> verifyModel(String path) async {
    try {
      final (helper, model) = await _checkInputs(path);
      final child = await _start(helper, ['--verify-model', model]);
      return await settleWindowsModelVerifier(OwnedTextProcess(child));
    } on Object {
      return false;
    }
  }

  /// Recheck both artifact locations before every start; the native runner
  /// independently verifies the selected bytes before loading the model.
  LocalTextBackend backendFor(String path) => checkedWindowsChatBackend(
    verify: () => _checkInputs(path),
    launch: (helper, model) async =>
        OwnedTextProcess(await _start(helper, [model])),
  );

  Future<(String, String)> _checkInputs(String path) async {
    if (!isWindowsPreviewModelPath(path)) {
      throw const FormatException('local model is unavailable');
    }
    final canonicalRoot = await _root.resolveSymbolicLinks();
    final expected = '$canonicalRoot\\runtime\\haley-local-text.exe';
    final helper = File('${_root.path}\\runtime\\haley-local-text.exe');
    final candidate = await helper.resolveSymbolicLinks();
    if (candidate.toLowerCase() != expected.toLowerCase() ||
        (await helper.length()) > 100 * 1024 * 1024 ||
        (await sha256.bind(helper.openRead()).first).toString() !=
            _helperReceipt) {
      throw const FormatException('local helper did not match this preview');
    }
    final model = await File(path).resolveSymbolicLinks();
    if (!isWindowsPreviewModelPath(model) ||
        model.toLowerCase() != path.toLowerCase() ||
        await FileSystemEntity.type(model, followLinks: false) !=
            FileSystemEntityType.file) {
      throw const FormatException('local model is unavailable');
    }
    return (candidate, model);
  }

  Future<Process> _start(String helper, List<String> args) => Process.start(
    helper,
    args,
    workingDirectory: _root.path,
    runInShell: false,
    includeParentEnvironment: false,
    environment: {'SystemRoot': _systemRoot},
  );
}

/// Keep preview validation separate from the exact launch. A cancelled
/// request may finish checking inputs, but it cannot start the helper.
LocalTextBackend checkedWindowsChatBackend({
  required Future<(String, String)> Function() verify,
  required Future<TextPipeProcess> Function(String helper, String model) launch,
}) => PipeLocalTextBackend.afterVerification((_) async {
  final (helper, model) = await verify();
  return () => launch(helper, model);
});

/// A timed-out verifier cannot leave its model reader running while the setup
/// screen enables a second verification or a chat request.
Future<bool> settleWindowsModelVerifier(
  TextPipeProcess child, {
  Duration timeout = const Duration(seconds: 15),
}) async {
  final exit = child.exitCode;
  var emittedOutput = false;
  Future<void> drain(Stream<List<int>> stream) => stream.forEach((chunk) {
    if (chunk.isNotEmpty) emittedOutput = true;
  });

  try {
    final results = await Future.wait<Object?>([
      exit,
      drain(child.stdout),
      drain(child.stderr),
      child.sendAndClose(Uint8List(0)),
    ], eagerError: true).timeout(timeout);
    return results.first == 0 && !emittedOutput;
  } on Object {
    try {
      child.stop();
    } on Object {
      // A stop request is not proof that the exact process has exited.
    }
    await exit;
    return false;
  }
}

/// Explicit development opt-in stays unchanged until the shell has a picker.
LocalTextBackend? configureWindowsTextPreview(List<String> args) {
  if (!const bool.fromEnvironment('HALEY_WINDOWS_LOCAL_PREVIEW') ||
      args.length != 2 ||
      args[0] != _previewArg ||
      !isWindowsPreviewModelPath(args[1])) {
    return null;
  }
  return WindowsLocalModelRuntime.forCurrentApp()?.backendFor(args[1]);
}

/// Deliberately narrow for a developer-only local fixture, not a file picker.
bool isWindowsPreviewModelPath(String value) {
  if (value.length > 240 ||
      !RegExp(
        r'^[A-Za-z]:\\[^:\x00-\x1f<>"/|?*]+\.gguf$',
        caseSensitive: false,
      ).hasMatch(value)) {
    return false;
  }
  return value.substring(3).split('\\').every(isOrdinaryWindowsComponent);
}
