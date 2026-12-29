import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:private_agent/services/haley_model_catalog.dart';
import 'package:private_agent/services/haley_online_pictures.dart';
import 'package:private_agent/services/settings_service.dart';
import 'package:shared_preferences/shared_preferences.dart';
// ignore: depend_on_referenced_packages
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';
// ignore: depend_on_referenced_packages
import 'package:shared_preferences_platform_interface/types.dart';

/// Settings storage that lets something happen while it is being read.
class _SlowStore extends InMemorySharedPreferencesStore {
  _SlowStore(super.data) : super.withData();
  void Function()? whenRead;
  @override
  Future<Map<String, Object>> getAllWithParameters(GetAllParameters parameters) async {
    final now = whenRead;
    whenRead = null;
    now?.call();
    await Future<void>.delayed(Duration.zero);
    return super.getAllWithParameters(parameters);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final phoneCalls = <String>[];
  late HaleyPictures pictures;
  setUp(() => pictures = HaleyPictures());
  var drawsHere = false;
  Future<Object?> phone(String method, [Object? args]) async {
    phoneCalls.add(method);
    return switch (method) {
      'available' => drawsHere,
      'generate' => {'id': 'here', 'version': 'v'},
      'keepMade' => {'id': 'kept', 'version': 'v', 'preview': (args as Map)['bytes'], 'width': 1024, 'height': 1024},
      _ => null,
    };
  }

  Future<void> setUpPhone({required bool online, bool chosen = true}) async {
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(const MethodChannel('haley/models'), (call) async =>
        call.method == 'first' && call.arguments == 'picture' ? 'online'
            : call.method == 'picks' ? {if (chosen) 'picture.primary': 'online'} : null);
    addTearDown(() => messenger.setMockMethodCallHandler(const MethodChannel('haley/models'), null));
    SharedPreferences.setMockInitialValues({'haley_online_allowed': online, 'ai_provider': 'xai'});
    final kept = <String, String>{};
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel('com.local.haley/secrets'), (call) async {
      final a = call.arguments;
      if (a is Map && a['value'] is String) kept['${a['name']}'] = a['value'] as String;
      return true;
    });
    await SettingsService.instance.init();
    await SettingsService.instance.setProviderKey('xai', 'test-key');
    phoneCalls.clear();
    HaleyModelCatalog.clientForTest = () => MockClient((_) async => http.Response(
        jsonEncode({'data': [{'id': 'grok-4.7'}, {'id': 'grok-imagine-image'}, {'id': 'grok-imagine-image-2.0'}, {'id': 'grok-imagine-video'}]}), 200));
  }

  test('the picture model is the current one from the list, never a video or chat model', () {
    expect(HaleyPictures.pick(['grok-4.7', 'grok-imagine-image', 'grok-imagine-image-2.0', 'grok-imagine-image-pro', 'grok-imagine-video']), 'grok-imagine-image-2.0');
    expect(HaleyPictures.pick(['gpt-5', 'dall-e-3', 'gpt-image-1', 'gpt-image-1-mini']), 'gpt-image-1-mini');
    expect(HaleyPictures.pick(['deepseek-chat']), '');
  });

  test('a phone that draws never goes online automatically', () async {
    await setUpPhone(online: true, chosen: false);
    drawsHere = true;
    HaleyPictures.clientForTest = () => throw StateError('went online');
    expect((await pictures.through(phone, 'generate', 'a unicorn') as Map)['id'], 'here');
  });

