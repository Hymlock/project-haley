import 'dart:convert';
import 'package:haley_core/link_merge.dart' as link;
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/owner_memory.dart';
import 'package:private_agent/services/haley_memory.dart';
import 'package:private_agent/services/sealed_fact_text.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late FakeMemoryBackend store;
  late OwnerMemory gate;
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    store = FakeMemoryBackend();
    gate = await OwnerMemory.openBackend(store);
  });
  Future<void> confirm(String input) async {
    final reply = await gate.handle(input, MemorySource.ownerTyped);
    expect(gate.pendingChallenge, isNotNull, reason: reply == null || reply.length < 120 ? reply : reply.substring(0, 120));
    await gate.answer('yes', source: MemorySource.ownerTyped, dedicatedTurn: true, challenge: gate.pendingChallenge);
  }

  for (final size in [200, 201, 4096]) {
    test('exact text and backup at $size', () async {
      final value = 'Z' * size;
      await confirm('remember my project is $value');
      final raw = jsonDecode(store.payload!);
      expect(raw['schema'], size > 200 ? 3 : 2);
      final span = raw['outbox']['p'].single['sp'].single;
      expect('remember my project is $value'.substring(span['s'], span['e']), value);
      if (size > 200) {
        expect(raw['factText'][raw['entries'].single['textRef']], value);
        expect(value.allMatches(store.payload!).length, 1);
      }
      expect((await OwnerMemory.openBackend(store)).live.single.value, value);
      final backup = await OwnerMemory.carryErasures(store.payload!, null);
      expect(SealedFactText.decode(backup!)['entries'].single['value'], value);
    });
  }
  test('reject oversized instead of clipping', () async {
    await gate.handle('remember my project is ${"z" * 4097}', MemorySource.ownerTyped);
    expect(gate.pendingChallenge, isNull);
    expect(store.payload, isNull);
  });
  test('forget removes long text and fences old backup', () async {
    final value = 'Blue café ' * 30 + 'Finish!';
    await confirm('remember my project is $value');
    final old = store.payload!;
    expect((await OwnerMemory.openBackend(store)).live.single.value, value);
    await confirm('forget my project');
    expect(store.payload, isNot(contains('Finish')));
    final restored = await OwnerMemory.carryErasures(old, store.payload);
    expect(restored ?? '', isNot(contains('Finish')));
  });
  test('long erasure matches full phrase only, even late in a chat', () {
    final prefix = 'same words ' * 17;
    final marks = link.erasureMarks('project', '${prefix}blue');
    expect(link.mentionsErased(marks, 'I said ${prefix}green'), isFalse);
    expect(link.mentionsErased(marks, 'I said ${prefix}blue today'), isTrue);
    expect(link.mentionsErased(marks, '${"other " * 4100}${prefix}blue'), isTrue);
  });
  test('legacy opaque erasure still matches a 25-plus-word short stored fact', () {
    final value = 'the ${'old ' * 29}green';
    expect(value.length, lessThanOrEqualTo(200));
    final marks = {link.digest(['v', link.canonical(value)]), link.digest(['p', 'the'])};
    expect(link.mentionsErased(marks, '${'elsewhere ' * 4100}$value'), isTrue);
    expect(link.mentionsErased(marks, '${value.replaceFirst('green', 'orange')} today'), isFalse);
  });

  test('multilingual long correction, tidy undo, and stale archive cannot revive erased history', () async {
    final before = 'é猫🌱' * 1024;
    final corrected = 'ò墨🧊' * 1024;
    expect(before.length, 4096);
    expect(corrected.length, 4096);
    await confirm('remember my project is $before');
    final unrelated = {'at': 2, 'u': 'unrelated synthetic discussion', 'h': 'ok'};
    final prior = {'at': 1, 'u': before, 'h': 'ok'};
    expect(await gate.commitLayers((_) => {'episodes': [prior, unrelated]}, MemorySource.ownerTyped), isNull);
    final archive = store.payload!;

    await confirm('change my project to $corrected');
    expect(gate.live.single.value, corrected);
    expect(gate.past.single['value'], before);
    final hub = HaleyMemory.instance;
    hub.useForTest(() => OwnerMemory.openBackend(store));
    addTearDown(() => hub.useForTest(() async => null));
    final active = (await hub.memory())!;
    expect(await hub.applyTidy(TidyPlan(revision: active.syncVersion,
      forget: [(subject: 'project', keeps: 'unrelated')])), isNull);
    expect((await OwnerMemory.openBackend(store)).live, isEmpty);
    expect(await hub.undoTidy(), startsWith('Done'));
    expect((await OwnerMemory.openBackend(store)).live.single.value, corrected);

    expect(await gate.commitChanges(source: MemorySource.ownerTyped, forget: ['project']), isNull);
    expect(gate.live, isEmpty);
    final marks = {...link.erasureMarks('project', before), ...link.erasureMarks('project', corrected)};
    expect(await gate.commitChanges(source: MemorySource.ownerTyped, wiped: marks,
      forgotten: {link.fact('project', before), link.fact('project', corrected)}), isNull);
    expect(store.payload, isNot(contains(before)));
    expect(store.payload, isNot(contains(corrected)));

    final restored = await OwnerMemory.carryErasures(archive, store.payload);
    expect(restored, isNotNull);
    expect(restored, isNot(contains(before)));
    expect(restored, contains('unrelated synthetic discussion'));
    final replica = link.SyncReplica()..merge({
      'v': 1, 'records': [], 'forgotten': [], 'dead': [], 'erased': marks.toList(),
    });
    final late = link.journalRow('episodes', prior);
    final safe = link.journalRow('episodes', unrelated);
    replica.merge({'v': 1, 'records': [late, safe], 'forgotten': [], 'dead': []});
    expect(replica.records.keys, [safe['id']]);
  });

  test('fresh local long marks need only hinted lengths, while old marks still work by default', () {
    final value = 'the old records ' * 14 + 'unique finish';
    final marks = link.erasureMarks('project', value);
    expect(link.mentionsErased(marks, 'before $value after', mayHaveLegacyLong: false), isTrue);
    expect(link.mentionsErased(marks, 'before ${value.replaceFirst('finish', 'start')} after',
        mayHaveLegacyLong: false), isFalse);
  });
  test('broken reference fails closed', () async {
    await confirm('remember my project is ${"z" * 300}');
    final raw = jsonDecode(store.payload!);
    raw['entries'].single['textRef'] = 'wrong';
    store.payload = jsonEncode(raw);
    expect((await OwnerMemory.openBackend(store)).broken, isTrue);
    expect(await OwnerMemory.carryErasures(store.payload!, null), isNull);
  });
}
