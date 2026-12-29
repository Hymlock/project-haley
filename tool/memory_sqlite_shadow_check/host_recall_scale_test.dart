// Run explicitly: flutter test --no-pub tool/memory_sqlite_shadow_check/host_recall_scale_test.dart
// Synthetic in-memory fixture on the host. This does not measure Android,
// encryption, disk, a real embedding model, or a fact-store capacity increase.
import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_memory.dart';
import 'package:private_agent/services/owner_memory.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final hub = HaleyMemory.instance;
  const buried = 'I moved the cobalt telescope to the balcony.';
  const kept = 'Example Dentist';
  final now = DateTime(2026, 12, 16, 12);
  final yesterday = DateTime(2026, 12, 15).millisecondsSinceEpoch;

  for (final count in [200, 500, 2000, 20000]) {
    test('synthetic host archive: $count complete exchanges', () async {
      SharedPreferences.setMockInitialValues({});
      final oldScorer = hub.scorer;
      hub.scorer = null;
      addTearDown(() => hub.scorer = oldScorer);
      final payload = jsonEncode({
        'schema': 2,
        'floor': 1,
        'entries': [
          MemoryEntry(
            'dentist-fixture',
            MemoryKind.fact,
            'dentist',
            kept,
            yesterday,
            1,
          ).toJson(),
        ],
        'layers': {
          'episodes': [
            {'at': yesterday, 'u': buried, 'h': 'Noted.'},
            for (var i = 1; i < count; i++)
              {'at': yesterday + i, 'u': 'Garden archive $i.', 'h': 'Noted.'},
          ],
        },
      });
      final bytes = utf8.encode(payload).length;
      final backend = FakeMemoryBackend()
        ..payload = payload
        ..version = 1;
      hub.useForTest(() => OwnerMemory.openBackend(backend), clock: () => now);
      final cold = Stopwatch()..start();
      await hub.init();
      final first = await hub.recall('cobalt telescope balcony');
      cold.stop();
      expect(first.any((hit) => hit.text.contains(buried)), isTrue);

      Future<Map<String, Object?>> measure(Future<bool> Function() run) async {
        final samples = <double>[];
        var delivered = 0;
        for (var n = 0; n < 12; n++) {
          final timer = Stopwatch()..start();
          final matched = await run();
          timer.stop();
          if (matched) delivered++;
          samples.add(timer.elapsedMicroseconds / 1000);
        }
        samples.sort();
        return {
          'samples': samples.length,
          'matches': delivered,
          'p50_ms': samples[(samples.length - 1) ~/ 2],
          'p95_ms':
              samples[min(
                samples.length - 1,
                (samples.length * .95).ceil() - 1,
              )],
        };
      }

      final exact = await measure(
        () async =>
            (await hub.answerQuestion(
              'Who is my dentist?',
              budget: const Duration(milliseconds: 500),
            ))?.contains(kept) ==
            true,
      );
      final dated = await measure(
        () async =>
            (await hub.answerDayHistory(
              'what did we talk about yesterday',
              active: () => true,
            ))?.contains('$count saved exchanges') ==
            true,
      );
      final lexical = await measure(
        () async => (await hub.recall(
          'cobalt telescope balcony',
        )).any((hit) => hit.text.contains(buried)),
      );
      final schedule = Stopwatch()..start();
      var priorTick = 0, longestGap = 0, ticks = 0;
      final ticker = Timer.periodic(const Duration(milliseconds: 2), (_) {
        final at = schedule.elapsedMicroseconds;
        longestGap = max(longestGap, at - priorTick);
        priorTick = at;
        ticks++;
      });
      final optional = await measure(
        () async =>
            (await hub.prepare('cobalt telescope balcony')).contains(buried),
      );
      ticker.cancel();
      longestGap = max(longestGap, schedule.elapsedMicroseconds - priorTick);
      expect(exact['matches'], 12);
      expect(dated['matches'], 12);
      expect(lexical['matches'], 12);
      // Deliberately no elapsed-time assertion: shared Windows test load can change it.
      // ignore: avoid_print
      print(
        'HOST_SYNTHETIC_RECALL ' +
            jsonEncode({
              'episodes': count,
              'serialized_bytes': bytes,
              'cold_word_ms': cold.elapsedMicroseconds / 1000,
              'exact': exact,
              'dated': dated,
              'word': lexical,
              'optional_context': optional,
              'timer_ticks': ticks,
              'longest_event_gap_ms': longestGap / 1000,
            }),
      );
    });
  }
}