  test('the online model leads when it stands first for pictures; the phone makes it when the service cannot', () async {
    await setUpPhone(online: true);
    drawsHere = true;
    var code = 200;
    HaleyPictures.clientForTest = () => MockClient((_) async => http.Response(jsonEncode({'data': [{'b64_json': base64Encode([1])}]}), code));
    expect((await pictures.through(phone, 'generate', 'a unicorn') as Map)['by'], 'xAI (Grok)');
    expect(phoneCalls, isNot(contains('generate')));
    code = 500;
    final failed = await pictures.through(phone, 'generate', 'a unicorn') as Map;
    expect([failed['id'], failed['note']], ['here', allOf(contains('error 500'), contains('on the phone instead'))]);
    expect(pictures.why, isEmpty);
    // Not known whether it was made: the phone makes one, and says so.
    HaleyPictures.clientForTest = () => MockClient((_) async => throw http.ClientException('closed'));
    final after = await pictures.through(phone, 'generate', 'a unicorn') as Map;
    expect([after['id'], after['note']], ['here', contains('may still charge')]);
    // Made but not kept: no second one by itself.
    phoneCalls.clear();
    HaleyPictures.clientForTest = () => MockClient((_) async => http.Response(jsonEncode({'data': [{'b64_json': base64Encode([1])}]}), 200));
    expect(await pictures.through((m, [a]) async => m == 'keepMade' ? null : phone(m, a), 'generate', 'a unicorn'), isNull);
    expect(pictures.why, contains('could not keep it'));
    expect(phoneCalls, isNot(contains('generate')));
  });

  test('a picture started again by itself never goes online; the phone says so before it begins one', () async {
    await setUpPhone(online: true);
    HaleyPictures.clientForTest = () => throw StateError('went online');
    var told = 0;
    final again = HaleyPictures(onlyHere: true, beforeHere: () async {
      told++;
      expect(phoneCalls, isNot(contains('generate')));
    });
    drawsHere = false;
    expect(await again.through(phone, 'generate', 'a unicorn'), isNull);
    expect(told, 0);
    drawsHere = true;
    expect((await again.through(phone, 'generate', 'a unicorn') as Map)['id'], 'here');
    expect(told, 1);
  });

  test('a configured picture service is not permission to send an automatic request', () async {
    await setUpPhone(online: true, chosen: false);
    drawsHere = false;
    var submitted = 0, discovery = 0;
    HaleyModelCatalog.clientForTest = () => MockClient((_) async {
      discovery++;
      return http.Response('{"data":[{"id":"grok-imagine-image-2.0"}]}', 200);
    });
    HaleyPictures.clientForTest = () => MockClient((_) async {
      submitted++;
      return http.Response(jsonEncode({'data': [{'b64_json': base64Encode([1, 2, 3])}]}), 200);
    });
    expect(await pictures.through(phone, 'generate', 'a unicorn'), isNull);
    expect(pictures.why, contains('Model selection'));
    expect(submitted, 0);
    expect(discovery, 0);
    expect(phoneCalls, ['available']);
  });

  test('a local queued prompt is not sent after Online is selected later', () async {
    await setUpPhone(online: true, chosen: false);
    drawsHere = true;
    expect(await pictures.prepareQueued(local: phone, allowOnline: true), isNull);
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(const MethodChannel('haley/models'), (c) async =>
        c.method == 'first' ? 'online' : c.method == 'picks' ? {'picture.primary': 'online'} : null);
    var submitted = 0;
    HaleyPictures.clientForTest = () => MockClient((_) async {
      submitted++;
      return http.Response('{}', 200);
    });
    expect((await pictures.through(phone, 'generate', 'a local-only prompt') as Map)['id'], 'here');
    drawsHere = false;
    expect(await pictures.through(phone, 'generate', 'a local-only prompt'), isNull);
    expect(submitted, 0);
  });

  test('a queued picture cannot switch to a later provider or stale authorization', () async {
    await setUpPhone(online: true);
    drawsHere = false;
    var discovery = 0, submitted = 0;
    HaleyModelCatalog.clientForTest = () => MockClient((_) async {
      discovery++;
      return http.Response('{"data":[{"id":"grok-imagine-image-2.0"}]}', 200);
    });
    HaleyPictures.clientForTest = () => MockClient((_) async {
      submitted++;
      return http.Response('{}', 200);
    });
    expect(await pictures.prepareQueued(local: phone, allowOnline: true), isNull);
    expect((discovery, submitted), (0, 0), reason: 'intake never contacts the provider');
    await SettingsService.instance.setProvider('openai');
    expect(await pictures.through(phone, 'generate', 'a queued prompt'), isNull);
    expect(pictures.why, contains('changed meanwhile'));
    expect((discovery, submitted), (0, 0));
  });

