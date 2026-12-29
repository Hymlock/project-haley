import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// The working indicator for a long job that runs in Dart: the same bar as the phone-side
/// engines use (HaleyProgress: a notification and the bar on Haley's screens). Off Android and
/// in tests it does nothing.
class HaleyWork {
  HaleyWork._();
  static const _channel = MethodChannel('haley/models');

  static Future<void> _call(String method, [Object? args]) async {
    try {
      await _channel.invokeMethod<void>(method, args);
    } on Object {
      // Not this phone, or no indicator now: the job goes on without it.
    }
  }

  /// Everything with a progress bar that is not already a step in the queue: model downloads,
  /// backups, translations. The queue card lists them (owner, Dec 8). Kept current by the working
  /// bar, which is on every screen.
  static final others = ValueNotifier<List<Map<String, Object?>>>(const []);

  static Future<void> readOthers() async {
    try {
      final r = await _channel.invokeListMethod<Object?>('others') ?? const [];
      final now = [for (final w in r) if (w is Map) w.cast<String, Object?>()];
      if (jsonEncode(now) != jsonEncode(others.value)) others.value = now;
    } on Object {
      // Nothing to list here.
    }
  }

  /// The others the queue card lists by themselves: a download, anything going 30 seconds or
  /// more, or several at once (owner: the card only for work over 30 seconds or several tasks).
  /// Shorter single jobs show on the working bar only.
  static List<Map<String, Object?>> forCard(List<Map<String, Object?>> others, {bool runShowing = false}) =>
      runShowing || others.length > 1
          ? others
          : [for (final w in others) if ('${w['key']}'.startsWith('download-') || w['key'] == 'warming' || ((w['seconds'] as num?) ?? 0) >= 30) w];

  static Future<void> stopOther(String key) async {
    await _call('stopOther', key);
    await readOthers();
  }

  /// [job] in the queue card and the working bar when it takes more than a moment.
  static Future<T> show<T>(String title, Future<T> Function() job) async {
    final key = 'dart-${++_last}-${DateTime.now().microsecondsSinceEpoch}';
    var up = false;
    final late = Timer(const Duration(seconds: 1), () {
      up = true;
      unawaited(_call('progressStart', {'key': key, 'title': title}));
    });
    try {
      return await job();
    } finally {
      late.cancel();
      if (up) unawaited(_call('progressClose', key));
    }
  }

  static int _last = 0;

  /// What the job in progress itself reports: title, text, done, total, seconds. Empty when
  /// nothing long is running (and off Android).
  static Future<Map<String, Object?>> current({String? jobId}) async {
    try {
      return ((await _channel.invokeMethod<Map<Object?, Object?>>(jobId == null ? 'progress' : 'jobProgress', jobId)) ?? const {}).cast<String, Object?>();
    } on PlatformException {
      return const {};
    } on MissingPluginException {
      return const {};
    }
  }

  /// Runs [job] under an indicator named [title]. The job calls `step(done, total)` as it goes
  /// (total 0 while it cannot say how far it is). The indicator closes however the job ends.
  static Future<T> run<T>(String title, Future<T> Function(void Function(int done, int total, [String text]) step) job) async {
    final key = 'dart-${++_last}-${DateTime.now().microsecondsSinceEpoch}';
    await _call('progressStart', {'key': key, 'title': title});
    try {
      return await job((done, total, [text = '']) => _call('progressSet', {'key': key, 'done': done, 'total': total, 'text': text}));
    } finally {
      await _call('progressClose', key);
    }
  }
}
