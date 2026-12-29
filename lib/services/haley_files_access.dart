import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:shizuku_api/shizuku_api.dart';
import 'haley_shell.dart';

class HaleyFilesAccess {
  static const port = MethodChannel('haley/files');

  /// Where the diagnostics line goes (the hearing log, in both engines); a test replaces it.
  @visibleForTesting
  static void Function(String line) diagSink = (line) => unawaited(const MethodChannel('haley/hearing')
      .invokeMethod<void>('note', line)
      .catchError((Object _) {}));
  static String? _lastDiag;

  /// Use Android's existing diagnostics port in both the app and the wake card.
  /// No separate QA-package file or unbounded fallback write.
  static void trace(String line) => diagSink(line);

  @visibleForTesting
  static void resetDiagForTest() => _lastDiag = null;

  /// "shizuku binder=ready|missing", written when it changes: whether the Shizuku binder
  /// reached this app (it arrives through ShizukuProvider, declared in the manifest).
  static void _diag(bool ready) {
    final line = 'shizuku binder=${ready ? 'ready' : 'missing'}';
    if (line == _lastDiag) return;
    _lastDiag = line;
    diagSink(line);
  }

  /// Read live on every call (Shizuku.pingBinder() and its permission), never remembered: the
  /// binder can arrive or go away at any time, and this is what the panel and the walkthrough show.
  static Future<({bool running, bool allowed, bool enabled})> status() async {
    final enabled = await HaleyShell.on();
    try {
      final api = ShizukuApi();
      final running = await api.pingBinder() == true;
      _diag(running);
      return (
        running: running,
        allowed: running && await api.checkPermission() == true,
        enabled: enabled,
      );
    } on Exception {
      _diag(false);
      return (running: false, allowed: false, enabled: enabled);
    }
  }

  /// The last thing the one-tap start said (shown under the Shizuku row).
  static String? lastStart;

  /// One tap (owner, Dec 8): when Shizuku is stopped, Haley's own shell starts it, offline
  /// too once the local port is open (until the next restart). Only if that cannot work does
  /// the Shizuku app open.
  static Future<bool> request() async {
    var s = await status();
    if (!s.running) {
      try {
        lastStart = await const MethodChannel('haley/adb').invokeMethod<String>('startShizuku');
      } on Exception {
        lastStart = null;
      }
      for (var i = 0; i < 12 && !s.running; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 500));
        s = await status();
      }
      if (!s.running) {
        await port.invokeMethod<void>('openShizuku');
        return false;
      }
    }
    return s.allowed || await ShizukuApi().requestPermission() == true;
  }

  static String describe(({bool running, bool allowed, bool enabled}) s) =>
      !s.running
      ? 'Shizuku is stopped. Tap to start it with one tap, offline too. After a phone restart it needs Wi-Fi or USB once (Wireless debugging on), then works offline until the next restart.${lastStart == null ? '' : ' Last try: $lastStart'}'
      : !s.allowed
      ? 'Shizuku is running. Haley needs your Shizuku permission for restricted shared folders.'
      : !s.enabled
      ? 'Shizuku is authorized. Turn on the shell route in Skills to use restricted shared folders.'
      : 'Shizuku is running and authorized for restricted shared folders.';
}
