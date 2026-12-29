import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'haley_media_control.dart';
import 'voice_service.dart';

enum AcousticRequest {
  room, song;

  /// Only commands or direct questions; no microphone action from quotes,
  /// documentation, or ordinary references to a radar or to music.
  static AcousticRequest? fromWords(String said) {
    final t = said.trim().toLowerCase().replaceFirst(RegExp(r'[.?!]+$'), '');
    final words = t.replaceFirst(RegExp(
      r'^(?:(?:hey )?(?:haley|jarvis)[, ]+)?(?:(?:can|could|would) you )?(?:please )?',
    ), '').replaceFirst(RegExp(r' please$'), '');
    if (RegExp(r'^(?:what song is playing|identify this song|name this song|what music is this)(?: right now)?$').hasMatch(words)) {
      return song;
    }
    if (RegExp(r'^(?:scan ambient sound|(?:(?:open|start|use|run) )?(?:the )?sound radar|listen to the room|what do you hear)(?: right now)?$').hasMatch(words)) {
      return room;
    }
    return null;
  }

  /// The room: the same sound meter as "how loud is it in here" (1.5 seconds of loudness, nothing
  /// kept), on her screen and on the card. A level never names what made the sound. Phone media
  /// titles come from the existing media route.
  Future<String> report({
    double? Function()? recentLevel,
    Future<String?> Function()? phonePlayer,
    Future<String?> Function()? meter,
  }) async {
    if (this == song) {
      final player = await (phonePlayer ??
          () => HaleyMediaControl().run(const MediaAsk('now')))();
      return "I can't identify music from room audio. "
          "${player ?? 'I could not read the phone player.'}";
    }
    if (await (meter ?? _meter)() case final said? when said.trim().isNotEmpty) {
      return '${said.trim()} I cannot tell what made it from the level alone.';
    }
    return SoundRadarService.describeLevel(
      (recentLevel ?? () => VoiceService.instance.recentSoundLevel)(),
    );
  }
}

Future<String?> _meter() async {
  try {
    return await const MethodChannel('com.local.haley/device_facts').invokeMethod<String>('answer', 'how loud is it in here');
  } on Object {
    return null;
  }
}

/// Giving J.A.R.V.I.S. ears for the physical world:
/// - Real-time environmental sound radar (decibels, acoustic anomalies, knocks, sirens)
/// - Ambient music & song recognition.
class SoundRadarService {
  SoundRadarService._();
  static final SoundRadarService instance = SoundRadarService._();

  final http.Client _client = http.Client();

  /// Identifies music currently playing in the room or queries song lyrics/tracks.
  Future<String> identifyMusic([String? sampleOrHint]) async {
    try {
      final hint = sampleOrHint?.trim() ?? '';
      if (hint.isNotEmpty) {
        final queryUrl = Uri.parse(
          'https://itunes.apple.com/search?term=${Uri.encodeComponent(hint)}&entity=song&limit=1',
        );
        final res = await _client.get(queryUrl).timeout(const Duration(seconds: 5));
        if (res.statusCode == 200) {
          final data = jsonDecode(res.body);
          final results = data['results'] as List?;
          if (results != null && results.isNotEmpty) {
            final track = results.first as Map;
            final trackName = track['trackName'] ?? 'Unknown Track';
            final artistName = track['artistName'] ?? 'Unknown Artist';
            final collection = track['collectionName'] ?? '';
            final extra = collection.isNotEmpty ? ' from the album "$collection"' : '';
            return 'A catalog search found "$trackName" by $artistName$extra.';
          }
        }
      }

      return AcousticRequest.song.report();
    } catch (_) {
      return 'Unable to resolve acoustic music fingerprint at this moment.';
    }
  }

  /// Android gives the recognizer an uncalibrated microphone level, not a
  /// room sound measurement or classification of what made the sound.
  static String describeLevel(double? level) {
    if (level == null || !level.isFinite) {
      return "I don't have a recent microphone level to report.";
    }
    final what = level > 40 ? 'high' : level > 18 ? 'moderate' : 'low';
    return 'The most recent microphone signal was $what. I cannot tell what made it from the level alone.';
  }

  Future<String> scanAmbientEnvironment() => AcousticRequest.room.report();
}

