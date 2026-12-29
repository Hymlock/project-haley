import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

/// The existing Gemini connection can make songs via Interactions. The
/// caller owns the model pick, permission and billing confirmation; this
/// transport only handles a single approved request. No redirects or retries.
final class HaleyLyria {
  static final endpoint = Uri.https(
    'generativelanguage.googleapis.com',
    '/v1beta/interactions',
  );
  static const model = 'lyria-3.5';
  // 4 minutes of 48 kHz stereo PCM16 plus space for the WAV header, then
  // base64 expansion and small JSON fields. Bound the response as it arrives.
  static const maxWaveBytes = 48 * 1024 * 1024;
  static const maxResponseBytes = (maxWaveBytes ~/ 3 + 1) * 4 + 65536;

  static Future<Uint8List?> make(
    http.Client client, {
    required String key,
    required String caption,
    required String lyrics,
    required int seconds,
    required Future<bool> Function() stillAllowed,
    Duration timeout = const Duration(minutes: 4),
  }) async {
    if (key.isEmpty ||
        caption.trim().isEmpty ||
        caption.length > 400 ||
        lyrics.length > 4000 ||
        seconds < 10 ||
        seconds > 240) {
      return null;
    }
    if (!await stillAllowed()) return null;

    final request = http.Request('POST', endpoint)
      ..followRedirects = false
      ..headers.addAll({
        'Content-Type': 'application/json',
        'Api-Revision': '2026-05-20',
        'x-goog-api-key': key,
      })
      ..body = jsonEncode({
        'model': model,
        'store': false,
        'input': lyrics.trim() == '[Instrumental]'
            ? 'Instrumental only, no vocals. Target duration: $seconds seconds. ${caption.trim()}'
            : lyrics.trim().isEmpty
            ? 'Write and sing original lyrics. Target duration: $seconds seconds. ${caption.trim()}'
            : 'Target duration: $seconds seconds. ${caption.trim()}\nLyrics:\n${lyrics.trim()}',
        'response_format': {'type': 'audio', 'mime_type': 'audio/wav'},
      });

    try {
      final wav = await _receive(client, request).timeout(timeout);
      return await stillAllowed() ? wav : null;
    } on TimeoutException {
      // This client belongs to this job only. Abort instead of continuing
      // to buffer the response while the phone fallback runs.
      client.close();
      return null;
    } on http.ClientException {
      return null;
    } on FormatException {
      return null;
    }
  }

  static Future<Uint8List?> _receive(
    http.Client client,
    http.Request request,
  ) async {
    final response = await client.send(request);
    final stream = StreamIterator(response.stream);
    try {
      if (response.statusCode != 200 ||
          (response.contentLength ?? 0) > maxResponseBytes) {
        return null;
      }
      final body = BytesBuilder(copy: false);
      while (await stream.moveNext()) {
        if (body.length + stream.current.length > maxResponseBytes) return null;
        body.add(stream.current);
      }
      final json = jsonDecode(utf8.decode(body.takeBytes()));
      if (json is! Map ||
          json['status'] != 'completed' ||
          json['steps'] is! List) {
        return null;
      }
      Uint8List? wav;
      for (final step in json['steps'] as List) {
        if (step is! Map ||
            step['type'] != 'model_output' ||
            step['content'] is! List)
          continue;
        for (final block in step['content'] as List) {
          if (block is! Map || block['type'] != 'audio') continue;
          final data = block['data'];
          if (wav != null ||
              data is! String ||
              block['mime_type'] != 'audio/wav')
            return null;
          final bytes = base64Decode(data);
          if (bytes.length < 44 ||
              bytes.length > maxWaveBytes ||
              ascii.decode(bytes.sublist(0, 4), allowInvalid: true) != 'RIFF' ||
              ascii.decode(bytes.sublist(8, 12), allowInvalid: true) != 'WAVE')
            return null;
          // Full RIFF validation and durable filing are owned by the catalog.
          wav = bytes;
        }
      }
      return wav;
    } finally {
      await stream.cancel();
    }
  }
}
