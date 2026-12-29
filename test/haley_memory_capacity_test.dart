import 'dart:async';
import 'dart:convert';
import 'package:private_agent/services/haley_experience.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:private_agent/services/haley_memory.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/owner_memory.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  for (final count in [200, 500, 501, 2000, 20000]) {
    test('open $count synthetic fact slots and try one new fact', () async {
      final payload = jsonEncode({
        'schema': 2, 'floor': count,
        'entries': List.generate(count, (i) =>
            MemoryEntry('id$i', MemoryKind.fact, 'fact $i', 'synthetic', i + 1, 1).toJson()),
      });
      final backend = FakeMemoryBackend()..payload = payload..version = 1;
      final memory = await OwnerMemory.openBackend(backend);
      expect(memory.broken, count > 500);
      if (count > 500) return;
      expect(memory.live.length, count);
      final result = await memory.handle('remember my locker is blue', MemorySource.ownerTyped);
      expect(result, count == 500 ? contains('full') : contains('yes'));
    });
  }

  test('correction and Forget still work with every fact slot occupied', () async {
    SharedPreferences.setMockInitialValues({});
    final backend = FakeMemoryBackend()
      ..version = 1
      ..payload = jsonEncode({
        'schema': 2, 'floor': 500,
        'entries': List.generate(500, (i) =>
            MemoryEntry('id$i', MemoryKind.fact, 'fixture fact $i', 'value $i', i + 1, 1).toJson()),
      });
    final hub = HaleyMemory.instance;
    hub.useForTest(() => OwnerMemory.openBackend(backend));
    await hub.init();
    final memory = (await hub.memory())!;
    expect(memory.live, hasLength(500));
    expect(await hub.put('fixture fact 250', 'corrected teal value', MemoryKind.fact), isNull);
    expect(memory.live, hasLength(500));
    expect(memory.live.singleWhere((e) => e.subject == 'fixture fact 250').value, 'corrected teal value');
    expect(memory.past.any((e) => e['subject'] == 'fixture fact 250'), isTrue);
    expect(await hub.forget('fixture fact 250'), isNull);
    final reopened = await OwnerMemory.openBackend(backend);
    expect(reopened.live, hasLength(499));
    expect(reopened.live.any((e) => e.subject == 'fixture fact 250'), isFalse);
    expect(reopened.past.any((e) => e['subject'] == 'fixture fact 250'), isFalse);
    expect(reopened.live.singleWhere((e) => e.subject == 'fixture fact 249').value, 'value 249');
  });

  test('rolling UTF-8 budget keeps the new multilingual exchange whole and searchable', () async {
    SharedPreferences.setMockInitialValues({});
    final backend = FakeMemoryBackend();
    final hub = HaleyMemory.instance;
    hub.useForTest(() => OwnerMemory.openBackend(backend));
    await hub.init();
    await hub.recordEpisode('Retired fixture at the boundary', 'x' * (HaleyMemory.historyBytes - 650));
    expect(hub.lastHistoryError, isNull);
    expect(hub.episodes, hasLength(1));
    final previous = hub.episodes.single;
    expect(hub.historyRolloverNotice, isNull);
    expect(await hub.handleVoice('show memory usage'), isNot(contains(OwnerMemory.historyRolloverMessage)));

    const start = 'The cobalt telescope is on the balcony.';
    final phrase = '\u65e5\u672c\u8a9e ' * 65;
    final said = '$start\n$phrase\u00e9t\u00e9';
    const answer = 'Not\u00e9. \u0634\u0643\u0631\u0627. \u{1f30c}';
    final stable = backend.payload;
    backend.nextCommit = BackendStatus.writeFailed;
    await hub.recordEpisode(said, answer, intakeId: 'b17e5ca9000000000000000000000001');
    expect(hub.lastHistoryError, contains('could not save'));
    expect(backend.payload, stable);
    expect(hub.historyRolloverNotice, isNull);
    await hub.recordEpisode(said, answer, intakeId: 'b17e5ca9000000000000000000000001');
    expect(hub.lastHistoryError, isNull);
    final reopened = await OwnerMemory.openBackend(backend);
    expect(reopened.historyRolloverNotice, OwnerMemory.historyRolloverMessage);
    expect(hub.historyRolloverNotice, reopened.historyRolloverNotice);
    expect(await hub.handleVoice('show memory usage'), contains(reopened.historyRolloverNotice));
    final success = backend.version;
    await hub.recordEpisode(said, answer, intakeId: 'b17e5ca9000000000000000000000001');
    expect(backend.version, success, reason: 'a duplicate completion must not write');
    await runZoned(() async {
      expect(hub.historyRolloverNotice, isNull);
      expect(await hub.handleVoice('show memory usage'), isNot(contains(OwnerMemory.historyRolloverMessage)));
    }, zoneValues: {HaleyExperience.lockedZoneKey: () => true});
    final kept = reopened.layers['episodes'] as List;
    expect(kept, hasLength(1));
    final both = jsonEncode([previous, kept.single]);
    expect(both.length, lessThan(HaleyMemory.historyBytes));
    expect(utf8.encode(both).length, greaterThan(HaleyMemory.historyBytes));
    expect((kept.single as Map)['u'], said);
    expect((kept.single as Map)['h'], answer);
    final recalled = await hub.recall('the cobalt telescope on the balcony');
    expect(recalled.where((e) => e.layer == 'episode').any((e) => e.text.contains(start)), isTrue);
    expect(recalled.any((e) => e.text.contains(OwnerMemory.historyRolloverMessage)), isFalse);
    final backup = OwnerMemory.transferableSnapshot(backend.payload!)!;
    expect(jsonDecode(backup), isNot(contains('localHistoryRollover')));
    expect(await hub.clearEverything(), isNull);
    expect((await OwnerMemory.openBackend(backend)).historyRolloverNotice, isNull);
    expect(await OwnerMemory.carryErasures(backup, backend.payload), isNull,
        reason: 'clear lineage still rejects the old archive');
  });

  for (final count in [200, 500, 2000, 20000]) {
    test('conversation writer keeps newest rows within its separate byte budget: $count', () async {
      SharedPreferences.setMockInitialValues({});
      final rows = List.generate(count, (i) => {
        'at': i, 'u': 'Synthetic question $i', 'h': 'x' * 80, 'source': 'ownerVoice',
      });
      final backend = FakeMemoryBackend()
        ..version = 1
        ..payload = jsonEncode({'schema': 2, 'floor': 0, 'entries': [], 'layers': {'episodes': rows}});
      final hub = HaleyMemory.instance;
      hub.useForTest(() => OwnerMemory.openBackend(backend));
      await hub.init();
      await hub.recordEpisode('Another synthetic question', 'ok');
      final opened = await OwnerMemory.openBackend(backend);
      final kept = opened.layers['episodes'] as List;
      expect((kept.last as Map)['u'], 'Another synthetic question');
      expect(kept.length, count < 20000 ? count + 1 : lessThan(count));
      expect(utf8.encode(jsonEncode(kept)).length, lessThanOrEqualTo(HaleyMemory.historyBytes));
      final saved = backend.payload;
      await hub.recordEpisode('Oversized exchange', 'x' * HaleyMemory.historyBytes);
      expect(backend.payload, saved);
      expect(hub.lastHistoryError, contains('too large'));
      print('input=$count retained=${kept.length} episodeBytes=${utf8.encode(jsonEncode(kept)).length}');
    });
  }
}
