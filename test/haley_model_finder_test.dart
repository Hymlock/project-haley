// Broken model addresses, the same file found elsewhere, and new models by name.
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:private_agent/services/haley_model_finder.dart';
import 'package:private_agent/services/haley_model_vault.dart';
import 'package:private_agent/services/settings_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('test/model_finder');
  final calls = <MethodCall>[];
  final hash = 'a' * 64;
  late Map<String, http.Response> web;
  var down = false;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    calls.clear();
    web = {};
    down = false;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(channel, (c) async {
      calls.add(c);
      return c.method == 'judge' ? ((c.arguments as Map)['kind'] == 'clip' ? 'It reads pictures.' : '') : null;
    });
  });

  final vault = ModelVaultService(channel: channel, onlineAllowed: () => true);
  HaleyModelFinder finder() => HaleyModelFinder(
      vault: vault,
      online: () => true,
      client: () => MockClient((r) async {
            if (down) throw http.ClientException('no network');
            return web['${r.method} ${r.url.toString().split('?').first}'] ?? http.Response('', 404);
          }));
  http.Response file(int size) => http.Response('', 200, headers: {'content-length': '$size'});
  http.Response json(Object o) => http.Response(jsonEncode(o), 200);
  final status = ModelVaultStatus.fromMap({
    'ramBytes': 8 << 30,
    'items': [
      {'id': 'one', 'title': 'One', 'file': 'One-Q4_0.gguf', 'size': 100, 'hash': hash, 'urls': ['https://a.example/one', 'https://b.example/one']},
      {'id': 'two', 'title': 'Two', 'file': 'two.onnx', 'size': 50, 'hash': hash, 'urls': ['https://a.example/two']},
      {'id': 'here', 'title': 'Here', 'file': 'h', 'size': 5, 'present': true, 'urls': ['https://a.example/gone']},
    ],
  });

  test('broken only when every address says the right file is gone; no network proves nothing', () async {
    web = {'HEAD https://b.example/one': file(100), 'HEAD https://a.example/two': file(49)};
    expect(await finder().check(status), {'two'}, reason: 'one has a working second address, two has the wrong file');
    down = true;
    expect(await finder().check(status, again: true), {'two'});
    down = false;
    web['HEAD https://a.example/two'] = file(50);
    expect(await finder().check(status), isEmpty, reason: 'a broken one is asked about again at once');
  });

  test('the same file is found by its contents and used; a wrong one is refused', () async {
    web = {
      'GET https://huggingface.co/api/models': json([{'id': 'copy/other'}, {'id': 'good/one'}]),
      'GET https://huggingface.co/api/models/copy/other/tree/main': json([{'type': 'file', 'path': 'One-Q4_0.gguf', 'size': 100, 'lfs': {'oid': 'b' * 64}}]),
      'GET https://huggingface.co/api/models/good/one/tree/main': json([{'type': 'file', 'path': 'x/One 4.gguf', 'size': 100, 'lfs': {'oid': hash}}]),
      'HEAD https://huggingface.co/good/one/resolve/main/x/One%204.gguf': file(100),
      'HEAD https://c.example/wrong': file(7),
    };
    final found = await finder().elsewhere(status.item('one')!);
    expect(found?.publisher, 'good');
    expect(await finder().use(status.item('one')!, 'https://c.example/wrong'), contains('not at that address'));
    expect(calls.where((c) => c.method == 'setAddress'), isEmpty);
    expect(await finder().use(status.item('one')!, found!.url), isNull);
    expect((calls.last.arguments as Map)['url'], found.url);
  });

  test('a new model by name: the size that fits, and why not for one that cannot be used', () async {
    Map<String, Object> f(String path, int size) => {'type': 'file', 'path': path, 'size': size, 'lfs': {'oid': hash}};
    web = {
      'GET https://huggingface.co/api/models': json([{'id': 'eyes/mm'}, {'id': 'maker/Nice-GGUF'}, {'id': 'shut/gated'}]),
      'GET https://huggingface.co/api/models/maker/Nice-GGUF': json({'gguf': {'architecture': 'qwen3', 'chat_template': '<|im_start|>'}, 'gated': false}),
      'GET https://huggingface.co/api/models/maker/Nice-GGUF/tree/main':
          json([f('Nice-Q8_0.gguf', 9 << 30), f('mmproj-Nice.gguf', 1 << 28), f('Nice-Q4_K_M.gguf', 4 << 30), f('Nice-Q2_K.gguf', 2 << 30)]),
      'GET https://huggingface.co/api/models/eyes/mm': json({'gguf': {'architecture': 'clip'}}),
      'GET https://huggingface.co/api/models/eyes/mm/tree/main': json([f('mm-Q4_0.gguf', 1 << 30)]),
      'GET https://huggingface.co/api/models/shut/gated': json({'gguf': {'architecture': 'qwen3'}, 'gated': 'manual'}),
    };
    final found = await finder().find('nice', status);
    expect([for (final m in found) (m.name, m.file, m.why)], [('Nice', 'Nice-Q4_K_M.gguf', ''), ('mm', 'mm-Q4_0.gguf', 'It reads pictures.')]);
    expect((await finder().find('https://huggingface.co/maker/Nice-GGUF', status)).single.hash, hash);
  });

  test('privacy mode or offline: not one request goes out, and it says why', () async {
    var asked = 0;
    final shut = HaleyModelFinder(vault: vault, online: () => false, client: () => MockClient((r) async {
          asked++;
          return http.Response('', 200);
        }));
    expect(await shut.check(status, again: true), isEmpty);
    expect(await shut.elsewhere(status.item('one')!), isNull);
    expect(await shut.find('nice', status), isEmpty);
    expect(await shut.use(status.item('one')!, 'https://c.example/one'), shut.closed);
    expect(asked, 0);

    SharedPreferences.setMockInitialValues({'haley_online_allowed': true});
    await SettingsService.instance.init();
    expect(HaleyModelFinder().closed, isNull);
    await SettingsService.instance.setLocalFirstPrivacyMode(true);
    expect(HaleyModelFinder().closed, contains('Privacy mode'));
  });

  test('privacy mode turned on while a request is out: its reply is not used and nothing follows', () async {
    for (final look in <Future<Object?> Function(HaleyModelFinder)>[
      (f) async => (await f.check(status, again: true)).isEmpty ? null : 'told',
      (f) => f.elsewhere(status.item('one')!),
      (f) async => (await f.find('nice', status)).firstOrNull,
    ]) {
      var open = true, asked = 0;
      final f = HaleyModelFinder(vault: vault, online: () => open, client: () => MockClient((r) async {
            asked++;
            open = false;
            return http.Response('[{"id":"maker/Nice-GGUF"}]', 404);
          }));
      expect(await look(f), isNull);
      expect(asked, inInclusiveRange(1, 2)); // the address check asks for its files side by side
    }
  });

  test('a page about a file becomes the file; words are not an address', () {
    expect(HaleyModelFinder.direct('huggingface.co/a/b/blob/main/c.gguf?x=1'), 'https://huggingface.co/a/b/resolve/main/c.gguf');
    expect(HaleyModelFinder.direct('http://a.example/c.gguf'), isNull);
    expect(HaleyModelFinder.direct('qwen 3'), isNull);
  });
}
