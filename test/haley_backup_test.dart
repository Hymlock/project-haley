import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/screens/settings/haley_backup_screen.dart';
import 'package:private_agent/services/haley_backup.dart';
import 'package:private_agent/services/haley_skill_book.dart';
import 'package:private_agent/services/memory_backend.dart';
import 'package:shared_preferences/shared_preferences.dart';

final class FakeMemory implements CheckedMemoryBackend {
  int version = 3;
  void Function()? beforeCommit;
  int _era = 0;
  String? _payload = jsonEncode({'schema': 2, 'floor': 1, 'entries': [
    {'id': 'l1', 'kind': 'fact', 'subject': 'locker', 'value': 'on the fridge', 'version': 1, 'updated': 1}]});
  String? get payload => _payload;
  set payload(String? next) {
    _payload = next;
    _era++;
  }

  String get _stamp => _era.toRadixString(16).padLeft(64, '0');

  @override
  Future<BackendSnapshot> loadChecked() async =>
      BackendSnapshot(payload == null ? BackendStatus.empty : BackendStatus.ok,
          payload == null ? 0 : version, payload, _stamp);

  @override
  Future<BackendSnapshot> commitChecked(BackendSnapshot reviewed, String next) async {
    beforeCommit?.call();
    if (reviewed.version != version || reviewed.stamp != _stamp) {
      return BackendSnapshot(BackendStatus.conflict, version);
    }
    payload = next;
    version++;
    return BackendSnapshot(BackendStatus.ok, version, next);
  }

  @override
  Future<BackendSnapshot> load() async =>
      payload == null ? BackendSnapshot(BackendStatus.empty, 0) : BackendSnapshot(BackendStatus.ok, version, payload);
  @override
  Future<BackendSnapshot> commit(int expected, String p) async {
    beforeCommit?.call();
    if (expected != version) return BackendSnapshot(BackendStatus.conflict, version);
    payload = p;
    version++;
    return BackendSnapshot(BackendStatus.ok, version, p);
  }

  @override
  Future<BackendSnapshot> reset() async => BackendSnapshot(BackendStatus.empty, 0);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('test/backup');
  test('recall and online consent never travel in settings backup or restore', () {
    for (final key in [
      'haley_memory_recall_policy_v1', 'haley_memory_switch_recall', 'haley_memory_switch_shareOnline',
    ]) {
      expect(HaleyBackup.neverBackedUp(key), true, reason: key);
    }
  });
  // Stands in for the native sealer: keeps the parts per file and passphrase.
  final files = <String, (String, Map<String, String>)>{};

  setUp(() {
    files.clear();
    SharedPreferences.setMockInitialValues({
      'haley.pipelines.v2': '{"poster":"graph"}',
      'haley_online_allowed': true,
      'jarvis_notes_knowledge_v1': '[]',
      'telegram_bot_token': 'secret-123',
      'openai_api_key': 'sk-xyz',
      'haley_volume': 0.7,
      'haley_recent': ['a', 'b'],
    });
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(channel, (call) async {
      final a = (call.arguments as Map?) ?? const {};
      switch (call.method) {
        case 'export':
          final path = '/backups/b${files.length}.haleybackup';
          files[path] = (a['passphrase'] as String, (a['parts'] as Map).cast<String, String>());
          return {'status': 'OK', 'path': path, 'name': path.split('/').last, 'size': 100};
        case 'open':
          final f = files[a['path']];
          if (f == null) return {'status': 'NOT_FOUND'};
          if (f.$1 != a['passphrase']) return {'status': 'WRONG_PASSPHRASE'};
          return {'status': 'OK', 'parts': f.$2};
        case 'list':
          return {
            'status': 'OK',
            'items': [for (final p in files.keys) {'path': p, 'name': p.split('/').last, 'size': 100, 'modified': 0, 'own': true}],
          };
      }
      return null;
    });
  });

  test('a backup holds workflows, memory and settings but never secrets', () async {
    final mem = FakeMemory();
    final b = HaleyBackup(channel: channel, memory: mem);
    expect((await b.create('short')).file, isNull);
    final r = await b.create('correct horse');
    expect(r.file, isNotNull, reason: r.message);
    final parts = files.values.single.$2;
    expect(parts.keys, containsAll(['workflows.json', 'settings.json', 'memory.json', 'manifest.json']));
    final all = parts.values.join();
    expect(all, isNot(contains('secret-123')));
    expect(all, isNot(contains('sk-xyz')));
    expect(jsonDecode(parts['workflows.json']!), contains('haley.pipelines.v2'));
    expect(jsonDecode(parts['settings.json']!), contains('haley_online_allowed'));
  });

