import 'package:flutter_test/flutter_test.dart';

import 'support/haley_both_ways.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  test('spoken Steps dates use local history boundaries, not today by default', () async {
    final h = await HaleyBothWays.start(binding, standIn: false);
    final queries = <Map>[];
    h.answers['haley/sensor_record.status'] = (_) => {'step_tracking': true};
    h.answers['haley/sensor_record.buckets'] = (args) {
      final a = args! as Map;
      queries.add(a);
      return {'steps_total': [{'start': a['from'], 'n': 2, 'inc': 37}]};
    };
    final now = DateTime.now();
    for (final on in [h.screen, h.card]) {
      for (final (words, from, until) in [
        ('how many steps did I take last month', DateTime(now.year, now.month - 1), DateTime(now.year, now.month)),
        ('how many steps did I take on 2025-02-14', DateTime(2025, 2, 14), DateTime(2025, 2, 15)),
        ('how many steps did I take on February 29, 2024', DateTime(2024, 2, 29), DateTime(2024, 3, 1)),
        ('how many steps did I take on March 9, 2025', DateTime(2025, 3, 9), DateTime(2025, 3, 10)),
      ]) {
        queries.clear();
        await on(words);
        expect(queries, hasLength(1), reason: words + h.trace.toString());
        expect(queries.single['streams'], ['steps_total']);
        expect(queries.single['from'], from.millisecondsSinceEpoch, reason: words);
        expect(queries.single['to'], until.millisecondsSinceEpoch, reason: words);
        expect(h.spoken, contains('37 steps'));
        expect(h.spoken, isNot(contains('today')));
        expect(h.asked, isEmpty);
      }
      for (final words in [
        'how many steps did I take on 2025-02-30',
        'how many steps did I take on February 29, 2025',
        'how many steps did I take on 2099-02-14',
        'how many steps did I take during the spring festival',
      ]) {
        queries.clear();
        await on(words);
        expect(queries, isEmpty, reason: words);
        expect(h.spoken, contains('could not read that date'), reason: words);
        expect(h.asked, isEmpty);
      }
    }
  });
}