  test('a phone that cannot asks the connected service and keeps the picture', () async {
    await setUpPhone(online: true);
    drawsHere = false;
    late http.Request sent;
    HaleyPictures.clientForTest = () => MockClient((r) async {
          sent = r;
          return http.Response(jsonEncode({'data': [{'b64_json': base64Encode([1, 2, 3])}]}), 200);
        });
    final made = await pictures.through(phone, 'generate', {'prompt': 'a unicorn', 'width': 768, 'height': 512}) as Map;
    expect(sent.url.toString(), 'https://api.x.ai/v1/images/generations');
    expect(sent.followRedirects, isFalse);
    expect(jsonDecode(sent.body), {'model': 'grok-imagine-image-2.0', 'prompt': 'a unicorn', 'n': 1, 'response_format': 'b64_json', 'aspect_ratio': '3:2'});
    expect(made['id'], 'kept');
    expect(made['by'], 'xAI (Grok)');
    expect(pictures.why, isEmpty);
  });

  test('an explicit Online choice does not fall back to another configured provider', () async {
    await setUpPhone(online: true);
    drawsHere = false;
    await SettingsService.instance.setProvider('deepseek');
    var submitted = 0;
    HaleyPictures.clientForTest = () => MockClient((_) async {
      submitted++;
      return http.Response('{}', 200);
    });
    expect(await pictures.through(phone, 'generate', 'a unicorn'), isNull);
    expect(pictures.why, contains('chosen picture service'));
    expect(submitted, 0);
    expect(phoneCalls, ['available']);
  });

  test('a refusal gives its real reason and never talks of unlocking', () async {
    await setUpPhone(online: true);
    drawsHere = false;
    HaleyPictures.clientForTest = () => MockClient((_) async => http.Response('{}', 429));
    expect(await pictures.through(phone, 'generate', 'a unicorn'), isNull);
    expect(pictures.why, contains('out of credit'));
    expect(phoneCalls, isNot(contains('keepMade')));
  });

  test('with online features off nothing is sent', () async {
    await setUpPhone(online: false);
    drawsHere = false;
    HaleyPictures.clientForTest = () => throw StateError('went online');
    expect(await pictures.through(phone, 'available'), isFalse);
    expect(await pictures.through(phone, 'generate', 'a unicorn'), isNull);
    expect(pictures.why, contains('going online is turned off'));
  });

  http.Response drawn() => http.Response(jsonEncode({'data': [{'b64_json': base64Encode([1, 2, 3])}]}), 200);

  test('stopping one picture leaves another being made elsewhere alone', () async {
    await setUpPhone(online: true);
    drawsHere = false;
    final gates = <Completer<void>>[];
    HaleyPictures.clientForTest = () => MockClient((_) async {
          final gate = Completer<void>();
          gates.add(gate);
          await gate.future;
          return drawn();
        });
    final other = HaleyPictures();
    final stopped = pictures.through(phone, 'generate', 'a unicorn'), kept = other.through(phone, 'generate', 'a dragon');
    while (gates.length < 2) {
      await Future<void>.delayed(Duration.zero);
    }
    await pictures.through(phone, 'cancel');
    for (final g in gates) {
      g.complete();
    }
    expect(await stopped, isNull);
    expect(pictures.why, 'Stopped.');
    expect((await kept as Map)['id'], 'kept');
    expect(phoneCalls, isNot(contains('cancel')), reason: 'the phone was making nothing');
  });

