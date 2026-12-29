// The card's answers carry the last few turns, and the owner's notes are never cut mid-word.
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_headless_turn.dart';
import 'package:private_agent/services/personality_service.dart';

void main() {
  test('the last turns are kept for follow-ups and dropped after ten quiet minutes', () {
    var now = DateTime(2026, 12, 10, 20);
    HaleyHeadlessTurn.turnClock = () => now;
    addTearDown(() => HaleyHeadlessTurn.turnClock = DateTime.now);
    for (var i = 0; i < 6; i++) {
      HaleyHeadlessTurn.keepTurn('question $i', 'answer $i');
    }
    final turns = HaleyHeadlessTurn.recentTurns();
    expect(turns, hasLength(8));
    expect(turns.first, {'role': 'user', 'content': 'question 2'});
    expect(turns.last, {'role': 'assistant', 'content': 'answer 5'});
    now = now.add(const Duration(minutes: 11));
    expect(HaleyHeadlessTurn.recentTurns(), isEmpty);
  });

  test('notes are cut at a sentence end, or at a whole word', () {
    expect(PersonalityService.cutClean('She likes tea. She dislikes copies of things.', 24), 'She likes tea.');
    expect(PersonalityService.cutClean('Not copied from anywhere else at all', 10), 'Not copied');
    expect(PersonalityService.cutClean('Not copied from anywhere', 8), 'Not');
    expect(PersonalityService.cutClean('short', 30), 'short');
  });
}
