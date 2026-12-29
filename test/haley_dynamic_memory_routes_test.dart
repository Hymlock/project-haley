import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_memory.dart';
import 'package:private_agent/services/haley_headless_turn.dart';
import 'package:private_agent/services/jarvis_service.dart';
import 'package:private_agent/services/haley_personality_growth.dart';
import 'package:private_agent/services/owner_memory.dart';

import 'support/haley_both_ways.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();

  test('ordinary chat learns, wake corrects, and exact Forget reaches both surfaces', () async {
    final h = await HaleyBothWays.start(binding, standIn: false);
    final hub = HaleyMemory.instance;
    final backend = FakeMemoryBackend();
    hub.useForTest(() => OwnerMemory.openBackend(backend));
    HaleyPersonalityGrowth.instance.useMemoryForTest(hub.memory);
    await hub.init();
    // Both entry points have their own gate against the same on-device store.
    // The fake platform channel shares the same durable fixture as afterTurn.
    const channel = MethodChannel('haley/owner_memory');
    binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (call) async {
      final stamp = 'a' * 64;
      final args = call.arguments;
      if (call.method == 'commitChecked') expect((args as Map)['stamp'], stamp);
      final state = switch (call.method) {
        'load' || 'loadChecked' => await backend.load(),
        'commit' || 'commitChecked' => await backend.commit(
            (args as Map)['expected'] as int, (args as Map)['payload'] as String),
        _ => throw StateError('Unexpected memory call: ${call.method}'),
      };
      return {
        'status': state.status.name.toUpperCase(),
        'version': state.version,
        'payload': state.payload,
        if (call.method == 'loadChecked') 'stamp': stamp,
      };
    });
    addTearDown(() => binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, null));
    addTearDown(hub.resetForTest);
    HaleyHeadlessTurn.resetMemoryForTest();
    addTearDown(HaleyHeadlessTurn.resetMemoryForTest);
    const subject = 'qa violet juniper binder';

    Future<String?> value() async {
      final m = (await hub.memory())!;
      await m.refresh();
      return m.live.where((e) => e.subject == subject).firstOrNull?.value;
    }

    Future<void> waitFor(String expected) async {
      for (var n = 0; n < 30; n++) {
        if (await value() == expected) return;
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }
      expect(await value(), expected, reason: [h.spoken, h.result, h.trace].join(" "));
    }

    await h.screen('My qa violet juniper binder is copper orchard');
    await waitFor('copper orchard');
    await h.screen('What is my qa violet juniper binder');
    expect(h.spoken, contains('copper orchard'));
    expect(h.asked, isEmpty);

    final card = await h.card('Actually my qa violet juniper binder is silver meadow');
    expect(h.spoken, contains('silver meadow'), reason: [card, h.result, h.trace].join(' '));
    await waitFor('silver meadow');
    await h.screen('What is my qa violet juniper binder');
    expect(h.spoken, contains('silver meadow'));
    expect(h.spoken, isNot(contains('copper orchard')));
    expect(h.asked, isEmpty);

    // Learn a separate ordinary fact and align both surfaces on the correction.
    const other = 'qa amber kite case';
    await h.screen('My $other is teahouse beacon');
    final memory = (await hub.memory())!;
    await memory.refresh();
    expect(memory.live.singleWhere((entry) => entry.subject == other).value, 'teahouse beacon');
    await h.card('What is my $subject');
    expect(h.spoken, contains('silver meadow'));
    expect(h.asked, isEmpty);

    await h.screen('Forget my $subject', fresh: false);
    final jarvis = JarvisService.instance;
    final review = jarvis.typedMemoryReadBack;
    expect(review, isNotNull, reason: [h.spoken, h.trace].join(' '));
    expect(review!.text, contains('silver meadow'));
    expect(review.armed, isFalse);
    expect(await value(), 'silver meadow', reason: 'preview alone never changes storage');
    jarvis.acknowledgeTypedReadBack(review.id);
    expect(jarvis.typedMemoryReadBack?.armed, isTrue);
    await jarvis.confirmTypedReadBack(review.id);
    expect(jarvis.lastJarvisSpeech, startsWith('Forgotten.'));
    expect(await value(), isNull);

    // Keep the existing wake engine alive across the app-side Forget.
    await h.card('What is my $subject', fresh: false);
    expect(h.spoken, isNot(contains('silver meadow')));
    expect(h.spoken, isNot(contains('copper orchard')));
    expect(h.spoken.toLowerCase(), matches(RegExp(r'not (?:have|know|find)|nothing saved|no saved')));
    expect(h.asked, isEmpty, reason: 'a known missing personal fact is not guessed by a model');
    await h.card('What is my $other', fresh: false);
    expect(h.spoken, contains('teahouse beacon'));
    expect(h.asked, isEmpty);
    final reopened = await OwnerMemory.openBackend(backend);
    final episodes = (reopened.layers['episodes'] as List).cast<Map>();
    final retainedOwnerWords = episodes.map((episode) => '${episode['u']}').join('\n');
    expect(retainedOwnerWords, contains('My $other is teahouse beacon'));
    expect(retainedOwnerWords, isNot(contains('copper orchard')));
    expect(retainedOwnerWords, isNot(contains('silver meadow')));
  });
}
