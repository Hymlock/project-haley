import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:private_agent/services/haley_lyria.dart';

void main() {
  Uint8List fakeWave() => Uint8List(46)
    ..setAll(0, ascii.encode('RIFF'))
    ..setAll(8, ascii.encode('WAVE'));
  http.Response response({
    String status = 'completed',
    String mime = 'audio/wav',
  }) => http.Response(
    jsonEncode({
      'status': status,
      'steps': [
        {
          'type': 'model_output',
          'content': [
            {'type': 'text', 'text': 'not audio'},
            {
              'type': 'audio',
              'mime_type': mime,
              'data': base64Encode(fakeWave()),
            },
          ],
        },
      ],
    }),
    200,
    headers: {'content-type': 'application/json'},
  );
  Future<Uint8List?> make(
    http.Client client, {
    String lyrics = '[Instrumental]',
    Future<bool> Function()? gate,
  }) => HaleyLyria.make(
    client,
    key: 'synthetic',
    caption: 'Quiet guitar',
    lyrics: lyrics,
    seconds: 30,
    stillAllowed: gate ?? () async => true,
  );

  test(
    'only the selected Gemini endpoint receives a single instrumental request',
    () async {
      var sent = 0;
      final client = MockClient((request) async {
        sent++;
        expect(request.url, HaleyLyria.endpoint);
        expect(request.followRedirects, isFalse);
        expect(request.headers['x-goog-api-key'], 'synthetic');
        expect(jsonDecode(request.body), {
          'model': 'lyria-3.5',
          'store': false,
          'input':
              'Instrumental only, no vocals. Target duration: 30 seconds. Quiet guitar',
          'response_format': {'type': 'audio', 'mime_type': 'audio/wav'},
        });
        return response();
      });
      expect(await make(client), fakeWave());
      expect(sent, 1);
    },
  );

  test(
    'explicit lyrics are included; revocation after response discards audio',
    () async {
      var checks = 0;
      final client = MockClient((request) async {
        expect(jsonDecode(request.body)['input'], endsWith('Lyrics:\nLa la'));
        return response();
      });
      expect(
        await make(client, lyrics: 'La la', gate: () async => ++checks == 1),
        isNull,
      );
      expect(checks, 2);
    },
  );

  test('no HTTP request when the existing gate declines', () async {
    final client = MockClient((_) async => throw StateError('must not send'));
    expect(await make(client, gate: () async => false), isNull);
  });

  test(
    'refusal, redirect, incomplete interaction, and non-WAV audio yield no result',
    () async {
      for (final reply in [
        http.Response('', 403),
        http.Response('', 302),
        response(status: 'failed'),
        response(mime: 'audio/mp3'),
      ]) {
        var sends = 0;
        expect(
          await make(
            MockClient((_) async {
              sends++;
              return reply;
            }),
          ),
          isNull,
        );
        expect(sends, 1);
      }
    },
  );
}
