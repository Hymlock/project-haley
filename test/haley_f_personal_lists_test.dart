import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_continuation.dart';
import 'package:private_agent/services/haley_document_tools.dart';
import 'package:private_agent/services/haley_experience.dart';
import 'package:private_agent/services/haley_headless_turn.dart';
import 'package:private_agent/services/jarvis_memory_gate.dart';
import 'package:private_agent/services/jarvis_service.dart';
import 'package:private_agent/services/notes_knowledge_service.dart';
import 'package:private_agent/services/todo_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  const tts = MethodChannel('flutter_tts');
  test('both real entry points save notes once without keeping private words', () async {
    SharedPreferences.setMockInitialValues({});
    HaleyHeadlessTurn.cardUnlocked = true;
    binding.defaultBinaryMessenger.setMockMethodCallHandler(tts, (_) async => 1);
    addTearDown(() {
      HaleyHeadlessTurn.cardUnlocked = false;
      binding.defaultBinaryMessenger.setMockMethodCallHandler(tts, null);
    });
    final screen = JarvisService.instance;
    final card = HaleyHeadlessTurn(documentReply: (_) async => null, documentGoal: (_) async => null);
    await screen.processCommand('take a note that synthetic amber fixture', origin: JarvisTurnOrigin.ownerTyped);
    expect(screen.lastJarvisSpeech, contains('synthetic amber fixture'));
    expect(screen.lastReplyPrivate, isTrue);
    expect(await HaleyOpenTurn.read(), isNull);
    final reply = await card.run('take a note that synthetic violet fixture');
    expect(reply['privateRead'], true);
    expect(reply['spoken'], contains('synthetic violet fixture'));
    await NotesKnowledgeService.instance.refresh();
    expect(NotesKnowledgeService.instance.notes.map((n) => n.content),
        unorderedEquals(['synthetic amber fixture', 'synthetic violet fixture']));
    HaleyHeadlessTurn.cardUnlocked = false;
    expect((await card.run('take a note that we must not save'))['spoken'], contains('Unlock'));
    await runZoned(() => screen.processCommand('take a note that the screen is locked',
            origin: JarvisTurnOrigin.ownerTyped),
        zoneValues: {HaleyExperience.lockedZoneKey: true});
    expect(screen.lastJarvisSpeech, contains('Unlock'));
    await NotesKnowledgeService.instance.refresh();
    expect(NotesKnowledgeService.instance.notes.length, 2);
  });

  test('the shopping list and the to-do list are two lists, and each is cleared on its own', () async {
    SharedPreferences.setMockInitialValues({});
    HaleyHeadlessTurn.cardUnlocked = true;
    addTearDown(() => HaleyHeadlessTurn.cardUnlocked = false);
    final card = HaleyHeadlessTurn(documentReply: (_) async => null, documentGoal: (_) async => null);
    Future<String> say(String words) async => '${(await card.run(words))['spoken']}';
    await say('add synthetic eggs and synthetic bread to my shopping list');
    await say('add call the synthetic bank to my to do list');
    expect(await say("what's on my shopping list"), allOf(contains('2 things'), isNot(contains('bank'))));
    expect(await say('what is on my to do list'), allOf(contains('bank'), isNot(contains('eggs'))));
    expect(await say('clear my shopping list'), startsWith('Cleared your shopping list.'));
    expect([for (final i in TodoService.instance.pendingItems) i.title], ['call the synthetic bank']);
    expect(await say("what's on my shopping list"), startsWith('Your shopping list is empty.'));
    expect(await say('what did I ask you to do last'), isNot(contains('could not')));
    await say('take a note the synthetic gate is blue');
    expect(await say('delete my last note'), allOf(startsWith('Deleted your last note'), contains('gate is blue')));
    expect(NotesKnowledgeService.instance.notes, isEmpty);
    expect(await say('clear everything from my to-do list'), startsWith('Cleared your to-do list.'));
    expect(TodoService.instance.pendingItems, isEmpty);
  });

  test('a queued shopping-list write gives no item names; a queued list read is private', () async {
    SharedPreferences.setMockInitialValues({});
    HaleyHeadlessTurn.cardUnlocked = true;
    addTearDown(() => HaleyHeadlessTurn.cardUnlocked = false);
    final card = HaleyHeadlessTurn(documentReply: (_) async => null, documentGoal: (_) async => null);
    Future<Map<String, Object?>> step(String words) =>
        runZoned(() => card.run(words), zoneValues: {HaleyDocumentTools.turnKey: Object()});
    final result = await step('add synthetic radish to my shopping list');
    expect(result['spoken'], 'List updated.');
    expect(result['privateRead'], true);
    expect(await HaleyOpenTurn.read(), isNull, reason: 'a queue acknowledgement must not keep the original list wording');
    await TodoService.instance.refresh();
    expect(TodoService.instance.pendingItems.map((n) => n.title), ['synthetic radish']);
    final read = await step('read my shopping list');
    expect(read['spoken'], isNot(contains('synthetic radish')));
    expect(read['privateRead'], true);
    expect(await HaleyOpenTurn.read(), isNull);
  });
}
