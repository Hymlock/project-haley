// Security sweep S-9: personal text in preferences is sealed by the native Keystore channel.
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_sealed_prefs.dart';
import 'package:private_agent/services/todo_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('haley/secrets');
  final names = <String>[];

  setUp(() {
    names.clear();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(channel, (call) async {
      final a = call.arguments as Map;
      final name = a['name'] as String, value = a['value'] as String;
      names.add(name);
      // A stand-in cipher bound to the name, as the Keystore AAD is.
      if (call.method == 'seal') return base64Encode(utf8.encode('$name|$value'));
      if (call.method == 'open') {
        final s = utf8.decode(base64Decode(value));
        return s.startsWith('$name|') ? s.substring(name.length + 1) : null;
      }
      return null;
    });
  });

  test('automation and learning stores seal legacy data on write', () async {
    for (final key in ['haley_taught_skills_v1', 'skill_memory_v1', 'jarvis_workflows_v1', 'haley_macro_active', 'haley.studio.graphs.v1', 'haley_experience']) {
      expect(HaleySealedPrefs.keys, contains(key));
      SharedPreferences.setMockInitialValues({key: 'old'});
      final p = await SharedPreferences.getInstance();
      expect(await HaleySealedPrefs.read(p, key), 'old');
      expect(await HaleySealedPrefs.write(p, key, 'new'), isTrue);
      expect(p.getString(key), startsWith('hs1:'));
      expect(await HaleySealedPrefs.read(p, key), 'new');
    }
  });

  test('a to-do is stored sealed and read back', () async {
    SharedPreferences.setMockInitialValues({});
    final t = TodoService.instance;
    await t.refresh();
    await t.addTask('buy milk');
    final raw = (await SharedPreferences.getInstance()).getString('jarvis_todos_v1')!;
    expect(raw, startsWith(HaleySealedPrefs.prefix));
    expect(raw, isNot(contains('milk')));
    await t.refresh();
    expect(t.items.map((i) => i.title), contains('buy milk'));
    expect(names, contains('pref:jarvis_todos_v1'));
  });

  test('a plain list from an older build is still read, then sealed on its next write', () async {
    SharedPreferences.setMockInitialValues({
      'jarvis_todos_v1': jsonEncode([
        {'id': '1', 'title': 'old task', 'priority': 'medium', 'isDone': false, 'createdAt': DateTime(2026).toIso8601String()},
      ]),
    });
    final t = TodoService.instance;
    await t.refresh();
    expect(t.items.map((i) => i.title), contains('old task'));
    await t.addTask('new task');
    final raw = (await SharedPreferences.getInstance()).getString('jarvis_todos_v1')!;
    expect(raw, startsWith(HaleySealedPrefs.prefix));
    await t.refresh();
    expect(t.items.map((i) => i.title), containsAll(['old task', 'new task']));
  });

  test('a sealed value cannot be opened under another key', () async {
    SharedPreferences.setMockInitialValues({});
    final p = await SharedPreferences.getInstance();
    await HaleySealedPrefs.write(p, 'jarvis_todos_v1', 'secret');
    expect(await HaleySealedPrefs.open('jarvis_notes_knowledge_v1', p.getString('jarvis_todos_v1')), isNull);
    expect(await HaleySealedPrefs.read(p, 'jarvis_todos_v1'), 'secret');
  });

  test('when a sealed list cannot be opened, nothing overwrites it', () async {
    SharedPreferences.setMockInitialValues({'jarvis_todos_v1': '${HaleySealedPrefs.prefix}broken'});
    final p = await SharedPreferences.getInstance();
    expect(await HaleySealedPrefs.read(p, 'jarvis_todos_v1'), isNull);
    expect(await HaleySealedPrefs.write(p, 'jarvis_todos_v1', '[]'), isFalse);
    expect(p.getString('jarvis_todos_v1'), '${HaleySealedPrefs.prefix}broken');
  });
}
