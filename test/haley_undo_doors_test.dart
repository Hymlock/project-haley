import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_skill_phone.dart';
import 'package:private_agent/services/haley_setting_routes.dart';
import 'package:private_agent/services/haley_standard_commands.dart';
import 'package:private_agent/services/haley_undo.dart';
import 'package:private_agent/services/haley_undo_doors.dart';
import 'package:private_agent/services/settings_service.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';

/// Undo cannot be forgotten (owner, Dec 12): nothing in these tests calls HaleyUndo.did. The doors
/// under the app see each change by themselves.
void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  const codec = StandardMethodCodec();
  final log = <MethodCall>[];

  Future<Map<Object?, Object?>> reverse(Object? id) async {
    Object? out;
    await binding.defaultBinaryMessenger
        .handlePlatformMessage('haley/undo', codec.encodeMethodCall(MethodCall('reverse', id)), (data) => out = codec.decodeEnvelope(data!));
    return out! as Map<Object?, Object?>;
  }

  Iterable<MethodCall> filed() => log.where((c) => c.method == 'did' || c.method == 'cannot');
  Future<void> settle() => Future<void>.delayed(const Duration(milliseconds: 5));

  /// "Undo": every entry of the last request, newest first, as the phone's list does it.
  Future<List<Map<Object?, Object?>>> undo() async {
    await settle();
    final all = filed().toList(), group = (all.last.arguments as Map)['group'];
    final mine = [for (final c in all.reversed) if (c.method == 'did' && (c.arguments as Map)['group'] == group) c];
    return [for (final c in mine) await reverse((c.arguments as Map)['id'])];
  }

  setUp(() {
    log.clear();
    SharedPreferences.setMockInitialValues({});
    HaleyPrefsDoor.install();
    HaleyUndo.instance = HaleyUndo();
    binding.defaultBinaryMessenger.setMockMethodCallHandler(const MethodChannel('haley/undo'), (call) async {
      log.add(call);
      return null;
    });
  });

  group('settings', () {
    test('every listed setting goes back to how it was, and forward again', () async {
      final p = await SharedPreferences.getInstance();
      for (final MapEntry(:key, :value) in HaleyPrefsDoor.kinds.entries) {
        if (value is! Setting || value.take != null) continue;
        for (final (before, after) in <(Object?, Object)>[(null, true), (false, true), ('a', 'b'), (3, 4), (0.5, 0.7), (const ['a'], const ['a', 'b'])]) {
          Future<bool> put(Object? v) => switch (v) {
                null => p.remove(key),
                final bool v => p.setBool(key, v),
                final int v => p.setInt(key, v),
                final double v => p.setDouble(key, v),
                final String v => p.setString(key, v),
                _ => p.setStringList(key, v as List<String>),
              };
          await put(before);
          log.clear();
          await HaleyUndo.asOne(() => put(after));
          final r = (await undo()).single;
          expect(r['how'], 'done', reason: key);
          expect(p.get(key), before, reason: key);
          expect((await reverse(r['redo']))['how'], 'done');
          expect(p.get(key), after, reason: '$key again');
        }
      }
    });

    test('what the other engine wrote since is the value that comes back', () async {
      final p = await SharedPreferences.getInstance();
      await p.setString('ui_app_mode', 'old');
      // The other engine, past this one's memory.
      await SharedPreferencesStorePlatform.instance.setValue('String', 'flutter.ui_app_mode', 'theirs');
      await HaleyUndo.asOne(() => p.setString('ui_app_mode', 'mine'));
      expect((await undo()).single['how'], 'done');
      expect(p.getString('ui_app_mode'), 'theirs');
    });

    test('what the owner changed since stays, and outside a request nothing is filed', () async {
      final p = await SharedPreferences.getInstance();
      await HaleyUndo.asOne(() => p.setString('ui_app_mode', 'x'));
      await p.setString('ui_app_mode', 'mine');
      expect(filed(), hasLength(1));
      expect((await undo()).single['how'], 'gone');
      expect(p.getString('ui_app_mode'), 'mine');
    });

    test('her own bookkeeping is never an entry; what cannot go back says why', () async {
      final p = await SharedPreferences.getInstance();
      await HaleyUndo.asOne(() => p.setString('haley_runs_v1', 'x'));
      await settle();
      expect(filed(), isEmpty);
      await HaleyUndo.asOne(() => p.setBool('haley_owner_check', true));
      await settle();
      expect(filed().single.method, 'cannot');
    });

    test('every name that is stored is listed, so it has been thought about', () {
      final src = {
        for (final f in Directory('lib').listSync(recursive: true).whereType<File>())
          if (f.path.endsWith('.dart')) f.path.replaceAll(r'\', '/'): f.readAsStringSync(),
      };
      final write = RegExp(r"\.(?:setString|setBool|setInt|setDouble|setStringList)\(\s*([^,]+),|HaleySealedPrefs\.write\(\s*\w+,\s*([^,]+),");
      final missing = <String>{}, seen = <String>{};
      for (final MapEntry(key: file, value: text) in src.entries) {
        if (file.endsWith('haley_undo_doors.dart') || file.endsWith('haley_sealed_prefs.dart') || file.endsWith('haley_backup.dart')) continue;
        for (final m in write.allMatches(text)) {
          final raw = (m[1] ?? m[2])!.trim(), name = raw.split('.').last;
          final named = RegExp("\\b$name\\s*=\\s*'([^']+)'").firstMatch(text)?[1];
          final key = raw.startsWith("'") ? raw.substring(1, raw.length - 1) : named;
          if (key == null) continue;
          seen.add(key);
          final plain = key.replaceAll(RegExp(r'\$(?:\{[^}]*\}|_prefix)'), 'x').replaceAll(RegExp(r'\$\w+'), 'x');
          if (!key.startsWith(r'$_prefix') && !HaleyPrefsDoor.listed(plain)) missing.add('$key in $file');
        }
      }
      expect(seen.length, greaterThan(100));
      expect(missing, isEmpty, reason: 'list it in HaleyPrefsDoor.kinds: how does it go back?');
    });

    test('"turn off dark theme", then undo (owner, Dec 12)', () async {
      await SettingsService.instance.init();
      await SettingsService.instance.setThemeMode(ThemeMode.dark);
      final was = HaleyStandardCommands.phoneLook;
      addTearDown(() => HaleyStandardCommands.phoneLook = was);
      HaleyStandardCommands.phoneLook = (_) async => SettingSet.notSent;
      var heard = 0;
      void listen() => heard++;
      SettingsService.instance.addListener(listen);
      addTearDown(() => SettingsService.instance.removeListener(listen));
      await HaleyUndo.asOne(() => SettingsService.instance.setThemeMode(ThemeMode.light));
      expect(SettingsService.instance.themeMode, ThemeMode.light);
      heard = 0;
      expect((await undo()).single['how'], 'done');
      expect(SettingsService.instance.themeMode, ThemeMode.dark);
      expect(heard, greaterThan(0), reason: 'the screens repaint');
    });
  });

  group('the phone', () {
    late HaleyDoorMessenger door;
    final state = <String, Object>{};
    MethodChannel on(String name) => MethodChannel(name, codec, door);
    void answer(String name, Object? Function(MethodCall) how) =>
        binding.defaultBinaryMessenger.setMockMethodCallHandler(MethodChannel(name), (c) async => how(c));
    setUp(() {
      door = HaleyDoorMessenger(binding.defaultBinaryMessenger);
      state
        ..clear()
        ..['volume'] = 40
        ..['ringer'] = 'normal'
        ..['bargeIn'] = true;
      answer('haley/media', (c) {
        final a = c.arguments as Map?;
        if (c.method != 'volume') return 'OK';
        if (a!['action'] == 'set') state['volume'] = a['percent'] as Object;
        return state['volume'];
      });
      answer('haley/phone_commands', (c) {
        final mode = (c.arguments as Map)['mode'];
        if (mode == 'read') return 'is_${state['ringer']}';
        state['ringer'] = mode as Object;
        return 'OK';
      });
      answer('com.local.haley/local_voice', (c) {
        if (c.method == 'setBargeIn') state['bargeIn'] = c.arguments as Object;
        return c.method == 'bargeIn' ? state['bargeIn'] : true;
      });
      answer('com.privateagent/accessibility', (c) => true);
    });

    test('what can be read goes back, without a word from the feature', () async {
      for (final (channel, method, args, name, before) in <(String, String, Object, String, Object)>[
        ('haley/media', 'volume', {'action': 'set', 'percent': 90}, 'volume', 40),
        ('haley/phone_commands', 'ringer', {'mode': 'silent'}, 'ringer', 'normal'),
        ('com.local.haley/local_voice', 'setBargeIn', false, 'bargeIn', true),
      ]) {
        log.clear();
        await HaleyUndo.asOne(() => on(channel).invokeMethod<Object?>(method, args));
        expect(state[name], isNot(before), reason: name);
        final r = (await undo()).single;
        expect((r['how'], state[name]), ('done', before), reason: name);
        expect((await reverse(r['redo']))['how'], 'done');
        expect(state[name], isNot(before));
      }
    });

    test('a change with no way back, listed or not, says so; a look leaves nothing', () async {
      await HaleyUndo.asOne(() => on('com.privateagent/accessibility').invokeMethod<Object?>('clickAt', {'x': 1, 'y': 2}));
      await settle();
      expect(filed().single.method, 'cannot');
      expect((filed().single.arguments as Map)['say'], contains('tapped'));
      log.clear();
      answer('haley/never_listed', (_) => true);
      await HaleyUndo.asOne(() => on('haley/never_listed').invokeMethod<Object?>('doit'));
      await settle();
      expect(filed().single.method, 'cannot');
      log.clear();
      await HaleyUndo.asOne(() => on('haley/media').invokeMethod<Object?>('volume', {'action': 'read'}));
      await settle();
      expect(filed(), isEmpty);
    });

    test('looking for a Clock timer files nothing and marks no change', () async {
      answer('haley/clock_commands', (_) => 'none');
      for (final want in ['look', 'find']) {
        log.clear();
        final before = HaleyUndo.instance.marks;
        await HaleyUndo.asOne(() => on('haley/clock_commands').invokeMethod<Object?>('timerNote', {'want': want, 'label': 'Haley timer'}));
        await settle();
        expect(filed(), isEmpty, reason: want);
        expect(HaleyUndo.instance.marks, before, reason: want);
      }
    });

    test('an edit in an open document goes back in that document only', () async {
      final sent = <Object?>[];
      var open = 1; // the session the editor has open; another id is stale
      answer('haley/office', (c) {
        final a = c.arguments as Map;
        if (c.method == 'uno') sent.add('${a['command']} ${a['sessionId']}');
        return a['sessionId'] == open ? {'status': 'OK'} : {'status': 'STALE_SESSION'};
      });
      Future<void> uno(String command) => HaleyUndo.asOne(() =>
          on('haley/office').invokeMethod<Object?>('uno', {'command': command, 'args': null, 'sessionId': open}));
      await uno('.uno:GoToCell');
      await settle();
      expect(filed(), isEmpty);
      await uno('.uno:EnterString');
      final back = await undo();
      expect(back.single['how'], 'done');
      expect(sent.last, '.uno:Undo 1');
      // Redo goes to the same document by its own id.
      expect((await reverse(back.single['redo']))['how'], 'done');
      expect(sent.last, '.uno:Redo 1');
      await uno('.uno:EnterString');
      // Document B replaces A: A's old undo names A's session, and the editor refuses it.
      open = 2;
      expect((await undo()).single['how'], 'gone');
      expect(sent.last, '.uno:Undo 1');
    });

    test('a better way left by the feature goes alone, and a failure leaves nothing', () async {
      await HaleyUndo.asOne(() async {
        await on('com.privateagent/accessibility').invokeMethod<Object?>('clickAt', {});
        HaleyUndo.instance.did(() async => const Undone.done('mine'));
      });
      await settle();
      expect(filed().single.method, 'did');
      log.clear();
      answer('com.privateagent/accessibility', (_) => false);
      await HaleyUndo.asOne(() => on('com.privateagent/accessibility').invokeMethod<Object?>('clickAt', {}));
      await settle();
      expect(filed(), isEmpty);
    });

    test('a feature that files its own way back for a paired state: one change back, one sentence', () async {
      for (final MapEntry(key: full, value: pair) in HaleyCalls.paired.entries) {
        final [channel, set] = full.split(' ');
        final (Object before, Object after) = switch (pair.read) {
          'volume' => (40, 90),
          'getVolume' || 'getSystemScreenBrightness' => (0.4, 0.9),
          'ringer' => ('is_normal', 'is_silent'),
          _ => (true, false),
        };
        Object held = before;
        var sets = 0;
        Object? value(Object? a) => a is Map ? a.values.firstWhere((v) => v.runtimeType == before.runtimeType && v != 'set' || a.containsKey('mode'), orElse: () => null) : a;
        answer(channel, (c) {
          if (c.method == set && !(c.arguments is Map && ((c.arguments as Map)['action'] == 'read' || (c.arguments as Map)['mode'] == 'read'))) {
            sets++;
            final v = value(c.arguments);
            held = pair.read == 'ringer' ? 'is_$v' : v!;
            return pair.read == 'volume' ? held : true;
          }
          return held;
        });
        Future<void> put(Object v) => on(channel).invokeMethod<Object?>(set, pair.args(v));
        log.clear();
        await HaleyUndo.asOne(() async {
          await put(after);
          HaleyUndo.instance.did(() async {
            await put(before);
            return const Undone.done('mine');
          });
        });
        expect(held, after, reason: full);
        sets = 0;
        final r = await undo();
        expect(held, before, reason: full);
        expect(sets, 1, reason: '$full: put back once');
        expect([for (final x in r) if ('${x['say']}'.isNotEmpty) x['say']], ['mine'], reason: full);
      }
    });

    test('the two steps of one request go back together', () async {
      await HaleyUndo.asOne(() async {
        await HaleyUndo.asOne(() => on('haley/media').invokeMethod<Object?>('volume', {'action': 'set', 'percent': 90}));
        await HaleyUndo.asOne(() => on('haley/phone_commands').invokeMethod<Object?>('ringer', {'mode': 'silent'}));
      });
      expect((await undo()).map((r) => r['how']), ['done', 'done']);
      expect((state['volume'], state['ringer']), (40, 'normal'));
    });
  });

  test("every method Android answers is in the table, and the table names nothing Android doesn't", () {
    final missing = <String>[];
    final channel = RegExp(r'"((?:haley|com\.local\.haley|com\.privateagent)/[a-z_]+)"');
    final listed = {for (final t in HaleyCalls.table.values) for (final names in t.values) ...names.split(' ')};
    final java = [
      for (final f in Directory('android/app/src').listSync(recursive: true).whereType<File>())
        if (f.path.endsWith('.java') || f.path.endsWith('.kt')) f.readAsStringSync(),
    ];
    final own = {for (final t in java) for (final m in channel.allMatches(t)) m[1]!};
    // Two folders the made things are kept in, and the ones that only tell Dart something or draw.
    const notCalls = {'haley/generated', 'haley/studio', 'com.local.haley/local_voice_events', 'com.local.haley/studio_trigger_events', 'haley/office_events', 'haley/office_view', 'haley/sensor_live', 'haley/sensor_resets', 'haley/spirit_level', 'haley/pulse', 'haley/made', 'haley/outbox', 'haley/settings_taps'};
    for (final c in own.difference(notCalls)) {
      if (!HaleyCalls.table.containsKey(c) && !HaleyCalls.quiet.any(c.startsWith)) missing.add(c);
    }
    // What Dart calls on those channels, by name ('end' is what haley/phone_commands call is told).
    final call = RegExp(r"(?:invokeMethod|invokeMapMethod|invokeListMethod|\b_(?:call|ask|invoke|native|send))(?:<[^(]*>)?\((?:\s*_\w+,)?\s*'(\w+)'");
    for (final f in Directory('lib').listSync(recursive: true).whereType<File>()) {
      if (!f.path.endsWith('.dart')) continue;
      for (final m in call.allMatches(f.readAsStringSync())) {
        if (!listed.contains(m[1]) && m[1] != 'setPersona' && m[1] != 'end') missing.add('${m[1]} in ${f.path}');
      }
    }
    expect(missing, isEmpty, reason: 'list it in HaleyCalls.table: does it read, change, leave or open something?');
    final all = java.join('\n');
    for (final MapEntry(key: c, value: kinds) in HaleyCalls.table.entries) {
      if (!own.contains(c)) continue;
      for (final name in kinds.values.expand((n) => n.split(' '))) {
        expect(all, contains('"$name"'), reason: '$c $name');
      }
    }
  });

  test('nothing writes files or goes around the doors unseen', () {
    // Each of these is Haley's own storage, a copy she makes, or files its own way back.
    const files = {
      'studio_session', 'haley_backup_screen', 'haley_document_screen', 'haley_memory_hub_sheet', 'haley_model_choices_screen', 'haley_model_pick_voice', 'edge_tts_service',
      'haley_artifact_store', 'haley_code', 'haley_code_voice', 'haley_code_workspace', 'haley_google_media', 'haley_job_queue', 'haley_library',
      'haley_media_studio', 'haley_media_studio_engine', 'haley_memory', 'haley_output_history', 'haley_recording_notes', 'haley_screenshot',
      'haley_skill_phone', 'haley_starter_files', 'macro_recorder_service', 'memory_backend', 'routine_dispatch', 'routine_memory', 'haley_skills_card',
      // The learning index (W4.1) deletes only through the store that owns each entry.
      'haley_learning_index',
      // What waits to be filed, and the list of what was: the filed copy goes back by the files door.
      'haley_filing',
      // XML element copies in memory. The new presentation goes through HaleyLibrary.save.
      'haley_slides', 'haley_report_copies',
      // Files from the owner's computer, kept until they are filed.
      'haley_file_drop',
      // A download: "undo" puts the filed copy in the trash.
      'haley_web_download',
      // Copies in the owner's Exports folder, never over anything, through the files door.
      'haley_exports', 'haley_files_screen',
    };
    final write = RegExp(r'writeAsString|writeAsBytes|openWrite\(|\.delete\(|\.deleteSync\(|\.rename\(|\.renameSync\(|\.copy\(|\.copySync\(|\.create\(|createSync\(');
    final wrote = <String>{};
    for (final f in Directory('lib').listSync(recursive: true).whereType<File>()) {
      if (!f.path.endsWith('.dart')) continue;
      final name = f.uri.pathSegments.last.replaceAll('.dart', ''), text = f.readAsStringSync();
      if (write.hasMatch(text)) wrote.add(name);
      if (name != 'haley_undo_doors') {
        expect(text, isNot(contains('SharedPreferencesStorePlatform')), reason: name);
        expect(text.contains('IsolateNameServer') && text.contains('BackgroundIsolateBinaryMessenger'), isFalse, reason: name);
      }
    }
    expect(wrote.difference(files), isEmpty, reason: 'a new place writes files: how does that go back?');
  });

  test('both engines start through the doors', () {
    final main = File('lib/main.dart').readAsStringSync();
    expect('HaleyBinding.ensure();'.allMatches(main), hasLength(2));
    expect(HaleySkillPhone.routeSet, isNotNull);
  });
}
