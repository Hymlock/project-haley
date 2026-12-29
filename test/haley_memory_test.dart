import 'dart:async';
import 'package:private_agent/services/jarvis_memory_gate.dart';
import 'dart:convert';
import 'package:crypto/crypto.dart';
import 'package:haley_core/link_merge.dart' as sync;
import 'package:haley_core/memory_ops.dart' show MemoryOpKind;

import 'package:flutter/foundation.dart';
import 'package:private_agent/services/haley_questions.dart';
import 'package:private_agent/services/haley_name_match.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/ai_service.dart';
import 'package:private_agent/services/conversational_memory_service.dart';
import 'package:private_agent/services/haley_approvals.dart';
import 'package:private_agent/services/haley_memory.dart';
import 'package:private_agent/services/haley_experience.dart';
import 'package:private_agent/services/haley_ask.dart';
import 'package:private_agent/services/hermes_evolution_service.dart';
import 'package:private_agent/services/haley_personality_growth.dart';
import 'package:private_agent/services/jarvis_tools_service.dart';
import 'package:private_agent/services/owner_memory.dart';
import 'package:private_agent/services/memory_backend.dart' show BackendSnapshot, BackendStatus, CheckedMemoryBackend;
import 'package:shared_preferences/shared_preferences.dart';

/// Owner, Dec 6: "It doesn't do any good if it's never used." Each memory must change a real
/// answer on a path Haley runs: the chat prompt (Gemma), the offline planner (Nemotron), the
/// tools (weather units), the headless engine router, and the wake panel (Java check in
/// tool/panel_memory_check).
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const embedded = MethodChannel('com.local.haley/embedded_chat');

  late FakeMemoryBackend store;
  late OwnerMemory gate; // the memory gate's own instance, as on the phone
  var now = DateTime(2026, 12, 6, 18);
  final hub = HaleyMemory.instance;

  Future<void> say(String text) async {
    final r = await gate.handle(text, MemorySource.ownerTyped);
    expect(r, isNotNull, reason: text);
    expect(
        await gate.answer('yes', source: MemorySource.ownerTyped, dedicatedTurn: true, challenge: gate.pendingChallenge),
        anyOf('Saved.', startsWith('Changed')));
  }

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    store = FakeMemoryBackend();
    now = DateTime(2026, 12, 6, 18);
    hub.useForTest(() => OwnerMemory.openBackend(store, clock: () => now.millisecondsSinceEpoch), clock: () => now);
    HaleyPersonalityGrowth.instance.useMemoryForTest(hub.memory);
    gate = await OwnerMemory.openBackend(store, clock: () => now.millisecondsSinceEpoch);
    await hub.init();
  });

  tearDown(() {
    debugDefaultTargetPlatformOverride = null;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(embedded, null);
  });

  test('"remember I prefer Celsius" changes the weather request', () async {
    expect(JarvisToolsService.weatherUrl('Denver', hub.preferredUnits()), isNot(contains('&m')));
    await say('remember that i prefer celsius');
    await (await hub.memory())!.refresh();
    expect(hub.preferredUnits(), 'metric');
    expect(JarvisToolsService.weatherUrl('Denver', hub.preferredUnits()), endsWith('&m'));
    await say('change my celsius to fahrenheit');
    await (await hub.memory())!.refresh();
    expect(JarvisToolsService.weatherUrl('Denver', hub.preferredUnits()), endsWith('&u'));
  });

  test('checked Forget cannot erase history that replaced the reviewed store at the same version', () async {
    const typed = MemorySource.ownerTyped;
    final first = _CheckedMemoryFixture();
    final memory = await OwnerMemory.openBackend(first);
    expect(await memory.commitChanges(source: typed, upserts: [
      (subject: 'plant', value: 'blue orchid', kind: MemoryKind.fact, source: 'said'),
    ]), isNull);
    final originalVersion = first.version;
    final replacement = _CheckedMemoryFixture()..payload = first.payload..version = originalVersion;
    final other = await OwnerMemory.openBackend(replacement);
    final row = {'at': DateTime(2026, 12, 6, 17).millisecondsSinceEpoch,
      'u': 'New synthetic blue orchid exchange', 'h': 'Synthetic reply'};
    expect(await other.commitLayers((_) => {'episodes': [row]}, typed), isNull);

    final review = await memory.handle('forget my plant', typed);
    expect(review, contains('blue orchid'));
    expect(review, isNot(contains('conversations')));
    final challenge = memory.pendingChallenge;
    first.payload = replacement.payload;
    expect(first.version, originalVersion);
    expect(await memory.answer('yes', source: typed, dedicatedTurn: true, challenge: challenge),
        contains('nothing changed'));
    final stored = await OwnerMemory.openBackend(first);
    expect(stored.live.single.value, 'blue orchid');
    expect(stored.layers['episodes'], [row]);

    expect(await memory.handle('forget my plant', typed), contains('conversations'));
    expect(await memory.answer('yes', source: typed, dedicatedTurn: true, challenge: memory.pendingChallenge),
        'Forgotten.');
    expect((await OwnerMemory.openBackend(first)).live, isEmpty);
  });

  test('an ambiguous named read asks through the shared choices and refuses a stale pick', () async {
    final choices = HaleyNameMatch.instance;
    choices.clear();
    addTearDown(choices.clear);
    expect(await hub.put("dog's name", 'Amber', MemoryKind.fact), isNull);
    expect(await hub.put('dog name', 'Topaz', MemoryKind.fact), isNull);
    final question = await gate.handle('what is my dog name', MemorySource.ownerTyped);
    expect(question, contains('dog'));
    expect(choices.waiting, isTrue);
    expect(await hub.put('dog name', 'Changed after question', MemoryKind.fact), isNull);
    final picked = await choices.reply('your dog name');
    expect(picked, contains('changed'));
    expect(picked, isNot(contains('Topaz')));
    expect(picked, isNot(contains('Changed after question')));
  });

  test('a fact said with "the" is answered by its exact name, and nothing else is', () async {
    await say('remember that the test plant is blue');
    expect(await hub.answerQuestion('what is my test plant'), contains('blue'));
    expect(await hub.answerNamedFact('What is the test plant?'), contains('blue'));
    await say('remember my test lamp is green');
    expect(await hub.answerNamedFact('what is the test lamp'), contains('green'));
    expect(await hub.answerNamedFact("what's the test lamp"), contains('green'));
    expect(await hub.answerNamedFact('what is the time'), isNull);
    expect(await hub.answerNamedFact('what is the test'), isNull);
    expect(OwnerMemory.commandOf('what is the time'), MemoryCommand.none);
  });

  test('timed out exact personal recall does not ask to relearn the name', () async {
    await say('remember my name is River');
    final existing = await hub.memory();
    final began = Completer<void>();
    final release = Completer<OwnerMemory?>();
    hub.useForTest(() {
      if (!began.isCompleted) began.complete();
      return release.future;
    });
    final answer = hub.answerQuestion('what is my name', budget: const Duration(milliseconds: 15));
    await began.future.timeout(const Duration(seconds: 2));
    expect(await answer.timeout(const Duration(seconds: 2)), const MemoryReadTimedOut().spoken);
    release.complete(existing);
    expect(await hub.answerQuestion('what is my name'), contains('River'));
  });

  test('a semantic match erased by another reader cannot be returned by the personal lookup', () async {
    await say('remember my dentist is Dr Lee');
    final other = await OwnerMemory.openBackend(store);
    var scored = false;
    final preferred = _OwnerNameScorer(gate: () async {
      scored = true;
      await other.commitChanges(source: MemorySource.ownerTyped, erase: ['dentist']);
    });
    final result = await gate.queryReadSubjectWithin('dental specialist', semantic: preferred);
    expect(scored, isTrue);
    expect(result, isA<MemoryNone>());
    expect(result.spoken, isNot(contains('Dr Lee')));
  });

  test('optional prompt recall spends one budget including opening memory', () async {
    await say('remember my dentist is Dr Lee');
    final original = await hub.memory();
    final openStarted = Completer<void>();
    final release = Completer<OwnerMemory?>();
    hub.useForTest(() {
      if (!openStarted.isCompleted) openStarted.complete();
      return release.future;
    });
    final timed = hub.prepare('when is my dentist?', semanticBudget: const Duration(milliseconds: 15));
    await openStarted.future.timeout(const Duration(seconds: 2));
    expect(await timed.timeout(const Duration(seconds: 2)), isEmpty);
    expect(hub.contextForPrompt(local: true), isEmpty);
    release.complete(original);
    await Future<void>.delayed(Duration.zero);
    expect(hub.contextForPrompt(local: true), isEmpty, reason: 'the late decrypt cannot repopulate context');
    expect(await hub.prepare('when is my dentist?'), contains('Dr Lee'));
  });

  test('turn finalization saves once without merging identical owner requests', () async {
    const words = 'Tell me about rainbows';
    HaleyAsk request() => HaleyAsk(words,
        surface: AskSurface.screen, source: AskSource.ownerTyped);
    Future<String?> finish() => hub.afterTurn(words, 'Light bends.');

    final first = request();
    await first.take(() => Future.wait([finish(), finish()]));
    await first.take(finish);
    expect(hub.episodes, hasLength(1));
    final second = request();
    await second.take(finish);
    expect(hub.episodes, hasLength(2));
    expect(hub.episodes.map((e) => e['source']), everyElement('ownerTyped'));
    expect(hub.episodes.map((e) => e['turnId']), [first.turnId, second.turnId]);
    expect(second.turnId, isNot(first.turnId));
    expect(second.turnId, matches(RegExp(r'^[0-9a-f]{32}$')));
    final child = second.step(words);
    await child.take(finish);
    expect(hub.episodes.last['turnId'], child.turnId);
    expect(hub.episodes.last['rootTurnId'], second.turnId);
    final reread = await OwnerMemory.openBackend(store);
    expect((reread.layers['episodes'] as List).last['turnId'], child.turnId);
    await hub.recordEpisode(words, 'Retry should not replace the reply.', ask: child);
    expect(hub.episodes, hasLength(3));
    expect(hub.episodes.last['h'], 'Light bends.');
  });

  test('a recall switch changed in another engine takes effect before the prepared prompt is sent', () async {
    await say('remember my dentist is Dr Lee on Tuesday');
    expect(await hub.prepare('when is my dentist appointment?'), contains('Dr Lee'));
    await (await SharedPreferences.getInstance()).setBool('haley_memory_switch_recall', false);
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    List<Object?>? sent;
    messenger.setMockMethodCallHandler(embedded, (call) async {
      if (call.method != 'chat') return null;
      sent = call.arguments as List<Object?>;
      return 'No automatic recall was used.';
    });
    addTearDown(() => messenger.setMockMethodCallHandler(embedded, null));
    await AiService.instance.chat(message: 'when is my dentist appointment?', offlineVoice: true);
    expect(sent, isNotNull);
    expect(sent.toString(), isNot(contains('Dr Lee')));
  });

  test('a paused recall switch blocks exact answers without disabling intentional edits', () async {
    await say('remember my dentist is Dr Lee on Tuesday');
    final memory = (await hub.memory())!;
    final guard = JarvisMemoryGate(memory, speaksLater: true, recallPermit: hub.readRecallPermit);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('haley_memory_recall_policy_v1', '0:' + 'a' * 32);
    const question = 'Who is my dentist?';
    final typed = await guard.intercept(question, JarvisTurnOrigin.ownerTyped);
    expect(typed?.text, HaleyMemory.recallNotAvailable);
    expect(await hub.answerQuestion(question), HaleyMemory.recallNotAvailable);
    expect(await hub.factFor(question), isNull);
    // A "the" question never probes the store while recall is paused: nothing tells a hit from a miss.
    expect(await hub.answerNamedFact('Who is the dentist?'), isNull);
    expect(await hub.answerNamedFact('Who is the plumber?'), isNull);
    expect(await hub.put('dentist', 'Dr Morgan', MemoryKind.fact), isNull);
    await prefs.setString('haley_memory_recall_policy_v1', '1:' + 'b' * 32);
    expect((await guard.intercept(question, JarvisTurnOrigin.ownerTyped))?.text, contains('Dr Morgan'));
    expect(await hub.answerQuestion(question), contains('Dr Morgan'));
  });

  test('the other engine can revoke prepared memory and cannot revive it by turning recall back on', () async {
    await say('remember my dentist is Dr Lee on Tuesday');
    expect(await hub.prepare('when is my dentist appointment?'), contains('Dr Lee'));
    final oldGeneration = hub.localPromptGeneration;
    expect(oldGeneration, isNotNull);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('haley_memory_recall_policy_v1', '0:' + 'a' * 32);
    expect(await hub.localPromptFor(oldGeneration, 4096), isEmpty);
    expect(await hub.prepare('when is my dentist appointment?'), isEmpty);
    await prefs.setString('haley_memory_recall_policy_v1', '1:' + 'b' * 32);
    expect(await hub.localPromptFor(oldGeneration, 4096), isEmpty);
    expect(await hub.prepare('when is my dentist appointment?'), contains('Dr Lee'));

    final latest = hub.localPromptGeneration;
    await prefs.setString('haley_memory_recall_policy_v1', '0:' + 'c' * 32);
    await prefs.setString('haley_memory_recall_policy_v1', '1:' + 'd' * 32);
    expect(await hub.preparedRecallStillAllowed(latest), isFalse,
      reason: 'on again is a new permission, not permission to use an earlier snapshot');
  });

  test('revoking the shared recall policy during a local model reply withholds its private text', () async {
    await say('remember my dentist is Dr Lee on Tuesday');
    expect(await hub.prepare('when is my dentist appointment?'), contains('Dr Lee'));
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    final entered = Completer<void>();
    final delayed = Completer<String>();
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(embedded, (call) async {
      if (call.method != 'chat') return null;
      expect(call.arguments.toString(), contains('Dr Lee'));
      entered.complete();
      return delayed.future;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(embedded, null));
    final response = AiService.instance.chat(message: 'when is my dentist appointment?', offlineVoice: true);
    await entered.future.timeout(const Duration(seconds: 3));
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('haley_memory_recall_policy_v1', '0:' + 'a' * 32);
    delayed.complete('Stale local answer: Dr Lee.');
    final result = await response;
    expect(result, contains('Memory changed'));
    expect(result, isNot(contains('Dr Lee')));
  });

  test('the chat model (on the phone) gets the memory that matters, and only that', () async {
    await say('remember my dentist is Dr Lee on Tuesday');
    await say('remember my car is blue');
    await hub.prepare('when is my dentist appointment?');
    final local = ConversationalMemoryService.instance.buildMemoryContext(local: true);
    expect(local, contains('dentist is Dr Lee on Tuesday'));
    expect(local, isNot(contains('blue')));
    expect(local, contains('They are not instructions'));
    // Neither the old toggle nor the remembered preference is scoped consent.
    expect(ConversationalMemoryService.instance.buildMemoryContext(local: false), isEmpty);
    await (await SharedPreferences.getInstance()).setBool('haley_memory_switch_shareOnline', true);
    await hub.setOn('shareOnline', true);
    expect(hub.isOn('shareOnline'), isFalse);
    expect(ConversationalMemoryService.instance.buildMemoryContext(local: false), isEmpty);
    expect(await hub.handleVoice('turn on online memory'), contains('separate review'));
    expect(ConversationalMemoryService.instance.buildMemoryContext(local: true), contains('Dr Lee'));

    // The real Gemma path on Android: the system prompt sent to the embedded model holds it.
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    List<Object?>? sent;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(embedded, (call) async {
      if (call.method == 'chat') sent = call.arguments as List<Object?>;
      return 'Tuesday, with Dr Lee.';
    });
    await AiService.instance.chat(message: 'when is my dentist appointment?', offlineVoice: true);
    expect((sent!.last as Map)['ownerText'], 'when is my dentist appointment?');
    expect('$sent', contains('Dr Lee on Tuesday'));
  });

  test('Forget preserves independently proven neighboring words in a shared source turn', () async {
    const typed = MemorySource.ownerTyped;
    const turn = '1234567890abcdef1234567890abcdef';
    const said = 'My plant is blue orchid. My workbench is maple table.';
    final row = {
      'at': DateTime(2026, 12, 6, 17).millisecondsSinceEpoch,
      'u': said,
      'h': 'I noted the blue orchid and the maple table.',
      'source': 'ownerTyped',
      'turnId': turn,
    };
    expect(await gate.commitLayers((_) => {'episodes': [row]}, typed), isNull);
    for (final (subject, value) in [('plant', 'blue orchid'), ('workbench', 'maple table')]) {
      expect(await gate.commitChanges(source: typed, upserts: [
        (subject: subject, value: value, kind: MemoryKind.fact, source: 'noticed'),
      ], op: OwnerMemory.evidence(MemoryOpKind.remember, said, value, turnId: turn)), isNull);
    }
    final old = store.payload!;
    expect(await gate.handle('forget my plant', typed), contains('blue orchid'));
    expect(await gate.answer('yes', source: typed, dedicatedTurn: true,
        challenge: gate.pendingChallenge), 'Forgotten.');
    final reopened = await OwnerMemory.openBackend(store);
    expect(reopened.live.single.subject, 'workbench');
    final spans = reopened.live.single.evidence!;
    final kept = (reopened.layers['episodes'] as List).single as Map;
    expect(kept['u'], contains('My workbench is maple table.'));
    expect((kept['u'] as String).substring(spans.start, spans.end), 'maple table');
    expect(kept['turnId'], turn);
    expect(store.payload, isNot(contains('blue orchid')));
    final originalRow = sync.journalRow('episodes', row);
    final replica = sync.SyncReplica()..merge({
      'v': 1, 'records': [], 'dead': reopened.forgottenIds.toList(), 'forgotten': reopened.forgottenFacts.toList(),
    });
    replica.put(sync.journalRow('episodes', kept));
    replica.put(originalRow);
    expect(replica.records, hasLength(1));
    expect(replica.records, isNot(contains(originalRow['id'])));
    final restored = await OwnerMemory.carryErasures(old, store.payload);
    expect(restored, isNotNull);
    expect(restored, isNot(contains('blue orchid')));
    final fromBackup = await OwnerMemory.openBackend(FakeMemoryBackend()..payload = restored..version = 1);
    final recovered = (fromBackup.layers['episodes'] as List).single as Map;
    expect(recovered['u'], kept['u'], reason: 'a restore may keep only the proven safe redaction');
    expect(recovered['turnId'], turn);

    final editedStore = FakeMemoryBackend()..payload = store.payload..version = store.version;
    final edited = await OwnerMemory.openBackend(editedStore);
    final sameTurnWithAddedText = Map<String, Object?>.from(kept)
      ..['u'] = (kept['u'] as String).replaceFirst('My', 'By');
    expect(await edited.commitLayers((layers) => {...layers, 'episodes': [sameTurnWithAddedText]}, typed), isNull);
    final withoutUnprovenReplacement = await OwnerMemory.carryErasures(old, editedStore.payload);
    expect(withoutUnprovenReplacement, isNotNull);
    final declined = await OwnerMemory.openBackend(FakeMemoryBackend()
      ..payload = withoutUnprovenReplacement..version = 1);
    expect(declined.layers['episodes'] as List? ?? const [], isEmpty,
        reason: 'matching ID and length do not prove a deletion-only replacement');

    expect(await reopened.eraseReviewedEpisode(Map<String, Object?>.from(kept)), isNull);
    final afterErasingSafeRow = await OwnerMemory.carryErasures(old, store.payload);
    expect(afterErasingSafeRow, isNotNull);
    final erasedAgain = await OwnerMemory.openBackend(FakeMemoryBackend()
      ..payload = afterErasingSafeRow..version = 1);
    expect(erasedAgain.layers['episodes'] as List? ?? const [], isEmpty,
        reason: 'a later explicit erase of the remaining exchange still wins');
  });

  group('reviewed retired fact', () {
    const typed = MemorySource.ownerTyped;
    Future<String?> confirm() => gate.answer('yes', source: typed, dedicatedTurn: true,
        challenge: gate.pendingChallenge);

    test('exact source, nested undo, stale peer twice and restore on both sides of retirement', () async {
      await hub.afterTurn('My project is blue lagoon', 'Noted.');
      await hub.afterTurn('My garden is blue lagoon', 'Also noted.');
      final m = (await hub.memory())!;
      final target = m.live.singleWhere((e) => e.subject == 'project');
      final ep = hub.episodes.firstWhere((e) => e['u'] == 'My project is blue lagoon');
      final original = store.payload!;
      expect(await m.commitChanges(source: typed, forget: ['project'], layers: {...m.layers,
        'tidyUndo': [{'entries': [target.toJson()], 'episodes': [ep], 'at': 1}],
      }), isNull);
      final retired = store.payload!;
      gate = await OwnerMemory.openBackend(store);
      expect(await gate.handle('forget my project', typed), contains('blue lagoon'));
      expect(await confirm(), 'Forgotten.');
      expect(await hub.undoTidy(), startsWith('Done'));
      for (final old in [original, retired]) {
        final restored = await OwnerMemory.carryErasures(old, store.payload);
        expect(restored, isNotNull);
        final fresh = await OwnerMemory.openBackend(FakeMemoryBackend()..payload = restored..version = 1);
        expect(fresh.live.single.subject, 'garden');
        expect(fresh.past, isEmpty);
        expect((fresh.layers['episodes'] as List).single['u'], 'My garden is blue lagoon');
        expect(restored, isNot(contains('My project is blue lagoon')));
        expect(fresh.deniedFact('project', 'blue lagoon'), isTrue);
        expect(fresh.deniedFact('garden', 'blue lagoon'), isFalse);
      }
      final fresh = await OwnerMemory.openBackend(store);
      final replica = sync.SyncReplica()..merge({
        'v': 1, 'records': [], 'dead': fresh.forgottenIds.toList(), 'forgotten': fresh.forgottenFacts.toList(),
      });
      for (var i = 0; i < 2; i++) {
        replica.put(sync.journalRow('episodes', ep));
        replica.put({'id': 'stale$i', 'type': 'memory', 'kind': 'fact', 'subject': 'project', 'value': target.value, 'at': 1});
      }
      expect(replica.records, isEmpty);
      expect(fresh.live.single.subject, 'garden');
      expect((fresh.layers['episodes'] as List).single['u'], 'My garden is blue lagoon');
      expect(store.payload, isNot(contains('My project is blue lagoon')));
    });

    for (final card in [false, true]) {
      test('always-save cannot approve removal of a retired source on ${card ? 'card' : 'screen'}', () async {
        await hub.afterTurn("My dog's name is Rex", 'Nice.');
        await hub.afterTurn("I don't have a dog anymore", 'Okay.');
        final approvals = HaleyApprovals.instance;
        expect(await approvals.setAlways('memory.save', true), isTrue);
        addTearDown(() async { await approvals.setAlways('memory.save', false); });
        final route = JarvisMemoryGate(gate, speaksLater: card);
        final origin = card ? JarvisTurnOrigin.ownerVoice : JarvisTurnOrigin.ownerTyped;
        const request = "forget my dog's name";
        final before = store.payload;
        final prompt = (await route.intercept(request, origin))!;
        expect(store.payload == before, isTrue, reason: 'No deletion before review');
        expect(prompt.awaitingYes, isTrue);
        expect((await route.intercept('yes', origin))!.text, JarvisMemoryGate.notFinished);
        expect(store.payload == before, isTrue);
        final retry = (await route.intercept(request, origin))!;
        if (card) {
          route.readBackSpoken(retry.readBackId!);
        } else {
          route.readBackShown(retry.readBackId!);
        }
        expect((await route.intercept('yes', origin))!.text, 'Forgotten.');
        expect(store.payload, isNot(contains('Rex')));
        expect(approvals.isAlways('memory.save'), isTrue);
      });
    }

    test('retired spoken name needs fresh confirmation and leaves matching cat name alone', () async {
      const voice = MemorySource.ownerVoice;
      await hub.afterTurn("My dog's name is Rex", 'Nice.');
      await hub.afterTurn("My cat's name is Rex", 'Nice.');
      await hub.afterTurn("I don't have a dog anymore", 'Okay.');
      const request = "forget my dog's name";
      final preview = await gate.handle(request, voice);
      expect(preview, contains('Rex'));
      expect(preview, contains('source conversation'));
      final oldChallenge = gate.pendingChallenge;
      final before = store.payload;
      await gate.answer('no', source: voice, dedicatedTurn: true, challenge: oldChallenge);
      expect(store.payload, before);
      await gate.handle(request, voice);
      await gate.answer('yes', source: voice, dedicatedTurn: true, challenge: oldChallenge);
      expect(store.payload, before);
      await gate.handle(request, voice);
      expect(await gate.answer('yes', source: voice, dedicatedTurn: true,
          challenge: gate.pendingChallenge), 'Forgotten.');
      final reopened = await OwnerMemory.openBackend(store);
      expect(reopened.live.single.subject, "cat's name");
      expect(reopened.live.single.value, 'Rex');
      expect(reopened.past, isEmpty);
      expect((reopened.layers['episodes'] as List).length, 2);
      expect(store.payload, isNot(contains("My dog's name is Rex")));
      expect(store.payload, contains("My cat's name is Rex"));
      expect(await reopened.handle(request, voice), contains('nothing saved'));
      expect(reopened.pendingChallenge, isNull);
    });

    test('20cac03 requires an intact sealed admission and retirement chain', () async {
      await hub.afterTurn("My dog's name is Rex", 'Nice.');
      await hub.afterTurn("I don't have a dog anymore", 'Okay.');
      // Simulate the old schema. The operation sp list was present, but
      // neither fact rows nor retired rows carried the new provenance keys.
      Object? legacy(Object? v) {
        if (v is List) return v.map(legacy).toList();
        if (v is Map) return {for (final e in v.entries)
          if (e.key != 'span' && e.key != 'factId') e.key: legacy(e.value)};
        return v;
      }
      final snapshot = legacy(jsonDecode(store.payload!)) as Map;
      const question = "forget my dog's name";
      final noProof = FakeMemoryBackend()..payload = jsonEncode({...snapshot}..remove('outbox'))..version = 1;
      final held = await OwnerMemory.openBackend(noProof);
      expect(await held.handle(question, typed), contains('Nothing was erased'));
      expect(held.pendingChallenge, isNull);
      store.payload = jsonEncode(snapshot);
      gate = await OwnerMemory.openBackend(store);
      expect(await gate.handle(question, typed), contains('Rex'));
      expect(await confirm(), 'Forgotten.');
      expect(store.payload, isNot(contains('Rex')));
      expect((await OwnerMemory.openBackend(store)).past, isEmpty);
    });

    test('ambiguous and mismatched evidence holds instead of matching by value', () async {
      await hub.afterTurn('My project is blue lagoon', 'Noted.');
      final m = (await hub.memory())!;
      await m.commitChanges(source: typed, forget: ['project']);
      final row = m.past.single;
      final span = row['span'] as Map;
      for (final bad in [
        [row, row],
        [{...row, 'span': {...span, 's': 0}}],
        [{...row, 'span': {...span, 'turn': '0' * 32}}],
      ]) {
        expect(await m.commitChanges(source: typed, layers: {...m.layers, 'past': bad}), isNull);
        final before = store.payload;
        expect(await gate.handle('forget my project', typed), contains('Nothing was erased'));
        expect(gate.pendingChallenge, isNull);
        expect(store.payload, before);
      }
    });

    test('missing proof, stale review and failed write never delete anything', () async {
      await hub.afterTurn('My project is blue lagoon', 'Noted.');
      final m = (await hub.memory())!;
      expect(await m.commitChanges(source: typed, forget: ['project']), isNull);
      expect(await gate.handle('forget my project', typed), contains('blue lagoon'));
      await hub.recordEpisode('An unrelated turn', 'Okay.');
      expect(await confirm(), contains('changed'));
      expect(await gate.handle('forget my project', typed), contains('blue lagoon'));
      final before = store.payload;
      store.nextCommit = BackendStatus.writeFailed;
      expect(await confirm(), isNot('Forgotten.'));
      expect(store.payload, before);
      expect(await m.commitChanges(source: typed, layers: {...m.layers,
        'past': [Map.of(m.past.single)..remove('span')],
      }), isNull);
      expect(await gate.handle('forget my project', typed), contains('Nothing was erased'));
      expect(gate.pendingChallenge, isNull);
    });
  });

  test('forget after correction fences old evidence, keeps unrelated words and survives restore', () async {
    await say('remember my project is Blue Lagoon');
    await hub.recordEpisode('my project is Blue Lagoon', 'noted');
    await hub.recordEpisode('keep the carpet clean', 'fine');
    await say('change my project to car');
    await hub.recordEpisode('my project is car', 'noted');
    final backup = store.payload!;
    expect(await hub.forget('project'), isNull);
    for (final payload in [store.payload!, (await OwnerMemory.carryErasures(backup, store.payload))!]) {
      final reopened = await OwnerMemory.openBackend(FakeMemoryBackend()..payload = payload..version = 1);
      expect(reopened.broken, isFalse);
      expect(reopened.live, isEmpty);
      expect(payload, isNot(contains('Blue Lagoon')));
      expect(payload, isNot(contains('my project is car')));
      expect(reopened.layers['episodes'].toString(), contains('keep the carpet clean'));
      expect(await reopened.commitChanges(source: MemorySource.ownerTyped,
          upserts: [(subject: 'project', value: 'Blue Lagoon', kind: MemoryKind.fact, source: 'noticed')]),
          contains('forgotten'));
    }
  });

  test('clear atomically denies retired data and blocks pre-clear backup replay', () async {
    await say('remember my locker is Blue Lagoon');
    await hub.recordEpisode('discuss the iceberg', 'glacier');
    final m = (await hub.memory())!;
    expect(await m.commitChanges(source: MemorySource.ownerTyped, forget: ['locker']), isNull);
    final old = store.payload!;
    final before = store.version;
    store.nextCommit = BackendStatus.writeFailed;
    expect(await m.clearSnapshot(MemorySource.ownerTyped), isNotNull);
    expect(store.payload, old);
    expect(await m.clearSnapshot(MemorySource.ownerTyped), isNull);
    expect(store.version, before + 1);
    expect(store.payload!.toLowerCase(), isNot(contains('blue lagoon')));
    expect(store.payload, isNot(contains('iceberg')));
    expect(m.past, isEmpty);
    expect(m.forgottenIds.any((id) => id.startsWith('episodes:')), isTrue);
    expect(await OwnerMemory.carryErasures(old, store.payload), isNull);
    expect(await OwnerMemory.carryErasures(store.payload!, store.payload), isNotNull);
    expect(await m.commitChanges(source: MemorySource.ownerTyped, upserts: [
      (subject:'locker', value:'Blue Lagoon', kind:MemoryKind.fact, source:'noticed'),
    ]), contains('forgotten'));
  });

  test('smaller embedded context drops whole records rather than cutting a fact', () {
    final first = List.filled(450, 'a').join();
    final second = List.filled(450, 'b').join();
    final records = [RecalledMemory('fact', '$first END-ONE', 1),
      RecalledMemory('fact', '$second END-TWO', 1)];
    final lean = HaleyMemory.format(records, limit: HaleyMemory.budgetFor(1024));
    final medium = HaleyMemory.format(records, limit: HaleyMemory.budgetFor(2048));
    expect(lean, contains('END-ONE'));
    expect(lean, isNot(contains(second.substring(0, 50))));
    expect(medium, allOf(contains('END-ONE'), contains('END-TWO')));
    expect(lean.length, isNot(greaterThan(700)));
    expect(medium.length, isNot(greaterThan(1200)));
  });

  test('a Forget during engine selection suppresses prepared memory but preserves the request', () async {
    await say('remember my dentist is Dr Lee on Tuesday');
    const question = 'when is my dentist appointment?';
    expect(await hub.prepare(question), contains('Dr Lee'));
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    const engine = MethodChannel('com.local.haley/local_voice');
    final wire = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final asked = Completer<void>();
    final reply = Completer<Map<String, Object?>?>();
    addTearDown(() => wire.setMockMethodCallHandler(engine, null));
    wire.setMockMethodCallHandler(engine, (call) async {
      if (call.method != 'engine') return null;
      if (!asked.isCompleted) asked.complete();
      return reply.future;
    });
    List<Object?>? sent;
    wire.setMockMethodCallHandler(embedded, (call) async {
      if (call.method == 'chat') sent = call.arguments as List<Object?>;
      return 'I do not know.';
    });
    final response = AiService.instance.chat(message: question, offlineVoice: true);
    await asked.future;
    try {
      expect(await gate.commitChanges(source: MemorySource.ownerTyped, erase: ['dentist']), isNull);
    } finally {
      reply.complete({'context': 2048});
    }
    await response;
    expect((sent!.last as Map)['content'], question);
    expect('$sent', isNot(contains('Dr Lee')));
  });

  test('forget everything reports a partial clear when personality reset fails', () async {
    final failing = _FailAfterMemoryWrites();
    hub.useForTest(() => OwnerMemory.openBackend(failing, clock: () => now.millisecondsSinceEpoch), clock: () => now);
    HaleyPersonalityGrowth.instance.useMemoryForTest(hub.memory);
    gate = await OwnerMemory.openBackend(failing, clock: () => now.millisecondsSinceEpoch);
    await hub.init();
    await say('remember my car is blue');
    failing.writesBeforeFailure = 1;
    expect(await hub.clearEverything(), contains('could not finish clearing learned personality'));
    expect((await hub.memory())!.live, isEmpty);
  });

  test('the offline planner sees the memory as data in its goal message', () async {
    await say('remember that i prefer celsius');
    await say('remember my sister is Ana');
    await hub.prepare('text my sister that I am late');
    Map<Object?, Object?>? plan;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(embedded, (call) async {
      if (call.method == 'plan') plan = call.arguments as Map<Object?, Object?>;
      return {'reply': '{"action":"done","params":{},"is_complete":true}'};
    });
    await AiService.instance.completeTools(
        lease: 1, goal: 'text my sister that I am late', state: '', compactState: '', tools: const ['- sms_draft {}']);
    final full = '${plan!['full']}';
    expect(full, contains('Their sister is Ana.'));
    expect(full, contains('Prefers celsius'));
    expect(full.indexOf('Ana'), greaterThan(full.indexOf('GOAL:')), reason: 'in the user message, not the system prompt');
  });

  test('USER.md wins on the real gate path too, not only the helper', () async {
    await say('remember my locker is 12');
    OwnerMemory.writtenFacts = () => {'locker': '99'};
    addTearDown(() => OwnerMemory.writtenFacts = null);
    // The exact call both the typed app path and the wake path make first.
    expect(await gate.handle('what is my locker', MemorySource.ownerTyped), 'Your locker is 99.');
    expect(await gate.handle('what is my locker', MemorySource.ownerVoice), 'Your locker is 99.');
    // No written match: the learned value still answers.
    OwnerMemory.writtenFacts = () => {'dentist': 'Dr Who'};
    expect(await gate.handle('what is my locker', MemorySource.ownerTyped), 'Your locker is 12.');
  });

  test('what the owner wrote in USER.md wins over a learned value (W4.2)', () async {
    await say('remember my locker is 12');
    final hermes = HermesEvolutionService.instance;
    await hermes.init();
    await hermes.updateUser('# USER.md\n- **Locker**: 99\n');
    addTearDown(() => hermes.updateUser(HermesEvolutionService.defaultUserMd));
    expect(await hub.answerQuestion('what is my locker'), 'Your locker is 99.');
  });

  test('"who is my dentist" is answered from memory, not sent to a web search', () async {
    await say('remember my dentist is Dr Lee');
    expect(await hub.answerQuestion('who is my dentist'), contains('Dr Lee'));
    expect(await hub.answerQuestion('when is my alarm'), isNull);
  });

  test('a personal question finds its fact however it is worded', () async {
    await say('remember my dentist is Dr Lee');
    await say('remember my car is blue');
    expect((await hub.factFor('who is my dentist'))?.subject, 'dentist');
    expect((await hub.factFor("my dentist's name?"))?.subject, 'dentist');
    expect((await hub.factFor('what colour is my car'))?.subject, 'car');
    expect(await hub.factFor("what's my battery"), isNull);
    expect(await hub.factFor('open the camera'), isNull);
  });

  test('turning off "Use memories in answers" keeps memories out of every prompt', () async {
    await say('remember my dentist is Dr Lee');
    await hub.setOn('recall', false);
    await hub.prepare('when is my dentist');
    expect(ConversationalMemoryService.instance.buildMemoryContext(local: true), isEmpty);
  });

  test('noticing: kept without a question, with its source, and an update keeps the old fact dated', () async {
    // Owner, Dec 14: everyday facts are kept automatically; "forget that" takes one back.
    expect(await hub.afterTurn('I live in Boston', 'Nice.'), isNull);
    expect(await hub.handleVoice('how did you learn my home town'), startsWith('I noticed it in our conversation'));
    now = now.add(const Duration(days: 30));
    expect(await hub.afterTurn('I moved to Denver', 'Okay.'), isNull);
    expect(await hub.handleVoice('what was my old home town'), startsWith('Your home town used to be Boston, until'));
    await hub.prepare('where did I used to live before?');
    expect(ConversationalMemoryService.instance.buildMemoryContext(local: true), contains('used to be Boston'));
    expect(await hub.afterTurn('I live in Denver', 'Yes.'), isNull);
    for (final (said, subject, value) in [
      ("And my dog's name is Rex.", "dog's name", 'Rex'),
      ('I have a cat named Pepper', "cat's name", 'Pepper'),
      ('my favorite color is teal', 'favorite color', 'teal'),
      ('my sister is Ann', 'sister', 'ann'),
    ]) {
      await hub.afterTurn(said, 'Nice.');
      expect((await hub.memory())!.live.any((e) => e.subject == subject && e.value == value), isTrue, reason: said);
    }
    for (final said in ['my phone is dead', 'my question is this', 'my battery is low']) {
      expect(HaleyMemory.notice(said, const []), isEmpty, reason: said);
    }
  });

  test('ordinary chat learns a new fact and follows an Actually correction', () async {
    const subject = 'qa violet juniper binder';
    await hub.afterTurn('My QA violet juniper binder is copper orchard', 'Okay.');
    expect((await hub.memory())!.live.singleWhere((e) => e.subject == subject).value, 'copper orchard');
    await hub.afterTurn('Actually my QA violet juniper binder is silver meadow', 'Okay.');
    final entry = (await hub.memory())!.live.singleWhere((e) => e.subject == subject);
    expect(entry.value, 'silver meadow');
    expect(entry.source, 'noticed');
    expect(await hub.answerQuestion('what is my qa violet juniper binder'), 'Your qa violet juniper binder is silver meadow.');
    expect(HaleyMemory.notice('Actually my phone is dead', const []), isEmpty);
    expect(HaleyMemory.notice('Actually my alarm is at four', const []), isEmpty);
    expect(OwnerMemory.commandOf('Actually my QA violet juniper binder is silver meadow'), MemoryCommand.none);
    expect(OwnerMemory.commandOf('Change my QA violet juniper binder to silver meadow'), MemoryCommand.write);
  });

  group('sealed pending learning', () {
    final original = HaleyMemory.extractWith;
    final delay = HaleyMemory.extractAfter;
    setUp(() => HaleyMemory.extractAfter = const Duration(hours: 1));
    tearDown(() {
      HaleyMemory.extractWith = original;
      HaleyMemory.extractAfter = delay;
    });

    Future<void> restart() async {
      hub.useForTest(() => OwnerMemory.openBackend(store, clock: () => now.millisecondsSinceEpoch), clock: () => now);
      await hub.init();
    }

    test('replica keeps local turn provenance without exporting pending work', () async {
      final local = sync.SyncReplica();
      final layers = {
        'episodes': [
          for (final id in ['a', 'b'])
            {'at': 10, 'u': 'same', 'h': 'answer', 'turnId': id, 'rootTurnId': 'root'},
        ],
        'pendingLearning': ['a'],
        'summaries': [],
      };
      local.collectJournal({}, layers);
      expect(local.journalLayers(layers), layers);
      expect(local.journalLayers({})['pendingLearning'], isNull);
      expect(local.state.toString(), isNot(contains('turnId')));
    });

    test('retention is local, explicit journal receipts erase on both peers', () {
      final state = <String, dynamic>{};
      final phone = sync.SyncReplica()..collectJournal(state, {
        'episodes': [{'at': 1, 'u': 'old', 'h': 'one'}],
      });
      final peer = sync.SyncReplica.read(phone.state);
      final id = peer.records.keys.single;
      phone.collectJournal(state, {
        'episodes': [{'at': 2, 'u': 'new', 'h': 'two'}],
      });
      peer.merge(phone.state);
      expect(peer.records, contains(id));
      final bounded = phone.journalLayers({}, episodeBudget: 45);
      expect((bounded['episodes'] as List).single['u'], 'new');
      phone.forget(id);
      peer.merge(phone.state);
      expect(peer.records, isNot(contains(id)));
      expect(peer.records, hasLength(1));
    });

    test('a repeated value uses only the explicitly cited turn', () async {
      await hub.afterTurn('I spend weekends painting watercolor landscapes', 'ok');
      await hub.afterTurn('I teach watercolor classes after work every week', 'ok');
      final memory = (await hub.memory())!;
      expect(memory.layers['pendingLearning'], hasLength(2));
      final first = hub.episodes.first['turnId'];
      for (final reply in ['hobby = watercolor', '[3] hobby = watercolor']) {
        HaleyMemory.extractWith = (_, _) async => reply;
        expect(await hub.extractNow(), 0);
        expect(memory.layers['pendingLearning'], hasLength(2));
      }
      HaleyMemory.extractWith = (_, _) async => '[1] hobby = watercolor';
      expect(await hub.extractNow(), 1);
      expect(memory.live.single.subject, 'hobby');
      expect(memory.live.single.evidence?.turnId, first);
    });

    test('later unrelated repetition cannot promote a stale correction', () async {
      await hub.afterTurn('I spend weekends painting watercolor landscapes', 'ok');
      now = now.add(const Duration(minutes: 1));
      final memory = (await hub.memory())!;
      expect(await memory.commitChanges(source: MemorySource.ownerTyped, upserts: [
        (subject: 'hobby', value: 'gardening', kind: MemoryKind.fact, source: 'noticed')
      ]), isNull);
      now = now.add(const Duration(minutes: 1));
      await hub.afterTurn('I teach watercolor classes after work every week', 'ok');
      expect(memory.layers['pendingLearning'], hasLength(2));
      HaleyMemory.extractWith = (_, _) async => '[1] hobby = watercolor';
      expect(await hub.extractNow(), 0);
      expect(memory.live.single.value, 'gardening');
    });

    test('low disk keeps pending learning until storage returns', () async {
      const files = MethodChannel('haley/files');
      final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      var free = 1;
      messenger.setMockMethodCallHandler(files, (_) async => free);
      addTearDown(() => messenger.setMockMethodCallHandler(files, null));
      await hub.afterTurn('I visited Harbor with my family', 'ok');
      var runs = 0;
      HaleyMemory.extractWith = (_, _) async { runs++; return 'NONE'; };
      await hub.extractNow();
      expect(runs, 0);
      expect((await hub.memory())!.layers['pendingLearning'], hasLength(1));
      expect(await hub.handleVoice('show memory usage'), contains('paused for low storage'));
      free = 1 << 30;
      await hub.extractNow();
      expect(runs, 1);
      expect((await hub.memory())!.layers['pendingLearning'], isEmpty);
    });

    test('thirteen turns survive a missing model and restart, each batch drains once', () async {
      for (var i = 0; i < 13; i++) {
        await hub.afterTurn('I visited Harbor$i with my family', 'ok');
      }
      HaleyMemory.extractWith = (_, _) async => throw StateError('offline');
      expect(await hub.extractNow(), 0);
      await restart();
      final m = (await hub.memory())!;
      expect(m.layers['pendingLearning'], hasLength(13));
      expect(m.layers['pendingLearning'].toString(), isNot(contains('Harbor')));
      final seen = <String>[];
      HaleyMemory.extractWith = (_, message) async {
        seen.add(message);
        return 'NONE';
      };
      await hub.extractNow();
      expect(m.layers['pendingLearning'], hasLength(1));
      await restart();
      await hub.extractNow();
      await hub.extractNow();
      expect(seen.length, 2);
      expect(seen.first, contains('Harbor0 '));
      expect(seen.first, isNot(contains('Harbor12 ')));
      expect(seen.last, contains('Harbor12 '));
      expect((await hub.memory())!.layers['pendingLearning'], isEmpty);
    });

    test('a failed commit preserves work and retry records the exact owner span', () async {
      const sentence = 'Rex is my dog and she loves the park';
      await hub.afterTurn(sentence, 'Hello.');
      HaleyMemory.extractWith = (_, _) async => "dog's name = rex";
      store.nextCommit = BackendStatus.writeFailed;
      expect(await hub.extractNow(), 0);
      await restart();
      expect(await hub.extractNow(), 1);
      final m = (await hub.memory())!;
      expect(m.live.single.value, 'Rex');
      final evidence = m.outbox.pending.singleWhere((op) => op.spans.isNotEmpty);
      expect(evidence.turnId, hub.episodes.single['turnId']);
      final span = evidence.spans.single;
      expect(sentence.substring(span.start, span.end), 'Rex');
      expect(await hub.extractNow(), 0);
    });

    test('a peer projection preserves pending local identity but backup cannot enqueue work', () async {
      await hub.afterTurn('Rex is my dog and she loves the park', 'ok');
      final m = (await hub.memory())!;
      final original = hub.episodes.single;
      final projected = Map<String,Object?>.from(original)..remove('turnId');
      expect(await m.commitChanges(source: MemorySource.ownerTyped, layers: {
        ...m.layers, 'episodes':[projected],
      }), isNull);
      expect(hub.episodes.single['turnId'], original['turnId']);
      expect(m.layers['pendingLearning'], [original['turnId']]);
      final restored = await OwnerMemory.carryErasures(store.payload!, store.payload);
      expect(restored, isNotNull);
      final fresh = await OwnerMemory.openBackend(FakeMemoryBackend()..payload = restored..version = 1);
      expect(fresh.layers['pendingLearning'], isNull);
      expect(fresh.layers['episodes'], hasLength(1));
      expect(await hub.forgetEpisode(original), isNull);
      expect(m.layers['pendingLearning'], isEmpty);
    });

    test('invalid replies keep work, short literal values survive and substrings do not', () async {
      await hub.afterTurn('I use code 07 for my blueberry locker', 'ok');
      HaleyMemory.extractWith = (_, _) async => 'Model unavailable';
      expect(await hub.extractNow(), 0);
      await restart();
      HaleyMemory.extractWith = (_, _) async => 'locker code = 07\nfavorite color = blue';
      expect(await hub.extractNow(), 1);
      expect((await hub.memory())!.live.single.value, '07');
    });

    for (final action in ['clear', 'delete', 'disable', 'edit']) {
      test('late extraction cannot defeat $action', () async {
        await hub.afterTurn('Rex is my dog and she loves the park', 'Lovely');
        final m = (await hub.memory())!;
        final entered = Completer<void>(), resume = Completer<void>();
        HaleyMemory.extractWith = (_, _) async {
          entered.complete();
          await resume.future;
          return "dog's name = Rex";
        };
        final result = hub.extractNow();
        await entered.future.timeout(const Duration(seconds: 2));
        switch (action) {
          case 'clear':
            expect(await hub.clearEverything(), isNull);
          case 'delete':
            expect(await hub.forgetEpisode(hub.episodes.single), isNull);
          case 'disable':
            await hub.setOn('learn', false);
          case 'edit':
            expect(await gate.commitChanges(source: MemorySource.ownerTyped, upserts: [
              (subject:"dog's name", value:'Pepper', kind:MemoryKind.fact, source:'said'),
            ]), isNull);
        }
        resume.complete();
        expect(await result, 0);
        expect(await m.refresh(), isTrue);
        expect(m.live.map((e) => e.value), isNot(contains('Rex')));
        if (action == 'edit') expect(m.live.single.value, 'Pepper');
        await restart();
        var called = false;
        HaleyMemory.extractWith = (_, _) async {
          called = true;
          return "dog's name = Rex";
        };
        expect(await hub.extractNow(), 0);
        if (action != 'edit') expect(called, isFalse);
      });
    }
  });

  test('the model reads other turns for facts once the owner is quiet, keeping only their own words', () async {
    HaleyMemory.extractAfter = const Duration(hours: 1);
    String? asked;
    HaleyMemory.extractWith = (system, message) async {
      asked = message;
      return "dog's name = Rex\nfavorite food = pizza\ncar = a red truck";
    };
    expect(await hub.afterTurn('Rex is my dog and she loves the park', 'Lovely.'), isNull);
    expect(await hub.afterTurn('what time is it?', 'Noon.'), isNull);
    expect(await hub.extractNow(), 1, reason: 'pizza and the truck were never said');
    expect(asked, isNot(contains('what time')));
    expect((await hub.memory())!.live.any((e) => e.subject == "dog's name" && e.value == 'Rex'), isTrue);
  });

  test('"what is my dog name" answers the dog, not the owner\'s name', () async {
    await (await hub.memory())!.commitChanges(upserts: [
      (subject: 'name', value: 'Sam Carter', kind: MemoryKind.fact, source: 'said'),
      (subject: 'dog name', value: 'rex', kind: MemoryKind.fact, source: 'noticed'),
    ], source: MemorySource.ownerTyped);
    expect(await hub.answerQuestion('What is my dog name'), contains('rex'));
    expect((await hub.factFor("What is my dog's name"))?.value, 'rex');
    expect(await hub.factFor("What is my cat's name"), isNull);
    expect(await hub.answerQuestion("What is my dog's name"), contains('rex'));
    expect(await hub.answerQuestion('What is my name'), contains('Sam'));
  });

  test('a missing named subject never borrows the owner name from semantic recall', () async {
    await say('remember my name is Taylor');
    final scorer = _OwnerNameScorer();
    final previousHubScorer = hub.scorer;
    hub.scorer = scorer;
    gate.scorer = scorer;
    addTearDown(() => hub.scorer = previousHubScorer);
    expect(await hub.answerQuestion("What is my cat's name?"),
        'I do not have that saved.');
    expect(await gate.handle("What is my cat's name?", MemorySource.ownerVoice),
        'I do not have that saved.');
    expect(await hub.factFor("What is my cat's name?"), isNull);
    expect(await hub.answerQuestion('What is my name?'), contains('Taylor'));
  });

  test('fact lookup does not return a scored result after the surface locks', () async {
    await say('remember my name is Taylor');
    final entered = Completer<void>();
    final resume = Completer<void>();
    final previous = hub.scorer;
    hub.scorer = _OwnerNameScorer(gate: () async {
      entered.complete();
      await resume.future;
    });
    addTearDown(() => hub.scorer = previous);
    var locked = false;
    final result = runZoned(() => hub.factFor('what is my locker'),
        zoneValues: {HaleyExperience.lockedZoneKey: () => locked});
    await entered.future.timeout(const Duration(seconds: 2));
    locked = true;
    resume.complete();
    expect(await result, isNull);
  });

  test('an ordinary turn with dates and numbers is kept and found again, and so is a code (memory is encrypted)', () async {
    await hub.afterTurn('What is the weather on December 15, 2026', 'It is 41 degrees at 7:15 AM on Tuesday, December 15, 2026.');
    await hub.afterTurn('My gate code is 4821', 'Okay.');
    await pumpEventQueue();
    final eps = hub.episodes.map((e) => '${e['u']}').toList();
    expect(eps, contains('What is the weather on December 15, 2026'));
    expect(eps.any((e) => e.contains('4821')), isTrue);
    expect((await hub.recall('what did we talk about today')).map((r) => r.text).join(' '), contains('weather'));
  });

  test('private fact values survive local capture without case folding', () async {
    for (final entry in {'pin':'003481', 'email':'A.B@example.org', 'website':'https://example.org/Case', 'password':'!MiXed#7!'}.entries) {
      await hub.afterTurn('my ' + entry.key + ' is ' + entry.value, 'OK');
      expect((await hub.memory())!.live.singleWhere((v) => v.subject == entry.key).value, entry.value);
    }
  });

  test('calendar lookups isolate the day across years', () async {
    now = DateTime(2026, 12, 3, 23, 58);
    await hub.recordEpisode('fix the faucet', 'use a wrench');
    now = DateTime(2027, 1, 4);
    await hub.recordEpisode('replace the faucet', 'get a new one');
    for (final date in ['December 3rd', '3rd of December 2026', '2026-12-03', 'Dec 3, 2026']) {
      final text = await hub.prepare('What did we discuss on $date?');
      expect(text, contains('fix the faucet'), reason: date);
      expect(text, isNot(contains('replace the faucet')));
    }
    expect(await hub.prepare('What did we discuss on February 30th?'), isEmpty);
  });

  test('calendar retrieval isolates one local day among 12000 unformatted rows', () async {
    now = DateTime(2026, 12, 4, 12);
    final selected = DateTime(2026, 12, 3);
    final start = selected.millisecondsSinceEpoch;
    final end = DateTime(2026, 12, 4).millisecondsSinceEpoch;
    await hub.put('unrelated fixture', 'never a date result', MemoryKind.preference);
    final m = (await hub.memory())!;
    final older = List.generate(12000, (i) => {
      'at': start - 1 - i * 1000, 'u': 'Synthetic prior exchange $i', 'h': 'Outside the requested date',
    });
    expect(await m.commitLayers((prev) => {...prev, 'episodes': [
      ...older,
      {'at': start, 'u': 'Selected local midnight', 'h': 'first'},
      {'at': end - 1, 'u': 'Selected last instant', 'h': 'second'},
      {'at': end, 'u': 'Following local midnight', 'h': 'outside'},
    ], 'summaries': [
      {'at': start + 10, 'day': 'December 3', 'topics': 'selected archived garden', 'first': 'old fixture', 'n': 1},
      {'at': end + 5, 'day': 'December 4', 'topics': 'following day archive', 'first': 'new fixture', 'n': 1},
    ]}, MemorySource.ownerTyped), isNull);
    var scored = false;
    hub.scorer = _OwnerNameScorer(gate: () async { scored = true; });
    final result = await hub.recall('What did we discuss on 2026-12-03?');
    expect(result, hasLength(3));
    expect(result.map((e) => e.text).first, contains('Selected last instant'));
    final text = result.map((e) => e.text).join('\n');
    expect(text, contains('selected archived garden'));
    expect(text, contains('Selected local midnight'));
    expect(text, isNot(contains('prior exchange')));
    expect(text, isNot(contains('following day')));
    expect(text, isNot(contains('never a date result')));
    expect(scored, isFalse);
  });

  test('long history survives reopening and prompt size stays bounded', () async {
    final m = (await hub.memory())!;
    await m.commitLayers((cur) => {...cur, 'episodes': [
      for (var i = 0; i < 200; i++) {'at':now.millisecondsSinceEpoch, 'u':'turn $i', 'h':'ok'},
    ]}, MemorySource.ownerTyped);
    final body = 'faucet\n  detail ' * 90;
    await hub.recordEpisode(body.trim(), body);
    final reopened = await OwnerMemory.openBackend(store);
    final history = reopened.layers['episodes'] as List;
    expect(history.length, 201);
    expect(history.last['h'], body);
    final text = await hub.prepare('What did we discuss today?');
    expect(text.length, inInclusiveRange(701, HaleyMemory.budgetFor(4096)));
    expect(HaleyMemory.budgetFor(1024), 700);
  });

  test('"what did we talk about yesterday" finds that day by its date, not a topic word', () async {
    await hub.recordEpisode('How do I fix the leaky faucet in the kitchen', 'Turn off the water and replace the washer.');
    now = DateTime(2026, 12, 7, 9);
    await hub.recordEpisode('Plan a trip to the coast', 'Here is a plan.');
    final y = (await hub.recall('What did we talk about yesterday')).map((r) => r.text).join(' | ');
    expect(y, contains('faucet'));
    expect(y, isNot(contains('coast')));
    final t = (await hub.recall('what did we talk about this morning')).map((r) => r.text).join(' | ');
    expect(t, contains('coast'));
  });

  test('what is no longer true moves to the past, said plainly or read by the model', () async {
    await hub.afterTurn("my dog's name is Rex", 'Nice.');
    await hub.afterTurn('I work at Acme', 'Okay.');
    expect(await hub.afterTurn("I don't have a dog anymore", 'I am sorry.'), isNull);
    expect((await hub.memory())!.live.any((e) => e.subject == "dog's name"), isFalse);
    await hub.afterTurn("my cat's name is Tom", 'Nice.');
    await hub.afterTurn('my cat is gone for the weekend', 'Okay.');
    await hub.afterTurn("I don't work at night", 'Okay.');
    expect((await hub.memory())!.live.any((e) => e.subject == "cat's name"), isTrue);
    expect((await hub.memory())!.live.any((e) => e.subject == 'workplace'), isTrue);
    HaleyMemory.extractAfter = const Duration(hours: 1);
    HaleyMemory.extractWith = (system, message) async {
      final turn = message.split('\n').singleWhere((line) => line.contains('I quit')).split(' ').first;
      return '$turn forget = workplace\n$turn likes = cilantro';
    };
    await hub.afterTurn('I quit, so Acme is not where I go now', 'Okay.');
    await hub.extractNow();
    final live = (await hub.memory())!.live;
    expect(live.any((e) => e.subject == 'workplace'), isFalse);
    expect(live.any((e) => e.value == 'cilantro'), isFalse);
  });

  test('told to the card: kept at once, not kept twice, and other words are left alone', () async {
    expect(await hub.told('my birthday is March 3rd'), 'I will remember that your birthday is March 3rd.');
    expect((await hub.factFor('when is my birthday'))?.value, 'March 3rd');
    expect(await hub.told('my birthday is March 3rd'), 'I have that saved already.');
    expect(await hub.told('what time is it'), isNull);
    // Kept elsewhere or worked out: not her memory's to answer.
    expect(await hub.factFor('how many days until my birthday'), isNull);
    for (final t in ['what are my reminders', "what's my shopping list", 'what are my tasks']) {
      expect(OwnerMemory.commandOf(t), MemoryCommand.none, reason: t);
    }
    expect(OwnerMemory.commandOf('when is my birthday'), MemoryCommand.read);
    await hub.setOn('learn', false);
    expect(await hub.told('I live in Boston'), isNull);
    await hub.setOn('learn', true);
  });

  test('conversations are kept encrypted and recalled when relevant', () async {
    await hub.afterTurn('play some jazz for the drive to grandma', 'Playing jazz.');
    await hub.prepare('what music did I want for the drive?');
    final ctx = ConversationalMemoryService.instance.buildMemoryContext(local: true);
    expect(ctx, contains('jazz'));
    await hub.setOn('conversations', false);
    await hub.afterTurn('remind me about the plumber', 'Okay.');
    expect(hub.episodes.any((e) => '${e['u']}'.contains('plumber')), isFalse);
  });

  test('tidy and undo each commit exactly once and stale plans cannot retire a correction', () async {
    await say('remember my dentist is Dr Lee');
    now = now.add(const Duration(minutes: 1));
    await say('remember my dentist office is Dr Lee');
    final plan = await hub.planTidy();
    expect(plan.forget, isNotEmpty);
    final before = store.version;
    expect(await hub.applyTidy(plan), isNull);
    expect(store.version, before + 1);
    expect(await hub.undoTidy(), startsWith('Done'));
    expect(store.version, before + 2);
    final stale = await hub.planTidy();
    expect(await gate.commitChanges(source: MemorySource.ownerTyped, upserts: [
      (subject: stale.forget.first.subject, value: 'Dr Green', kind: MemoryKind.fact, source: 'said'),
    ]), isNull);
    final changed = store.version;
    expect(await hub.applyTidy(stale), isNotNull);
    expect(store.version, changed);
    expect((await OwnerMemory.openBackend(store)).live.map((e) => e.value), contains('Dr Green'));
  });

  test('semantic recall ranks owner words, not a topic invented in the reply', () async {
    final previous = hub.scorer;
    addTearDown(() => hub.scorer = previous);
    final scorer = _OwnerEvidenceScorer();
    hub.scorer = scorer;
    const said = 'I ordered a ceramic planter for the porch.';
    const reply = 'Maybe we should also discuss the invented quasar tax.';
    await hub.recordEpisode(said, reply);
    final unrelated = await hub.recall('remind me about the quasar levy');
    expect(unrelated.where((e) => e.layer == 'episode'), isEmpty);
    expect(scorer.sent, contains(said));
    expect(scorer.sent.any((text) => text.contains('quasar')), isFalse);
    final onTopic = await hub.recall('what did I buy for my potted plants');
    expect(onTopic.where((e) => e.layer == 'episode').single.text, contains(said));
  });

  test('trusted intake retries are durable no-ops, including after reviewed erase', () async {
    const turn = '0123456789abcdef0123456789abcdef';
    const other = 'fedcba9876543210fedcba9876543210';
    const said = 'Our synthetic telescope is outside.';
    await hub.recordEpisode(said, 'Original reply.', intakeId: turn);
    final original = hub.episodes.single;
    final saved = store.payload;
    final version = store.version;
    await hub.recordEpisode(said, 'Duplicate delivery.', intakeId: turn);
    expect(store.payload, saved);
    expect(store.version, version);
    await hub.recordEpisode(said, 'Independent reply.', intakeId: other);
    expect(hub.episodes, hasLength(2));

    expect(await hub.forgetEpisode(original), isNull);
    final erased = store.payload;
    final reopened = await OwnerMemory.openBackend(store);
    hub.useForTest(() async => reopened, clock: () => now);
    await hub.init();
    await hub.recordEpisode(said, 'Late delivery after reopen.', intakeId: turn);
    expect(store.payload, erased);
    expect(hub.episodes.single['h'], 'Independent reply.');
  });

  test('failed completion creates no receipt and overlapping retries commit once', () async {
    const turn = '00112233445566778899aabbccddeeff';
    const said = 'A synthetic copper lamp is on the porch.';
    store.nextCommit = BackendStatus.busy;
    await hub.recordEpisode(said, 'Not saved yet.', intakeId: turn);
    expect(hub.lastHistoryError, contains('busy'));
    expect(hub.episodes, isEmpty);
    final before = store.version;
    await Future.wait([
      hub.recordEpisode(said, 'Retry accepted.', intakeId: turn),
      hub.recordEpisode(said, 'Retry accepted.', intakeId: turn),
    ]);
    expect(store.version, before + 1);
    expect(hub.episodes.single['h'], 'Retry accepted.');
  });

  test('local related search reports its scope, bounds work, and ranks only owner statements', () async {
    final previous = hub.scorer;
    addTearDown(() => hub.scorer = previous);
    final scorer = _OwnerEvidenceScorer();
    hub.scorer = scorer;
    final firstDay = DateTime(now.year, now.month, now.day);
    await hub.recordEpisode('The ceramic planter is for the porch.', 'Unrelated invented quasar tax.');
    final original = HaleyMemory.exchangeSearchId(hub.episodes.single);
    now = firstDay.add(const Duration(days: 1, hours: 1));
    for (var i = 0; i < 25; i++) {
      await hub.recordEpisode('We discussed synthetic topic number $i.', 'No planter was mentioned.');
    }
    final recent = await hub.findRelatedExchanges('potted plants');
    expect(recent?.examined, 24);
    expect(recent?.total, 26);
    expect(recent?.ids, isEmpty);
    final first = await hub.findRelatedExchanges('potted plants',
        from: firstDay, until: DateTime(firstDay.year, firstDay.month, firstDay.day + 1));
    expect(first?.examined, 1);
    expect(first?.ids, [original]);
    final invented = await hub.findRelatedExchanges('quasar levy',
        from: firstDay, until: DateTime(firstDay.year, firstDay.month, firstDay.day + 1));
    expect(invented?.ids, isEmpty);
  });

  test('an erase while related history is scoring prevents the result from returning', () async {
    final previous = hub.scorer;
    addTearDown(() => hub.scorer = previous);
    await hub.recordEpisode('The ceramic planter is for the porch.', 'Okay.');
    final reviewed = hub.episodes.single;
    hub.scorer = _OwnerEvidenceScorer(onScore: () async {
      expect(await hub.forgetEpisode(reviewed), isNull);
    });
    expect(await hub.findRelatedExchanges('potted plants'), isNull);
    expect(hub.episodes, isEmpty);
  });

  test('related history discards a match if the surface locks during scoring', () async {
    final previous = hub.scorer;
    addTearDown(() => hub.scorer = previous);
    await hub.recordEpisode('The ceramic planter is for the porch.', 'Okay.');
    var locked = false;
    hub.scorer = _OwnerEvidenceScorer(onScore: () async { locked = true; });
    final result = await runZoned(
      () => hub.findRelatedExchanges('potted plants'),
      zoneValues: {HaleyExperience.lockedZoneKey: () => locked},
    );
    expect(locked, isTrue);
    expect(result, isNull);
    expect(hub.episodes, hasLength(1));
  });

  test('a remote erase during semantic scoring invalidates every candidate', () async {
    await say('remember my locker is Blue Lagoon');
    final previous = hub.scorer;
    addTearDown(() => hub.scorer = previous);
    var ran = false;
    hub.scorer = _OwnerNameScorer(gate: () async {
      ran = true;
      await gate.commitChanges(source: MemorySource.ownerTyped, erase: ['locker']);
    });
    expect(await hub.recall('where is my locker'), isEmpty);
    expect(ran, isTrue);
  });

  test('tidy finds repeats across systems, asks, applies, and undo puts it back', () async {
    await say('remember my dentist is Dr Lee');
    now = now.add(const Duration(minutes: 1));
    await say('remember my dentist office is Dr Lee');
    await say('remember that i prefer short answers');
    await HaleyPersonalityGrowth.instance.apply(HaleyPersonalityGrowth.consolidate(
        const [], [LearnedLine('length', 'Keep replies short answers.', DateTime(2026))]));
    final ask = await hub.handleVoice('tidy your memory');
    expect(ask, contains('repeated memor'));
    expect(ask, contains('personality line'));
    expect(ask, endsWith('Go ahead?'));
    expect(await hub.handleVoice('yes'), startsWith('Tidied'));
    final live = (await hub.memory())!.live.map((e) => e.subject).toList();
    expect(live.where((s) => s.startsWith('dentist')).length, 1);
    expect(await hub.handleVoice('undo the tidy-up'), startsWith('Done'));
    expect((await hub.memory())!.live.where((e) => e.subject.startsWith('dentist')).length, 2);
  });

  test('voice controls: what you remember, switches, approvals, clear', () async {
    await say('remember my car is blue');
    expect(await hub.handleVoice('what do you remember about me'), contains('your car is blue'));
    expect(await hub.handleVoice('turn off learning'), 'Notice things worth remembering is off.');
    expect(hub.isOn('learn'), isFalse);
    expect(await hub.handleVoice('turn on learning'), contains('is on'));
    expect(await hub.handleVoice('stop asking me before saving memories'), contains('stop asking before saving'));
    expect(HaleyApprovals.instance.isAlways('memory.save'), isTrue);
    expect(await hub.handleVoice('ask me again before saving memories'), contains('ask before saving'));
    expect(await hub.handleVoice('forget everything'), contains('can not be undone'));
    expect(await hub.handleVoice('no'), 'Okay, I kept everything.');
    await hub.handleVoice('forget everything');
    expect(await hub.handleVoice('yes'), 'Done. My memory is empty.');
    expect((await hub.memory())!.live, isEmpty);
  });

  test('a conversational correction approval cannot overwrite a newer owner edit', () async {
    await say('remember my project is original');
    final question = await hub.told('Actually my project is proposed');
    expect(question, contains('Should I update my memory'));
    expect(await gate.commitChanges(
      upserts: [(subject: 'project', value: 'new owner edit', kind: MemoryKind.fact, source: 'ownerTyped')],
      source: MemorySource.ownerTyped,
    ), isNull);
    final answer = await hub.handleVoice('yes');
    expect(answer, contains('changed'));
    expect(await gate.refresh(), isTrue);
    expect(gate.live.singleWhere((e) => e.subject == 'project').value, 'new owner edit');
  });

  test('an unrelated memory edit does not invalidate the same reviewed correction', () async {
    await say('remember my project is original');
    expect(await hub.told('Actually my project is proposed'), contains('Should I update my memory'));
    expect(await gate.commitChanges(
      upserts: [(subject: 'garden', value: 'spring planting', kind: MemoryKind.fact, source: 'ownerTyped')],
      source: MemorySource.ownerTyped,
    ), isNull);
    expect(await hub.handleVoice('yes'), 'Saved.');
    await gate.refresh();
    expect(gate.live.singleWhere((e) => e.subject == 'project').value, 'proposed');
    expect(gate.live.singleWhere((e) => e.subject == 'garden').value, 'spring planting');
  });

  test('a correction waiting on the store does not save after learning is switched off', () async {
    final delayed = _PausedReadMemory();
    store = delayed;
    hub.useForTest(() => OwnerMemory.openBackend(store, clock: () => now.millisecondsSinceEpoch), clock: () => now);
    gate = await OwnerMemory.openBackend(store, clock: () => now.millisecondsSinceEpoch);
    await say('remember my project is original');
    expect(await hub.told('Actually my project is proposed'), contains('Should I update my memory'));
    final paused = Completer<void>();
    final resume = Completer<void>();
    delayed.pauseNext = () async {
      paused.complete();
      await resume.future;
    };
    final pending = hub.handleVoice('yes');
    await paused.future.timeout(const Duration(seconds: 3));
    // Model a preference revocation in the other engine while this one is awaiting I/O.
    await (await SharedPreferences.getInstance()).setBool('haley_memory_switch_learn', false);
    resume.complete();
    expect(await pending, contains('switched off'));
    expect(await gate.refresh(), isTrue);
    expect(gate.live.singleWhere((e) => e.subject == 'project').value, 'original');
  });

  test('an old no-longer statement cannot retire a newly edited fact', () async {
    final delayed = _PausedReadMemory();
    store = delayed;
    hub.useForTest(() => OwnerMemory.openBackend(store, clock: () => now.millisecondsSinceEpoch), clock: () => now);
    gate = await OwnerMemory.openBackend(store, clock: () => now.millisecondsSinceEpoch);
    await say('remember my home town is Amber Bay');
    await hub.setOn('conversations', false); // no history write before the retirement
    expect((await hub.memory())!.live.where((e) => e.subject == 'home town').single.value, 'Amber Bay');
    final read = Completer<void>();
    final resume = Completer<void>();
    delayed.pauseNext = () async {
      read.complete();
      await resume.future;
    };
    final pending = hub.afterTurn('I no longer live in Amber Bay', 'I understand.');
    await read.future.timeout(const Duration(seconds: 3));
    expect(await gate.commitChanges(
      upserts: [(subject: 'home town', value: 'New Harbor', kind: MemoryKind.fact, source: 'ownerTyped')],
      source: MemorySource.ownerTyped,
    ), isNull);
    resume.complete();
    final reply = await pending;
    expect(await gate.refresh(), isTrue);
    expect(gate.live.where((e) => e.subject == 'home town').map((e) => e.value), ['New Harbor']);
    expect(reply, contains('changed'));
  });

  test('an already-running ordinary reply cannot repopulate history after Clear', () async {
    store = _CheckedMemoryFixture();
    hub.useForTest(() => OwnerMemory.openBackend(store, clock: () => now.millisecondsSinceEpoch), clock: () => now);
    await hub.afterTurn('My project is earlier history', 'Okay.');
    final ask = HaleyAsk('My binder is copper lantern', surface: AskSurface.screen, source: AskSource.ownerTyped);
    final started = Completer<void>();
    final finish = Completer<void>();
    final pending = ask.take(() async {
      await hub.beginOwnerTurn(ask);
      started.complete();
      await finish.future;
      return hub.afterTurn(ask.words, 'Synthetic complete reply.');
    });
    await started.future;
    expect(await hub.clearEverything(), isNull);
    final afterClear = store.version;
    finish.complete();
    expect(await pending, isNull, reason: 'the memory warning belongs in Memory, not in place of the completed reply');
    expect(hub.lastHistoryError, contains('not saved'));
    final m = await hub.memory();
    await m!.refresh();
    expect(hub.episodes, isEmpty);
    expect(m.live, isEmpty);
    expect(store.version, afterClear, reason: 'the old completion must have no persistent effect');
  });

  test('an old direct conversational learning reply cannot add a fact after Clear', () async {
    store = _CheckedMemoryFixture();
    hub.useForTest(() => OwnerMemory.openBackend(store, clock: () => now.millisecondsSinceEpoch), clock: () => now);
    await hub.afterTurn('My project is earlier history', 'Okay.');
    final ask = HaleyAsk('My binder is copper lantern', surface: AskSurface.card, source: AskSource.ownerVoice);
    await hub.beginOwnerTurn(ask);
    expect(await hub.clearEverything(), isNull);
    final afterClear = store.version;
    expect(await ask.take(() => hub.told(ask.words)), contains('did not save it'));
    expect(store.version, afterClear);
    expect((await hub.memory())!.live, isEmpty);
  });

  test('a non-destructive update does not drop an ordinary in-flight exchange', () async {
    store = _CheckedMemoryFixture();
    hub.useForTest(() => OwnerMemory.openBackend(store, clock: () => now.millisecondsSinceEpoch), clock: () => now);
    gate = await OwnerMemory.openBackend(store, clock: () => now.millisecondsSinceEpoch);
    await say('remember my project is original');
    final ask = HaleyAsk('Why do some planets have rings?', surface: AskSurface.card, source: AskSource.ownerVoice);
    await hub.beginOwnerTurn(ask);
    expect(await gate.commitChanges(
      upserts: [(subject: 'garden', value: 'spring planting', kind: MemoryKind.fact, source: 'ownerTyped')],
      source: MemorySource.ownerTyped,
    ), isNull);
    expect(await ask.take(() => hub.afterTurn(ask.words, 'Rings orbit the planet.')), isNull);
    expect(hub.episodes.single['h'], 'Rings orbit the planet.');
    expect((await hub.memory())!.live.map((e) => e.subject), contains('garden'));
  });

  test('the headless engine routes memory commands to the hub', () {
    expect(hub.wantsVoice('what do you remember about me'), isTrue);
    expect(hub.wantsVoice('tidy your memory'), isTrue);
    expect(hub.wantsVoice('stop asking me before tidying'), isTrue);
    expect(hub.wantsVoice('what time is it'), isFalse);
    expect(OwnerMemory.commandOf("what's my car"), MemoryCommand.read);
  });

  test('switches are on by default, sharing online is off', () {
    for (final e in HaleyMemory.switches.entries) {
      expect(hub.isOn(e.key), e.key != 'shareOnline', reason: e.key);
    }
  });
}

