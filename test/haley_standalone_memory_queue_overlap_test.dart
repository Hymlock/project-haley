import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_run.dart';
import 'package:private_agent/services/jarvis_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/haley_both_ways.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  test('a standalone typed memory review stays out of shared task history even during overlapping work', () async {
    final h = await HaleyBothWays.start(binding, standIn: false);
    final runs = HaleyRuns.instance;
    final service = JarvisService.instance;
    addTearDown(() => service.expireTypedMemoryReadBack(reason: 'fixture ended'));
    final stamp = List.filled(64, 'a').join();
    var commits = 0;
    h.answers['haley/owner_memory.load'] = (_) => {'status': 'EMPTY', 'version': 0};
    h.answers['haley/owner_memory.loadChecked'] = (_) =>
        {'status': 'EMPTY', 'version': 0, 'stamp': stamp};
    for (final method in ['commit', 'commitChecked', 'reset']) {
      h.answers['haley/owner_memory.$method'] = (_) {
        commits++;
        return {'status': 'WRITE_FAILED', 'version': 0};
      };
    }
    const value = 'moonlit snow';
    await h.screen('remember that my QA slate is $value', before: () async {
      runs.begin('Unrelated synthetic long task', ['Background work fixture']).show();
    });
    expect(h.spoken.toLowerCase(), contains(value));
    expect(service.typedMemoryReadBack?.armed, false);
    expect(h.asked, isEmpty);
    expect(commits, 0);
    final prefs = await SharedPreferences.getInstance();
    String? saved;
    for (var i = 0; i < 100; i++) {
      await prefs.reload();
      saved = prefs.getString('haley_runs_v1');
      if (saved?.contains('Background work fixture') == true) break;
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    expect(saved, contains('Background work fixture'));
    expect(saved, isNot(contains(value)));
    expect(runs.runs.where((run) => run.shown).map((run) => run.toJson()).toString(),
        isNot(contains(value)));
    expect(runs.runs.single.steps.single.text, 'Background work fixture');
    await h.screen('yes', fresh: false);
    expect(commits, 0, reason: 'a yes before rendering must not write');

    await h.screen('remember that my QA slate is $value', fresh: false);
    final card = service.typedMemoryReadBack!;
    service.acknowledgeTypedReadBack(card.id);
    expect(service.typedMemoryReadBack?.armed, true);
    await h.screen('no', fresh: false);
    expect(service.typedMemoryReadBack, isNull);
    expect(commits, 0);
    expect(runs.runs.single.steps.single.text, 'Background work fixture');
    await prefs.reload();
    expect(prefs.getString('haley_runs_v1'), isNot(contains(value)));
  });
}

