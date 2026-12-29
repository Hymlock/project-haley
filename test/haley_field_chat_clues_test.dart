import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_document_tools.dart';
import 'package:private_agent/services/haley_home_voice.dart';
import 'package:private_agent/services/haley_headless_turn.dart';
import 'package:private_agent/services/haley_memory.dart';
import 'package:private_agent/services/owner_memory.dart';

import 'support/haley_both_ways.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  const model = 'com.local.haley/embedded_chat';

  for (final (wake, budget) in [(false, 4096), (true, 4096), (false, 1024), (true, 1024)]) {
    test('three clues stay live across the clock: wake=$wake budget=$budget', () async {
      final h = await HaleyBothWays.start(binding, standIn: false);
      final hub = HaleyMemory.instance;
      final backend = FakeMemoryBackend();
      hub.useForTest(() => OwnerMemory.openBackend(backend));
      await hub.init();
      addTearDown(hub.resetForTest);
      final clock = HaleyHeadlessTurn.turnClock;
      addTearDown(() => HaleyHeadlessTurn.turnClock = clock);
      HaleyHeadlessTurn.turnClock = () => DateTime.now().add(const Duration(minutes: 11));
      HaleyHeadlessTurn.recentTurns();
      HaleyHeadlessTurn.turnClock = clock;
      h.answers['com.local.haley/local_voice.engine'] = (_) => {'context': budget};
      const opener = "Let's guess which animal I'm thinking of.";
      const first = 'It lives on sea ice.';
      const second = 'No, it has broad paws.';
      const third = 'It swims between ice floes.';
      const finalWords = 'What is your guess now?';
      const reply1 = 'Sea ice, got it.';
      const reply2 = 'Broad paws also fit.';
      const reply3 = 'Swimming between floes is a useful clue.';
      final prompts = <(String, String)>[];
      String fake(Object? args) {
        final rows = (args as List).cast<Map>();
        final head = rows.first['content'].toString();
        if (head.contains('You route requests for Haley')) return 'SKILL: chat';
        if (head.startsWith('The owner asked:')) return 'NEW';
        final input = rows.last['content'].toString().split(RegExp(r'\n\nTHE OWNER SAYS: ', caseSensitive: false)).last;
        final recent = rows.take(rows.length - 1).map((row) => row['content']).join('\n').toLowerCase();
        prompts.add((input, recent));
        if (input == first) return reply1;
        if (input == second) return reply2;
        if (input == third) return reply3;
        if (input == finalWords) {
          if (['sea ice', 'broad paws', 'ice floes'].every(recent.contains)) {
            return 'Those three clues suggest a polar bear.';
          }
          return 'I need a clue repeated.';
        }
        return 'Give me a clue.';
      }
      h.answers['$model.chat'] = h.answers['$model.chatFull'] = fake;
      Future<String> ask(String words) async {
        if (!wake) {
          await h.screen(words, fresh: false);
          return h.spoken;
        }
        await h.card(words, fresh: false, dispatchFromHome: true);
        return h.result['handled'] == true ? h.spoken :
            await HaleyHeadlessTurn.answerInPlace(words) ?? '';
      }
      expect(await ask(opener), contains('Give me a clue'));
      expect(await ask(first), contains(reply1));
      expect(await ask(second), contains(reply2));
      final beforeTime = prompts.length;
      expect(await ask('Thanks, what time is it?'), matches(RegExp(r'^It is \d{1,2}:\d{2}(?: [AP]M)?\.$')));
      expect(prompts, hasLength(beforeTime), reason: 'the clock uses its real local route, not Chat');
      // Closing a follow-up/card invalidates pending approvals, not delivered
      // non-private chat. Exercise the Android message that onHide sends.
      final oldSession = HaleyDocumentTools.sessionGeneration;
      if (wake) {
        const name = 'com.local.haley/headless_turn';
        const codec = StandardMethodCodec();
        const channel = MethodChannel(name);
        final messenger = binding.defaultBinaryMessenger;
        final wasCardOnly = HaleyHomeVoice.instance.cardOnly;
        messenger.setMockMethodCallHandler(channel, (_) async => null);
        addTearDown(() {
          channel.setMethodCallHandler(null);
          messenger.setMockMethodCallHandler(channel, null);
          HaleyHomeVoice.instance.cardOnly = wasCardOnly;
        });
        HaleyHeadlessTurn.serve();
        await messenger.handlePlatformMessage(
          name, codec.encodeMethodCall(const MethodCall('sessionEnded', '')),
          (response) { if (response != null) codec.decodeEnvelope(response); },
        );
        HaleyHeadlessTurn.turnClock = () => clock().add(const Duration(minutes: 3));
      } else {
        // The typed app has no wake timer to expire. Confirm its live transcript
        // survives the same document-review boundary without using a saved fact.
        HaleyDocumentTools.endSession();
      }
      expect(HaleyDocumentTools.sessionGeneration, greaterThan(oldSession));
      final thirdReply = await ask(third);
      expect(thirdReply, contains(reply3));
      expect(prompts.last.$2, allOf(contains('sea ice'), contains('broad paws')),
          reason: 'the pronoun-only clue itself must reach the earlier thread');
      expect(await ask(finalWords), contains('polar bear'), reason: prompts.map((p) => p.$1).join(', '));
      final finalContext = prompts.lastWhere((p) => p.$1 == finalWords).$2;
      expect(finalContext, allOf(contains('sea ice'), contains('broad paws'), contains('ice floes')));
      expect((await hub.memory())!.live, isEmpty, reason: 'fictional clues and clock output are not durable facts');
    });
  }
}