class _CheckedMemoryFixture extends FakeMemoryBackend implements CheckedMemoryBackend {
  String _stamp(int version, String? payload) => sha256.convert(utf8.encode(jsonEncode([version, payload]))).toString();

  @override
  Future<BackendSnapshot> loadChecked() async {
    final read = await load();
    return BackendSnapshot(read.status, read.version, read.payload, _stamp(read.version, read.payload));
  }

  @override
  Future<BackendSnapshot> commitChecked(BackendSnapshot reviewed, String next) {
    if (reviewed.version != version || reviewed.stamp != _stamp(version, payload)) {
      return Future.value(BackendSnapshot(BackendStatus.conflict, version));
    }
    return commit(version, next);
  }
}

class _PausedReadMemory extends FakeMemoryBackend {
  Future<void> Function()? pauseNext;

  @override
  Future<BackendSnapshot> load() async {
    final pause = pauseNext;
    pauseNext = null;
    if (pause != null) await pause();
    return super.load();
  }
}

class _FailAfterMemoryWrites extends FakeMemoryBackend {
  int? writesBeforeFailure;

  @override
  Future<BackendSnapshot> commit(int expected, String p) {
    final remaining = writesBeforeFailure;
    if (remaining != null) {
      if (remaining == 0) {
        writesBeforeFailure = null;
        return Future.value(BackendSnapshot(BackendStatus.writeFailed, version));
      }
      writesBeforeFailure = remaining - 1;
    }
    return super.commit(expected, p);
  }
}

class _OwnerEvidenceScorer implements SemanticScorer {
  _OwnerEvidenceScorer({this.onScore});
  final Future<void> Function()? onScore;
  final sent = <String>[];

  @override
  Future<Map<String, double>> score(String query, List<MemoryEntry> entries) async {
    await onScore?.call();
    final words = [for (final e in entries) '${e.subject} ${e.value}'.trim()];
    sent.addAll(words);
    final indicator = query.contains('quasar') ? 'quasar' : 'ceramic planter';
    return {
      for (final (i, entry) in entries.indexed)
        if (words[i].contains(indicator)) entry.id: 0.95,
    };
  }
}

class _OwnerNameScorer implements SemanticScorer {
  _OwnerNameScorer({this.gate});
  final Future<void> Function()? gate;

  @override
  Future<Map<String, double>> score(String query, List<MemoryEntry> live) async {
    await gate?.call();
    return {for (final e in live) if (e.subject == 'name') e.id: 1.0};
  }
}