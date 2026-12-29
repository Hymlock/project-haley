import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_model_vault.dart';
import 'package:private_agent/services/haley_model_vault_voice.dart';
import 'package:private_agent/services/haley_skill_book.dart';

const _gib = 1024 * 1024 * 1024;

Map<String, Object?> _item(String id, int size, {bool present = false, String phase = 'missing', int done = 0}) => {
      'id': id, 'title': id, 'purpose': '', 'file': '$id.gguf', 'size': size,
      'present': present, 'verified': present, 'phase': present ? 'ready' : phase, 'done': done, 'message': '',
    };

Map<String, Object?> _status({int ram = 12 * _gib, bool online = true, bool gemma = false}) => {
      'items': [
        _item('nemotron', 6180446624),
        _item('gemma', 4590807392, present: gemma),
        _item('gemma-vision', 559874848),
      ],
      'freeBytes': 40 * _gib, 'ramBytes': ram, 'online': online, 'allFilesAccess': false,
    };

void main() {
  test('fixed feature models distinguish missing, checking, and verified files', () {
    const base = {'id': 'gemma', 'title': 'Gemma', 'present': true, 'verified': true};
    Map<String, Object> sidecar({String phase = 'missing', bool present = false, bool verified = false}) =>
        {'id': 'gemma-vision', 'title': 'Picture reader', 'phase': phase, 'present': present, 'verified': verified};
    String photo(List<Map<String, Object>> items) =>
        ModelVaultStatus.fromMap({'items': items}).featureFiles(const ['gemma', 'gemma-vision']);
    expect(photo([base]), 'Not listed for this Android build.');
    expect(photo([base, sidecar()]), 'Not installed: Picture reader.');
    expect(photo([base, sidecar(phase: 'verifying')]), 'Picture reader: checking the file.');
    expect(photo([base, sidecar(present: true)]), contains('not all have been verified'));
    expect(photo([base, sidecar(present: true, verified: true)]), 'Verified local files are installed.');
  });

  test('the home download observer starts verification after Android finishes', () {
    final src = File('android/app/src/main/java/com/local/haley/agent/'
        'HaleyModelVault.java').readAsStringSync();
    final observer = src.split('static List<Map<String, Object>> going(Context c)').last
        .split('finishDownload(c, i, dl);');
    expect(observer.first, contains('if (st == DownloadManager.STATUS_SUCCESSFUL)'));
    expect(observer[1], contains('text = "Checking the file"'));
    expect(src, contains('if (JOBS.putIfAbsent(i.id(), job) != null) return;'));
  });

  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('test/model_vault');
  final calls = <MethodCall>[];
  late Map<String, Object?> status;

  setUp(() {
    calls.clear();
    status = _status();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return switch (call.method) {
        'status' => status,
        'download' => null,
        'scan' => {
            'access': true,
            'found': [
              {'id': 'gemma', 'name': 'gemma-4-E4B-it-Q4_0.gguf', 'size': 4590807392, 'path': '/sdcard/Download/g.gguf', 'sizeMatches': true},
              {'id': 'nemotron', 'name': 'Nemotron.gguf', 'size': 12, 'path': '/sdcard/Download/n.gguf', 'sizeMatches': false},
            ],
          },
        'importFile' => null,
        _ => null,
      };
    });
  });

  test('status parses and recommends by phone memory', () async {
    final s = await ModelVaultService(channel: channel, onlineAllowed: () => true).status();
    expect(s.items.map((i) => i.id), ['nemotron', 'gemma', 'gemma-vision']);
    expect(s.recommended, ['nemotron', 'gemma', 'gemma-vision']);
    expect(s.hasChatModel, isFalse);
    expect(ModelVaultStatus.fromMap(_status(ram: 8 * _gib)).recommended, ['gemma', 'gemma-vision']);
    expect(ModelVaultStatus.fromMap(_status(gemma: true)).hasChatModel, isTrue);
    expect(ModelVaultStatus.fromMap(_status(gemma: true)).bytesToFetch(['gemma', 'gemma-vision']), 559874848);
  });

  test('no download reaches native code while Online features is off', () async {
    final vault = ModelVaultService(channel: channel, onlineAllowed: () => false);
    final s = await vault.status();
    expect(await vault.download('gemma'), contains('Online features'));
    expect(await vault.downloadAll(s.recommended, s), contains('Online features'));
    expect(calls.where((c) => c.method == 'download'), isEmpty);
  });

  test('download all starts only missing files, Wi-Fi only by default', () async {
    status = _status(gemma: true);
    final vault = ModelVaultService(channel: channel, onlineAllowed: () => true);
    final s = await vault.status();
    expect(await vault.downloadAll(s.recommended, s), isNull);
    final started = calls.where((c) => c.method == 'download').map((c) => (c.arguments as Map)['id']).toList();
    expect(started, ['nemotron', 'gemma-vision']);
    expect(calls.where((c) => c.method == 'download').every((c) => (c.arguments as Map)['wifiOnly'] == true), isTrue);
  });

  test('a download batch rechecks Online at each dispatch after revocation', () async {
    var allowed = true;
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      if (call.method == 'status') return status;
      if (call.method == 'download') allowed = false;
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    final vault = ModelVaultService(channel: channel, onlineAllowed: () => allowed);
    final s = await vault.status();
    expect(await vault.downloadAll(s.recommended, s), contains('Turn on Online features'));
    final downloads = calls.where((call) => call.method == 'download').toList();
    expect(downloads, hasLength(1));
    expect((downloads.single.arguments as Map)['id'], s.recommended.first);
  });

  test('scan keeps only exact-size files and import passes the owner choice', () async {
    final vault = ModelVaultService(channel: channel, onlineAllowed: () => false);
    final finds = await vault.scan();
    expect(finds!.map((f) => f.id), ['gemma']);
    expect(await vault.import(finds.single, move: true), isNull);
    final call = calls.lastWhere((c) => c.method == 'importFile');
    expect(call.arguments, {'id': 'gemma', 'path': '/sdcard/Download/g.gguf', 'move': true});
  });

  test('voice opens the screen and never downloads', () async {
    final opened = <bool>[];
    final voice = ModelVaultVoice(vault: ModelVaultService(channel: channel, onlineAllowed: () => true), open: opened.add);
    expect(ModelVaultVoice.parse('set up my models'), ModelVaultAsk.open);
    expect(ModelVaultVoice.parse('open the model vault'), ModelVaultAsk.open);
    expect(ModelVaultVoice.parse('open model selection'), isNull, reason: 'that is a page of its own');
    expect(ModelVaultVoice.parse('find model files on my phone'), ModelVaultAsk.find);
    expect(ModelVaultVoice.parse('are my models ready?'), ModelVaultAsk.status);
    expect(ModelVaultVoice.parse('download the song I like'), isNull);
    expect(ModelVaultVoice.parse('what is the weather'), isNull);
    final reply = await voice.handle('download the models');
    expect(reply, contains('Download all'));
    expect(opened, [false]);
    expect(await voice.handle('find model files'), contains('Nothing is copied'));
    expect(opened, [false, true]);
    expect(await voice.handle('which models do I have'), contains('No big model files'));
    for (final ask in ['what model am I missing', 'which model is missing?', 'which models are missing']) {
      expect(ModelVaultVoice.parse(ask), ModelVaultAsk.status);
      expect(HaleySkillBook.match(ask)?.id, 'models.status', reason: ask);
    }
    final s = await ModelVaultService(channel: channel, onlineAllowed: () => true).status();
    expect(s.missing, isNotEmpty);
    expect(await voice.handle('which model is missing'), allOf([for (final i in s.missing) contains(i.title)]));
    expect(calls.where((c) => c.method == 'download'), isEmpty);
  });

  test('voice does not call unverified local files ready or start a download', () async {
    status = _status(online: false);
    status['items'] = [
      {..._item('nemotron', 6180446624, present: true), 'verified': false},
      _item('gemma', 4590807392, present: true),
      _item('gemma-vision', 559874848, present: true),
    ];
    final opened = <bool>[];
    final voice = ModelVaultVoice(vault: ModelVaultService(channel: channel, onlineAllowed: () => false), open: opened.add);
    final setup = await voice.handle('download the chat model');
    expect(setup, contains('Present but not verified: nemotron'));
    expect(setup, isNot(contains('all in place')));
    final inventory = await voice.handle('which models are installed');
    expect(inventory, contains('Present but not verified: nemotron'));
    expect(inventory, isNot(contains('Ready: nemotron')));
    expect(opened, [false]);
    expect(calls.map((call) => call.method), ['status', 'status']);
  });

  test('a smaller planner is not missing when the larger one is here', () {
    ModelVaultStatus has(bool large, bool medium) => ModelVaultStatus.fromMap({'items': [
          {'id': 'song-planner-4b', 'title': 'Large planner', 'size': 2, 'present': large},
          {'id': 'song-planner-1.7b', 'title': 'Medium planner', 'size': 1, 'present': medium},
        ]});
    expect([for (final i in has(true, false).missing) i.title], isEmpty);
    expect([for (final i in has(false, true).missing) i.title], ['Large planner']);
    expect([for (final i in has(false, false).missing) i.title], ['Large planner', 'Medium planner']);
  });

  test('skill book routes model requests to Model Vault entries', () {
    expect(HaleySkillBook.match('set up my models')?.id, 'online.models');
    expect(HaleySkillBook.match('find model files on my phone')?.id, 'models.import');
    expect(HaleySkillBook.match('are my models ready')?.id, 'models.status');
    expect(HaleySkillBook.match('switch to the other model')?.id, 'app.model');
  });
}
