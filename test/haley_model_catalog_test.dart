import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:private_agent/services/haley_model_catalog.dart';

void main() {
  tearDown(() => HaleyModelCatalog.clientForTest = http.Client.new);

  test('lists the models for the key, sorted, at the provider address', () async {
    http.Request? seen;
    HaleyModelCatalog.clientForTest = () => MockClient((r) async {
          seen ??= r; // the list is asked for once more without the key
          return http.Response('{"object":"list","data":[{"id":"b-model"},{"id":"a-model"},{"id":""},{"x":1}]}', 200);
        });
    final out = await HaleyModelCatalog.list(baseUrl: 'https://api.example.test/v1/', key: ' k ', online: true);
    expect(out.problem, isNull);
    expect(out.models, ['a-model', 'b-model']);
    expect('${seen!.url}', 'https://api.example.test/v1/models');
    expect(seen!.headers['Authorization'], 'Bearer k');
  });

  test('only explicit image input and text output count as photo understanding', () async {
    final methods = <String>[];
    HaleyModelCatalog.clientForTest = () => MockClient((r) async {
      methods.add(r.method);
      return http.Response('{"data":['
          '{"id":"chat-with-vision-in-name"},'
          '{"id":"generator","architecture":{"input_modalities":["text"],"output_modalities":["image"]}},'
          '{"id":"image-transformer","architecture":{"input_modalities":["image"],"output_modalities":["image"]}},'
          '{"id":"unknown-output","architecture":{"input_modalities":["image"]}},'
          '{"id":"real-reader","architecture":{"input_modalities":["text","image"],"output_modalities":["text"]}}'
          ']}', 200);
    });
    final out = await HaleyModelCatalog.list(baseUrl: 'https://api.example.test/v1', key: '', online: true);
    expect(out.imageReaders, ['real-reader']);
    expect(out.models, hasLength(5));
    expect(methods, ['GET'], reason: 'compatibility discovery never uploads an image');
  });

  test('with Online off nothing is sent', () async {
    var calls = 0;
    HaleyModelCatalog.clientForTest = () => MockClient((r) async {
          calls++;
          return http.Response('{}', 200);
        });
    final out = await HaleyModelCatalog.list(baseUrl: 'https://api.example.test/v1', key: 'k', online: false);
    expect(out.problem, contains('Online features are off'));
    expect(calls, 0);
  });

  test('a rejected key, a limit, an error and an unreadable reply are told apart', () async {
    Future<String?> problem(int status, String body) async {
      HaleyModelCatalog.clientForTest = () => MockClient((r) async => http.Response(body, status));
      return (await HaleyModelCatalog.list(baseUrl: 'https://api.example.test/v1', key: 'k', online: true)).problem;
    }

    expect(await problem(401, '{}'), 'That key was not accepted.');
    expect(await problem(429, '{}'), contains('out of credit'));
    expect(await problem(503, 'x'), contains('503'));
    expect(await problem(200, '<html>'), contains('could not read'));
    expect(await problem(200, '{"data":[]}'), contains('listed no models'));
    HaleyModelCatalog.clientForTest = () => MockClient((r) async => throw Exception('down'));
    expect((await HaleyModelCatalog.list(baseUrl: 'https://api.example.test/v1', key: 'k', online: true)).problem,
        'I could not reach the provider.');
    expect((await HaleyModelCatalog.list(baseUrl: 'not an address', key: 'k', online: true)).problem, contains('not complete'));
  });
}
