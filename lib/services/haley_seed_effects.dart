import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

import 'haley_media_studio_engine.dart';

/// Seed Audio supports effects without speech. OpenRouter delivers MP3 for
/// this model; use Haley's existing Studio FFmpeg engine for the catalog WAV.
final class HaleySeedEffects {
  static final endpoint = Uri.https('openrouter.ai', '/api/v1/audio/speech');
  static const model = 'bytedance-seed/seed-audio-1-5';
  static const _limit = 2 * 1024 * 1024;

  static Future<Uint8List?> fetchMp3(
    http.Client client, {
    required String key,
    required String prompt,
    required int seconds,
    required Future<bool> Function() stillAllowed,
  }) async {
    if (key.isEmpty ||
        prompt.trim().isEmpty ||
        prompt.length > 400 ||
        seconds < 2 ||
        seconds > 11 ||
        !await stillAllowed())
      return null;
    final req = http.Request('POST', endpoint)
      ..followRedirects = false
      ..headers.addAll({
        'Content-Type': 'application/json',
        'Authorization': 'Bearer $key',
      })
      ..body = jsonEncode({
        'model': model,
        'input':
            'Sound effect only, no speech, singing or music. 0-$seconds seconds: ${prompt.trim()}',
        'response_format': 'mp3',
        'provider': {
          'only': ['seed'],
          'allow_fallbacks': false,
        },
      });
    try {
      final bytes = await _receive(
        client,
        req,
      ).timeout(const Duration(seconds: 90));
      if (bytes == null || !await stillAllowed()) return null;
      return bytes;
    } on TimeoutException {
      client.close();
      return null;
    } on http.ClientException {
      return null;
    }
  }

  static Future<Uint8List?> _receive(
    http.Client client,
    http.Request req,
  ) async {
    final result = await client.send(req);
    final stream = StreamIterator(result.stream);
    try {
      if (result.statusCode != 200 ||
          (result.contentLength ?? 0) > _limit ||
          !{
            'audio/mpeg',
            'audio/mp3',
          }.contains(result.headers['content-type']?.split(';').first.trim())) {
        return null;
      }
      final body = BytesBuilder(copy: false);
      while (await stream.moveNext()) {
        if (body.length + stream.current.length > _limit) return null;
        body.add(stream.current);
      }
      return body.isEmpty ? null : body.takeBytes();
    } finally {
      await stream.cancel();
    }
  }

  static Future<Uint8List?> studioWave(Uint8List mp3, int seconds) =>
      AppStudioEngine.waveFromService(mp3, seconds);
}
