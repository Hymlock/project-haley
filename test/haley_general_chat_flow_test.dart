import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_headless_turn.dart';
import 'package:private_agent/services/haley_app_control.dart';
import 'package:private_agent/services/haley_continuation.dart';
import 'package:private_agent/services/haley_memory.dart';
import 'package:private_agent/services/owner_memory.dart';

import 'support/haley_both_ways.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  const model = 'com.local.haley/embedded_chat';

  for (final (onCard, contextSize) in [(false, 4096), (true, 4096), (false, 1024), (true, 1024)]) {
    test('An ordinary conversation survives a clock question at $contextSize tokens on ${onCard ? "wake" : "screen"}', () async {
      final h = await HaleyBothWays.start(binding, standIn: false);
      final clock = HaleyHeadlessTurn.turnClock;
      addTearDown(() => HaleyHeadlessTurn.turnClock = clock);
      HaleyHeadlessTurn.turnClock = () => DateTime.now().add(const Duration(minutes: 11));
      HaleyHeadlessTurn.recentTurns();
      HaleyHeadlessTurn.turnClock = clock;
      h.answers['com.local.haley/local_voice.engine'] = (_) => {'context': contextSize};
      const start = "Let's guess which animal I'm thinking of.";
      const clue = 'It lives on sea ice.';
      const finish = 'That fits. What is your guess?';
      const firstReply = 'Give me the first clue and I will keep track.';
      const clueReply = 'Sea ice narrows it down. One more clue?';
      final prompts = <(String, String)>[];
      String fake(Object? args) {
        final raw = (args as List).cast<Map>();
        final head = raw.first['content'].toString();
        if (head.contains('You route requests for Haley')) return 'SKILL: chat';
        if (head.startsWith('The owner asked:')) return 'NEW';
        final input = raw.last['content'].toString().split(RegExp(r'\n\nTHE OWNER SAYS: ', caseSensitive: false)).last;
        final context = raw.take(raw.length - 1).map((m) => m['content']).join('\n');
        prompts.add((input, context));
        if (input.toLowerCase().contains('sea ice')) return clueReply;
        if (input.toLowerCase().contains('your guess')) return 'My guess is a polar bear based on those clues.';
        return firstReply;
      }
      h.answers['$model.chat'] = h.answers['$model.chatFull'] = fake;
      Future<String> ask(String words) async {
        if (!onCard) {
          await h.screen(words, fresh: false);
          return h.spoken;
        }
        await h.card(words, fresh: false, dispatchFromHome: true);
        return h.result['handled'] == true ? h.spoken :
            await HaleyHeadlessTurn.answerInPlace(words) ?? '';
      }
      expect(await ask(start), contains(firstReply));
      expect(await ask(clue), contains(clueReply));
      final beforeClock = prompts.length;
      final clockQuestion = contextSize == 1024 ? 'Thanks, what time is it?' : 'what time is it';
      expect(await ask(clockQuestion), matches(RegExp(r'^It is \d{1,2}:\d{2}(?: [AP]M)?\.$')));
      expect(prompts, hasLength(beforeClock), reason: 'The clock does not need the model.');
      expect(await ask(finish), contains('polar bear'));
      final concluding = prompts.lastWhere((e) => e.$1.toLowerCase().contains('your guess'));
      expect(concluding.$2, contains(firstReply));
      expect(concluding.$2, contains(clueReply));
      expect(concluding.$2.toLowerCase(), contains('sea ice'));
      if (contextSize == 1024) {
        expect(concluding.$2, contains('verified tool result'));
        expect(concluding.$1, finish);
      }
    });
  }

  test('an accepted New chat resets live context on both surfaces without deleting saved history', () async {
    final h = await HaleyBothWays.start(binding, standIn: false);
    final control = HaleyAppControl.instance;
    final previousHost = control.host;
    final host = _NewChatHost();
    control.host = host;
    addTearDown(() => control.host = previousHost);
    final hub = HaleyMemory.instance;
    final backend = FakeMemoryBackend();
    hub.useForTest(() => OwnerMemory.openBackend(backend));
    await hub.init();
    addTearDown(hub.resetForTest);
    await hub.recordEpisode('An unrelated preserved synthetic exchange.', 'History stays.');
    h.answers['com.local.haley/local_voice.engine'] = (_) => {'context': 4096};
    final prompts = <String>[];
    String mock(Object? args) {
      final rows = (args as List).cast<Map>();
      if (rows.first['content'].toString().contains('You route requests for Haley')) return 'SKILL: chat';
      prompts.add(rows.take(rows.length - 1).map((row) => row['content']).join('\n'));
      return 'A complete synthetic conversation reply for this test.';
    }
    h.answers['$model.chat'] = h.answers['$model.chatFull'] = mock;
    const earlier = 'Suppose an imaginary golden sailboat stopped by.';
    await h.screen(earlier, fresh: false);
    await HaleyHeadlessTurn.answerInPlace(earlier);
    await h.screen('Let us keep talking for a moment.', fresh: false);
    expect(prompts.last, contains('golden sailboat'), reason: 'the foreground has live context before reset');
    await HaleyHeadlessTurn.answerInPlace('It is still there, right?');
    expect(prompts.last, contains('golden sailboat'), reason: 'the wake engine has live context before reset');

    final oldAsk = DateTime.now().subtract(const Duration(seconds: 5));
    await h.screen('open new chat', fresh: false);
    expect(host.opens, [AppPage.newChat]);
    await HaleyOpenTurn.write(request: earlier, reply: earlier,
        by: HaleyOpenTurn.card, asked: oldAsk);
    expect(await HaleyOpenTurn.lastReply(by: HaleyOpenTurn.card, own: earlier), isEmpty);
    const next = 'Let us discuss an imaginary autumn garden.';
    await h.screen(next, fresh: false);
    expect(prompts.last, isNot(contains('golden sailboat')));
    await HaleyHeadlessTurn.answerInPlace(next);
    expect(prompts.last, isNot(contains('golden sailboat')));
    expect(hub.episodes.any((row) => row['u'] == 'An unrelated preserved synthetic exchange.'), isTrue);
    final before = await HaleyChatBoundary.current();
    await h.card('open new chat', unlocked: false, fresh: false, dispatchFromHome: true);
    expect(await HaleyChatBoundary.current(), before, reason: 'locked voice cannot reset the chat');
    HaleyHeadlessTurn.cardUnlocked = true;
  });

  test('a typed farewell closes live conversation without touching saved history', () async {
    final h = await HaleyBothWays.start(binding, standIn: false);
    final hub = HaleyMemory.instance;
    hub.useForTest(() => OwnerMemory.openBackend(FakeMemoryBackend()));
    await hub.init();
    addTearDown(hub.resetForTest);
    await hub.recordEpisode('Synthetic saved exchange.', 'Retained.');
    final prompts = <String>[];
    String mock(Object? args) {
      final rows = (args as List).cast<Map>();
      if (rows.first['content'].toString().contains('You route requests for Haley')) return 'SKILL: chat';
      prompts.add(rows.take(rows.length - 1).map((row) => row['content']).join('\n'));
      return 'Here is a suitable reply.';
    }
    h.answers['$model.chat'] = h.answers['$model.chatFull'] = mock;
    h.answers['com.local.haley/local_voice.engine'] = (_) => {'context': 4096};
    await h.screen('Imagine a greenhouse full of indigo orchids.', fresh: false);
    await h.screen('Goodbye for Now could be the title. What about the second flower?', fresh: false);
    expect(prompts.last, contains('indigo orchids'));
    final before = await HaleyChatBoundary.current();
    final modelCalls = prompts.length;

    await h.screen('Goodbye for now.', fresh: false);
    expect(prompts, hasLength(modelCalls), reason: 'An explicit farewell is not a model turn.');
    expect(await HaleyChatBoundary.current(), isNot(before));
    await HaleyHeadlessTurn.answerInPlace('Would you suggest a plant?');
    expect(prompts.last, isNot(contains('indigo orchids')));
    expect(hub.episodes.any((row) => row['u'] == 'Synthetic saved exchange.'), isTrue);
  });

  test('explicit Stop clears both live transcripts but a clock question does not', () async {
    final h = await HaleyBothWays.start(binding, standIn: false);
    h.answers['com.local.haley/local_voice.engine'] = (_) => {'context': 4096};
    final prompts = <String>[];
    String mock(Object? args) {
      final rows = (args as List).cast<Map>();
      if (rows.first['content'].toString().contains('You route requests for Haley')) return 'SKILL: chat';
      prompts.add(rows.take(rows.length - 1).map((row) => row['content']).join('\n'));
      return 'I am following the ordinary conversation so far.';
    }
    h.answers['$model.chat'] = h.answers['$model.chatFull'] = mock;
    const old = 'Suppose an imaginary lighthouse is made of amber glass.';
    await h.screen(old, fresh: false);
    await HaleyHeadlessTurn.answerInPlace(old);
    final count = prompts.length;
    await h.screen('what time is it', fresh: false);
    expect(prompts, hasLength(count));
    await h.screen('Let us keep talking.', fresh: false);
    expect(prompts.last, contains('amber glass'));
    await HaleyHeadlessTurn.answerInPlace('Would it need shade?');
    expect(prompts.last, contains('amber glass'));

    final prior = await HaleyChatBoundary.current();
    await h.screen('stop listening', fresh: false);
    expect(h.spoken, contains('only listen for my name'));
    await h.screen('Let us discuss a fictional cotton umbrella.', fresh: false);
    expect(prompts.last, isNot(contains('amber glass')));
    await HaleyHeadlessTurn.answerInPlace('What kind is best for a fictional umbrella?');
    expect(prompts.last, isNot(contains('amber glass')));
    expect(await HaleyChatBoundary.current(), isNot(prior));
  });

  test('a late old wake reply cannot reattach after an explicit New Chat', () async {
    final h = await HaleyBothWays.start(binding, standIn: false);
    final original = HaleyHeadlessTurn.answerForTest;
    final started = Completer<void>();
    final release = Completer<String>();
    HaleyHeadlessTurn.answerForTest = (_) async {
      started.complete();
      return release.future;
    };
    addTearDown(() => HaleyHeadlessTurn.answerForTest = original);
    final pending = HaleyHeadlessTurn.answerInPlace('Synthetic old orange kite discussion.');
    await started.future;
    final reset = await HaleyAppControl.instance.answer('open new chat', withoutScreen: true);
    expect(reset?.spoken, contains('Started a new chat'));
    release.complete('This older answer should not be carried over.');
    expect(await pending, isNull);
    expect(HaleyHeadlessTurn.recentTurns(), isEmpty);
    expect(h.asked, isEmpty);
  });
}

final class _NewChatHost implements HaleyAppHost {
  final opens = <AppPage>[];

  @override
  Future<bool> openPage(AppPage page) async {
    opens.add(page);
    return page == AppPage.newChat;
  }
}
