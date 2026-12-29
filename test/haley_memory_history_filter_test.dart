import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_memory_history_filter.dart';

void main() {
  test('local word and person filters use complete words across both sides of a conversation', () {
    final f = MemoryHistoryFilter('ANN orbit');
    expect(f.matches(['Ann asked', 'The orbit was blue.']), isTrue);
    expect(f.matches(['Joanne asked', 'The orbit was blue.']), isFalse);
    expect(f.matches(['Ann asked', 'Her neighbor answered.']), isFalse);
  });

  test('person and topic intersect within owner text, day and general query', () {
    final start = DateTime(2026, 12, 15);
    final filter = MemoryHistoryFilter('orbit', from: start, until: DateTime(2026, 12, 16),
        person: 'Ann Lee', topic: 'blue moon');
    bool matches(String user, String reply, int time) => filter.matchesOwner(user) &&
        filter.matches([user, reply], timestamp: time);
    final at = start.millisecondsSinceEpoch;
    expect(matches('Ann Lee on blue-moon', 'orbit', at), isTrue);
    expect(matches('Ann Lee on blue moon', 'orbit', at - 1), isFalse);
    expect(matches('Joann Lee on blue moon', 'Ann Lee orbit', at), isFalse);
    expect(matches('Ann or Lee on blue moon', 'orbit', at), isFalse);
    expect(matches('Ann Lee', 'blue moon orbit', at), isFalse);
    expect(matches('Ann Lee on blue moon', 'unrelated', at), isFalse);
    expect(MemoryHistoryFilter('', person: 'Li Li').matchesOwner('Li'), isFalse);
    expect(MemoryHistoryFilter('', person: '...').matchesOwner('anything'), isFalse);
  });

  test('large history keeps older names, punctuation and Unicode boundaries exact', () {
    final filter = MemoryHistoryFilter('tent', person: 'Alex Kim', topic: 'blue tent');
    final matches = <int>[];
    for (var i = 0; i < 9000; i++) {
      final message = i % 150 == 0
          ? 'Ask ALEX-Kim about the BLUE, tent.'
          : i.isEven ? 'Alex Kimura has a blue tent' : 'An unrelated exchange $i';
      if (filter.matchesOwner(message) && filter.matches([message])) matches.add(i);
    }
    expect(matches, List.generate(60, (i) => i * 150));
    expect(MemoryHistoryFilter('', person: 'Ren\u00e9e').matchesOwner('REn\u00e9e arrived'), isTrue);
    expect(MemoryHistoryFilter('', person: 'Ren\u00e9e').matchesOwner('Ren\u00e9es'), isFalse);
  });

  test('date filter includes the full selected day and rejects unknown dates', () {
    final day = DateTime(2026, 12, 15), next = DateTime(2026, 12, 16);
    final f = MemoryHistoryFilter('', from: day, until: next);
    expect(f.matches([], timestamp: day.millisecondsSinceEpoch), isTrue);
    expect(f.matches([], timestamp: next.millisecondsSinceEpoch - 1), isTrue);
    expect(f.matches([], timestamp: next.millisecondsSinceEpoch), isFalse);
    expect(f.matches(['undated']), isFalse);
  });
}

