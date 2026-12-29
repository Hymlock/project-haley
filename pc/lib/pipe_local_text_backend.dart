import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'local_text_session.dart';

/// One local helper, one request. Prompt and answer are UTF-8 over the child's
/// private stdin/stdout; EOF frames each stream. The helper independently
/// enforces the request cap. No prompt is passed to the launcher.
final class PipeLocalTextBackend implements LocalTextBackend {
  PipeLocalTextBackend(ProcessLaunch launch) : _prepare = ((_) async => launch);

  /// Keep potentially expensive checks separate from process creation so
  /// cancellation during verification cannot start a child afterwards.
  PipeLocalTextBackend.afterVerification(this._prepare);

  final ProcessPreparation _prepare;

  @override
  LocalTextJob start(String prompt) {
    if (prompt.length > LocalTextSession.maxPromptBytes) {
      throw const FormatException('request too large');
    }
    final bytes = Uint8List.fromList(utf8.encode(prompt));
    if (bytes.isEmpty ||
        bytes.length > LocalTextSession.maxPromptBytes ||
        bytes.contains(0)) {
      throw const FormatException('invalid request');
    }
    return _PipeJob(_prepare, bytes);
  }

  /// Binary alternative for the Windows offline recognizer only. A private
  /// copy survives asynchronous checks without reading mutable caller bytes.
  LocalTextJob startPcm16(Uint8List pcm) {
    const minBytes = 3200;
    const maxBytes = 384000;
    if (pcm.length < minBytes || pcm.length > maxBytes || pcm.length.isOdd) {
      throw const FormatException('invalid offline speech audio');
    }
    return _PipeJob(_prepare, Uint8List.fromList(pcm));
  }
}

/// Testable subset of an owned child process. A native adapter must launch
/// a verified absolute executable, with fixed arguments and no shell.
typedef ProcessLaunch = Future<TextPipeProcess> Function();
typedef ProcessPreparation =
    Future<ProcessLaunch> Function(bool Function() isCancelled);

abstract interface class TextPipeProcess {
  Stream<List<int>> get stdout;
  Stream<List<int>> get stderr;
  Future<int> get exitCode;
  Future<void> sendAndClose(Uint8List body);
  void stop();
}

final class OwnedTextProcess implements TextPipeProcess {
  OwnedTextProcess(this._child);
  final Process _child;

  @override
  Stream<List<int>> get stdout => _child.stdout;
  @override
  Stream<List<int>> get stderr => _child.stderr;
  @override
  Future<int> get exitCode => _child.exitCode;
  @override
  Future<void> sendAndClose(Uint8List body) async {
    // Attach to IOSink.done before writing; a child that exits early may
    // report a broken pipe on both done and close.
    final done = _child.stdin.done;
    final settled = done.then<void>((_) {}, onError: (Object _) {});
    try {
      _child.stdin.add(body);
      await _child.stdin.close();
      await done;
    } finally {
      await settled;
    }
  }

  @override
  void stop() {
    _child.kill();
  }
}

final class _PipeJob implements LocalTextJob {
  _PipeJob(ProcessPreparation prepare, Uint8List body) {
    answer = _run(prepare, body);
  }

  @override
  late final Future<String> answer;
  TextPipeProcess? _child;
  bool _cancelled = false;
  bool _stopSent = false;

  @override
  void cancel() {
    _cancelled = true;
    _stop();
  }

  void _stop() {
    final child = _child;
    if (child == null || _stopSent) return;
    _stopSent = true;
    try {
      child.stop();
    } on Object {
      // Do not claim prior cancellation released the child. _run still
      // waits for the exact child to exit, leaving the session slot occupied.
    }
  }

  Future<String> _run(ProcessPreparation prepare, Uint8List body) async {
    try {
      final launch = await prepare(() => _cancelled);
      if (_cancelled) throw const FormatException('local request cancelled');
      final child = await launch();
      _child = child;
      final output = BytesBuilder(copy: false);
      var overflow = false;
      if (_cancelled) _stop();
      var status = -1;
      bool failed = false;
      Future<void> watch(Future<dynamic> future) async {
        try {
          await future;
        } on Object {
          failed = true;
          _stop();
        }
      }

      await Future.wait([
        watch(child.exitCode.then((code) => status = code)),
        watch(
          child.stdout.forEach((chunk) {
            if (_cancelled || overflow) return;
            if (chunk.length > LocalTextSession.maxReplyBytes - output.length) {
              overflow = true;
              _stop();
              return;
            }
            output.add(chunk);
          }),
        ),
        watch(child.stderr.drain<void>()),
        if (!_cancelled) watch(child.sendAndClose(body)),
      ]);
      if (_cancelled || failed || overflow || status != 0) {
        throw const FormatException('local helper did not complete');
      }
      return utf8.decode(output.takeBytes());
    } on Object {
      throw const FormatException('local text unavailable');
    } finally {
      body.fillRange(0, body.length, 0);
      _child = null;
    }
  }
}
