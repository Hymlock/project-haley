// Regression fixtures from the Dec 14 owner conversations. The real screen
// and wake entry points get the same turns, with only the model and phone mocked.
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/jarvis_service.dart';
import 'package:private_agent/services/jarvis_memory_gate.dart';
import 'package:private_agent/services/haley_headless_turn.dart';
import 'package:private_agent/services/haley_memory.dart';
import 'package:private_agent/services/haley_questions.dart';
import 'package:private_agent/services/owner_memory.dart';

import 'support/haley_both_ways.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  const model = 'com.local.haley/embedded_chat';

  for (final card in [false, true]) {
    test('completed history rollover is disclosed on ${card ? 'wake card' : 'screen'}', () async {
      final h = await HaleyBothWays.start(binding, standIn: false);
      final backend = FakeMemoryBackend();
      final hub = HaleyMemory.instance;
      hub.useForTest(() => OwnerMemory.openBackend(backend));
      await hub.init();
      addTearDown(hub.resetForTest);
      await hub.recordEpisode('Synthetic older turn', 'x' * (HaleyMemory.historyBytes - 650));
      await hub.recordEpisode('Synthetic recent turn', 'b' * 900);
      expect(hub.historyRolloverNotice, OwnerMemory.historyRolloverMessage);
      if (card) {
        await h.card('show memory usage', fresh: false, dispatchFromHome: true);
      } else {
        await h.screen('show memory usage', fresh: false);
      }
      expect(h.spoken, contains(OwnerMemory.historyRolloverMessage));
      expect(hub.episodes.any((e) => e['h'].toString().contains(OwnerMemory.historyRolloverMessage)), isFalse);
      if (card) {
        await h.card('show memory usage', unlocked: false, fresh: false, dispatchFromHome: true);
        expect(h.spoken, isNot(contains(OwnerMemory.historyRolloverMessage)));
      }
    });
  }

  for (final card in [false, true]) {
    test('Dec 14 conversation replay on ${card ? 'wake card' : 'screen'}', () async {
      final h = await HaleyBothWays.start(binding, standIn: false);
      final backend = FakeMemoryBackend();
      final hub = HaleyMemory.instance;
      hub.useForTest(() => OwnerMemory.openBackend(backend));
      await hub.init();
      addTearDown(hub.resetForTest);
      const memoryChannel = MethodChannel('haley/owner_memory');
      binding.defaultBinaryMessenger.setMockMethodCallHandler(memoryChannel, (call) async {
        final stamp = 'a' * 64;
        if (call.method == 'commitChecked') expect((call.arguments as Map)['stamp'], stamp);
        final state = switch (call.method) {
          'load' || 'loadChecked' => await backend.load(),
          'commit' || 'commitChecked' => await backend.commit(
            (call.arguments as Map)['expected'] as int,
            (call.arguments as Map)['payload'] as String,
          ),
          _ => throw StateError('Unexpected memory call: ${call.method}'),
        };
        return {'status': state.status.name.toUpperCase(), 'version': state.version, 'payload': state.payload,
          if (call.method == 'loadChecked') 'stamp': stamp};
      });
      addTearDown(() => binding.defaultBinaryMessenger.setMockMethodCallHandler(memoryChannel, null));
      HaleyHeadlessTurn.resetMemoryForTest();
      JarvisMemoryGate.resetNameForTest();
      HaleyHeadlessTurn.turnClock = () => DateTime.now().add(const Duration(minutes: 12));
      HaleyHeadlessTurn.recentTurns(); // Expire any prior fixture's window.
      HaleyHeadlessTurn.turnClock = DateTime.now;

      h.answers['com.local.haley/local_voice.engine'] = (_) => <String, Object?>{'context': 4096};
      final prompts = <List<Map>>[];
      String fake(Object? args) {
        final messages = (args as List).cast<Map>();
        if (messages.first['content'].toString().contains('You route requests for Haley')) {
          return 'SKILL: chat';
        }
        prompts.add(messages);
        final parts = messages.last['content'].toString().toLowerCase().split('\n\nthe owner says: ');
        final said = parts.last;
        final context = [...messages.take(messages.length - 1).map((x) => x['content']), if (parts.length > 1) parts.first].join(' ').toLowerCase();
        if (said.contains('about my dog') || said.contains("not what i'm asking")) {
          if (context.contains('rex')) return 'Your dog is named Rex.';
          return "I do not know your dog's name.";
        }
        if (said.contains('spelled it wrong')) {
          return context.contains('sem carter')
              ? 'How should I spell it?' : 'What was spelled wrong?';
        }
        if (said == 'what is my name' || said == "what's my first name") {
          return 'I do not have a confirmed name.';
        }
        return 'I hear you.';
      }
      h.answers['$model.chat'] = h.answers['$model.chatFull'] = fake;

      Future<String> turn(String said) async {
        if (card) {
          await h.card(said, fresh: false, dispatchFromHome: true);
        } else {
          await h.screen(said, fresh: false);
        }
        final reply = card && h.result['handled'] != true
            ? await HaleyHeadlessTurn.answerInPlace(said) ?? '' : h.spoken;
        expect(reply, isNotEmpty, reason: said);
        expect(reply.toLowerCase(), isNot(contains('ask me like this')), reason: said);
        return reply;
      }

      await turn('My favorite color is teal');
      await turn("And my dog's name is Rex");
      expect(await turn('What can you tell me about my dog'), contains('Rex'));
      expect(await turn("That's not what I'm asking you..."), contains('Rex'));
      expect(await turn('I would like you to tell me what you know about my dog'), contains('Rex'));
      final memory = (await hub.memory())!;
      await memory.refresh();
      expect(memory.live.any((e) => e.subject == 'favorite color' && e.value == 'teal'), isTrue);
      expect(memory.live.any((e) => e.subject == "dog's name" && e.value == 'Rex'), isTrue);
      await turn("I don't have a dog anymore");
      // The wake card commits after its answer, so observe the settled state.
      // This only waits for the real memory hook; the fixture never writes it.
      bool hasDog() => memory.live.any((e) => e.subject == "dog's name");
      for (var i = 0; i < 25 && hasDog(); i++) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
        await memory.refresh();
      }
      expect(hasDog(), isFalse);

      await turn('What is my name');
      await turn('Sem Carter');
      // The misheard name was not confirmed. The correction is a new turn.
      await turn('He spelled it wrong');
      expect(await turn("What's my first name"), isNot(contains('Sem')));
      final readBack = await turn('You were supposed to remember that my first name is Sam');
      expect(card ? readBack : JarvisService.instance.typedMemoryReadBack?.text ?? readBack, contains('Sam'));
      await memory.refresh();
      expect(memory.live.any((e) => e.subject == 'first name'), isFalse);
      if (card) {
        expect(h.result['memoryAck'], isA<String>());
        HaleyHeadlessTurn.memorySpoken(h.result['memoryAck'] as String);
      } else {
        final jarvis = JarvisService.instance;
        expect(jarvis.typedMemoryReadBack, isNotNull);
        jarvis.acknowledgeTypedReadBack(jarvis.typedMemoryReadBack!.id);
      }
      expect(await turn('yes'), anyOf('Saved.', startsWith('Changed')));
      await memory.refresh();
      expect(memory.live.any((e) => e.subject == 'first name' && e.value == 'Sam'), isTrue);
      expect(memory.live.any((e) => e.value == 'Sem'), isFalse);
      expect(prompts, isNotEmpty);
      await turn('Actually my favorite color is orange');
      for (var i = 0; i < 25; i++) {
        await memory.refresh();
        if (memory.live.any((e) => e.subject == 'favorite color' && e.value == 'orange') &&
            hub.episodes.any((e) => '${e['u']}'.toLowerCase().contains('favorite color is orange'))) break;
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      expect(memory.live.singleWhere((e) => e.subject == 'favorite color').value, 'orange');
      for (final color in ['teal', 'orange']) {
        expect(hub.episodes.where((e) => '${e['u']}'.toLowerCase().contains('favorite color is $color')), hasLength(1));
      }

      if (!card) {
        final jarvis = JarvisService.instance;
        final words = await turn('forget my first name');
        final review = jarvis.typedMemoryReadBack;
        expect(review, isNotNull, reason: words);

        // Another question can replace the sealed review after it was laid out
        // but before its post-frame acknowledgement gets back to the service.
        final questions = HaleyQuestions.instance;
        var otherWaiting = true;
        questions.ask('synthetic-other', 'Continue the unrelated synthetic request?',
            waiting: () => otherWaiting, drop: () => otherWaiting = false);
        jarvis.acknowledgeTypedReadBack(review!.id);
        expect(jarvis.typedMemoryReadBack, isNull,
            reason: 'A card whose gate has gone away must never look ready to confirm.');
        expect(questions.current?.owner, 'synthetic-other');
        expect(otherWaiting, isTrue);
        await memory.refresh();
        expect(memory.live.singleWhere((e) => e.subject == 'favorite color').value, 'orange');

        expect(memory.live.any((e) => e.subject == 'first name'), isTrue);
        questions.clear();

        await turn('forget my first name');
        final alreadyVisible = jarvis.typedMemoryReadBack!;
        jarvis.acknowledgeTypedReadBack(alreadyVisible.id);
        expect(jarvis.typedMemoryReadBack?.armed, true);
        otherWaiting = true;
        questions.ask('synthetic-other', 'Continue the unrelated synthetic request?',
            waiting: () => otherWaiting, drop: () => otherWaiting = false);
        expect(await turn('yes'), contains('Nothing changed.'));
        expect(questions.current?.owner, 'synthetic-other');
        expect(otherWaiting, isTrue, reason: 'The stale yes must not move the other request.');
        await memory.refresh();
        expect(memory.live.any((e) => e.subject == 'first name'), isTrue);
        questions.clear();

        await turn('forget my first name');
        final exact = jarvis.typedMemoryReadBack!;
        jarvis.acknowledgeTypedReadBack(exact.id);
        await jarvis.confirmTypedReadBack(alreadyVisible.id);
        expect(jarvis.typedMemoryReadBack?.id, exact.id, reason: 'An old button does not answer a new question.');
        await jarvis.confirmTypedReadBack(exact.id);
        expect(jarvis.lastJarvisSpeech, startsWith('Forgotten.'));
        await memory.refresh();
        expect(memory.live.any((e) => e.subject == 'first name'), isFalse);
        expect(memory.live.singleWhere((e) => e.subject == 'favorite color').value, 'orange');
      }
    });
  }
}
