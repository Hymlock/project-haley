import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_memory.dart';
import 'package:private_agent/services/owner_memory.dart';
import 'package:shared_preferences/shared_preferences.dart';

// Small synthetic owned-replay checks inspired by the LongMemEval and LoCoMo task
// categories. They are not a run of either public benchmark and use no model judge.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final root = Platform.environment['HALEY_MEMORY_BENCH_ROOT'];
  test('opt-in replay quality and abstention receipt', () async {
    SharedPreferences.setMockInitialValues({});
    final dir = await Directory(root!).createTemp('haley-replay-synthetic-');
    addTearDown(() => dir.delete(recursive: true));
    final file = FileMemoryBackend('${dir.path}${Platform.pathSeparator}replay.memory');
    final memory = await OwnerMemory.openBackend(file);
    final hub = HaleyMemory.instance;
    var now = DateTime(2026, 12, 11, 14);
    hub.useForTest(() async => memory, clock: () => now);
    hub.scorer = null;
    await hub.init();
    final scores = <String, bool>{};

    Future<void> named(String subject, String value) async {
      final failure = await memory.commitChanges(source: MemorySource.ownerTyped,
        upserts: [(subject: subject, value: value, kind: MemoryKind.fact, source: 'said')]);
      expect(failure, isNull);
    }

    await named('name', 'Jordan');
    await named("dog's name", 'Maple');
    scores['exact_qualified_fact'] =
        (await hub.answerQuestion('what is my dog name'))?.contains('Maple') ?? false;
    scores['separate_owner_fact'] =
        (await hub.answerQuestion('what is my name'))?.contains('Jordan') ?? false;
    await hub.recordEpisode('We planned a pottery lesson with cobalt glaze', 'Cobalt glaze is on the list.');

    now = DateTime(2026, 12, 14, 14);
    await named("dog's name", 'Juniper');
    await hub.recordEpisode('We booked an orchestra rehearsal for Saturday', 'Saturday rehearsal noted.');
    final corrected = await hub.answerQuestion("what is my dog's name?");
    scores['knowledge_update'] = corrected != null && corrected.contains('Juniper') && !corrected.contains('Maple');

    now = DateTime(2026, 12, 15, 14);
    Future<String> earlier(String question) async => (await hub.recall(question)).map((r) => r.text).join(' ');
    final week = await earlier('What did we talk about this week?');
    final yesterday = await earlier('What did we talk about yesterday?');
    final namedDate = await earlier('What did we talk about December 11?');
    scores['multi_session'] = week.contains('cobalt glaze') && week.contains('orchestra rehearsal');
    scores['relative_date'] = yesterday.contains('orchestra rehearsal') && !yesterday.contains('cobalt glaze');
    scores['absolute_date'] = namedDate.contains('cobalt glaze') && !namedDate.contains('orchestra rehearsal');
    final missing = await hub.answerQuestion("what is my cat's name?");
    scores['abstention'] = missing == 'I do not have that saved.';

    final lost = await memory.commitChanges(source: MemorySource.ownerTyped, erase: ["dog's name"]);
    expect(lost, isNull);
    final afterForget = await hub.answerQuestion("what is my dog's name?");
    scores['explicit_erase'] = afterForget == 'I do not have that saved.';

    final passed = scores.values.where((pass) => pass).length;
    print('HALEY_MEMORY_QUALITY ${jsonEncode({'commit':
      Platform.environment['HALEY_MEMORY_BENCH_HEAD'] ?? 'unspecified',
      'mode': 'synthetic host production routes; no semantic model or real conversations',
      'passed': passed, 'total': scores.length, 'cases': scores})}');
    expect(passed, scores.length, reason: 'regression cases: $scores');
  }, skip: root == null ? 'Set HALEY_MEMORY_BENCH_ROOT to a D: scratch folder.' : false);
}