  test('local retention evidence stays out of backup and cannot be restored', () async {
    final mem = FakeMemory();
    final b = HaleyBackup(channel: channel, memory: mem);
    final local = jsonDecode(mem.payload!) as Map<String, dynamic>;
    local['localHistoryRollover'] = true;
    local['layers'] = {'unrelated': {'localHistoryRollover': 'not the root key'}};
    mem.payload = jsonEncode(local);
    await b.create('correct horse');
    final file = (await b.list()).single;
    final parts = files.values.single.$2;
    final copy = jsonDecode(jsonDecode(parts['memory.json']!)['payload'] as String);
    expect(copy, isNot(contains('localHistoryRollover')));
    expect(copy['layers'], local['layers']);
    expect(jsonDecode(mem.payload!)['localHistoryRollover'], isTrue);
    // An older or artificially constructed archive cannot set this local bit.
    parts['memory.json'] = jsonEncode({'payload': jsonEncode(local)});
    final opened = (await b.open(file, 'correct horse')).contents!;
    expect(await b.restore(opened, {BackupPart.memory}), contains('Restored memory'));
    final result = jsonDecode(mem.payload!);
    expect(result, isNot(contains('localHistoryRollover')));
    expect(result['layers']['unrelated'], local['layers']['unrelated']);
  });

  for (final phase in ['preview', 'commit', 'reset', 'recreatedAtCommit']) {
    test('a concurrent write at $phase survives restore and settings stay untouched', () async {
      final mem = FakeMemory();
      final b = HaleyBackup(channel: channel, memory: mem);
      await b.create('correct horse');
      final c = (await b.open((await b.list()).single, 'correct horse')).contents!;
      final prefs = await SharedPreferences.getInstance();
      await prefs.setDouble('haley_volume', 0.1);
      final fresh = phase == 'recreatedAtCommit'
          ? mem.payload!
          : mem.payload!.replaceAll('on the fridge', 'new safe place');
      void write() {
        mem.payload = fresh;
        if (phase != 'reset' && phase != 'recreatedAtCommit') mem.version++;
      }
      if (phase == 'commit' || phase == 'recreatedAtCommit') {
        mem.beforeCommit = write;
      } else {
        write();
      }
      expect(await b.restore(c, {BackupPart.memory, BackupPart.settings}), contains('Nothing was restored'));
      expect(mem.payload, fresh);
      expect(prefs.getDouble('haley_volume'), 0.1);
    });
  }

  test('restore needs the passphrase and replaces only the ticked parts', () async {
    final mem = FakeMemory();
    final b = HaleyBackup(channel: channel, memory: mem);
    await b.create('correct horse');
    final file = (await b.list()).single;
    expect((await b.open(file, 'wrong pass')).why, contains('passphrase'));
    mem.payload = jsonEncode({'schema': 2, 'floor': 0, 'entries': []});
    mem.version++;
    final opened = await b.open(file, 'correct horse');
    final c = opened.contents!;
    expect(c.count(BackupPart.memory), 1);
    expect(c.count(BackupPart.workflows), 1);

    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('haley.pipelines.v2', '{}');
    await prefs.setBool('haley_online_allowed', false);
    await prefs.setDouble('haley_volume', 0.1);

    final msg = await b.restore(c, {BackupPart.workflows, BackupPart.memory});
    expect(msg, contains('Restored workflows, memory'));
    expect(prefs.getString('haley.pipelines.v2'), '{"poster":"graph"}');
    expect(prefs.getBool('haley_online_allowed'), isFalse, reason: 'settings were not ticked');
    expect(prefs.getDouble('haley_volume'), 0.1);
    expect(mem.payload, contains('locker'));

    await b.restore(c, {BackupPart.settings});
    expect(prefs.getBool('haley_online_allowed'), isTrue);
    expect(prefs.getDouble('haley_volume'), 0.7);
    expect(prefs.getStringList('haley_recent'), ['a', 'b']);
    expect(prefs.getString('telegram_bot_token'), 'secret-123', reason: 'secrets are never touched');
  });

  test('secret-looking keys are recognized and skills find backup requests', () {
    for (final k in ['telegram_bot_token', 'openai_api_key', 'gmail.oauth', 'vault_password', 'session_id']) {
      expect(HaleyBackup.isSecretKey(k), isTrue, reason: k);
    }
    expect(HaleyBackup.isSecretKey('haley_online_allowed'), isFalse);
    expect(HaleySkillBook.match('back up my haley')?.id, 'backup.make');
    expect(HaleySkillBook.match('restore my backup')?.id, 'backup.restore');
  });

  testWidgets('backing up from the screen closes the passphrase box cleanly (emulator, Dec 9)', (tester) async {
    final b = HaleyBackup(channel: channel, memory: FakeMemory());
    await tester.pumpWidget(MaterialApp(home: HaleyBackupScreen(backup: b)));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Back up now'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).at(0), 'correct horse');
    await tester.enterText(find.byType(TextField).at(1), 'correct horse');
    await tester.tap(find.text('Back up'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.text('Choose a passphrase'), findsNothing);
    expect(files, hasLength(1));
    await tester.pump(const Duration(seconds: 2)); // the fields are let go after the box fades
  });
}
