import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_personality_growth.dart';
import 'package:private_agent/services/owner_memory.dart';

import 'support/haley_both_ways.dart';

void main() => registerPersonalityReviewTest();

void registerPersonalityReviewTest() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  const words = 'self evolve';

  test('wake opens the real foreground review without acting or speaking the notes', () async {
    final h = await HaleyBothWays.start(binding, standIn: false);
    final growth = HaleyPersonalityGrowth.instance;
    final backend = FakeMemoryBackend();
    growth.useMemoryForTest(() => OwnerMemory.openBackend(backend));
    addTearDown(() => growth.useMemoryForTest(() async => null));
    await growth.init();
    await growth.setLearnFromWhatYouTellMe(true);
    await growth.observe('shorter please');

    await h.card(words, unlocked: false);
    expect(h.result['launch'], isNull);
    expect(h.spoken, contains('Unlock'));
    expect(growth.awaitingAnswer, isFalse);

    await h.card(words);
    expect(h.result['launch'], 'haley-app');
    expect(h.result['words'], words);
    expect(h.spoken, isNot(contains('Keep replies short.')));
    expect(growth.awaitingAnswer, isFalse);
    expect(growth.lines, isEmpty);

    // Replay exactly what the wake handoff supplies into the real app dispatcher.
    await h.screen(h.result['words'] as String);
    expect(h.spoken, contains('Keep replies short.'));
    expect(h.spoken, contains('Save this?'));
    expect(growth.awaitingAnswer, isTrue);
    expect(growth.lines, isEmpty);
    expect(await growth.answer('no'), 'Okay, nothing changed.');
    expect(growth.lines, isEmpty);
  });
}

