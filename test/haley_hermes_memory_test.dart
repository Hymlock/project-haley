import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/conversational_memory_service.dart';
import 'package:private_agent/services/haley_personality_growth.dart';
import 'package:private_agent/services/hermes_evolution_service.dart';
import 'package:private_agent/services/jarvis_memory_gate.dart';
import 'package:private_agent/services/owner_memory.dart';
import 'package:shared_preferences/shared_preferences.dart';

// Synthetic legacy data only (no real owner data).
const legacySoul = '# SOUL.md — J.A.R.V.I.S. Core Identity\n- Created and built by Abuzar. Address the operator as sir.';
const legacyUser = '# USER.md\n- Preferred Interaction: "Hey Jarvis" wake word.\n'
    '## 3. Dynamic Learned Preferences & Facts (1 facts)\n- [PERSONAL] my dog is Rex';
final legacyFacts = jsonEncode([
  {'id': '1', 'fact': 'my dog is Rex', 'category': 'personal', 'createdAt': '2026-01-01T00:00:00Z'},
]);
final legacyHistory = jsonEncode([
  {'role': 'user', 'content': 'my dog is Rex'},
]);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('legacy profile, evolve, teach/correct/reopen/forget/reopen: Haley identity, no stale fact in prompt', () async {
    SharedPreferences.setMockInitialValues({
      'hermes_soul_md_v1': legacySoul,
      'hermes_user_md_v1': legacyUser,
      'hermes_soul_md_v2': legacySoul, // an upstream identity that came back under the new key
      'jarvis_memory_facts_v1': legacyFacts,
      'jarvis_memory_history_v1': legacyHistory,
    });
    final prefs = await SharedPreferences.getInstance();
    final hermes = HermesEvolutionService.forTest()..setWakePhrase('Hey Nova');
    final chat = ConversationalMemoryService.instance;
    await chat.init();
    await hermes.init();

    String prompt() => '${hermes.buildHermesSystemContext()}\n${chat.buildMemoryContext()}';
    // Self-evolve adds approved lines to the owner notes; facts in the same encrypted store never go in.
    MemoryBackend store = FakeMemoryBackend();
    final growth = HaleyPersonalityGrowth.instance;
    Future<void> grow() async {
      growth.useMemoryForTest(() => OwnerMemory.openBackend(store));
      await growth.setLearnFromWhatYouTellMe(true);
      await growth.observe('shorter please');
      await growth.observe('remember my car is red');
      if ((await growth.ask()).endsWith('Save this?')) expect(await growth.answer('yes'), startsWith('Saved'));
      expect(prompt(), contains('Keep replies short.'));
    }
    void expectClean(String p, {List<String> absent = const []}) {
      final lower = p.toLowerCase();
      expect(p, contains('Haley'));
      expect(p, contains('"Hey Nova"'));
      for (final bad in ['rex', 'hey jarvis', 'abuzar', 'created and built', 'sir', 'you are jarvis', ...absent]) {
        expect(lower.contains(RegExp(r'\b' + RegExp.escape(bad.toLowerCase()) + r'\b')), isFalse,
            reason: 'prompt contains "$bad"');
      }
      expect(lower, isNot(contains('{{wake_phrase}}')));
    }

    expectClean(prompt());
    await grow();
    expectClean(prompt());

    // Legacy data is kept for the owner, but it is out of the active context.
    expect(chat.legacyFacts.single.fact, 'my dog is Rex');
    expect(chat.facts, isEmpty);
    expect(chat.persistedHistory, isEmpty);
    expect(prefs.getString('hermes_user_md_v1'), legacyUser);
    expect(prefs.getString('jarvis_memory_history_v1'), legacyHistory);

    // Old automatic paths write nothing new in plaintext.
    await chat.recordTurn('remember my cat is Tom', 'Okay.');
    await chat.addFact('my cat is Tom');
    expect(prefs.getString('jarvis_memory_history_v1'), legacyHistory);
    expect(prefs.getString('jarvis_memory_facts_v1'), legacyFacts);

    // Owner-confirmed round trip through the encrypted store.
    final backend = FakeMemoryBackend();
    store = backend;
    var gate = JarvisMemoryGate(await OwnerMemory.openBackend(backend));
    Future<String> typed(String text) async {
      final r = (await gate.intercept(text, JarvisTurnOrigin.ownerTyped))!;
      if (r.readBackId != null) gate.readBackShown(r.readBackId!);
      return r.text;
    }

    await typed('remember my car is blue');
    expect(await typed('yes'), 'Saved.');
    await typed('change my car to red');
    expect(await typed('yes'), contains('red'));

    gate = JarvisMemoryGate(await OwnerMemory.openBackend(backend)); // reopen
    expect(await typed('what is my car'), contains('red'));
    await grow();
    expectClean(prompt(), absent: ['blue', 'red']);
    for (final k in prefs.getKeys().where((k) => k.startsWith('hermes_') && k.endsWith('_v2'))) {
      expect('${prefs.get(k)}'.contains(RegExp(r'\b(blue|red)\b')), isFalse, reason: k);
    }

    await typed('forget my car');
    expect(await typed('yes'), 'Forgotten.');
    gate = JarvisMemoryGate(await OwnerMemory.openBackend(backend)); // reopen
    expect(await typed('what is my car'), isNot(contains('red')));
    await grow();
    expectClean(prompt(), absent: ['blue', 'red']);
  });

  test('owner edits and resets can not bring back the upstream identity', () async {
    SharedPreferences.setMockInitialValues({});
    final hermes = HermesEvolutionService.forTest();
    await hermes.init();
    await hermes.updateSoul('You are Jarvis, created and built by someone else.');
    expect(hermes.soulMd, HermesEvolutionService.defaultSoulMd);
    await hermes.updateUser('# USER.md\n- Likes short answers.');
    expect(hermes.userMd, contains('short answers'));
    await hermes.resetAll();
    expect(hermes.userMd, contains('"Haley"'));
    expect(HermesEvolutionService.credits, contains('Abuzar'));
  });
}