  test('a stop before it is known who makes the picture is kept, on the phone and online', () async {
    for (final here in [true, false]) {
      await setUpPhone(online: true);
      final gate = Completer<bool>();
      Future<Object?> slow(String method, [Object? args]) async {
        if (method != 'available') return phone(method, args);
        return gate.future;
      }

      HaleyPictures.clientForTest = () => throw StateError('went online');
      final made = pictures.through(slow, 'generate', 'a unicorn');
      await Future<void>.delayed(Duration.zero);
      await pictures.through(slow, 'cancel');
      gate.complete(here);
      expect(await made, isNull);
      expect(pictures.why, 'Stopped.');
      expect(phoneCalls, isEmpty);
    }
    // Explicitly choose local for this branch: one the phone is drawing
    // is stopped there, not by the online client.
    await setUpPhone(online: true, chosen: false);
    drawsHere = true;
    final drawing = Completer<Object?>();
    final made = pictures.through((m, [a]) async => m == 'generate' ? drawing.future : phone(m, a), 'generate', 'a unicorn');
    await pumpEventQueue();
    await pictures.through(phone, 'cancel');
    expect(phoneCalls, contains('cancel'));
    drawing.complete(null);
    expect(await made, isNull);
  });

  test('a stop that comes while the settings are read again still counts, before sending and before keeping', () async {
    for (final sends in [false, true]) {
      await setUpPhone(online: true);
      drawsHere = false;
      final store = _SlowStore(await SharedPreferencesStorePlatform.instance.getAll());
      final usual = SharedPreferencesStorePlatform.instance;
      SharedPreferencesStorePlatform.instance = store;
      addTearDown(() => SharedPreferencesStorePlatform.instance = usual);
      var sent = 0;
      // The stop is given from inside the read itself.
      void arm() => store.whenRead = () => unawaited(pictures.through(phone, 'cancel'));
      HaleyModelCatalog.clientForTest = () => MockClient((_) async {
            if (!sends) arm();
            return http.Response(jsonEncode({'data': [{'id': 'grok-imagine-image-2.0'}]}), 200);
          });
      await SettingsService.instance.setChoice('xai', baseUrl: 'https://${sends ? 'a' : 'b'}.api.x.ai/v1', model: 'grok-4.7'); // not looked up yet
      HaleyPictures.clientForTest = () => MockClient((_) async {
            sent++;
            arm();
            return drawn();
          });
      expect(await pictures.through(phone, 'generate', 'a unicorn'), isNull);
      expect(pictures.why, 'Stopped.');
      expect(sent, sends ? 1 : 0);
      expect(phoneCalls, isNot(contains('keepMade')));
    }
  });

  test('going offline or changing the service meanwhile keeps nothing', () async {
    for (final change in [
      () => SettingsService.instance.setOnlineAllowed(false),
      () => SettingsService.instance.setProviderKey('xai', 'another-key'),
      // Off and on again: what was under way stays ended.
      () async {
        await SettingsService.instance.setOnlineAllowed(false);
        await SettingsService.instance.setOnlineAllowed(true);
      },
      () async {
        await SettingsService.instance.setLocalFirstPrivacyMode(true);
        await SettingsService.instance.setLocalFirstPrivacyMode(false);
        await SettingsService.instance.setProvider('xai');
      },
    ]) {
      await setUpPhone(online: true);
      drawsHere = false;
      HaleyPictures.clientForTest = () => MockClient((_) async {
            await change();
            return drawn();
          });
      expect(await pictures.through(phone, 'generate', 'a unicorn'), isNull);
      expect(pictures.why, contains('changed meanwhile'));
      expect(phoneCalls, isNot(contains('keepMade')));
    }
  });

  test('turned off while the models were looked up: nothing is sent', () async {
    await setUpPhone(online: true);
    drawsHere = false;
    final list = HaleyModelCatalog.clientForTest;
    HaleyModelCatalog.clientForTest = () => MockClient((r) async {
          await SettingsService.instance.setOnlineAllowed(false);
          return http.Response(jsonEncode({'data': [{'id': 'grok-imagine-image-2.0'}]}), 200);
        });
    addTearDown(() => HaleyModelCatalog.clientForTest = list);
    await SettingsService.instance.setChoice('xai', baseUrl: 'https://eu.api.x.ai/v1', model: 'grok-4.7'); // not looked up yet
    HaleyPictures.clientForTest = () => throw StateError('sent');
    expect(await pictures.through(phone, 'generate', 'a unicorn'), isNull);
    expect(pictures.why, contains('changed meanwhile'));
  });
}
